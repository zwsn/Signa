import Foundation
import SignaCore
import XCTest

final class SigningDraftTests: XCTestCase {
    private typealias F = SigningFixture

    func testInitialDraftAndTrimmingDoNotAlterSourceMetadata() {
        let app = F.app()
        var draft = SigningDraft(app: app)
        XCTAssertEqual(draft.displayName, app.displayName)
        XCTAssertEqual(draft.bundleID, app.bundleIdentifier)
        XCTAssertNil(draft.icon)
        XCTAssertTrue(draft.libraries.isEmpty)
        XCTAssertTrue(draft.removedDylibLoadPaths.isEmpty)
        XCTAssertEqual(draft.signingOptions, .factoryDefaults)
        XCTAssertNil(draft.preferWildcardOverride)
        XCTAssertNil(draft.removeExtensionsOverride)

        draft.displayName = " \n 书 架 \t"
        draft.bundleID = " \tORG.Example-2.Reader\n"
        XCTAssertEqual(draft.name, "书 架")
        XCTAssertEqual(draft.identifier, "ORG.Example-2.Reader")
        XCTAssertNil(draft.metadataIssue)
        XCTAssertEqual(app.displayName, "Reader")
        XCTAssertEqual(app.bundleIdentifier, F.bundle)
    }

    func testNameUsesUTF16LimitsAndRejectsControlsAndBidiOverrides() {
        var draft = SigningDraft(app: F.app())
        let limit = String(repeating: "📚", count: 60)
        for valid in ["A", "书架", "قارئ", " \(limit) "] {
            draft.displayName = valid
            XCTAssertNil(draft.metadataIssue)
        }
        for invalid in ["", " \t\n", limit + "A", "a\nb", "a\u{0}b", "a\u{202E}b", "a\u{2066}b"] {
            draft.displayName = invalid
            XCTAssertEqual(draft.metadataIssue, .name, invalid.debugDescription)
        }
    }

    func testBundleLengthAndAllowedCharactersAfterTrimming() {
        var draft = SigningDraft(app: F.app())
        for valid in ["ab", "1.Example-A", String(repeating: "b", count: 255)] {
            draft.bundleID = " \(valid)\n"
            XCTAssertNil(draft.metadataIssue, valid)
        }
        for invalid in [
            "", "a", String(repeating: "a", count: 256), ".ab", "-ab", "ab.", "ab..cd",
            "org.example.*", "org.test_app", "org.a b", "org.应用", "org.a/b", "ab\ncd"
        ] {
            draft.bundleID = invalid
            XCTAssertEqual(draft.metadataIssue, .bundle, invalid.debugDescription)
        }
        draft.displayName = ""
        XCTAssertEqual(draft.metadataIssue, .name)
    }

    func testCloneUsesFirstAvailableCaseInsensitiveSuffixAndResetsOnlyOverrides() {
        var draft = SigningDraft(app: F.app())
        draft.bundleID = " Org.Example.Name "
        draft.preferWildcardOverride = true
        draft.removeExtensionsOverride = false
        draft.icon = Data([1])
        draft.signingOptions.enableGameMode = true
        draft.libraries = [URL(fileURLWithPath: "/fixtures/shared.dylib")]
        draft.removedDylibLoadPaths = ["@rpath/old.dylib"]
        let before = draft
        draft.clone(avoiding: [
            F.app(id: "org.example.name.COPY"), F.app(id: "Org.Example.Name.Copy2"),
            F.app(id: "ORG.EXAMPLE.NAME.copy4")
        ])
        XCTAssertEqual(draft.bundleID, "Org.Example.Name.copy3")
        XCTAssertNil(draft.preferWildcardOverride)
        XCTAssertNil(draft.removeExtensionsOverride)
        XCTAssertEqual(draft.displayName, before.displayName)
        XCTAssertEqual(draft.icon, before.icon)
        XCTAssertEqual(draft.signingOptions, before.signingOptions)
        XCTAssertEqual(draft.libraries, before.libraries)
        XCTAssertEqual(draft.removedDylibLoadPaths, before.removedDylibLoadPaths)
    }

    func testCloneWithoutConflictUsesUnnumberedSuffixAndStillValidatesLength() {
        var draft = SigningDraft(app: F.app())
        draft.clone(avoiding: [F.app(id: F.bundle + ".copy2")])
        XCTAssertEqual(draft.identifier, F.bundle + ".copy")
        draft.bundleID = String(repeating: "a", count: 251)
        XCTAssertNil(draft.metadataIssue)
        draft.clone(avoiding: [])
        XCTAssertEqual(draft.metadataIssue, .bundle)
    }
}
