import Foundation
import SignaCore
import XCTest

final class SigningPlanTests: XCTestCase {
    private typealias F = SigningFixture
    private let withWidget = F.app(extensions: [F.bundle + ".widget"])

    private func plan(
        _ identity: CertificateIdentity?, app: ImportedAppItem = F.app(),
        selected: ProvisioningProfile? = nil, device: String? = nil,
        edit: (inout SigningDraft) -> Void = { _ in }
    ) -> SigningPlan {
        var draft = SigningDraft(app: app)
        edit(&draft)
        return SigningPlan(app: app, draft: draft, identity: identity, selectedProfile: selected, deviceID: device)
    }

    private func assertBlocked(
        _ plan: SigningPlan, by issue: SigningIssue, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(plan.issue, issue, file: file, line: line)
        XCTAssertNil(plan.makeRequest(compressionMode: .fastLocalOTA), file: file, line: line)
    }

    func testMetadataTakesPriorityOverMissingIdentityAndProfile() {
        assertBlocked(plan(nil) { $0.displayName = " "; $0.bundleID = ".." }, by: .name)
        assertBlocked(plan(nil) { $0.bundleID = ".." }, by: .bundle)
        let missing = plan(nil, app: withWidget, selected: F.full)
        assertBlocked(missing, by: .missingIdentity)
        XCTAssertNil(missing.effectiveProfile)
        XCTAssertNil(missing.delta)
        XCTAssertEqual(missing.extensionPolicy, .removeAll)
        assertBlocked(plan(F.identity([])), by: .missingProfile)
        assertBlocked(plan(F.identity([]), selected: F.full), by: .missingProfile)
    }

    func testUnavailableCertificatesBlockEvenWithAValidProfile() {
        for identity in [
            F.identity([F.full], end: .distantPast),
            F.identity([F.full], start: .distantFuture),
            F.identity([F.full], status: .expired),
            F.identity([F.full], status: .revoked(date: nil, reason: nil))
        ] {
            assertBlocked(plan(identity), by: .invalidCertificate)
        }
        assertBlocked(plan(F.identity([], status: .expired)), by: .invalidCertificate)
    }

    func testUnavailableSelectionRetainsTheSpecificProfileError() {
        // Supplying the current selection distinguishes "no profile" from an invalid one.
        for invalid in [F.profile("expired", end: .distantPast), F.profile("future", start: .distantFuture)] {
            let identity = F.identity([invalid])
            assertBlocked(plan(identity), by: .missingProfile)
            assertBlocked(plan(identity, selected: invalid), by: .invalidProfile)
        }
        for mismatch in [F.profile("team", teams: ["another-team"]), F.profile("cert", cert: Data([0]))] {
            assertBlocked(plan(F.identity([mismatch]), selected: mismatch), by: .profileMismatch)
        }
        assertBlocked(plan(F.identity([F.full], teamID: ""), selected: F.full), by: .profileMismatch)
    }

    func testDeviceEligibilityNormalizesInputAndExcludesIneligibleProfiles() {
        let identity = F.identity([F.full])
        let known = plan(identity, device: " \nTEST-DEVICE ")
        XCTAssertEqual(known.deviceID, "TEST-DEVICE")
        XCTAssertNil(known.issue)
        let unknown = plan(identity, device: " \t ")
        XCTAssertNil(unknown.deviceID)
        XCTAssertNil(unknown.issue)
        assertBlocked(plan(identity, selected: F.full, device: "other-device"), by: .device)

        let enterprise = F.profile("all", pattern: "*", devices: [], allDevices: true)
        let fallback = plan(F.identity([F.full, enterprise]), selected: F.full, device: "other-device")
        XCTAssertNil(fallback.matchingExplicit)
        XCTAssertEqual(fallback.effectiveProfile, enterprise)
        XCTAssertNil(fallback.issue)
    }

    func testBothKindsDefaultToExplicitAndRemoveButWildcardCanRetainExtensions() throws {
        let identity = F.identity([F.wildcard, F.full])
        let defaultPlan = plan(identity, app: withWidget, selected: F.wildcard)
        XCTAssertTrue(defaultPlan.hasBothProfileKinds)
        XCTAssertTrue(defaultPlan.hasExtensions)
        XCTAssertFalse(defaultPlan.isRemovalRequired)
        XCTAssertEqual(defaultPlan.effectiveProfile, F.full)
        XCTAssertEqual(defaultPlan.extensionPolicy, .removeAll)
        XCTAssertEqual(defaultPlan.delta?.lostWhenSwitchingToWildcard, [.appGroups, .pushNotifications])
        XCTAssertEqual(defaultPlan.delta?.retainedInWildcard, [.keychainSharing])
        XCTAssertNil(defaultPlan.issue)

        let keep = plan(identity, app: withWidget) { $0.preferWildcardOverride = true }
        let request = try XCTUnwrap(keep.makeRequest(compressionMode: .fastLocalOTA))
        XCTAssertEqual(request.profile, F.wildcard)
        XCTAssertEqual(request.extensionPolicy, .keepAll)
        let remove = plan(identity, app: withWidget) {
            $0.preferWildcardOverride = true
            $0.removeExtensionsOverride = true
        }
        XCTAssertEqual(remove.effectiveProfile, F.wildcard)
        XCTAssertEqual(remove.extensionPolicy, .removeAll)
        let explicit = plan(identity, app: withWidget) {
            $0.preferWildcardOverride = false
            $0.removeExtensionsOverride = false
        }
        XCTAssertEqual(explicit.effectiveProfile, F.full)
        XCTAssertEqual(explicit.extensionPolicy, .removeAll)
    }

    func testOnlyOneKindIgnoresAnUnavailablePreference() {
        let explicit = plan(F.identity([F.full]), app: withWidget) {
            $0.preferWildcardOverride = true
            $0.removeExtensionsOverride = false
        }
        XCTAssertFalse(explicit.hasBothProfileKinds)
        XCTAssertTrue(explicit.isRemovalRequired)
        XCTAssertEqual(explicit.effectiveProfile, F.full)
        XCTAssertEqual(explicit.extensionPolicy, .removeAll)
        XCTAssertNil(explicit.delta)
        XCTAssertNil(explicit.issue)

        let wildcard = plan(F.identity([F.wildcard]), app: withWidget) { $0.preferWildcardOverride = false }
        XCTAssertFalse(wildcard.isRemovalRequired)
        XCTAssertEqual(wildcard.effectiveProfile, F.wildcard)
        XCTAssertEqual(wildcard.extensionPolicy, .keepAll)
        XCTAssertNil(wildcard.issue)

        let plain = plan(F.identity([F.full])) { $0.removeExtensionsOverride = true }
        XCTAssertFalse(plain.hasExtensions)
        XCTAssertFalse(plain.isRemovalRequired)
        XCTAssertEqual(plain.extensionPolicy, .keepAll)
    }

    func testExplicitPriorityIsExactThenSelectedThenFullThenFirst() {
        let first = F.profile("first", pattern: "org.example.first")
        let selected = F.profile("selected", pattern: "org.example.second")
        let exact = F.profile("exact")
        let all = F.identity([first, selected, F.full, exact])
        XCTAssertEqual(plan(all, selected: selected).matchingExplicit, F.full) // First exact match.
        let exactOnly = F.identity([first, selected, exact])
        XCTAssertEqual(plan(exactOnly, selected: selected).effectiveProfile, exact)
        let clone = F.app(id: "org.example.clone")
        XCTAssertEqual(plan(all, app: clone, selected: selected).effectiveProfile, selected)
        XCTAssertEqual(plan(all, app: clone).effectiveProfile, F.full)
        XCTAssertEqual(plan(F.identity([first, selected]), app: clone).effectiveProfile, first)
        XCTAssertNil(plan(all, app: clone).issue)
    }

    func testWildcardPrefersCoverageThenMainMatchAndReportsAnUncoveredExtension() {
        let unrelated = F.profile("other", pattern: "unrelated.*")
        let broad = F.profile("broad", pattern: "*")
        let app = F.app(extensions: [F.bundle + ".widget", "external.share"])
        let best = plan(F.identity([F.wildcard, broad]), app: app, selected: F.wildcard)
        XCTAssertEqual(best.matchingWildcard, broad)
        XCTAssertEqual(best.extensionPolicy, .keepAll)
        XCTAssertNil(best.issue)

        let partial = F.identity([unrelated, F.wildcard])
        let incomplete = plan(partial, app: app, selected: unrelated)
        XCTAssertEqual(incomplete.matchingWildcard, F.wildcard)
        assertBlocked(incomplete, by: .extensionMismatch)
        let stripped = plan(partial, app: app) { $0.removeExtensionsOverride = true }
        XCTAssertEqual(stripped.extensionPolicy, .removeAll)
        XCTAssertNil(stripped.issue)
    }

    func testMismatchedWildcardUsesSelectedOrFirstAndBlocksTheRequest() {
        let first = F.profile("first", pattern: "org.other.*")
        let second = F.profile("second", pattern: "net.example.*")
        let identity = F.identity([first, second])
        let initial = plan(identity, app: withWidget)
        XCTAssertEqual(initial.effectiveProfile, first)
        assertBlocked(initial, by: .bundleMismatch)
        let selected = plan(identity, app: withWidget, selected: second) { $0.removeExtensionsOverride = true }
        XCTAssertEqual(selected.effectiveProfile, second)
        assertBlocked(selected, by: .bundleMismatch)
    }

    func testExtensionCoverageRewritesOnlyTheOriginalBundlePrefix() {
        let target = F.profile("clone", pattern: "net.clone.*")
        let identity = F.identity([target])
        let renamed = plan(identity, app: withWidget) { $0.bundleID = " net.clone.reader " }
        XCTAssertEqual(renamed.extensionPolicy, .keepAll)
        XCTAssertNil(renamed.issue)
        let similarPrefix = F.app(extensions: [F.bundle + "2.widget"])
        let invalid = plan(identity, app: similarPrefix) { $0.bundleID = "net.clone.reader" }
        assertBlocked(invalid, by: .extensionMismatch)
    }

    func testRequestUsesTrimmedDraftOriginalVersionAndDeterministicRemovalOrder() throws {
        let identity = F.identity([F.full])
        let source = F.app()
        let icon = Data([3, 5])
        let libraries = ["b", "a"].map { URL(fileURLWithPath: "/fixtures/\($0).dylib") }
        let options = SigningOptions(enableFileSharing: true, enableGameMode: true)
        let result = plan(identity, app: source) {
            $0.displayName = " New Reader\n"
            $0.bundleID = " org.example.copy "
            $0.icon = icon
            $0.libraries = libraries
            $0.removedDylibLoadPaths = ["@rpath/z", "@rpath/a"]
            $0.signingOptions = options
        }
        let request = try XCTUnwrap(result.makeRequest(compressionMode: .standardExport))
        XCTAssertEqual(request.app, source)
        XCTAssertEqual(request.version, source.version)
        XCTAssertEqual(request.displayName, "New Reader")
        XCTAssertEqual(request.bundleIdentifier, "org.example.copy")
        XCTAssertEqual(request.identity, identity)
        XCTAssertEqual(request.profile, F.full)
        XCTAssertEqual(request.customIconData, icon)
        XCTAssertEqual(request.injectedDylibURLs, libraries)
        XCTAssertEqual(request.removedDylibLoadPaths, ["@rpath/a", "@rpath/z"])
        XCTAssertEqual(request.compressionMode, .standardExport)
        XCTAssertEqual(request.signingOptions, options)
    }
}
