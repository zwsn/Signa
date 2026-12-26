import Foundation
import os
import SignaCore

extension SignaStateStore {
    var iconsDirectory: URL { baseDirectory.appendingPathComponent("Icons", isDirectory: true) }

    // MARK: - App records and icon storage

    func restoreApps(from persisted: PersistedState) -> [ImportedAppItem] {
        let fm = FileManager.default
        let restoredApps: [ImportedAppItem] = persisted.apps.compactMap { record in
            guard let ipaURL = resolveSafeURL(relativePath: record.relativeIPAPath),
                  fm.fileExists(atPath: ipaURL.path) else {
                return nil
            }
            let iconData: Data? = record.relativeIconPath
                .flatMap(resolveSafeURL(relativePath:))
                .flatMap { try? Data(contentsOf: $0) }
            return ImportedAppItem(
                id: record.id,
                displayName: record.displayName,
                bundleIdentifier: record.bundleIdentifier,
                version: record.version,
                fileSizeBytes: record.fileSizeBytes,
                ipaURL: ipaURL,
                iconPNGData: iconData,
                extensions: record.extensions.map(\.model),
                isSigned: record.isSigned,
                signedDate: record.signedDate,
                sourceHostname: record.sourceHostname,
                sourceURL: record.sourceURL,
                sourceVersion: record.sourceVersion,
                lastVerificationReport: record.lastVerificationReport?.model
            )
        }
        return restoredApps
    }

    func makeAppRecords(from snapshot: Snapshot, fileManager fm: FileManager) -> [PersistedAppRecord] {
        // Resolve each root only if used, once per snapshot rather than once per app.
        lazy var docsPrefix = Self.directoryPrefix(documentsDirectory)
        lazy var basePrefix = Self.directoryPrefix(baseDirectory)
        func relativePath(for url: URL) -> String? {
            let target = url.resolvingSymlinksInPath().standardizedFileURL.path
            if target.hasPrefix(docsPrefix) {
                let relative = String(target.dropFirst(docsPrefix.count))
                return isSafeRelativePath(relative) ? "Documents/\(relative)" : nil
            }
            guard target.hasPrefix(basePrefix) else { return nil }
            let relative = String(target.dropFirst(basePrefix.count))
            return isSafeRelativePath(relative) ? relative : nil
        }

        var preparedIcons = false
        let appRecords: [PersistedAppRecord] = snapshot.apps.compactMap { app in
            guard let relativeIPAPath = relativePath(for: app.ipaURL) else { return nil }
            var relativeIconPath: String?
            if let iconData = app.iconPNGData, !iconData.isEmpty {
                let relIcon = "Icons/\(app.id.uuidString).png"
                let iconURL = baseDirectory.appendingPathComponent(relIcon)
                if fm.fileExists(atPath: iconURL.path) {
                    relativeIconPath = relIcon
                } else {
                    do {
                        if !preparedIcons {
                            try fm.createDirectory(at: iconsDirectory, withIntermediateDirectories: true)
                            preparedIcons = true
                        }
                        try iconData.write(to: iconURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                        relativeIconPath = relIcon
                    } catch {
                        Self.logger.error("Could not save a library icon.")
                    }
                }
            }
            return PersistedAppRecord(
                id: app.id,
                displayName: app.displayName,
                bundleIdentifier: app.bundleIdentifier,
                version: app.version,
                fileSizeBytes: app.fileSizeBytes,
                relativeIPAPath: relativeIPAPath,
                relativeIconPath: relativeIconPath,
                extensions: app.extensions.map(PersistedAppExtension.init),
                isSigned: app.isSigned,
                signedDate: app.signedDate,
                sourceHostname: app.sourceHostname,
                sourceURL: app.sourceURL,
                sourceVersion: app.sourceVersion,
                lastVerificationReport: app.lastVerificationReport.map(PersistedVerificationReport.init)
            )
        }
        return appRecords
    }

    // MARK: - Sandbox-relative paths

    private static func directoryPrefix(_ directory: URL) -> String {
        let path = directory.resolvingSymlinksInPath().standardizedFileURL.path
        return path.hasSuffix("/") ? path : "\(path)/"
    }

    private func resolveSafeURL(relativePath: String) -> URL? {
        guard isSafeRelativePath(relativePath) else { return nil }
        if relativePath.hasPrefix("Documents/") {
            let inner = String(relativePath.dropFirst("Documents/".count))
            guard isSafeRelativePath(inner) else { return nil }
            return documentsDirectory.appendingPathComponent(inner)
        }
        // A migration collision leaves the original in place. Don't silently bind a
        // verified record to an unrelated Documents file with the same name.
        let original = baseDirectory.appendingPathComponent(relativePath)
        if (relativePath.hasPrefix("Library/") || relativePath.hasPrefix("Signed/")),
           !FileManager.default.fileExists(atPath: original.path) {
            return documentsDirectory.appendingPathComponent(relativePath)
        }
        return original
    }

    private func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}

struct PersistedAppRecord: Codable {
    let id: UUID
    let displayName: String
    let bundleIdentifier: String
    let version: String
    let fileSizeBytes: Int64
    let relativeIPAPath: String
    let relativeIconPath: String?
    fileprivate let extensions: [PersistedAppExtension]
    let isSigned: Bool
    let signedDate: Date?
    let sourceHostname: String?
    let sourceURL: URL?
    let sourceVersion: String?
    fileprivate let lastVerificationReport: PersistedVerificationReport?
}

private struct PersistedAppExtension: Codable {
    let relativePath: String
    let displayName: String
    let bundleIdentifier: String
    let extensionPointIdentifier: String?
    let kind: ExtensionKind

    init(_ info: AppExtensionInfo) {
        self.relativePath = info.relativePath
        self.displayName = info.displayName
        self.bundleIdentifier = info.bundleIdentifier
        self.extensionPointIdentifier = info.extensionPointIdentifier
        self.kind = info.kind
    }

    var model: AppExtensionInfo {
        AppExtensionInfo(
            relativePath: relativePath,
            displayName: displayName,
            bundleIdentifier: bundleIdentifier,
            extensionPointIdentifier: extensionPointIdentifier,
            kind: kind
        )
    }
}

private struct PersistedVerificationReport: Codable {
    let checks: [PersistedVerificationCheck]

    init(_ report: VerificationReport) {
        self.checks = report.checks.map(PersistedVerificationCheck.init)
    }

    var model: VerificationReport {
        VerificationReport(checks: checks.map(\.model))
    }
}

private struct PersistedVerificationCheck: Codable {
    let kindRaw: String
    let outcome: PersistedVerificationOutcome

    init(_ check: VerificationCheck) {
        self.kindRaw = Self.raw(for: check.kind)
        self.outcome = PersistedVerificationOutcome(check.outcome)
    }

    var model: VerificationCheck {
        VerificationCheck(kind: Self.kind(from: kindRaw), outcome: outcome.model)
    }

    private static func raw(for kind: VerificationCheckKind) -> String {
        switch kind {
        case .embeddedProfile: "embeddedProfile"
        case .teamAndCertificate: "teamAndCertificate"
        case .codeSignature: "codeSignature"
        case .profileValidity: "profileValidity"
        case .bundleIdentifierMatch: "bundleIdentifierMatch"
        case .extensionsIntegrity: "extensionsIntegrity"
        case .deviceEligibility: "deviceEligibility"
        }
    }

    private static func kind(from raw: String) -> VerificationCheckKind {
        switch raw {
        case "embeddedProfile": .embeddedProfile
        case "teamAndCertificate": .teamAndCertificate
        case "codeSignature": .codeSignature
        case "profileValidity": .profileValidity
        case "bundleIdentifierMatch": .bundleIdentifierMatch
        case "extensionsIntegrity": .extensionsIntegrity
        default: .deviceEligibility
        }
    }
}

private enum PersistedVerificationOutcome: Codable {
    case passed(detail: String)
    case failed(reason: String, repair: String)
    case unknown(reason: String)
    case notRun

    init(_ outcome: VerificationCheckOutcome) {
        switch outcome {
        case .passed(let detail):
            self = .passed(detail: detail)
        case .failed(let reason, let repair):
            self = .failed(reason: reason, repair: repair)
        case .unknown(let reason):
            self = .unknown(reason: reason)
        case .notRun:
            self = .notRun
        }
    }

    var model: VerificationCheckOutcome {
        switch self {
        case .passed(let detail): .passed(detail: detail)
        case .failed(let reason, let repair): .failed(reason: reason, repair: repair)
        case .unknown(let reason): .unknown(reason: reason)
        case .notRun: .notRun
        }
    }
}
