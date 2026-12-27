import Foundation
import os
import SignaCore
import SignaEngine

public enum CertificateImportError: LocalizedError, Equatable {
    case profileDoesNotMatchCertificate(profileName: String)
    case profileTeamMismatch(profileName: String, expectedTeam: String)
    case unsafeProfileUUID(String)

    public var errorDescription: String? {
        switch self {
        case .profileDoesNotMatchCertificate(let name):
            "Provisioning profile '\(name)' does not match the imported certificate."
        case .profileTeamMismatch(let name, let team):
            "Provisioning profile '\(name)' does not belong to Team '\(team)'."
        case .unsafeProfileUUID(let uuid):
            "Provisioning profile UUID '\(uuid)' contains unsupported characters."
        }
    }
}

extension SignaAppViewModel {
    public var selectedIdentity: CertificateIdentity? {
        if let selectedIdentityID, let match = identities.first(where: { $0.id == selectedIdentityID }) {
            return match
        }
        return identities.first
    }

    public var selectedProfile: ProvisioningProfile? {
        guard let identity = selectedIdentity else { return nil }
        if let selectedProfileUUID, let match = identity.profiles.first(where: { $0.uuid == selectedProfileUUID }) {
            return match
        }
        if let defaultUUID = identity.defaultProfileUUID,
           let match = identity.profiles.first(where: { $0.uuid == defaultUUID }) {
            return match
        }
        return identity.profiles.first
    }

    public func selectProfile(identityID: String, profileUUID: String) {
        selectedIdentityID = identityID
        selectedProfileUUID = profileUUID
    }

    @discardableResult
    public func importCertificateFiles(
        p12URL: URL,
        password: String,
        profileURLs: [URL]
    ) async throws -> CertificateIdentity {
        let p12Access = p12URL.startAccessingSecurityScopedResource()
        defer {
            if p12Access { p12URL.stopAccessingSecurityScopedResource() }
        }
        let p12Data = try Data(contentsOf: p12URL)

        var profilePayloads: [Data] = []
        for url in profileURLs {
            let profAccess = url.startAccessingSecurityScopedResource()
            defer {
                if profAccess { url.stopAccessingSecurityScopedResource() }
            }
            profilePayloads.append(try Data(contentsOf: url))
        }

        return try ingestCertificate(p12Data: p12Data, password: password, profilePayloads: profilePayloads)
    }

    @discardableResult
    public func importCertificateBundleZIP(
        from zipURL: URL,
        password: String
    ) async throws -> CertificateIdentity {
        let didAccess = zipURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { zipURL.stopAccessingSecurityScopedResource() }
        }
        let extracted = try CertificateArchiveExtractor.extract(from: zipURL)
        return try ingestCertificate(
            p12Data: extracted.p12Data,
            password: password,
            profilePayloads: extracted.profiles.map(\.data)
        )
    }

    // MARK: - Identity management

    @discardableResult
    public func removeIdentity(id: String) -> Bool {
        guard let idx = identities.firstIndex(where: { $0.id == id }) else { return false }
        lastBannerError = nil
        do {
            let key = identities[idx].materialKey
            let directory = try managedProfilesDirectory(for: key, create: false)
            try keychainStore.deleteSecret(account: "\(key).password")
            do {
                try FileManager.default.removeItem(at: directory)
            } catch CocoaError.fileNoSuchFile {
                // The identity may have no profiles or this may be a retry.
            }
            // Restore uses the P12 as the existence marker. Delete it last so an
            // interrupted removal is still reachable for retry after relaunch.
            try keychainStore.deleteSecret(account: "\(key).p12")
        } catch {
            // Keychain deletion is idempotent. Keep the selection and record for retry.
            lastBannerError = error.localizedDescription
            return false
        }
        identities.remove(at: idx)
        if selectedIdentityID == id {
            selectedIdentityID = identities.first?.id
            selectedProfileUUID = identities.first?.defaultProfileUUID ?? identities.first?.profiles.first?.uuid
        }
        return true
    }

    // MARK: - Provider imports

    @discardableResult
    public func exchangeProviderSyncToken(
        providerOrigin: URL,
        token: String
    ) async throws -> CertificateIdentity {
        isSyncingCertificate = true
        lastBannerError = nil
        defer {
            isSyncingCertificate = false
            if let pending = pendingProviderDeepLink,
               pending.providerOrigin == providerOrigin,
               pending.token == token {
                pendingProviderDeepLink = nil
            }
        }

        let payload = try await syncClient.exchangeToken(providerOrigin: providerOrigin, token: token)
        return try ingestProviderCertificate(payload)
    }

    private func ingestProviderCertificate(_ payload: VerifiedCertSyncPayload) throws -> CertificateIdentity {
        try ingestCertificate(
            p12Data: payload.p12Data,
            password: payload.p12Password,
            profilePayloads: payload.profiles.map(\.data),
            deviceUDID: payload.deviceUDID
        )
    }

    @discardableResult
    public func importCertificateByOrder(
        providerOrigin: URL,
        orderNo: String
    ) async throws -> CertificateIdentity {
        isSyncingCertificate = true
        lastBannerError = nil
        defer { isSyncingCertificate = false }

        do {
            let payload = try await syncClient.importByOrder(providerOrigin: providerOrigin, orderNo: orderNo)
            orderImportRateLimitUntil = nil
            return try ingestProviderCertificate(payload)
        } catch let error as CertSyncError {
            if case .apiError(let statusCode, let detail) = error,
               statusCode == 429 || detail.code == "RATE_LIMITED" {
                let waitSeconds = max(1, detail.retryAfterSeconds ?? 60)
                orderImportRateLimitUntil = Date().addingTimeInterval(TimeInterval(waitSeconds))
            }
            throw error
        }
    }

    // MARK: - OCSP

    public func refreshAllOCSPStatuses() async {
        await withTaskGroup(of: Void.self) { group in
            for id in identities.map(\.id) {
                group.addTask { await self.refreshOCSPStatus(forIdentityID: id) }
            }
        }
    }

    private static let ocspLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.signa.app", category: "OCSP")

    private enum OCSPStage: String {
        case material, inspection, responderURL, issuer, request
    }

    private func recordRefresh(_ status: OCSPStatus, at index: Int, stage: OCSPStage = .request) {
        guard !Task.isCancelled else { return }
        switch status {
        case .unknown: Self.ocspLogger.notice("Unknown OCSP status at stage: \(stage.rawValue, privacy: .public)")
        case .offline: Self.ocspLogger.notice("OCSP offline: network unavailable")
        default: break
        }
        identities[index].recordOCSPStatus(status)
    }

    /// Live RFC 6960 OCSP verification matching the leaf certificate against its PKCS#12 chain
    /// and all embedded Apple WWDR G1–G8 intermediates.
    public func refreshOCSPStatus(forIdentityID id: String) async {
        guard !Task.isCancelled, let idx = identities.firstIndex(where: { $0.id == id }) else { return }
        if let notAfter = identities[idx].notAfter, notAfter <= Date() {
            recordRefresh(.expired, at: idx)
            return
        }

        let key = identities[idx].materialKey
        guard let p12Data = try? keychainStore.loadSecret(account: "\(key).p12") else {
            recordRefresh(.unknown(reason: "Certificate data unavailable."), at: idx, stage: .material)
            return
        }
        let passwordData = try? keychainStore.loadSecret(account: "\(key).password")
        let password = passwordData.flatMap { String(data: $0, encoding: .utf8) } ?? ""

        let inspected: (leaf: X509CertificateInfo, chain: [X509CertificateInfo])
        do {
            inspected = try PKCS12Inspector.inspectWithChain(p12Data: p12Data, password: password)
        } catch {
            recordRefresh(.unknown(reason: error.localizedDescription), at: idx, stage: .inspection)
            return
        }

        guard inspected.leaf.sha256Fingerprint == id else {
            recordRefresh(.unknown(reason: "Certificate data unavailable."), at: idx, stage: .material)
            return
        }
        await refreshOCSPStatus(using: inspected)
    }

    func refreshOCSPStatus(
        using inspected: (leaf: X509CertificateInfo, chain: [X509CertificateInfo]),
        transport: OCSPHTTPTransport = URLSessionOCSPTransport()
    ) async {
        let id = inspected.leaf.sha256Fingerprint
        guard !Task.isCancelled, let idx = identities.firstIndex(where: { $0.id == id }) else { return }
        if let notAfter = inspected.leaf.notAfter, notAfter <= Date() {
            recordRefresh(.expired, at: idx)
            return
        }
        guard !inspected.leaf.ocspResponderURLs.isEmpty else {
            recordRefresh(.unknown(reason: "No OCSP responder URL in certificate."), at: idx, stage: .responderURL)
            return
        }

        var issuer = OCSPClient.findIssuer(for: inspected.leaf, in: inspected.chain)
        if issuer == nil {
            for gen in 1...8 {
                if let pem = ZSignBridge.appleWWDRIntermediatePEM(generation: gen),
                   let parsed = X509CertificateParser.parsePEM(pem),
                   parsed.subjectNameSHA1 == inspected.leaf.issuerNameSHA1 {
                    issuer = parsed
                    break
                }
            }
        }
        guard let issuer else {
            recordRefresh(.unknown(reason: "Issuing Apple WWDR intermediate certificate not found."), at: idx, stage: .issuer)
            return
        }

        guard let status = await OCSPClient.checkStatusIfNotCancelled(
            cert: inspected.leaf, issuer: issuer, transport: transport
        ), !Task.isCancelled else { return }
        if let currentIdx = identities.firstIndex(where: { $0.id == id }) {
            recordRefresh(status, at: currentIdx)
        }
    }

    // MARK: - Certificate and profile storage

    private func ingestCertificate(
        p12Data: Data,
        password: String,
        profilePayloads: [Data],
        deviceUDID: String? = nil
    ) throws -> CertificateIdentity {
        guard let stateStore else { throw CocoaError(.fileWriteNoPermission) }
        let inspected = try PKCS12Inspector.inspectWithChain(p12Data: p12Data, password: password)
        let certInfo = inspected.leaf
        let parsedProfiles = try profilePayloads.map { try MobileProvisionParser.parse(data: $0) }

        let expectedTeamFromProfiles = parsedProfiles.first?.primaryTeamID
        for profile in parsedProfiles {
            guard ProvisioningProfile.isSafeStorageUUID(profile.uuid) else {
                throw CertificateImportError.unsafeProfileUUID(profile.uuid)
            }
            guard profile.matchesCertificate(sha1: certInfo.sha1Fingerprint, sha256: certInfo.sha256Fingerprint) else {
                throw CertificateImportError.profileDoesNotMatchCertificate(profileName: profile.name)
            }
            if let certTeam = certInfo.teamID, !certTeam.isEmpty {
                guard profile.teamIdentifiers.contains(certTeam) else {
                    throw CertificateImportError.profileTeamMismatch(profileName: profile.name, expectedTeam: certTeam)
                }
            } else if let expectedTeam = expectedTeamFromProfiles, !expectedTeam.isEmpty {
                guard profile.teamIdentifiers.contains(expectedTeam) else {
                    throw CertificateImportError.profileTeamMismatch(profileName: profile.name, expectedTeam: expectedTeam)
                }
            }
        }

        let initialOCSP: OCSPStatus = {
            if let notAfter = certInfo.notAfter, notAfter <= Date() {
                return .expired
            }
            return .unknown(reason: "Checking…")
        }()

        let teamID = certInfo.teamID ?? parsedProfiles.first?.primaryTeamID ?? ""
        let existingIndex = identities.firstIndex { $0.id == certInfo.sha256Fingerprint }
        let previous = existingIndex.map { identities[$0] }
        var identity = previous ?? CertificateIdentity(
            commonName: certInfo.commonName,
            teamID: teamID,
            sha1Fingerprint: certInfo.sha1Fingerprint,
            sha256Fingerprint: certInfo.sha256Fingerprint,
            notBefore: certInfo.notBefore,
            notAfter: certInfo.notAfter,
            ocspResponderURLs: certInfo.ocspResponderURLs,
            ocspStatus: initialOCSP
        )
        var payloads = [String: Data]()
        for (profile, data) in zip(parsedProfiles, profilePayloads) {
            identity.mergeProfile(profile)
            payloads[profile.uuid] = data
        }
        if identity.defaultProfileUUID == nil {
            identity.defaultProfileUUID = identity.matchingExplicitProfile()?.uuid ?? identity.profiles.first?.uuid
        }
        identity.materialGeneration = UUID()
        var proposal = stateSnapshot
        if let existingIndex {
            proposal.identities[existingIndex] = identity
        } else {
            proposal.identities.insert(identity, at: 0)
        }
        proposal.selectedIdentityID = identity.id
        proposal.selectedProfileUUID = identity.defaultProfileUUID
        if let udid = deviceUDID?.trimmingCharacters(in: .whitespacesAndNewlines), !udid.isEmpty {
            proposal.boundOrderUDID = udid
            proposal.knownDeviceUDID = udid
        }

        let change = try CertificateMaterialTransaction(
            store: stateStore, keys: keychainStore, replacing: previous, with: identity
        )
        try change.publish(p12: p12Data, password: password, payloads: payloads) {
            try stateStore.commitCertificateChange(proposal)
        }
        // No observer sees the replacement before its credentials and snapshot
        // have committed. Do not schedule another identical debounced save.
        isRestoringState = true
        identities = proposal.identities
        selectedIdentityID = proposal.selectedIdentityID
        selectedProfileUUID = proposal.selectedProfileUUID
        if boundOrderUDID != proposal.boundOrderUDID { boundOrderUDID = proposal.boundOrderUDID }
        isRestoringState = false

        if let previous, signingWork?.materialKey == previous.materialKey {
            // Only the generation named in the running request is still borrowed.
            // Repeated imports must not retain every intermediate key and profile.
            signingWork?.retireMaterial = change.retirePrevious
        } else {
            change.retirePrevious()
        }
        Task { await refreshOCSPStatus(using: inspected) }
        return identity
    }

    private func managedProfilesDirectory(for fingerprint: String, create: Bool = true) throws -> URL {
        guard ProvisioningProfile.isSafeStorageUUID(fingerprint) else {
            throw CertificateImportError.unsafeProfileUUID(fingerprint)
        }
        let base = try stateStore?.baseDirectory ?? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: create
        ).appendingPathComponent("Signa", isDirectory: true)
        let dir = base.appendingPathComponent("Profiles/\(fingerprint)", isDirectory: true)
        if create { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        return dir
    }

    public func importProvisioningProfile(data: Data) throws -> ProvisioningProfile {
        let profile = try MobileProvisionParser.parse(data: data)
        guard ProvisioningProfile.isSafeStorageUUID(profile.uuid) else {
            throw CertificateImportError.unsafeProfileUUID(profile.uuid)
        }
        guard let idx = identities.firstIndex(where: { identity in
            profile.teamIdentifiers.contains(identity.teamID)
                && profile.matchesCertificate(sha1: identity.sha1Fingerprint, sha256: identity.sha256Fingerprint)
        }) else {
            throw CertificateImportError.profileDoesNotMatchCertificate(profileName: profile.name)
        }
        let profilesDir = try managedProfilesDirectory(for: identities[idx].materialKey)
        let dest = profilesDir.appendingPathComponent("\(profile.uuid).mobileprovision")
        try data.write(to: dest, options: .atomic)
        identities[idx].mergeProfile(profile)
        return profile
    }
}

private extension CertificateIdentity {
    mutating func recordOCSPStatus(_ status: OCSPStatus) {
        ocspStatus = status
        ocspCheckedAt = Date()
    }
    mutating func mergeProfile(_ profile: ProvisioningProfile) {
        if let index = profiles.firstIndex(where: { $0.uuid == profile.uuid }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
    }
}
