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
        case .invalidRoutePath(let path):
            "Route path '\(path)' must start with '/'."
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

/// Sorted disjoint ranges, using exclusive upper bounds. Consecutive chunks
/// extend the tail in place without sorting or rebuilding an array.
struct DeliveredRanges {
    private var ranges: [Range<Int64>] = []

    mutating func record(_ chunk: Range<Int64>) -> Int64 {
        var lower = chunk.lowerBound
        var upper = chunk.upperBound
        var limit = ranges.count
        while limit > 0, ranges[limit - 1].lowerBound > upper { limit -= 1 }
        var first = limit
        while first > 0, ranges[first - 1].upperBound >= lower {
            first -= 1
            lower = min(lower, ranges[first].lowerBound)
            upper = max(upper, ranges[first].upperBound)
        }
        if first == limit {
            ranges.insert(lower..<upper, at: first)
        } else {
            ranges[first] = lower..<upper
            if first + 1 < limit { ranges.removeSubrange((first + 1)..<limit) }
        }
        return ranges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }
}

/// Network.framework loopback file server supporting HEAD, GET and Range.
public final class LoopbackHTTPServer: @unchecked Sendable {
    private static let maxHeaderBytes = 16 * 1024
    private static let streamChunkBytes = 256 * 1024

    private let queue = DispatchQueue(label: "org.signa.loopback-http-server")
    private let queueKey = DispatchSpecificKey<Void>()
    private var listener: NWListener?
    private var pendingStart: CheckedContinuation<UInt16, Error>?
    private var readyPort: UInt16?

    // The server queue owns open files. A peer reset may terminate a connection
    // before Network.framework processes its last send completion.
    private struct ActiveConnection {
        let connection: NWConnection
        var file: FileHandle?

        mutating func closeFile() {
            try? file?.close()
            file = nil
        }
    }

    private var activeConnections: [ObjectIdentifier: ActiveConnection] = [:]
    private var fileURL: URL?
    private var fileSize: Int64 = 0
    private var routePath: String = "/app.ipa"
    private var onLog: (@Sendable (RequestLogEntry) -> Void)?
    private var onProgress: (@Sendable (_ bytesTransferred: Int64, _ totalBytes: Int64) -> Void)?
    private var deliveredRanges = DeliveredRanges()
    private var lastReportedBytes: Int64 = 0
    private var lastProgressReportUptimeNanos: UInt64 = 0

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

    public func start(
        servingFileAt fileURL: URL,
        routePath: String = "/app.ipa",
        expectedFileSize: Int64? = nil,
        modifiedNoLaterThan: Date? = nil,
        onLog: (@Sendable (RequestLogEntry) -> Void)? = nil,
        onProgress: (@Sendable (_ bytesTransferred: Int64, _ totalBytes: Int64) -> Void)? = nil
    ) async throws -> UInt16 {
        guard routePath.hasPrefix("/") else {
            throw LoopbackServerError.invalidRoutePath(routePath)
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

    private func receiveRequestHeaders(connection: NWConnection, buffer: Data, remoteAddress: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection, self.activeConnections[ObjectIdentifier(connection)] != nil else { return }
            if let error {
                self.emitLog(
                    RequestLogEntry(
                        remoteAddress: remoteAddress,
                        method: "-",
                        path: "-",
                        userAgent: "-",
                        rangeHeader: nil,
                        statusCode: 0,
                        bytesSent: 0,
                        note: "Receive error: \(error.localizedDescription)"
                    )
                )
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }

            let headerEnd = accumulated.range(of: Data("\r\n\r\n".utf8))
            // Count the terminator but not any following bytes in the same read.
            if (headerEnd?.upperBound ?? accumulated.count) > Self.maxHeaderBytes {
                let isHead = String(decoding: accumulated.prefix(5), as: UTF8.self).uppercased() == "HEAD "
                self.sendSimpleResponse(
                    connection: connection,
                    statusCode: 431,
                    reason: "Request Header Fields Too Large",
                    body: Data("Header too large\n".utf8),
                    method: isHead ? "HEAD" : "GET"
                )
                return
            }

            if let headerEnd {
                let headerData = accumulated.subdata(in: 0..<headerEnd.lowerBound)
                self.processHTTPRequest(headerData: headerData, connection: connection, remoteAddress: remoteAddress)
                return
            }

            if isComplete {
                connection.cancel()
                return
            }

            self.receiveRequestHeaders(connection: connection, buffer: accumulated, remoteAddress: remoteAddress)
        }
    }

    private func processHTTPRequest(headerData: Data, connection: NWConnection, remoteAddress: String) {
        guard let rawHeader = String(data: headerData, encoding: .utf8) ?? String(data: headerData, encoding: .isoLatin1) else {
            sendSimpleResponse(connection: connection, statusCode: 400, reason: "Bad Request", body: Data(), method: "GET")
            return
        }

        let lines = rawHeader.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendSimpleResponse(connection: connection, statusCode: 400, reason: "Bad Request", body: Data(), method: "GET")
            return
        }

        let parts = requestLine.split(separator: " ", maxSplits: 2).map(String.init)
        guard parts.count >= 2 else {
            sendSimpleResponse(connection: connection, statusCode: 400, reason: "Bad Request", body: Data(), method: "GET")
            return
        }

        let method = parts[0].uppercased()
        let rawTarget = parts[1]
        let pathOnly = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if name == "range", headers[name] != nil {
                    // Keep repeated fields subject to our single-interval policy.
                    headers[name, default: ""] += ",\(value)"
                } else {
                    headers[name] = value
                }
            }
        }
        let userAgent = headers["user-agent"] ?? "-"
        let rangeHeader = headers["range"]

        guard method == "GET" || method == "HEAD" else {
            sendSimpleResponse(
                connection: connection,
                statusCode: 405,
                reason: "Method Not Allowed",
                body: Data("Method Not Allowed\n".utf8),
                method: method
            )
            emitLog(
                RequestLogEntry(
                    remoteAddress: remoteAddress,
                    method: method,
                    path: rawTarget,
                    userAgent: userAgent,
                    rangeHeader: rangeHeader,
                    statusCode: 405,
                    bytesSent: 0,
                    note: "Unsupported method"
                )
            )
            return
        }

        guard pathOnly == routePath else {
            sendSimpleResponse(
                connection: connection,
                statusCode: 404,
                reason: "Not Found",
                body: Data("Not Found\n".utf8),
                method: method
            )
            emitLog(
                RequestLogEntry(
                    remoteAddress: remoteAddress,
                    method: method,
                    path: rawTarget,
                    userAgent: userAgent,
                    rangeHeader: rangeHeader,
                    statusCode: 404,
                    bytesSent: 0,
                    note: "Route mismatch (expected \(routePath))"
                )
            )
            return
        }

        guard let fileURL else {
            sendSimpleResponse(
                connection: connection,
                statusCode: 500,
                reason: "Internal Server Error",
                body: Data(),
                method: method
            )
            return
        }

        let total = fileSize
        var startByte: Int64 = 0
        var endByte: Int64 = max(total - 1, 0)
        var statusCode = 200
        var reason = "OK"
        var contentRangeHeader: String?

        if let rangeHeader, method == "GET" {
            switch parseByteRange(rangeHeader, totalSize: total) {
            case .valid(let start, let end):
                startByte = start
                endByte = end
                statusCode = 206
                reason = "Partial Content"
                contentRangeHeader = "bytes \(start)-\(end)/\(total)"
            case .invalid:
                let response = "HTTP/1.1 416 Range Not Satisfiable\r\n"
                    + "Accept-Ranges: bytes\r\n"
                    + "Content-Range: bytes */\(total)\r\n"
                    + "Content-Length: 0\r\n"
                    + "Cache-Control: no-store\r\n"
                    + "Connection: close\r\n\r\n"
                sendAndClose(connection: connection, data: Data(response.utf8))
                emitLog(
                    RequestLogEntry(
                        remoteAddress: remoteAddress,
                        method: method,
                        path: rawTarget,
                        userAgent: userAgent,
                        rangeHeader: rangeHeader,
                        statusCode: 416,
                        bytesSent: 0,
                        note: "Range not satisfiable"
                    )
                )
                return
            }
        }

        let contentLength: Int64 = total == 0 ? 0 : (endByte - startByte + 1)
        var responseHeader = "HTTP/1.1 \(statusCode) \(reason)\r\n"
            + "Content-Type: application/octet-stream\r\n"
            + "Accept-Ranges: bytes\r\n"
            + "Content-Length: \(contentLength)\r\n"
            + "Cache-Control: no-store\r\n"
            + "X-Content-Type-Options: nosniff\r\n"
            + "Connection: close\r\n"
        if let contentRangeHeader {
            responseHeader += "Content-Range: \(contentRangeHeader)\r\n"
        }
        responseHeader += "\r\n"

        if method == "HEAD" || contentLength == 0 {
            sendAndClose(connection: connection, data: Data(responseHeader.utf8))
            emitLog(
                RequestLogEntry(
                    remoteAddress: remoteAddress,
                    method: method,
                    path: rawTarget,
                    userAgent: userAgent,
                    rangeHeader: rangeHeader,
                    statusCode: statusCode,
                    bytesSent: 0,
                    note: method == "HEAD" ? "HEAD OK" : "Empty file"
                )
            )
            return
        }

        let key = ObjectIdentifier(connection)
        do {
            let handle = try FileHandle(forReadingFrom: fileURL)
            activeConnections[key]?.file = handle
            try handle.seek(toOffset: UInt64(startByte))
        } catch {
            activeConnections[key]?.closeFile()
            sendSimpleResponse(
                connection: connection,
                statusCode: 500,
                reason: "Internal Server Error",
                body: Data(),
                method: method
            )
            emitLog(
                RequestLogEntry(
                    remoteAddress: remoteAddress,
                    method: method,
                    path: rawTarget,
                    userAgent: userAgent,
                    rangeHeader: rangeHeader,
                    statusCode: 500,
                    bytesSent: 0,
                    note: "File open error: \(error.localizedDescription)"
                )
            )
            return
        }

        let finalStatusCode = statusCode
        connection.send(content: Data(responseHeader.utf8), completion: .contentProcessed { [weak self, weak connection, startByte] error in
            guard let self, let connection, self.activeConnections[key] != nil else { return }
            if let error {
                self.activeConnections[key]?.closeFile()
                self.emitLog(
                    RequestLogEntry(
                        remoteAddress: remoteAddress,
                        method: method,
                        path: rawTarget,
                        userAgent: userAgent,
                        rangeHeader: rangeHeader,
                        statusCode: finalStatusCode,
                        bytesSent: 0,
                        note: "Header send error: \(error.localizedDescription)"
                    )
                )
                connection.cancel()
                return
            }

            self.streamBody(
                connection: connection,
                currentOffset: startByte,
                remaining: contentLength,
                sentSoFar: 0,
                remoteAddress: remoteAddress,
                method: method,
                path: rawTarget,
                userAgent: userAgent,
                rangeHeader: rangeHeader,
                statusCode: finalStatusCode
            )
        })
    }

    private func streamBody(
        connection: NWConnection,
        currentOffset: Int64,
        remaining: Int64,
        sentSoFar: Int64,
        remoteAddress: String,
        method: String,
        path: String,
        userAgent: String,
        rangeHeader: String?,
        statusCode: Int
    ) {
        let key = ObjectIdentifier(connection)
        // A progress callback may have stopped or replaced this session.
        guard let handle = activeConnections[key]?.file else { return }
        if remaining <= 0 {
            activeConnections[key]?.closeFile()
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
            emitLog(
                RequestLogEntry(
                    remoteAddress: remoteAddress,
                    method: method,
                    path: path,
                    userAgent: userAgent,
                    rangeHeader: rangeHeader,
                    statusCode: statusCode,
                    bytesSent: sentSoFar,
                    note: statusCode == 206 ? "Partial stream complete" : "Stream complete"
                )
            )
            return
        }

        let toRead = Int(min(Int64(Self.streamChunkBytes), remaining))
        let chunk: Data
        do {
            chunk = try handle.read(upToCount: toRead) ?? Data()
        } catch {
            activeConnections[key]?.closeFile()
            emitLog(
                RequestLogEntry(
                    remoteAddress: remoteAddress,
                    method: method,
                    path: path,
                    userAgent: userAgent,
                    rangeHeader: rangeHeader,
                    statusCode: statusCode,
                    bytesSent: sentSoFar,
                    note: "File read error: \(error.localizedDescription)"
                )
            )
            connection.cancel()
            return
        }

        if chunk.isEmpty {
            activeConnections[key]?.closeFile()
            connection.cancel()
            emitLog(
                RequestLogEntry(
                    remoteAddress: remoteAddress,
                    method: method,
                    path: path,
                    userAgent: userAgent,
                    rangeHeader: rangeHeader,
                    statusCode: statusCode,
                    bytesSent: sentSoFar,
                    note: "Unexpected EOF"
                )
            )
            return
        }

        let chunkCount = Int64(chunk.count)
        let nextOffset = currentOffset + chunkCount
        let nextRemaining = remaining - chunkCount
        let nextSent = sentSoFar + chunkCount
        connection.send(content: chunk, completion: .contentProcessed { [weak self, weak connection] error in
            guard let self, let connection, self.activeConnections[key] != nil else { return }
            if let error {
                self.activeConnections[key]?.closeFile()
                self.emitLog(
                    RequestLogEntry(
                        remoteAddress: remoteAddress,
                        method: method,
                        path: path,
                        userAgent: userAgent,
                        rangeHeader: rangeHeader,
                        statusCode: statusCode,
                        bytesSent: sentSoFar,
                        note: "Body send error: \(error.localizedDescription)"
                    )
                )
                connection.cancel()
                return
            }
            self.recordDeliveredRange(
                start: currentOffset,
                end: nextOffset - 1,
                isFinalChunk: nextRemaining <= 0
            )
            self.streamBody(
                connection: connection,
                currentOffset: nextOffset,
                remaining: nextRemaining,
                sentSoFar: nextSent,
                remoteAddress: remoteAddress,
                method: method,
                path: path,
                userAgent: userAgent,
                rangeHeader: rangeHeader,
                statusCode: statusCode
            )
        })
    }

    private func recordDeliveredRange(start: Int64, end: Int64, isFinalChunk: Bool) {
        guard let onProgress, fileSize > 0, end >= start else { return }
        let clampedStart = max(0, start)
        let clampedEnd = min(fileSize - 1, end)
        guard clampedEnd >= clampedStart else { return }

        let uniqueBytes = deliveredRanges.record(clampedStart..<(clampedEnd + 1))
        guard uniqueBytes > lastReportedBytes else { return }

        let nowNanos = DispatchTime.now().uptimeNanoseconds
        let minIntervalNanos: UInt64 = 80_000_000
        let shouldEmit = isFinalChunk
            || uniqueBytes >= fileSize
            || lastProgressReportUptimeNanos == 0
            || nowNanos >= lastProgressReportUptimeNanos &+ minIntervalNanos
        if shouldEmit {
            lastReportedBytes = uniqueBytes
            lastProgressReportUptimeNanos = nowNanos
            onProgress(uniqueBytes, fileSize)
        }
    }

    private func sendSimpleResponse(
        connection: NWConnection,
        statusCode: Int,
        reason: String,
        body: Data,
        method: String
    ) {
        let header = "HTTP/1.1 \(statusCode) \(reason)\r\n"
            + "Content-Type: text/plain; charset=utf-8\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Cache-Control: no-store\r\n"
            + "Connection: close\r\n\r\n"
        var payload = Data(header.utf8)
        if method != "HEAD" {
            payload.append(body)
        }
        sendAndClose(connection: connection, data: payload)
    }

    private func sendAndClose(connection: NWConnection, data: Data) {
        connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func emitLog(_ entry: RequestLogEntry) {
        onLog?(entry)
    }

    private enum RangeParseResult {
        case valid(start: Int64, end: Int64)
        case invalid
    }

    private func parseByteRange(_ header: String, totalSize: Int64) -> RangeParseResult {
        guard totalSize > 0, header.prefix(6).lowercased() == "bytes=" else { return .invalid }
        let spec = header.dropFirst(6)
        guard let separator = spec.firstIndex(of: "-") else { return .invalid }
        let startText = spec[..<separator]
        let endText = spec[spec.index(after: separator)...]

        // A single interval contains only ASCII digits and one hyphen. Saturate
        // oversized decimal values: a start is unsatisfiable, an end/suffix clips.
        func position(_ text: Substring) -> Int64? {
            guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int64(text) ?? .max
        }

        if startText.isEmpty {
            guard let suffix = position(endText), suffix > 0 else { return .invalid }
            return .valid(start: max(totalSize - suffix, 0), end: totalSize - 1)
        }

        guard let start = position(startText), start < totalSize else { return .invalid }
        if endText.isEmpty { return .valid(start: start, end: totalSize - 1) }
        guard let end = position(endText), end >= start else { return .invalid }
        return .valid(start: start, end: min(end, totalSize - 1))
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
