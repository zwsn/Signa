import Foundation
import os
import SignaCore

extension SignaStateStore {
    enum LoadError: Error { case unsupportedSchema }

    private var profilesDirectory: URL { baseDirectory.appendingPathComponent("Profiles", isDirectory: true) }

    struct Snapshot: Sendable {
        let customManifestWorkerURLString: String
        let defaultCompression: SigningCompressionMode
        let defaultSigningOptions: SigningOptions
        let languagePreference: AppLanguagePreference
        var knownDeviceUDID: String?
        var boundOrderUDID: String?
        let hasCompletedOnboarding: Bool
        let didSeedOfficialSource: Bool
        var selectedIdentityID: String?
        var selectedProfileUUID: String?
        let apps: [ImportedAppItem]
        var identities: [CertificateIdentity]
        let sources: [SubscribedSource]
    }

    /// Only a genuinely missing file permits first-launch initialization.
    func load(keychainStore: KeychainStoreProtocol) throws -> Snapshot? {
        let data: Data
        do {
            data = try Data(contentsOf: stateFileURL)
        } catch CocoaError.fileReadNoSuchFile {
            CertificateMaterialTransaction.recover(in: baseDirectory, keys: keychainStore, activeKeys: nil)
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let persisted = try decoder.decode(PersistedState.self, from: data)
        guard (1...3).contains(persisted.schemaVersion) else {
            throw LoadError.unsupportedSchema
        }

        CertificateMaterialTransaction.recover(
            in: baseDirectory, keys: keychainStore,
            activeKeys: Set(persisted.identities.map {
                CertificateIdentity.materialKey(fingerprint: $0.sha256Fingerprint, generation: $0.materialGeneration)
            })
        )
        let restoredApps = restoreApps(from: persisted)

        let restoredIdentities: [CertificateIdentity] = persisted.identities.compactMap { record in
            let materialKey = CertificateIdentity.materialKey(
                fingerprint: record.sha256Fingerprint, generation: record.materialGeneration
            )
            guard ProvisioningProfile.isSafeStorageUUID(record.sha256Fingerprint),
                  ProvisioningProfile.isSafeStorageUUID(materialKey) else { return nil }
            do {
                guard let existing = try keychainStore.loadSecret(account: "\(materialKey).p12"),
                      !existing.isEmpty else { return nil }
            } catch {
                // Unavailable is not absent. Keep the metadata; signing still requires a successful Keychain read.
                Self.logger.error("Keychain unavailable during restore; retaining certificate metadata.")
            }
            let certDir = profilesDirectory.appendingPathComponent(materialKey, isDirectory: true)
            let parsedProfiles: [ProvisioningProfile] = record.profileUUIDs.compactMap { uuid in
                guard ProvisioningProfile.isSafeStorageUUID(uuid) else { return nil }
                let profileURL = certDir.appendingPathComponent("\(uuid).mobileprovision")
                guard let profile = try? MobileProvisionParser.parse(fileAt: profileURL) else { return nil }
                return profile
            }
            let initialOCSP: OCSPStatus = {
                if let notAfter = record.notAfter, notAfter <= Date() {
                    return .expired
                }
                return record.ocspStatus ?? .unknown(reason: "Not checked")
            }()
            return CertificateIdentity(
                commonName: record.commonName,
                teamID: record.teamID,
                sha1Fingerprint: record.sha1Fingerprint,
                sha256Fingerprint: record.sha256Fingerprint,
                notBefore: record.notBefore,
                notAfter: record.notAfter,
                ocspResponderURLs: record.ocspResponderURLs,
                ocspStatus: initialOCSP,
                ocspCheckedAt: record.ocspCheckedAt,
                profiles: parsedProfiles,
                defaultProfileUUID: record.defaultProfileUUID,
                materialGeneration: record.materialGeneration
            )
        }

        let restoredSources: [SubscribedSource] = persisted.sources.map(\.model)

        let customWorker: String
        if let v2Custom = persisted.customManifestWorkerURLString {
            let trimmed = v2Custom.trimmingCharacters(in: .whitespacesAndNewlines)
            customWorker = (trimmed == SignaDefaults.manifestWorkerURL) ? "" : trimmed
        } else {
            let legacy = (persisted.manifestWorkerURLString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            customWorker = (legacy.isEmpty || legacy == SignaDefaults.manifestWorkerURL) ? "" : legacy
        }

        let inferredOnboardingComplete: Bool
        if let explicit = persisted.hasCompletedOnboarding {
            inferredOnboardingComplete = explicit
        } else {
            inferredOnboardingComplete = !restoredIdentities.isEmpty || !restoredApps.isEmpty || !restoredSources.isEmpty
        }

        return Snapshot(
            customManifestWorkerURLString: customWorker,
            defaultCompression: persisted.defaultCompression,
            defaultSigningOptions: persisted.defaultSigningOptions ?? SigningOptions(),
            languagePreference: persisted.languagePreference,
            knownDeviceUDID: persisted.knownDeviceUDID ?? persisted.boundOrderUDID,
            boundOrderUDID: persisted.boundOrderUDID,
            hasCompletedOnboarding: inferredOnboardingComplete,
            didSeedOfficialSource: persisted.didSeedOfficialSource ?? false,
            selectedIdentityID: persisted.selectedIdentityID,
            selectedProfileUUID: persisted.selectedProfileUUID,
            apps: restoredApps,
            identities: restoredIdentities,
            sources: restoredSources
        )
    }
}

struct PersistedState: Codable {
    let schemaVersion: Int
    let manifestWorkerURLString: String?
    let customManifestWorkerURLString: String?
    let defaultCompression: SigningCompressionMode
    let defaultSigningOptions: SigningOptions?
    let languagePreference: AppLanguagePreference
    let knownDeviceUDID: String?
    let boundOrderUDID: String?
    let hasCompletedOnboarding: Bool?
    let didSeedOfficialSource: Bool?
    let selectedIdentityID: String?
    let selectedProfileUUID: String?
    let apps: [PersistedAppRecord]
    let identities: [PersistedIdentityRecord]
    let sources: [PersistedSourceRecord]
}

struct PersistedIdentityRecord: Codable {
    let commonName: String
    let teamID: String
    let sha1Fingerprint: String
    let sha256Fingerprint: String
    let notBefore: Date?
    let notAfter: Date?
    let ocspResponderURLs: [URL]
    let ocspStatus: OCSPStatus?
    let ocspCheckedAt: Date?
    let defaultProfileUUID: String?
    let profileUUIDs: [String]
    let materialGeneration: UUID?
}
