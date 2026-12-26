import Foundation
import SignaCore
import SwiftUI
import XCTest

final class CertificatePresentationTests: XCTestCase {
    private typealias F = SigningFixture

    func testProfilesKeepFirstUUIDAndStableOrderWithinEachKind() {
        let second = F.profile("second")
        let broad = F.profile("broad", pattern: "*")
        let duplicate = F.profile(F.wildcard.uuid, pattern: "org.other.reader")
        let identity = F.identity([F.wildcard, second, broad, duplicate, F.full, second])
        XCTAssertEqual(CertificatePresentation.profiles(in: identity), [second, F.full, F.wildcard, broad])
        XCTAssertTrue(CertificatePresentation.profiles(in: F.identity([])).isEmpty)
    }

    func testMatchesRequiresANonemptyTeamAndAtLeastOneMatchingFingerprint() {
        let profile = F.profile("pair", teams: ["other-team", F.team])
        let sha1Only = F.identity([profile], fingerprint1: F.sha1.uppercased(), fingerprint256: "")
        let sha256Only = F.identity([profile], fingerprint1: "", fingerprint256: F.sha256.uppercased())
        XCTAssertTrue(CertificatePresentation.matches(profile, identity: sha1Only))
        XCTAssertTrue(CertificatePresentation.matches(profile, identity: sha256Only))
        XCTAssertFalse(CertificatePresentation.matches(profile, identity: F.identity([], teamID: "unlisted")))
        XCTAssertFalse(CertificatePresentation.matches(
            F.profile("empty", teams: [""]), identity: F.identity([], teamID: "")
        ))
        XCTAssertFalse(CertificatePresentation.matches(
            F.profile("other", cert: Data([4, 2])), identity: F.identity([])
        ))
    }

    func testSelectableTreatsStartAsInclusiveEndAsExclusiveAndChecksOCSP() {
        let instant = Date(timeIntervalSinceReferenceDate: 0)
        let later = instant.addingTimeInterval(1)
        XCTAssertTrue(CertificatePresentation.selectable(F.identity([], start: instant, end: later), at: instant))
        XCTAssertFalse(CertificatePresentation.selectable(F.identity([], start: later), at: instant))
        XCTAssertFalse(CertificatePresentation.selectable(F.identity([], end: instant), at: instant))
        for status in [OCSPStatus.active, .offline(reason: "offline"), .unknown(reason: "pending")] {
            let undated = F.identity([], status: status, start: nil, end: nil)
            XCTAssertTrue(CertificatePresentation.selectable(undated, at: instant))
        }
        for status in [OCSPStatus.expired, .revoked(date: instant, reason: nil)] {
            XCTAssertFalse(CertificatePresentation.selectable(F.identity([], status: status), at: instant))
        }
    }

    func testProfileDatesAllowMissingCreationDateButNotFutureOrExpiredProfiles() {
        let instant = Date(timeIntervalSinceReferenceDate: 0)
        let later = instant.addingTimeInterval(1)
        XCTAssertTrue(CertificatePresentation.validDates(F.profile("undated", start: nil, end: later), at: instant))
        XCTAssertTrue(CertificatePresentation.validDates(F.profile("new", start: instant, end: later), at: instant))
        XCTAssertFalse(CertificatePresentation.validDates(F.profile("future", start: later), at: instant))
        XCTAssertFalse(CertificatePresentation.validDates(F.profile("expired", end: instant), at: instant))
    }

    func testPresentationDistinguishesAllThreeProfileKinds() {
        XCTAssertEqual(CertificatePresentation.kind(F.full), "Full Entitlements")
        XCTAssertEqual(CertificatePresentation.kind(F.wildcard), "Wildcard")
        XCTAssertEqual(CertificatePresentation.kind(F.profile("plain")), "Standard Explicit")
    }

    func testEveryCapabilityHasTheExpectedLocalizationKey() {
        let expected: [CapabilityKey: LocalizedStringKey] = [
            .appGroups: "App Groups", .pushNotifications: "Push Notifications",
            .increasedMemoryLimit: "Increased Memory Limit",
            .vpnNetworkExtensions: "VPN and Network Extensions",
            .iCloud: "iCloud", .associatedDomains: "Associated Domains",
            .healthKit: "HealthKit", .homeKit: "HomeKit", .nfc: "NFC",
            .keychainSharing: "Keychain Sharing", .wifiInfo: "Wi-Fi Information",
            .siri: "Siri", .gameCenter: "Game Center", .dataProtection: "Data Protection",
            .autofillCredentialProvider: "AutoFill", .interAppAudio: "Inter-App Audio",
            .appleSignIn: "Sign in with Apple"
        ]
        XCTAssertEqual(Set(expected.keys), Set(CapabilityKey.allCases))
        for (capability, title) in expected {
            XCTAssertEqual(capability.displayTitle, title, capability.rawValue)
        }
    }

    func testDeltaPreservesChosenSideAndSkipsIncompatibleCompanions() {
        let unrelated = F.profile("scope", pattern: "net.other.*")
        let expired = F.profile("expired", pattern: "*", end: .distantPast)
        let foreign = F.profile("foreign", pattern: "*", teams: ["other-team"])
        let otherCert = F.profile("key", pattern: "*", cert: Data([2]))
        let second = F.profile("second", pattern: "org.example.second", keys: ["aps-environment"])
        let identity = F.identity([unrelated, expired, foreign, otherCert, F.full, second, F.wildcard])
        let expected = ProfilePairDelta(
            lostWhenSwitchingToWildcard: [.appGroups, .pushNotifications], retainedInWildcard: [.keychainSharing],
            explicitEntitlementCount: 3, wildcardEntitlementCount: 1
        )
        XCTAssertEqual(CertificatePresentation.delta(for: F.full, in: identity), expected)
        XCTAssertEqual(CertificatePresentation.delta(for: F.wildcard, in: identity), expected)
        let selected = CertificatePresentation.delta(for: second, in: identity)
        XCTAssertEqual(selected?.lostWhenSwitchingToWildcard, [.pushNotifications])
        XCTAssertEqual(selected?.explicitEntitlementCount, 1)
        XCTAssertNil(CertificatePresentation.delta(for: unrelated, in: identity))
        XCTAssertNil(CertificatePresentation.delta(for: expired, in: identity))
        XCTAssertNil(CertificatePresentation.delta(for: foreign, in: identity))
        XCTAssertNil(CertificatePresentation.delta(for: otherCert, in: identity))
    }

    func testNoDeltaForBlockedIdentityMissingCompanionOrUncoveredBundle() {
        let blocked = F.identity([F.full, F.wildcard], status: .revoked(date: nil, reason: nil))
        XCTAssertNil(CertificatePresentation.delta(for: F.full, in: blocked))
        XCTAssertNil(CertificatePresentation.delta(for: F.full, in: F.identity([F.full])))
        let other = F.profile("unrelated", pattern: "net.example.other")
        let mismatch = F.identity([other, F.wildcard])
        XCTAssertNil(CertificatePresentation.delta(for: other, in: mismatch))
        XCTAssertNil(CertificatePresentation.delta(for: F.wildcard, in: mismatch))
    }
}
