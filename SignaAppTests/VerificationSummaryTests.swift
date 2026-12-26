import Foundation
import SignaCore
import XCTest

final class VerificationSummaryTests: XCTestCase {
    private typealias Row = VerificationSummary.Row
    private typealias Outcome = VerificationCheckOutcome
    private let required: [VerificationCheckKind] = [
        .embeddedProfile, .teamAndCertificate, .bundleIdentifierMatch,
        .codeSignature, .extensionsIntegrity, .profileValidity
    ]
    private let pass = Outcome.passed(detail: "local fixture")
    private let fail = Outcome.failed(reason: "failed", repair: "retry")

    private func verifiedReport(device: Outcome? = nil) -> VerificationReport {
        var checks = required.map { VerificationCheck(kind: $0, outcome: pass) }
        if let device { checks.append(VerificationCheck(kind: .deviceEligibility, outcome: device)) }
        return VerificationReport(checks: checks)
    }

    private func summary(_ checks: [VerificationCheck]) -> VerificationSummary {
        VerificationSummary(report: VerificationReport(checks: checks))
    }

    func testFourRowsCoverEveryMandatoryCheckAndExcludeDevice() {
        XCTAssertEqual(Row.allCases.map(\.id), [.profile, .team, .signature, .validity])
        XCTAssertEqual(Row.profile.kinds, [.embeddedProfile])
        XCTAssertEqual(Row.team.kinds, [.teamAndCertificate, .bundleIdentifierMatch])
        XCTAssertEqual(Row.signature.kinds, [.codeSignature, .extensionsIntegrity])
        XCTAssertEqual(Row.validity.kinds, [.profileValidity])
        let empty = VerificationSummary(report: nil)
        XCTAssertEqual(empty.passedRows, 0)
        XCTAssertFalse(empty.isVerified)
        XCTAssertFalse(empty.missingProfile)
        for row in Row.allCases { XCTAssertEqual(empty.status(row), .notRun) }

        let complete = VerificationSummary(report: verifiedReport())
        XCTAssertEqual(complete.passedRows, 4)
        XCTAssertTrue(complete.isVerified)
        for row in Row.allCases { XCTAssertEqual(complete.status(row), .passed) }
    }

    func testEveryMissingFailedUnknownOrDuplicateMandatoryCheckBlocksDistribution() {
        let complete = verifiedReport().checks
        for kind in required {
            let others = complete.filter { $0.kind != kind }
            let absent = summary(others)
            XCTAssertEqual(absent.status(kind), .notRun)
            XCTAssertEqual(absent.passedRows, 3)
            XCTAssertFalse(absent.isVerified)
            for outcome in [fail, .unknown(reason: "pending"), .notRun] {
                let incomplete = summary(others + [VerificationCheck(kind: kind, outcome: outcome)])
                XCTAssertEqual(incomplete.passedRows, 3)
                XCTAssertFalse(incomplete.isVerified)
            }
            let duplicate = summary(complete + [VerificationCheck(kind: kind, outcome: pass)])
            XCTAssertEqual(duplicate.status(kind), .failed)
            XCTAssertEqual(duplicate.passedRows, 3)
            XCTAssertFalse(duplicate.isVerified)
        }
    }

    func testCompositeRowsPrioritizeFailureThenUnknownThenNotRun() {
        for row in [Row.team, .signature] {
            let first = row.kinds[0], second = row.kinds[1]
            func status(_ a: Outcome, _ b: Outcome) -> VerificationSummary.Status {
                summary([.init(kind: first, outcome: a), .init(kind: second, outcome: b)]).status(row)
            }
            XCTAssertEqual(status(.unknown(reason: "pending"), fail), .failed)
            XCTAssertEqual(status(fail, .notRun), .failed)
            XCTAssertEqual(status(.notRun, .unknown(reason: "pending")), .unknown)
            XCTAssertEqual(status(pass, .notRun), .notRun)
            XCTAssertEqual(status(pass, pass), .passed)
        }
    }

    func testDeviceStatusIsSeparateAndFailureOrDuplicatesVetoVerification() {
        let cases: [(Outcome?, VerificationSummary.Status, Bool)] = [
            (nil, .notRun, true), (.notRun, .notRun, true), (.unknown(reason: "unknown"), .unknown, true),
            (pass, .passed, true), (fail, .failed, false)
        ]
        for (device, status, verified) in cases {
            let result = VerificationSummary(report: verifiedReport(device: device))
            XCTAssertEqual(result.status(.deviceEligibility), status)
            XCTAssertEqual(result.passedRows, 4)
            XCTAssertEqual(result.isVerified, verified)
        }
        let duplicate = summary(verifiedReport(device: pass).checks + [.init(kind: .deviceEligibility, outcome: fail)])
        XCTAssertEqual(duplicate.status(.deviceEligibility), .failed)
        XCTAssertFalse(duplicate.isVerified)
    }

    func testMissingProfileOnlyRecognizesTheEmbeddedProfileFailureReason() {
        for reason in ["Install error 0xE8008015", "Embedded.mobileprovision is MISSING from bundle"] {
            let failure = Outcome.failed(reason: reason, repair: "")
            XCTAssertTrue(summary([.init(kind: .embeddedProfile, outcome: failure)]).missingProfile)
            XCTAssertFalse(summary([.init(kind: .profileValidity, outcome: failure)]).missingProfile)
            XCTAssertFalse(summary([.init(kind: .embeddedProfile, outcome: .unknown(reason: reason))]).missingProfile)
            XCTAssertFalse(summary([
                .init(kind: .embeddedProfile, outcome: .failed(reason: "expired", repair: reason))
            ]).missingProfile)
        }
    }

    func testDistributionRequiresSignedLocalFileAndVerifiedReport() throws {
        var app = SigningFixture.app()
        app.lastVerificationReport = verifiedReport()
        XCTAssertFalse(app.canDistribute)
        app.isSigned = true
        XCTAssertTrue(app.canDistribute)
        app.lastVerificationReport = nil
        XCTAssertFalse(app.canDistribute)
        app.lastVerificationReport = verifiedReport(device: fail)
        XCTAssertFalse(app.canDistribute)
        app.lastVerificationReport = verifiedReport()
        app.ipaURL = try XCTUnwrap(URL(string: "https://download.example/app.ipa"))
        XCTAssertFalse(app.canDistribute)
    }

    private func job(for app: ImportedAppItem) -> SigningJobSnapshot {
        SigningJobSnapshot(
            appName: app.displayName, bundleIdentifier: app.bundleIdentifier, version: app.version,
            fileSizeBytes: app.fileSizeBytes, phase: .package, fractionCompleted: 1,
            verificationReport: app.lastVerificationReport, signedIPAURL: app.ipaURL
        )
    }

    func testProgressClampsFiniteValuesAndResetsNonfiniteValues() {
        var snapshot = job(for: SigningFixture.app())
        let cases: [(Double, Double)] = [
            (-0.5, 0), (0, 0), (0.45, 0.45), (1, 1), (2, 1), (.nan, 0), (-.infinity, 0), (.infinity, 0)
        ]
        for (raw, expected) in cases {
            snapshot.fractionCompleted = raw
            XCTAssertEqual(snapshot.progressValue, expected)
        }
    }

    func testFinishedCopyRequiresPublishedOutputSameReportAndNoJobError() {
        var published = SigningFixture.app()
        published.isSigned = true
        published.lastVerificationReport = verifiedReport()
        var snapshot = job(for: published)

        var other = published
        other.ipaURL = URL(fileURLWithPath: "/fixtures/other.ipa")
        var stale = published
        stale.lastVerificationReport = verifiedReport(device: pass)
        XCTAssertTrue(stale.canDistribute)
        XCTAssertNil(snapshot.finishedCopy(in: [other, stale]))
        XCTAssertEqual(snapshot.finishedCopy(in: [other, stale, published]), published)
        var unsigned = published
        unsigned.isSigned = false
        XCTAssertNil(snapshot.finishedCopy(in: [unsigned]))

        snapshot.errorMessage = "failed"
        XCTAssertNil(snapshot.finishedCopy(in: [published]))
        snapshot.errorMessage = nil
        snapshot.verificationReport = verifiedReport(device: fail)
        XCTAssertNil(snapshot.finishedCopy(in: [published]))
        snapshot.verificationReport = published.lastVerificationReport
        snapshot.signedIPAURL = nil
        XCTAssertEqual(snapshot.progressValue, 1)
        XCTAssertNil(snapshot.finishedCopy(in: [published]))
    }
}
