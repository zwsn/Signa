import Foundation

public enum SourceFeedFormat: String, Sendable, Equatable, Codable {
    case altStoreV2
    case communityCompat
}

public enum SourceCompatibilityStatus: Sendable, Equatable {
    case full
    case partial(skippedCount: Int, reasons: [String])
    case empty
}

public enum SourceParserError: LocalizedError, Equatable {
    case insecureSchemeBlocked(String)
    case invalidURL(String)
    case credentialsForbidden
    case invalidJSON
    case unsupportedFeedStructure

    public var errorDescription: String? {
        switch self {
        case .insecureSchemeBlocked(let raw):
            "Blocked insecure non-HTTPS URL: \(raw)"
        case .invalidURL(let raw):
            "Invalid URL: \(raw)"
        case .credentialsForbidden:
            "URLs with embedded credentials are not allowed."
        case .invalidJSON:
            "Source feed is not valid JSON."
        case .unsupportedFeedStructure:
            "Source JSON format is not recognized."
        }
    }
}

public struct SourceNewsItem: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let title: String
    public let caption: String?
    public let date: String?
    public let tintColorHex: String?
    public let imageURL: URL?
    public let url: URL?
    public let appID: String?
    public let notify: Bool

    public init(
        id: String,
        title: String,
        caption: String? = nil,
        date: String? = nil,
        tintColorHex: String? = nil,
        imageURL: URL? = nil,
        url: URL? = nil,
        appID: String? = nil,
        notify: Bool = false
    ) {
        self.id = id
        self.title = title
        self.caption = caption
        self.date = date
        self.tintColorHex = tintColorHex
        self.imageURL = imageURL
        self.url = url
        self.appID = appID
        self.notify = notify
    }
}

public struct SourceAppVersion: Identifiable, Sendable, Equatable, Codable {
    public var id: String { "\(version)::\(buildVersion ?? "")::\(downloadURL.absoluteString)" }
    public let version: String
    public let buildVersion: String?
    public let date: String?
    public let downloadURL: URL
    public let sizeBytes: Int64?
    public let sha256: String?
    public let minOSVersion: String?
    public let localizedDescription: String?

    public init(
        version: String,
        buildVersion: String? = nil,
        date: String? = nil,
        downloadURL: URL,
        sizeBytes: Int64? = nil,
        sha256: String? = nil,
        minOSVersion: String? = nil,
        localizedDescription: String? = nil
    ) {
        self.version = version
        self.buildVersion = buildVersion
        self.date = date
        self.downloadURL = downloadURL
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.minOSVersion = minOSVersion
        self.localizedDescription = localizedDescription
    }
}

public struct SourceAppPermissions: Sendable, Equatable, Codable {
    public let entitlements: [String]
    public let privacy: [String: String]

    public var isEmpty: Bool { entitlements.isEmpty && privacy.isEmpty }

    public init(entitlements: [String] = [], privacy: [String: String] = [:]) {
        self.entitlements = entitlements
        self.privacy = privacy
    }
}

public struct SourceAppEntry: Identifiable, Sendable, Equatable {
    public var id: String { "\(sourceURL.absoluteString)::\(bundleIdentifier)::\(version)" }
    public let name: String
    public let bundleIdentifier: String
    public let version: String
    public let versionDate: String?
    public let sizeBytes: Int64?
    public let downloadURL: URL
    public let iconURL: URL?
    public let developerName: String?
    public let subtitle: String?
    public let localizedDescription: String?
    public let versionDescription: String?
    public let sourceURL: URL
    public let sourceHostname: String
    public let sourceName: String
    public let category: String?
    public let tintColorHex: String?
    public let minOSVersion: String?
    public let screenshotURLs: [URL]
    public let versions: [SourceAppVersion]
    public let permissions: SourceAppPermissions?

    public init(
        name: String,
        bundleIdentifier: String,
        version: String,
        versionDate: String?,
        sizeBytes: Int64?,
        downloadURL: URL,
        iconURL: URL?,
        developerName: String?,
        subtitle: String?,
        localizedDescription: String?,
        versionDescription: String?,
        sourceURL: URL,
        sourceHostname: String,
        sourceName: String,
        category: String? = nil,
        tintColorHex: String? = nil,
        minOSVersion: String? = nil,
        screenshotURLs: [URL] = [],
        versions: [SourceAppVersion] = [],
        permissions: SourceAppPermissions? = nil
    ) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.versionDate = versionDate
        self.sizeBytes = sizeBytes
        self.downloadURL = downloadURL
        self.iconURL = iconURL
        self.developerName = developerName
        self.subtitle = subtitle
        self.localizedDescription = localizedDescription
        self.versionDescription = versionDescription
        self.sourceURL = sourceURL
        self.sourceHostname = sourceHostname
        self.sourceName = sourceName
        self.category = category
        self.tintColorHex = tintColorHex
        self.minOSVersion = minOSVersion
        self.screenshotURLs = screenshotURLs
        self.versions = versions
        self.permissions = permissions
    }
}

public struct SourceDylibEntry: Identifiable, Sendable, Equatable {
    public var id: String { "\(sourceHostname)::\(name)::\(downloadURL.absoluteString)" }
    public let name: String
    public let version: String?
    public let downloadURL: URL
    public let localizedDescription: String?
    public let sourceHostname: String

    public init(
        name: String,
        version: String?,
        downloadURL: URL,
        localizedDescription: String?,
        sourceHostname: String
    ) {
        self.name = name
        self.version = version
        self.downloadURL = downloadURL
        self.localizedDescription = localizedDescription
        self.sourceHostname = sourceHostname
    }
}

public struct ParsedSourceFeed: Identifiable, Sendable, Equatable {
    public var id: String { sourceURL.absoluteString }
    public let sourceURL: URL
    public let sourceHostname: String
    public let name: String
    public let subtitle: String?
    public let iconURL: URL?
    public let detectedFormat: SourceFeedFormat
    public let compatibility: SourceCompatibilityStatus
    public let apps: [SourceAppEntry]
    public let dylibs: [SourceDylibEntry]
    public let identifier: String?
    public let descriptionText: String?
    public let headerURL: URL?
    public let tintColorHex: String?
    public let websiteURL: URL?
    public let isNSFW: Bool
    public let featuredAppIDs: [String]
    public let news: [SourceNewsItem]

    public init(
        sourceURL: URL,
        sourceHostname: String,
        name: String,
        subtitle: String?,
        iconURL: URL?,
        detectedFormat: SourceFeedFormat,
        compatibility: SourceCompatibilityStatus,
        apps: [SourceAppEntry],
        dylibs: [SourceDylibEntry],
        identifier: String? = nil,
        descriptionText: String? = nil,
        headerURL: URL? = nil,
        tintColorHex: String? = nil,
        websiteURL: URL? = nil,
        isNSFW: Bool = false,
        featuredAppIDs: [String] = [],
        news: [SourceNewsItem] = []
    ) {
        self.sourceURL = sourceURL
        self.sourceHostname = sourceHostname
        self.name = name
        self.subtitle = subtitle
        self.iconURL = iconURL
        self.detectedFormat = detectedFormat
        self.compatibility = compatibility
        self.apps = apps
        self.dylibs = dylibs
        self.identifier = identifier
        self.descriptionText = descriptionText
        self.headerURL = headerURL
        self.tintColorHex = tintColorHex
        self.websiteURL = websiteURL
        self.isNSFW = isNSFW
        self.featuredAppIDs = featuredAppIDs
        self.news = news
    }
}

public struct SourceAppCandidate: Sendable, Equatable {
    public let bundleIdentifier: String
    public let version: String
    public let sourceHostname: String
    public let sourceName: String
    public let entry: SourceAppEntry
}

// MARK: - Feed URL and text validation

extension UniversalSourceParser {
    public static func validateHTTPSURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            throw SourceParserError.invalidURL(raw)
        }
        guard let scheme = url.scheme?.lowercased() else {
            throw SourceParserError.invalidURL(raw)
        }
        guard scheme == "https" else {
            throw SourceParserError.insecureSchemeBlocked(raw)
        }
        guard let host = url.host, !host.isEmpty else {
            throw SourceParserError.invalidURL(raw)
        }
        if url.user != nil || url.password != nil {
            throw SourceParserError.credentialsForbidden
        }
        return url
    }

    /// Treats feed text strictly as untrusted plain text — strips HTML tags and decodes common entities.
    public static func sanitizePlainText(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let withoutTags = raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let decoded = withoutTags
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
        let normalized = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }
}
