import CryptoKit
import Foundation

public struct CertSyncDeepLink: Sendable, Equatable {
    public let providerOrigin: URL
    public let token: String

    public init(providerOrigin: URL, token: String) {
        self.providerOrigin = providerOrigin
        self.token = token
    }
}

public enum CertSyncProfileRole: Sendable, Equatable {
    case fullEntitlement
    case wildcard
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "full_entitlement":
            self = .fullEntitlement
        case "wildcard":
            self = .wildcard
        default:
            self = .other(rawValue)
        }
    }
}

public struct CertSyncProviderInfo: Sendable, Equatable, Decodable {
    public let id: String
    public let name: String
    public let supportUrl: String?
    public let ordersUrl: String?
}

public struct CertSyncErrorDetail: Sendable, Equatable, Decodable {
    public let code: String
    public let retryAfterSeconds: Int?
    public let message: String?
}

private struct CertSyncErrorEnvelope: Decodable {
    let ok: Bool?
    let error: CertSyncErrorDetail?
}

private struct CertSyncBundleWire: Decodable {
    let id: String?
    let bundleId: String?
    let orderNo: String?
    let deviceUdid: String?
    let generation: Int?
    let warrantyEndsAt: String?
    let p12: CertSyncP12Wire
    let profiles: [CertSyncProfileWire]
}

private struct CertSyncP12Wire: Decodable {
    let filename: String
    let contentBase64: String
    let password: String
    let sha256: String
}

private struct CertSyncProfileWire: Decodable {
    let role: String
    let isDefault: Bool?
    let filename: String
    let contentBase64: String
    let sha256: String
}

private struct CertSyncResponseWire: Decodable {
    let schemaVersion: Int
    let provider: CertSyncProviderInfo
    let bundle: CertSyncBundleWire
}

public struct VerifiedCertSyncProfile: Sendable, Equatable {
    public let role: CertSyncProfileRole
    public let isDefault: Bool
    public let filename: String
    public let data: Data
    public let sha256: String
}

public struct VerifiedCertSyncPayload: Sendable, Equatable {
    public let schemaVersion: Int
    public let provider: CertSyncProviderInfo
    public let bundleID: String
    public let orderNo: String?
    public let deviceUDID: String?
    public let generation: Int?
    public let warrantyEndsAt: String?
    public let p12Filename: String
    public let p12Data: Data
    public let p12Password: String
    public let p12SHA256: String
    public let profiles: [VerifiedCertSyncProfile]
}

public enum CertSyncError: LocalizedError, Equatable {
    case invalidDeepLink
    case invalidProviderOrigin
    case missingToken
    case invalidOrderNumber
    case crossOriginRedirectBlocked
    case unsupportedSchema(Int)
    case emptyProfiles
    case invalidBase64(String)
    case digestMismatch(filename: String)
    case apiError(statusCode: Int, detail: CertSyncErrorDetail)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidDeepLink:
            "Invalid Signa certificate import link."
        case .invalidProviderOrigin:
            "Provider URL must be a bare HTTPS origin with no path, query, fragment, or credentials."
        case .missingToken:
            "Import token is missing."
        case .invalidOrderNumber:
            "Order ID must start with P12- and cannot be a bare device UDID."
        case .crossOriginRedirectBlocked:
            "Refused redirect to a different origin or insecure URL."
        case .unsupportedSchema(let version):
            "Unsupported sync schema version \(version)."
        case .emptyProfiles:
            "Provider response contained no provisioning profiles."
        case .invalidBase64(let filename):
            "Invalid base64 payload for \(filename)."
        case .digestMismatch(let filename):
            "Integrity check failed: SHA-256 mismatch for \(filename)."
        case .apiError(let code, let detail):
            detail.message ?? "Provider error \(detail.code) (HTTP \(code))."
        case .invalidResponse:
            "Provider returned an invalid response."
        }
    }
}

public protocol CertSyncHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public final class NoCrossOriginRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let allowedOrigin: URL

    public init(allowedOrigin: URL) {
        self.allowedOrigin = allowedOrigin
    }

    fileprivate static func permits(_ destination: URL, from origin: URL) -> Bool {
        origin.scheme?.lowercased() == "https" && RemoteHTTPSHost.isValid(destination)
            && destination.host?.lowercased() == origin.host?.lowercased()
            && (destination.port ?? 443) == (origin.port ?? 443)
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url, Self.permits(nextURL, from: allowedOrigin) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

public struct URLSessionCertSyncTransport: CertSyncHTTPTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, RemoteHTTPSHost.isValid(url) else {
            throw CertSyncError.invalidProviderOrigin
        }
        let delegate = NoCrossOriginRedirectDelegate(allowedOrigin: url)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CertSyncError.invalidResponse
        }
        if (300..<400).contains(http.statusCode) {
            throw CertSyncError.crossOriginRedirectBlocked
        }
        return (data, http)
    }
}

/// Vendor-neutral public HTTPS certificate sync client (`CertSyncProvider` v1).
/// Security invariant: NEVER fetches `.p12` credentials using bare UDID alone.
public struct CertSyncProviderClient: Sendable {
    private let transport: CertSyncHTTPTransport

    public init(transport: CertSyncHTTPTransport = URLSessionCertSyncTransport()) {
        self.transport = transport
    }

    public static func validateProviderOrigin(_ raw: String) throws -> URL {
        guard let comps = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              comps.scheme?.lowercased() == "https",
              let host = comps.host, !host.isEmpty,
              comps.user == nil, comps.password == nil,
              (comps.path.isEmpty || comps.path == "/"),
              comps.query == nil,
              comps.fragment == nil,
              let url = comps.url, RemoteHTTPSHost.isValid(url)
        else {
            throw CertSyncError.invalidProviderOrigin
        }
        var canonical = URLComponents()
        canonical.scheme = "https"
        canonical.host = host
        canonical.port = comps.port
        guard let cleanURL = canonical.url else {
            throw CertSyncError.invalidProviderOrigin
        }
        return cleanURL
    }

    public static func parseDeepLink(_ url: URL) throws -> CertSyncDeepLink {
        // Match the route literally: URLComponents.port is nil for some malformed ports.
        let route = url.absoluteString.prefix { $0 != "?" }.lowercased()
        guard route == "signa://import-provider" || route == "signa://import-provider/",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              comps.fragment == nil else {
            throw CertSyncError.invalidDeepLink
        }
        let items = comps.queryItems ?? []
        let providers = items.filter { $0.name == "provider" }
        let tokens = items.filter { $0.name == "token" }
        guard providers.count <= 1, tokens.count <= 1 else { throw CertSyncError.invalidDeepLink }
        guard let providerRaw = providers.first?.value else {
            throw CertSyncError.invalidProviderOrigin
        }
        let origin = try validateProviderOrigin(providerRaw)
        guard let raw = tokens.first?.value else { throw CertSyncError.missingToken }
        guard raw.rangeOfCharacter(from: .controlCharacters) == nil else { throw CertSyncError.invalidDeepLink }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw CertSyncError.missingToken }
        return CertSyncDeepLink(providerOrigin: origin, token: token)
    }

    public func exchangeToken(providerOrigin: URL, token: String) async throws -> VerifiedCertSyncPayload {
        let origin = try Self.validateProviderOrigin(providerOrigin.absoluteString)
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw CertSyncError.missingToken
        }

        let endpoint = origin.appendingPathComponent("api/cert-sync/v1/exchange")
        let body = try JSONSerialization.data(withJSONObject: ["token": trimmedToken])
        let (data, response) = try await postJSON(to: endpoint, body: body)
        guard (200..<300).contains(response.statusCode) else {
            throw decodeAPIError(response, data: data)
        }
        return try verifyBundleJSON(data)
    }

    private static func isAllowedOrderSuffixScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 0x41 && v <= 0x5A) // A-Z
            || (v >= 0x30 && v <= 0x39) // 0-9
            || v == 0x2D                // -
    }

    public static func normalizeOrderNo(_ raw: String) -> String {
        let stripped = raw.unicodeScalars.filter { !$0.properties.isBidiControl }
        return String(stripped)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
    }

    public static func isValidOrderNo(_ raw: String) -> Bool {
        let normalized = normalizeOrderNo(raw)
        guard normalized.hasPrefix("P12-"),
              normalized != "P12-XXXXXXXXXX"
        else {
            return false
        }
        let suffix = normalized.dropFirst(4)
        guard suffix.count >= 6,
              suffix.count <= 64,
              !suffix.hasPrefix("-"),
              !suffix.hasSuffix("-")
        else {
            return false
        }
        return suffix.unicodeScalars.allSatisfy(isAllowedOrderSuffixScalar)
    }

    public static func isPotentialOrderNoPrefix(_ raw: String) -> Bool {
        let normalized = normalizeOrderNo(raw)
        if normalized.isEmpty { return true }
        if "P12-".hasPrefix(normalized) { return true }
        guard normalized.hasPrefix("P12-"),
              normalized != "P12-XXXXXXXXXX"
        else {
            return false
        }
        return normalized.dropFirst(4).unicodeScalars.allSatisfy(isAllowedOrderSuffixScalar)
    }

    public func importByOrder(
        providerOrigin: URL,
        orderNo: String
    ) async throws -> VerifiedCertSyncPayload {
        let origin = try Self.validateProviderOrigin(providerOrigin.absoluteString)
        let normalized = Self.normalizeOrderNo(orderNo)
        guard Self.isValidOrderNo(normalized) else {
            throw CertSyncError.invalidOrderNumber
        }

        let endpoint = origin.appendingPathComponent("api/cert-sync/v1/order")
        let body = try JSONSerialization.data(withJSONObject: ["orderNo": normalized])
        let (data, response) = try await postJSON(to: endpoint, body: body)
        guard (200..<300).contains(response.statusCode) else {
            throw decodeAPIError(response, data: data)
        }
        return try verifyBundleJSON(data)
    }

    private func postJSON(to url: URL, body: Data) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        let (data, response) = try await transport.send(request)
        guard let destination = response.url,
              NoCrossOriginRedirectDelegate.permits(destination, from: url),
              !(300..<400).contains(response.statusCode) else {
            throw CertSyncError.crossOriginRedirectBlocked
        }
        return (data, response)
    }

    private func decodeAPIError(_ response: HTTPURLResponse, data: Data) -> CertSyncError {
        let status = response.statusCode
        let detail = (try? JSONDecoder().decode(CertSyncErrorEnvelope.self, from: data))?.error
        var seconds = detail?.retryAfterSeconds
        if status == 429 || detail?.code == "RATE_LIMITED" {
            if let header = response.value(forHTTPHeaderField: "Retry-After"),
               let delay = Self.retryDelay(header, now: Date()) {
                seconds = delay
            }
            // A provider must not lock out the session indefinitely or overflow the countdown.
            seconds = seconds.map { min(3600, max(1, $0)) }
        }
        return .apiError(statusCode: status, detail: CertSyncErrorDetail(
            code: detail?.code ?? "HTTP_\(status)", retryAfterSeconds: seconds, message: detail?.message
        ))
    }

    static func retryDelay(_ header: String, now: Date) -> Int? {
        let value = header.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return nil }
        if value.utf8.allSatisfy({ (48...57).contains($0) }) {
            return Int(value) ?? Int.max
        }
        // RFC 9110: accept HTTP dates as well as decimal delay-seconds.
        guard value.utf8.count <= 40 else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["EEE, dd MMM yyyy HH:mm:ss 'GMT'", "EEEE, dd-MMM-yy HH:mm:ss 'GMT'", "EEE MMM d HH:mm:ss yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return Int(exactly: ceil(date.timeIntervalSince(now)))
            }
        }
        return nil
    }

    private func verifyBundleJSON(_ data: Data) throws -> VerifiedCertSyncPayload {
        guard let wire = try? JSONDecoder().decode(CertSyncResponseWire.self, from: data) else {
            throw CertSyncError.invalidResponse
        }
        guard wire.schemaVersion == 1 else {
            throw CertSyncError.unsupportedSchema(wire.schemaVersion)
        }
        guard !wire.bundle.profiles.isEmpty else {
            throw CertSyncError.emptyProfiles
        }

        guard let p12Data = Data(base64Encoded: wire.bundle.p12.contentBase64) else {
            throw CertSyncError.invalidBase64(wire.bundle.p12.filename)
        }
        guard !p12Data.isEmpty else { throw CertSyncError.invalidResponse }
        let actualP12Hash = HexEncoding.lowercaseHex(SHA256.hash(data: p12Data))
        guard actualP12Hash == wire.bundle.p12.sha256.lowercased() else {
            throw CertSyncError.digestMismatch(filename: wire.bundle.p12.filename)
        }

        var verifiedProfiles: [VerifiedCertSyncProfile] = []
        for prof in wire.bundle.profiles {
            guard let profData = Data(base64Encoded: prof.contentBase64) else {
                throw CertSyncError.invalidBase64(prof.filename)
            }
            guard !profData.isEmpty else { throw CertSyncError.invalidResponse }
            let actualHash = HexEncoding.lowercaseHex(SHA256.hash(data: profData))
            guard actualHash == prof.sha256.lowercased() else {
                throw CertSyncError.digestMismatch(filename: prof.filename)
            }
            verifiedProfiles.append(
                VerifiedCertSyncProfile(
                    role: CertSyncProfileRole(rawValue: prof.role),
                    isDefault: prof.isDefault ?? false,
                    filename: prof.filename,
                    data: profData,
                    sha256: actualHash
                )
            )
        }

        let resolvedID = wire.bundle.id ?? wire.bundle.bundleId ?? wire.bundle.orderNo ?? "unknown"
        return VerifiedCertSyncPayload(
            schemaVersion: wire.schemaVersion,
            provider: wire.provider,
            bundleID: resolvedID,
            orderNo: wire.bundle.orderNo,
            deviceUDID: wire.bundle.deviceUdid,
            generation: wire.bundle.generation,
            warrantyEndsAt: wire.bundle.warrantyEndsAt,
            p12Filename: wire.bundle.p12.filename,
            p12Data: p12Data,
            p12Password: wire.bundle.p12.password,
            p12SHA256: actualP12Hash,
            profiles: verifiedProfiles
        )
    }
}
