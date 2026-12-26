import Foundation

public enum SignaTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case apps
    case sources
    case certificates
    case settings

    public var id: String { rawValue }
}

public enum AppLibraryFilter: String, CaseIterable, Identifiable, Sendable {
    case library
    case signed

    public var id: String { rawValue }
}

public enum OTAInstallMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case localZeroUpload
    case relayWithConsent

    public var id: String { rawValue }
}

public enum AppLanguagePreference: String, CaseIterable, Identifiable, Sendable, Codable {
    case system
    case english
    case simplifiedChinese
    case arabic

    public var id: String { rawValue }

    public var localeIdentifier: String? {
        switch self {
        case .system: nil
        case .english: "en"
        case .simplifiedChinese: "zh-Hans"
        case .arabic: "ar"
        }
    }
}

public enum SignaDefaults {
    public static let manifestWorkerURL = "https://signa-ota.udidsign.com"
    public static let selfHostWorkerGuideURL = URL(string: "https://udidsign.com/guides/signa-self-host-cloudflare-worker")!
    public static let officialSourceURLString = "https://udidsign.com/repo/signa.json"
    public static let officialSourceURL = URL(string: officialSourceURLString)!
}

public struct StorageUsageBreakdown: Sendable, Equatable {
    public var libraryBytes: Int64
    public var signedBytes: Int64
    public var tempCacheBytes: Int64

    public var totalBytes: Int64 { libraryBytes + signedBytes + tempCacheBytes }

    public init(libraryBytes: Int64 = 0, signedBytes: Int64 = 0, tempCacheBytes: Int64 = 0) {
        self.libraryBytes = libraryBytes
        self.signedBytes = signedBytes
        self.tempCacheBytes = tempCacheBytes
    }
}

public struct SourceDownloadState: Identifiable, Sendable, Equatable {
    public var id: String { key }
    public let key: String
    public let bundleIdentifier: String
    public let version: String
    public let sourceHostname: String
    public var fractionCompleted: Double?
    public var bytesWritten: Int64
    public var totalBytesExpected: Int64

    public init(
        key: String,
        bundleIdentifier: String,
        version: String,
        sourceHostname: String,
        fractionCompleted: Double? = nil,
        bytesWritten: Int64 = 0,
        totalBytesExpected: Int64 = -1
    ) {
        self.key = key
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.sourceHostname = sourceHostname
        self.fractionCompleted = fractionCompleted
        self.bytesWritten = bytesWritten
        self.totalBytesExpected = totalBytesExpected
    }
}

public struct PendingSourceAdd: Identifiable, Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        case adding
        case failed(String)
    }

    public let id: UUID
    public let feedURL: URL
    public let hostname: String
    public var status: Status

    public init(id: UUID = UUID(), feedURL: URL, hostname: String, status: Status = .adding) {
        self.id = id
        self.feedURL = feedURL
        self.hostname = hostname
        self.status = status
    }
}

public enum SourceLibraryMatch: Sendable, Equatable {
    case notDownloaded
    case inLibrary(ImportedAppItem)
    case updateAvailable(existing: ImportedAppItem)
}

public struct ImportedAppItem: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var displayName: String
    public var bundleIdentifier: String
    public var version: String
    public var fileSizeBytes: Int64
    public var ipaURL: URL
    public var iconPNGData: Data?
    public var extensions: [AppExtensionInfo]
    public var isSigned: Bool
    public var signedDate: Date?
    public var sourceHostname: String?
    public var sourceURL: URL?
    public var sourceVersion: String?
    public var lastVerificationReport: VerificationReport?

    public init(
        id: UUID = UUID(),
        displayName: String,
        bundleIdentifier: String,
        version: String,
        fileSizeBytes: Int64,
        ipaURL: URL,
        iconPNGData: Data? = nil,
        extensions: [AppExtensionInfo] = [],
        isSigned: Bool = false,
        signedDate: Date? = nil,
        sourceHostname: String? = nil,
        sourceURL: URL? = nil,
        sourceVersion: String? = nil,
        lastVerificationReport: VerificationReport? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.fileSizeBytes = fileSizeBytes
        self.ipaURL = ipaURL
        self.iconPNGData = iconPNGData
        self.extensions = extensions
        self.isSigned = isSigned
        self.signedDate = signedDate
        self.sourceHostname = sourceHostname
        self.sourceURL = sourceURL
        self.sourceVersion = sourceVersion
        self.lastVerificationReport = lastVerificationReport
    }
}

public struct EmbeddedDylibInfo: Identifiable, Sendable, Equatable, Hashable, Codable {
    public var id: String { loadPath }
    public let loadPath: String
    public let fileName: String
    public let isWeak: Bool

    public init(loadPath: String, fileName: String, isWeak: Bool) {
        self.loadPath = loadPath
        self.fileName = fileName
        self.isWeak = isWeak
    }
}

public struct IPAImportProgress: Identifiable, Sendable, Equatable {
    public enum Stage: Sendable, Equatable {
        case transferring
        case inspecting
    }

    public let id: UUID
    public let fileName: String
    public var stage: Stage
    public var bytesCompleted: Int64
    public var totalBytesExpected: Int64
    public var canCancel: Bool

    public var fractionCompleted: Double? {
        guard stage == .transferring, totalBytesExpected > 0 else { return nil }
        return min(max(Double(bytesCompleted) / Double(totalBytesExpected), 0), 1)
    }

    public init(
        id: UUID,
        fileName: String,
        stage: Stage,
        bytesCompleted: Int64 = 0,
        totalBytesExpected: Int64 = -1,
        canCancel: Bool = true
    ) {
        self.id = id
        self.fileName = fileName
        self.stage = stage
        self.bytesCompleted = bytesCompleted
        self.totalBytesExpected = totalBytesExpected
        self.canCancel = canCancel
    }
}

public struct SubscribedSource: Identifiable, Sendable, Equatable {
    public var id: String { feedURL.absoluteString }
    public let feedURL: URL
    public let hostname: String
    public var name: String
    public var subtitle: String?
    public var lastRefreshedAt: Date?
    public var lastError: String?
    public var feed: ParsedSourceFeed?

    public init(
        feedURL: URL,
        hostname: String,
        name: String,
        subtitle: String? = nil,
        lastRefreshedAt: Date? = nil,
        lastError: String? = nil,
        feed: ParsedSourceFeed? = nil
    ) {
        self.feedURL = feedURL
        self.hostname = hostname
        self.name = name
        self.subtitle = subtitle
        self.lastRefreshedAt = lastRefreshedAt
        self.lastError = lastError
        self.feed = feed
    }
}
