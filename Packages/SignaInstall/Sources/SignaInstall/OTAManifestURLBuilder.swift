import Foundation

public enum LoopbackHost: String, CaseIterable, Identifiable, Sendable {
    case ipv4 = "127.0.0.1"
    case localhost = "localhost"
    case ipv6 = "[::1]"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ipv4: "127.0.0.1"
        case .localhost: "localhost"
        case .ipv6: "[::1]"
        }
    }
}

public struct OTAManifestRequest: Sendable, Equatable {
    public var workerBaseURL: URL
    public var loopbackHost: LoopbackHost
    public var port: UInt16
    public var packagePath: String
    public var bundleId: String
    public var version: String
    public var title: String
    public var iconURL: URL?

    public init(
        workerBaseURL: URL,
        loopbackHost: LoopbackHost,
        port: UInt16,
        packagePath: String = "/app.ipa",
        bundleId: String,
        version: String = "1.0",
        title: String,
        iconURL: URL? = nil
    ) {
        self.workerBaseURL = workerBaseURL
        self.loopbackHost = loopbackHost
        self.port = port
        self.packagePath = packagePath
        self.bundleId = bundleId
        self.version = version
        self.title = title
        self.iconURL = iconURL
    }
}

public struct WorkerHealthStatus: Sendable, Equatable, Decodable {
    public let ok: Bool
    public let service: String
    public let mode: String
    public let version: String?

    public init(ok: Bool, service: String, mode: String, version: String? = nil) {
        self.ok = ok
        self.service = service
        self.mode = mode
        self.version = version
    }
}

public enum OTAManifestError: LocalizedError, Equatable {
    case invalidWorkerURL
    case insecureWorkerURL
    case invalidPort(UInt16)
    case invalidPackagePath(String)
    case invalidMetadata(String)
    case failedToEncodeURL
    case unhealthyWorker(statusCode: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidWorkerURL:
            "Worker endpoint URL is invalid."
        case .insecureWorkerURL:
            "Worker endpoint URL must use HTTPS."
        case .invalidPort(let port):
            "Local loopback port \(port) must be between 1024 and 65535."
        case .invalidPackagePath(let path):
            "Package path '\(path)' must start with '/'."
        case .invalidMetadata(let field):
            "Missing or invalid metadata field: \(field)."
        case .failedToEncodeURL:
            "Failed to construct OTA URL."
        case .unhealthyWorker(let code):
            "Worker health check returned HTTP \(code)."
        }
    }
}

public enum OTAManifestURLBuilder {
    /// Strict RFC 3986 unreserved set for percent-encoding query parameter values inside `itms-services://`.
    private static let strictQueryValueAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        switch byte {
        case 48...57, 65...90, 97...122: true
        default: false
        }
    }

    public static func buildLoopbackPackageURL(
        host: LoopbackHost,
        port: UInt16,
        packagePath: String
    ) throws -> URL {
        guard port >= 1024 else {
            throw OTAManifestError.invalidPort(port)
        }
        guard packagePath.hasPrefix("/") else {
            throw OTAManifestError.invalidPackagePath(packagePath)
        }
        guard let url = URL(string: "http://\(host.rawValue):\(port)\(packagePath)") else {
            throw OTAManifestError.failedToEncodeURL
        }
        guard url.fragment == nil, url.absoluteString.utf16.count <= 2048 else {
            throw OTAManifestError.invalidMetadata("url")
        }
        return url
    }

    private static func isAllowedIconURL(_ url: URL) -> Bool {
        guard url.absoluteString.utf16.count <= 1024, url.user == nil, url.password == nil,
              let host = url.host, !host.isEmpty else { return false }
        if url.scheme?.lowercased() == "https" { return true }

        // Compare the encoded authority, not a decoded alias. Foundation escapes
        // embedded controls when constructing a URL, so check their escaped form too.
        guard url.scheme?.lowercased() == "http",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let literal = parts.percentEncodedHost?.lowercased(), LoopbackHost(rawValue: literal) != nil,
              let port = parts.port, (1024...65535).contains(port),
              parts.percentEncodedPath.hasPrefix("/"), parts.fragment == nil else { return false }
        return url.absoluteString.range(
            of: #"[\x00-\x1f\x7f]|%(?:[01][0-9a-f]|7f)"#, options: [.regularExpression, .caseInsensitive]
        ) == nil
    }

    public static func buildManifestURL(_ request: OTAManifestRequest) throws -> URL {
        guard let scheme = request.workerBaseURL.scheme?.lowercased(), scheme == "https" else {
            throw OTAManifestError.insecureWorkerURL
        }
        guard let host = request.workerBaseURL.host, !host.isEmpty else {
            throw OTAManifestError.invalidWorkerURL
        }

        let trimmedBundleId = request.bundleId.trimmingCharacters(in: .whitespacesAndNewlines)
        // Match the manifest worker's ASCII identifiers and JavaScript UTF-16 limits.
        guard (2...255).contains(trimmedBundleId.utf8.count),
              let first = trimmedBundleId.utf8.first, isASCIIAlphanumeric(first),
              trimmedBundleId.utf8.allSatisfy({ isASCIIAlphanumeric($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "-") }),
              !trimmedBundleId.contains(".."), !trimmedBundleId.hasSuffix(".") else {
            throw OTAManifestError.invalidMetadata("bundleId")
        }
        let trimmedTitle = request.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...120).contains(trimmedTitle.utf16.count),
              trimmedTitle.utf8.allSatisfy({ $0 >= 0x20 && $0 != 0x7f }) else {
            throw OTAManifestError.invalidMetadata("title")
        }
        let trimmedVersion = request.version.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveVersion = trimmedVersion.isEmpty ? "1.0" : trimmedVersion
        guard effectiveVersion.utf8.count <= 64,
              effectiveVersion.utf8.allSatisfy({ isASCIIAlphanumeric($0) || "._+-".utf8.contains($0) }) else {
            throw OTAManifestError.invalidMetadata("version")
        }

        let packageURL = try buildLoopbackPackageURL(
            host: request.loopbackHost,
            port: request.port,
            packagePath: request.packagePath
        )

        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = request.workerBaseURL.port

        let basePath = request.workerBaseURL.path
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = basePath.isEmpty ? "/manifest.plist" : "/\(basePath)/manifest.plist"

        // Encode each value just once. The fixed query names are already unreserved.
        func encode(_ value: String) throws -> String {
            guard let encoded = value.addingPercentEncoding(withAllowedCharacters: strictQueryValueAllowed) else {
                throw OTAManifestError.failedToEncodeURL
            }
            return encoded
        }
        var query = "url=\(try encode(packageURL.absoluteString))&bundleId=\(trimmedBundleId)"
        query += "&version=\(try encode(effectiveVersion))&title=\(try encode(trimmedTitle))"
        if let icon = request.iconURL {
            guard isAllowedIconURL(icon) else {
                throw OTAManifestError.invalidMetadata("iconUrl")
            }
            query += "&iconUrl=\(try encode(icon.absoluteString))"
        }
        components.percentEncodedQuery = query

        guard let manifestURL = components.url else {
            throw OTAManifestError.failedToEncodeURL
        }
        return manifestURL
    }

    public static func buildITMSServicesURL(manifestURL: URL) throws -> URL {
        guard let encodedManifest = manifestURL.absoluteString.addingPercentEncoding(
            withAllowedCharacters: strictQueryValueAllowed
        ) else {
            throw OTAManifestError.failedToEncodeURL
        }
        guard let url = URL(string: "itms-services://?action=download-manifest&url=\(encodedManifest)") else {
            throw OTAManifestError.failedToEncodeURL
        }
        return url
    }

    public static func checkWorkerHealth(
        workerBaseURL: URL,
        session: URLSession = .shared
    ) async throws -> WorkerHealthStatus {
        guard let scheme = workerBaseURL.scheme?.lowercased(), scheme == "https" else {
            throw OTAManifestError.insecureWorkerURL
        }
        guard let host = workerBaseURL.host, !host.isEmpty else {
            throw OTAManifestError.invalidWorkerURL
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = workerBaseURL.port
        let basePath = workerBaseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = basePath.isEmpty ? "/health" : "/\(basePath)/health"

        guard let healthURL = components.url else {
            throw OTAManifestError.failedToEncodeURL
        }

        var request = URLRequest(url: healthURL)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw OTAManifestError.unhealthyWorker(statusCode: 0)
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw OTAManifestError.unhealthyWorker(statusCode: httpResponse.statusCode)
        }
        return try JSONDecoder().decode(WorkerHealthStatus.self, from: data)
    }
}
