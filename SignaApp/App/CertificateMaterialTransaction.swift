import Darwin
import Foundation
import os
import SignaCore

/// A credential generation is immutable during replacement. The state snapshot,
/// not the presence of a file or keychain item, selects the active generation.
struct CertificateMaterialTransaction: Sendable {
    private struct Receipt: Codable, Sendable {
        let schema: Int
        let fingerprint: String
        let generation: UUID
        let profileIDs: [String]
        let priorGeneration: UUID?
        let priorProfileIDs: [String]? // nil: first import; []: legacy identity without profiles

        var key: String { CertificateIdentity.materialKey(fingerprint: fingerprint, generation: generation) }
        var priorKey: String { CertificateIdentity.materialKey(fingerprint: fingerprint, generation: priorGeneration) }
        var valid: Bool {
            schema == 1 && generation != priorGeneration
                && (priorGeneration == nil || priorProfileIDs != nil)
                && fingerprint.utf8.count == 64 && fingerprint.allSatisfy { $0.isASCII && $0.isHexDigit }
                && profileIDs.allSatisfy(ProvisioningProfile.isSafeStorageUUID)
                && (priorProfileIDs ?? []).allSatisfy(ProvisioningProfile.isSafeStorageUUID)
        }
    }

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.signa.app", category: "CertificateStorage")
    private let base: URL
    private let keys: KeychainStoreProtocol
    private let receipt: Receipt
    private var profiles: URL { base.appendingPathComponent("Profiles", isDirectory: true) }
    private var markers: URL { base.appendingPathComponent("CertificateChanges", isDirectory: true) }
    private var marker: URL { markers.appendingPathComponent("\(receipt.generation.uuidString).json") }

    init(
        store: SignaStateStore, keys: KeychainStoreProtocol,
        replacing previous: CertificateIdentity?, with candidate: CertificateIdentity
    ) throws {
        guard let generation = candidate.materialGeneration, previous == nil || previous?.id == candidate.id else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        self.init(base: store.baseDirectory, keys: keys, receipt: Receipt(
            schema: 1, fingerprint: candidate.id, generation: generation,
            profileIDs: candidate.profiles.map(\.uuid), priorGeneration: previous?.materialGeneration,
            priorProfileIDs: previous?.profiles.map(\.uuid)
        ))
        guard receipt.valid else { throw CocoaError(.fileWriteInvalidFileName) }
    }

    private init(base: URL, keys: KeychainStoreProtocol, receipt: Receipt) {
        self.base = base
        self.keys = keys
        self.receipt = receipt
    }

    /// Stage all profiles before touching Keychain. Never overwrite a live
    /// directory, even for a replacement with the same profile UUID.
    func publish(
        p12: Data, password: String, payloads: [String: Data], commit: () throws -> Void
    ) throws {
        let fm = FileManager.default
        for folder in [profiles, markers] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            guard ManagedIPAStorage.isDirectory(folder) else { throw CocoaError(.fileWriteInvalidFileName) }
        }
        let staging = profiles.appendingPathComponent(receipt.key, isDirectory: true)
        let original = profiles.appendingPathComponent(receipt.priorKey, isDirectory: true)
        let encoded = try JSONEncoder().encode(receipt)
        guard encoded.count <= Self.maximumReceiptSize, Self.missing(marker), Self.missing(staging) else {
            throw CocoaError(.fileWriteFileExists)
        }
        // Only identifiers go here. The P12 and password never enter this journal.
        try encoded.write(to: marker, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: false)
            for id in receipt.profileIDs {
                let name = "\(id).mobileprovision"
                let destination = staging.appendingPathComponent(name)
                if let replacement = payloads[id] {
                    try replacement.write(to: destination, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
                } else {
                    let source = original.appendingPathComponent(name)
                    guard receipt.priorProfileIDs?.contains(id) == true,
                          ManagedIPAStorage.isDirectory(original), Self.regular(source) else {
                        throw CocoaError(.fileReadNoSuchFile)
                    }
                    try fm.copyItem(at: source, to: destination)
                }
            }
            try keys.storeCertificateMaterial(fingerprint: receipt.key, p12: p12, password: password, writeProfiles: commit)
        } catch {
            finish(keeping: [receipt.priorKey])
            throw error
        }
    }

    /// The caller may defer retirement until a signing job using the old set ends.
    func retirePrevious() {
        finish(keeping: [receipt.key])
    }

    private func finish(keeping active: Set<String>) {
        do {
            if !active.contains(receipt.key) {
                try remove(key: receipt.key, profileIDs: receipt.profileIDs)
            }
            if let old = receipt.priorProfileIDs, !active.contains(receipt.priorKey) {
                try remove(key: receipt.priorKey, profileIDs: old)
            }
            if unlink(marker.path) != 0 && errno != ENOENT { throw CocoaError(.fileWriteUnknown) }
            _ = rmdir(markers.path)
        } catch {
            // A locked Keychain or protected file must not undo a committed
            // import. Keep the receipt and retry against the durable state.
            Self.logger.error("Certificate cleanup deferred until next launch.")
        }
    }

    private func remove(key: String, profileIDs: [String]) throws {
        try keys.deleteSecret(account: "\(key).p12")
        try keys.deleteSecret(account: "\(key).password")
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let root = open(profiles.path, flags)
        guard root >= 0 else { return try Self.ignoreMissing(errno) }
        defer { close(root) }
        let directory = openat(root, key, flags)
        guard directory >= 0 else { return try Self.ignoreMissing(errno) }
        defer { close(directory) }
        for id in profileIDs {
            if unlinkat(directory, "\(id).mobileprovision", 0) != 0 { try Self.ignoreMissing(errno) }
        }
        // Leave unrelated or unrecognized files alone.
        _ = unlinkat(root, key, AT_REMOVEDIR)
    }

    private static func ignoreMissing(_ code: Int32) throws {
        guard code != ENOENT else { return }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    private static let maximumReceiptSize = 512 * 1024

    private static func missing(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) < 0 && errno == ENOENT
    }

    private static func regular(_ url: URL, maxSize: Int = .max) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_size <= maxSize
    }

    /// Run before Keychain availability or a missing profile can filter the
    /// identities in memory. Unreadable or unknown snapshots must not call this.
    static func recover(
        in base: URL, keys: KeychainStoreProtocol, activeKeys: @autoclosure () -> Set<String>?
    ) {
        let directory = base.appendingPathComponent("CertificateChanges", isDirectory: true)
        guard ManagedIPAStorage.isDirectory(directory),
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        let active = activeKeys()
        for name in names where name.hasSuffix(".json") {
            let file = directory.appendingPathComponent(name)
            guard regular(file, maxSize: maximumReceiptSize),
                  let data = try? Data(contentsOf: file),
                  let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
                  name == "\(receipt.generation.uuidString).json", receipt.valid,
                  active != nil || receipt.priorProfileIDs == nil else { continue }
            let change = Self(base: base, keys: keys, receipt: receipt)
            change.finish(keeping: active ?? [])
        }
    }
}
