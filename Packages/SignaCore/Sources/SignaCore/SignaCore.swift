import Foundation

public enum SignaVersion {
    public static let current = "0.1.0-alpha"
}

public struct AppPackageMetadata: Sendable, Equatable, Codable, Identifiable {
    public var id: String { "\(bundleIdentifier)@\(version)" }
    public var displayName: String
    public var bundleIdentifier: String
    public var version: String
    public var fileSizeBytes: Int64

    public init(
        displayName: String,
        bundleIdentifier: String,
        version: String,
        fileSizeBytes: Int64
    ) {
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.fileSizeBytes = fileSizeBytes
    }
}
