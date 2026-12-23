import Foundation
import SignaCore

/// Six mandatory checks map to the four integrity rows. Device eligibility
/// remains a separate, explicit result: an unknown device is never a pass.
struct VerificationSummary {
    enum Row: CaseIterable, Identifiable {
        case profile, team, signature, validity
        var id: Self { self }

        var kinds: [VerificationCheckKind] {
            switch self {
            case .profile: [.embeddedProfile]
            case .team: [.teamAndCertificate, .bundleIdentifierMatch]
            case .signature: [.codeSignature, .extensionsIntegrity]
            case .validity: [.profileValidity]
            }
        }
    }

    enum Status { case passed, failed, unknown, notRun }
    let report: VerificationReport?

    func status(_ kind: VerificationCheckKind) -> Status {
        let matches = report?.checks.filter { $0.kind == kind } ?? []
        guard let check = matches.first else { return .notRun }
        guard matches.count == 1 else { return .failed }
        switch check.outcome {
        case .passed: return .passed
        case .failed: return .failed
        case .unknown: return .unknown
        case .notRun: return .notRun
        }
    }

    func status(_ row: Row) -> Status {
        let results = row.kinds.map(status)
        if results.contains(.failed) { return .failed }
        if results.contains(.unknown) { return .unknown }
        if results.contains(.notRun) { return .notRun }
        return .passed
    }

    var passedRows: Int { Row.allCases.filter { status($0) == .passed }.count }
    var isVerified: Bool {
        report?.isVerified == true && passedRows == Row.allCases.count && status(.deviceEligibility) != .failed
    }
    var missingProfile: Bool {
        guard case .failed(let reason, _) = report?.check(for: .embeddedProfile)?.outcome else { return false }
        return reason.localizedCaseInsensitiveContains("0xe8008015")
            || reason.localizedCaseInsensitiveContains("embedded.mobileprovision is missing")
    }
}

extension ImportedAppItem {
    var canDistribute: Bool {
        isSigned && ipaURL.isFileURL && VerificationSummary(report: lastVerificationReport).isVerified
    }
}

extension SigningJobSnapshot {
    var progressValue: Double {
        fractionCompleted.isFinite ? min(max(fractionCompleted, 0), 1) : 0
    }

    /// The engine may publish 100% compression before the final file exists.
    func finishedCopy(in apps: [ImportedAppItem]) -> ImportedAppItem? {
        guard errorMessage == nil, let output = signedIPAURL,
              VerificationSummary(report: verificationReport).isVerified else { return nil }
        return apps.first { $0.ipaURL == output && $0.canDistribute && $0.lastVerificationReport == verificationReport }
    }
}
