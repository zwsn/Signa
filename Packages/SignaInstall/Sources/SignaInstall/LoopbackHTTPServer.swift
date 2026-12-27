import Foundation
import Network

public enum LoopbackServerError: LocalizedError {
    case fileMissing(String)
    case fileChanged
    case listenerFailed(String)
    case invalidRoutePath(String)

    public var errorDescription: String? {
        switch self {
        case .fileMissing(let path):
            "Package file not found at \(path)."
        case .fileChanged:
            "The package no longer matches its recorded metadata."
        case .listenerFailed(let message):
            "Local HTTP server failed: \(message)"
        case .invalidRoutePath:
            "Package and icon routes must use distinct absolute paths."
        }
    }
}

public struct RequestLogEntry: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let remoteAddress: String
    public let method: String
    public let path: String
    public let userAgent: String
    public let rangeHeader: String?
    public let statusCode: Int
    public let bytesSent: Int64
    public let note: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        remoteAddress: String,
        method: String,
        path: String,
        userAgent: String,
        rangeHeader: String?,
        statusCode: Int,
        bytesSent: Int64,
        note: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.remoteAddress = remoteAddress
        self.method = method
        self.path = path
        self.userAgent = userAgent
        self.rangeHeader = rangeHeader
        self.statusCode = statusCode
        self.bytesSent = bytesSent
        self.note = note
    }
}

/// Network.framework loopback file server supporting HEAD, GET and Range.
public final class LoopbackHTTPServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.signa.loopback-http-server")
    private let queueKey = DispatchSpecificKey<Void>()
    private var listener: NWListener?
    private var pendingStart: CheckedContinuation<UInt16, Error>?
    private var readyPort: UInt16?

    // The server queue owns open files. A peer reset may terminate a connection
    // before Network.framework processes its last send completion.
    struct ActiveConnection {
        let connection: NWConnection
        var file: FileHandle?

        mutating func closeFile() {
            try? file?.close()
            file = nil
        }
    }

    // Shared with the request and streaming extensions on the server queue.
    var activeConnections: [ObjectIdentifier: ActiveConnection] = [:]
    private(set) var fileURL: URL?
    private(set) var fileSize: Int64 = 0
    private(set) var routePath: String = "/app.ipa"
    private(set) var icon: (path: String, data: Data)?
    private var onLog: (@Sendable (RequestLogEntry) -> Void)?
    private(set) var onProgress: (@Sendable (_ bytesTransferred: Int64, _ totalBytes: Int64) -> Void)?
    var deliveredRanges = DeliveredRanges()
    var lastReportedBytes: Int64 = 0
    var lastProgressReportUptimeNanos: UInt64 = 0

    public var boundPort: UInt16? { onQueue { readyPort } }
    var activeConnectionCount: Int { onQueue { activeConnections.count } }

    public init() {
        queue.setSpecific(key: queueKey, value: ())
    }

    // stop() can also be called by an onLog/onProgress callback on this queue.
    private func onQueue<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return body() }
        return queue.sync(execute: body)
    }

    deinit {
        stop()
    }

    /// This checks the PNG signature only, without decoding untrusted image data.
    public static func hasPNGSignature(_ data: Data) -> Bool {
        data.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
    }

    public func start(
        servingFileAt fileURL: URL,
        routePath: String = "/app.ipa",
        expectedFileSize: Int64? = nil,
        modifiedNoLaterThan: Date? = nil,
        iconData: Data? = nil,
        iconRoutePath: String? = nil,
        onLog: (@Sendable (RequestLogEntry) -> Void)? = nil,
        onProgress: (@Sendable (_ bytesTransferred: Int64, _ totalBytes: Int64) -> Void)? = nil
    ) async throws -> UInt16 {
        guard routePath.hasPrefix("/") else {
            throw LoopbackServerError.invalidRoutePath(routePath)
        }
        if let iconRoutePath {
            guard iconRoutePath.hasPrefix("/"), iconRoutePath != routePath,
                  !iconRoutePath.contains("?"), !iconRoutePath.contains("#") else {
                throw LoopbackServerError.invalidRoutePath(iconRoutePath)
            }
        }
        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        } catch CocoaError.fileReadNoSuchFile {
            throw LoopbackServerError.fileMissing(fileURL.path)
        }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        // Reuse the stat needed for HTTP ranges. This detects obvious changes,
        // not same-size replacements with a preserved timestamp.
        guard attrs[.type] as? FileAttributeType == .typeRegular else { throw LoopbackServerError.fileChanged }
        if let expectedFileSize, size <= 0 || size != expectedFileSize { throw LoopbackServerError.fileChanged }
        if let modifiedNoLaterThan {
            // Persisted ISO-8601 dates have second precision.
            guard let modified = attrs[.modificationDate] as? Date,
                  floor(modified.timeIntervalSince1970) <= floor(modifiedNoLaterThan.timeIntervalSince1970)
            else { throw LoopbackServerError.fileChanged }
        }

        try Task.checkCancellation()

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.acceptLocalOnly = true

        let listener: NWListener
        do {
            // Dual-stack ephemeral port on loopback interface so 127.0.0.1, localhost, and [::1] connect cleanly.
            listener = try NWListener(using: params, on: .any)
        } catch {
            throw LoopbackServerError.listenerFailed(error.localizedDescription)
        }

        return try await withTaskCancellationHandler {
            let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
                onQueue {
                    guard !Task.isCancelled else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    stopInternal()
                    self.fileURL = fileURL
                    self.fileSize = size
                    self.routePath = routePath
                    if let iconRoutePath, let iconData, Self.hasPNGSignature(iconData) {
                        self.icon = (iconRoutePath, iconData)
                    }
                    self.onLog = onLog
                    self.onProgress = onProgress
                    self.listener = listener
                    pendingStart = continuation

                    listener.stateUpdateHandler = { [weak self, weak listener] state in
                        guard let self, let listener, self.listener === listener else { return }
                        switch state {
                        case .ready:
                            guard let port = listener.port?.rawValue else {
                                self.stopInternal(error: LoopbackServerError.listenerFailed("Missing bound port"))
                                return
                            }
                            self.readyPort = port
                            let pending = self.pendingStart
                            self.pendingStart = nil
                            pending?.resume(returning: port)
                        case .failed(let error), .waiting(let error):
                            self.stopInternal(error: LoopbackServerError.listenerFailed(error.localizedDescription))
                        case .cancelled:
                            self.stopInternal()
                        default:
                            break
                        }
                    }
                    listener.newConnectionHandler = { [weak self, weak listener] connection in
                        guard let self, let listener, self.listener === listener else {
                            connection.cancel()
                            return
                        }
                        self.handleNewConnection(connection)
                    }
                    listener.start(queue: queue)
                }
            }
            try Task.checkCancellation()
            return port
        } onCancel: {
            self.queue.async { [weak self] in
                guard let self, self.listener === listener else { return }
                self.stopInternal()
            }
        }
    }

    public func stop() {
        onQueue { stopInternal() }
    }

    private func stopInternal(error: Error = CancellationError()) {
        let pending = pendingStart
        pendingStart = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        readyPort = nil
        fileURL = nil
        icon = nil
        onLog = nil
        onProgress = nil
        pending?.resume(throwing: error)
        for active in activeConnections.values {
            try? active.file?.close()
            active.connection.cancel()
        }
        activeConnections.removeAll()
        deliveredRanges = DeliveredRanges()
        lastReportedBytes = 0
        lastProgressReportUptimeNanos = 0
    }

    private func handleNewConnection(_ connection: NWConnection) {
        let remoteAddress = extractHostString(from: connection.endpoint)
        guard isLoopbackAddress(remoteAddress) else {
            emitLog(
                RequestLogEntry(
                    remoteAddress: remoteAddress,
                    method: "-",
                    path: "-",
                    userAgent: "-",
                    rangeHeader: nil,
                    statusCode: 403,
                    bytesSent: 0,
                    note: "Rejected non-loopback peer"
                )
            )
            connection.cancel()
            return
        }

        let key = ObjectIdentifier(connection)
        activeConnections[key] = ActiveConnection(connection: connection)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .cancelled, .failed:
                let active = self.activeConnections.removeValue(forKey: key)
                try? active?.file?.close()
                if case .failed = state { connection.cancel() }
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveRequestHeaders(connection: connection, buffer: Data(), remoteAddress: remoteAddress)
    }

    func emitLog(_ entry: RequestLogEntry) {
        onLog?(entry)
    }

    private func extractHostString(from endpoint: NWEndpoint) -> String {
        switch endpoint {
        case .hostPort(let host, _):
            switch host {
            case .ipv4(let address):
                return "\(address)"
            case .ipv6(let address):
                return "\(address)"
            case .name(let name, _):
                return name
            @unknown default:
                return String(describing: host)
            }
        default:
            return String(describing: endpoint)
        }
    }

    private func isLoopbackAddress(_ rawHost: String) -> Bool {
        // Strip IPv6 zone identifier if present (e.g. ::1%lo0)
        let host = rawHost.split(separator: "%", maxSplits: 1).first.map(String.init) ?? rawHost
        let normalized = host.lowercased()
        return normalized == "127.0.0.1"
            || normalized == "::1"
            || normalized == "::ffff:127.0.0.1"
            || normalized == "localhost"
    }
}
