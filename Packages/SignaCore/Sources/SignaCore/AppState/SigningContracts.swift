import Foundation

public enum SigningCompressionMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case fastLocalOTA
    case standardExport

    public var id: String { rawValue }
}

public enum ExtensionHandlingPolicy: String, Sendable, Equatable, Codable {
    case keepAll
    case removeAll
}

public struct SigningOptions: Sendable, Equatable, Codable, Hashable {
    public var enableFileSharing: Bool
    public var removeURLSchemes: Bool
    public var allowProMotion: Bool
    public var enableGameMode: Bool
    public var enableIPadFullscreen: Bool
    public var enableLiquidGlass: Bool

    public static let factoryDefaults = SigningOptions()

    public init(
        enableFileSharing: Bool = false,
        removeURLSchemes: Bool = false,
        allowProMotion: Bool = false,
        enableGameMode: Bool = false,
        enableIPadFullscreen: Bool = false,
        enableLiquidGlass: Bool = false
    ) {
        self.enableFileSharing = enableFileSharing
        self.removeURLSchemes = removeURLSchemes
        self.allowProMotion = allowProMotion
        self.enableGameMode = enableGameMode
        self.enableIPadFullscreen = enableIPadFullscreen
        self.enableLiquidGlass = enableLiquidGlass
    }

    private enum CodingKeys: String, CodingKey {
        case enableFileSharing
        case removeURLSchemes
        case allowProMotion
        case enableGameMode
        case enableIPadFullscreen
        case enableLiquidGlass
    }

    /// Backward-compatible decoder: legacy v0.3.0 JSON containing only 4 keys defaults new flags to `false`.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.enableFileSharing = try container.decodeIfPresent(Bool.self, forKey: .enableFileSharing) ?? false
        self.removeURLSchemes = try container.decodeIfPresent(Bool.self, forKey: .removeURLSchemes) ?? false
        self.allowProMotion = try container.decodeIfPresent(Bool.self, forKey: .allowProMotion) ?? false
        self.enableGameMode = try container.decodeIfPresent(Bool.self, forKey: .enableGameMode) ?? false
        self.enableIPadFullscreen = try container.decodeIfPresent(Bool.self, forKey: .enableIPadFullscreen) ?? false
        self.enableLiquidGlass = try container.decodeIfPresent(Bool.self, forKey: .enableLiquidGlass) ?? false
    }

    public var enabledCount: Int {
        (enableFileSharing ? 1 : 0)
            + (removeURLSchemes ? 1 : 0)
            + (allowProMotion ? 1 : 0)
            + (enableGameMode ? 1 : 0)
            + (enableIPadFullscreen ? 1 : 0)
            + (enableLiquidGlass ? 1 : 0)
    }

    public var isFactoryDefault: Bool {
        enabledCount == 0
    }

    public func differenceCount(from baseline: SigningOptions) -> Int {
        (enableFileSharing != baseline.enableFileSharing ? 1 : 0)
            + (removeURLSchemes != baseline.removeURLSchemes ? 1 : 0)
            + (allowProMotion != baseline.allowProMotion ? 1 : 0)
            + (enableGameMode != baseline.enableGameMode ? 1 : 0)
            + (enableIPadFullscreen != baseline.enableIPadFullscreen ? 1 : 0)
            + (enableLiquidGlass != baseline.enableLiquidGlass ? 1 : 0)
    }

    public func differs(from baseline: SigningOptions) -> Bool {
        self != baseline
    }
}

public struct SigningRequest: Sendable, Equatable {
    public let app: ImportedAppItem
    public var displayName: String
    public var bundleIdentifier: String
    public var version: String
    public var customIconData: Data?
    public var identity: CertificateIdentity
    public var profile: ProvisioningProfile
    public var extensionPolicy: ExtensionHandlingPolicy
    public var injectedDylibURLs: [URL]
    public var removedDylibLoadPaths: [String]
    public var compressionMode: SigningCompressionMode
    public var signingOptions: SigningOptions

    public init(
        app: ImportedAppItem,
        displayName: String,
        bundleIdentifier: String,
        version: String,
        customIconData: Data? = nil,
        identity: CertificateIdentity,
        profile: ProvisioningProfile,
        extensionPolicy: ExtensionHandlingPolicy = .removeAll,
        injectedDylibURLs: [URL] = [],
        removedDylibLoadPaths: [String] = [],
        compressionMode: SigningCompressionMode = .fastLocalOTA,
        signingOptions: SigningOptions = SigningOptions()
    ) {
        self.app = app
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.customIconData = customIconData
        self.identity = identity
        self.profile = profile
        self.extensionPolicy = extensionPolicy
        self.injectedDylibURLs = injectedDylibURLs
        self.removedDylibLoadPaths = removedDylibLoadPaths
        self.compressionMode = compressionMode
        self.signingOptions = signingOptions
    }
}

public enum SigningPhase: Int, CaseIterable, Sendable, Equatable, Codable {
    case download = 0
    case unpack = 1
    case prepare = 2
    case sign = 3
    case verify = 4
    case package = 5
    case install = 6
}

public struct SigningJobSnapshot: Identifiable, Sendable, Equatable {
    public var id: UUID { jobID }
    public let jobID: UUID
    public let appName: String
    public let bundleIdentifier: String
    public let version: String
    /// Input size during signing; the published IPA size once available for OTA.
    public var fileSizeBytes: Int64
    public var phase: SigningPhase
    public var fractionCompleted: Double
    public var canCancel: Bool
    public var verificationReport: VerificationReport?
    public var signedIPAURL: URL?
    public var transportUsed: OTAInstallMode
    public var sentToiOS: Bool
    public var bytesTransferred: Int64
    public var preSignIssue: PreSignValidationIssue?
    public var errorMessage: String?

    public init(
        jobID: UUID = UUID(),
        appName: String,
        bundleIdentifier: String,
        version: String,
        fileSizeBytes: Int64,
        phase: SigningPhase,
        fractionCompleted: Double,
        canCancel: Bool = true,
        verificationReport: VerificationReport? = nil,
        signedIPAURL: URL? = nil,
        transportUsed: OTAInstallMode = .localZeroUpload,
        sentToiOS: Bool = false,
        bytesTransferred: Int64 = 0,
        preSignIssue: PreSignValidationIssue? = nil,
        errorMessage: String? = nil
    ) {
        self.jobID = jobID
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.fileSizeBytes = fileSizeBytes
        self.phase = phase
        self.fractionCompleted = fractionCompleted
        self.canCancel = canCancel
        self.verificationReport = verificationReport
        self.signedIPAURL = signedIPAURL
        self.transportUsed = transportUsed
        self.sentToiOS = sentToiOS
        self.bytesTransferred = bytesTransferred
        self.preSignIssue = preSignIssue
        self.errorMessage = errorMessage
    }
}

public struct SignaLiveActivityState: Codable, Hashable, Sendable {
    public let appName: String
    public let phase: SigningPhase
    public let fractionCompleted: Double
    public let transportUsed: OTAInstallMode
    public let isVerified: Bool
    public let hasSignedPackage: Bool
    public let sentToiOS: Bool
    public let hasFailed: Bool
    public let isIndeterminate: Bool
    public let transferCompleted: Bool
    public let verificationPassedCount: Int?
    public let verificationTotalCount: Int?
    public let isSourceDownload: Bool

    private enum CodingKeys: String, CodingKey {
        case appName
        case phase
        case fractionCompleted
        case transportUsed
        case isVerified
        case hasSignedPackage
        case sentToiOS
        case hasFailed
        case isIndeterminate
        case transferCompleted
        case verificationPassedCount
        case verificationTotalCount
        case isSourceDownload
    }

    public init(
        appName: String,
        phase: SigningPhase,
        fractionCompleted: Double,
        transportUsed: OTAInstallMode = .localZeroUpload,
        isVerified: Bool = false,
        hasSignedPackage: Bool = false,
        sentToiOS: Bool = false,
        hasFailed: Bool = false,
        isIndeterminate: Bool = false,
        transferCompleted: Bool = false,
        verificationPassedCount: Int? = nil,
        verificationTotalCount: Int? = nil,
        isSourceDownload: Bool = false
    ) {
        self.appName = appName
        self.phase = phase
        self.fractionCompleted = min(max(fractionCompleted, 0), 1)
        self.transportUsed = transportUsed
        self.isVerified = isVerified
        self.hasSignedPackage = hasSignedPackage
        self.sentToiOS = sentToiOS
        self.hasFailed = hasFailed
        self.isIndeterminate = isIndeterminate
        self.transferCompleted = transferCompleted
        self.verificationPassedCount = verificationPassedCount
        self.verificationTotalCount = verificationTotalCount
        self.isSourceDownload = isSourceDownload
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        appName = try container.decode(String.self, forKey: .appName)
        phase = try container.decode(SigningPhase.self, forKey: .phase)
        fractionCompleted = try container.decode(Double.self, forKey: .fractionCompleted)
        transportUsed = try container.decode(OTAInstallMode.self, forKey: .transportUsed)
        isVerified = try container.decode(Bool.self, forKey: .isVerified)
        hasSignedPackage = try container.decode(Bool.self, forKey: .hasSignedPackage)
        sentToiOS = try container.decode(Bool.self, forKey: .sentToiOS)
        hasFailed = try container.decode(Bool.self, forKey: .hasFailed)
        isIndeterminate = try container.decode(Bool.self, forKey: .isIndeterminate)
        transferCompleted = try container.decode(Bool.self, forKey: .transferCompleted)
        verificationPassedCount = try container.decodeIfPresent(Int.self, forKey: .verificationPassedCount)
        verificationTotalCount = try container.decodeIfPresent(Int.self, forKey: .verificationTotalCount)
        isSourceDownload = try container.decodeIfPresent(Bool.self, forKey: .isSourceDownload) ?? false
    }

    public init(from snapshot: SigningJobSnapshot) {
        let groups: [[VerificationCheckKind]] = [
            [.embeddedProfile],
            [.teamAndCertificate, .bundleIdentifierMatch],
            [.codeSignature, .extensionsIntegrity],
            [.profileValidity],
        ]
        let passedGroups: Int? = snapshot.verificationReport.map { report in
            groups.filter { kinds in
                kinds.allSatisfy { kind in
                    if case .passed = report.check(for: kind)?.outcome { return true }
                    return false
                }
            }.count
        }
        let isTransferred = snapshot.phase == .install
            && snapshot.sentToiOS
            && snapshot.fileSizeBytes > 0
            && snapshot.bytesTransferred >= snapshot.fileSizeBytes
        self.init(
            appName: snapshot.appName,
            phase: snapshot.phase,
            fractionCompleted: snapshot.fractionCompleted,
            transportUsed: snapshot.transportUsed,
            isVerified: snapshot.verificationReport?.isVerified == true,
            hasSignedPackage: snapshot.signedIPAURL != nil,
            sentToiOS: snapshot.sentToiOS,
            hasFailed: snapshot.errorMessage != nil,
            isIndeterminate: false,
            transferCompleted: isTransferred,
            verificationPassedCount: passedGroups,
            verificationTotalCount: passedGroups == nil ? nil : groups.count
        )
    }
}

#if canImport(ActivityKit) && os(iOS)
import ActivityKit

public struct SignaSigningActivityAttributes: ActivityAttributes, Sendable {
    public typealias ContentState = SignaLiveActivityState

    public let jobID: UUID

    public init(jobID: UUID) {
        self.jobID = jobID
    }
}
#endif

public enum SigningEngineError: LocalizedError, Equatable {
    case engineUnavailable
    case cancelled
    case preSignValidationFailed(PreSignValidationIssue)
    case verificationFailed(VerificationReport)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .engineUnavailable:
            "On-device signing engine is currently unavailable."
        case .cancelled:
            "Signing was cancelled."
        case .preSignValidationFailed(let issue):
            issue.fallbackDescription
        case .verificationFailed(let report):
            report.checks.compactMap { check -> String? in
                if case .failed(let reason, _) = check.outcome { return reason }
                return nil
            }.first ?? "Signed app failed post-sign integrity verification."
        case .failed(let message):
            message
        }
    }
}

public protocol SignaSigningEngineProtocol: Sendable {
    func sign(
        _ request: SigningRequest,
        onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
    ) async throws -> SigningJobSnapshot

    func sign(
        _ request: SigningRequest,
        jobID: UUID,
        onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
    ) async throws -> SigningJobSnapshot

    func cancel(jobID: UUID) async
}

public extension SignaSigningEngineProtocol {
    /// Existing engines can still supply their own ID. Engines supporting immediate
    /// cancellation implement this requirement to accept the caller's ID instead.
    func sign(
        _ request: SigningRequest,
        jobID: UUID,
        onProgress: @escaping @Sendable (SigningJobSnapshot) -> Void
    ) async throws -> SigningJobSnapshot {
        try await sign(request, onProgress: onProgress)
    }
}
