import Foundation
import SignaCore
import XCTest

extension SignaAppTests {
    func testRemovalOnlyUnlinksOneManagedIPAAndNeverRecurses() throws {
        let fm = FileManager.default
        let root = try temporaryDirectory()
        let store = SignaStateStore(baseDirectory: root.appendingPathComponent("Support"), documentsDirectory: root.appendingPathComponent("Documents"))
        let storage = try ManagedIPAStorage(store: store)
        func item(in folder: URL, id: UUID = UUID(), signed: Bool = false) throws -> ImportedAppItem {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("app.ipa")
            try Data([1]).write(to: file)
            return ImportedAppItem(
                id: id, displayName: "Demo", bundleIdentifier: "example.demo", version: "2",
                fileSizeBytes: 1, ipaURL: file, isSigned: signed
            )
        }

        let unmanaged = try item(in: storage.documents.appendingPathComponent("Library-backup"))
        try storage.removeFile(for: unmanaged)
        XCTAssertTrue(fm.fileExists(atPath: unmanaged.ipaURL.path))
        let other = try item(in: storage.library.appendingPathComponent(UUID().uuidString))
        try storage.removeFile(for: other)
        XCTAssertTrue(fm.fileExists(atPath: other.ipaURL.path))

        for folder in [storage.library, storage.legacyLibrary, storage.signed, storage.legacySigned] {
            let flat = try item(in: folder, signed: folder.lastPathComponent == "Signed")
            try storage.removeFile(for: flat)
            XCTAssertFalse(fm.fileExists(atPath: flat.ipaURL.path))
            XCTAssertTrue(fm.fileExists(atPath: folder.path))
            try storage.removeFile(for: flat)
        }

        let id = UUID()
        let dir = storage.library.appendingPathComponent(id.uuidString)
        let grouped = try item(in: dir, id: id)
        let sibling = dir.appendingPathComponent("personal.txt")
        try Data([9]).write(to: sibling)
        try storage.removeFile(for: grouped)
        XCTAssertFalse(fm.fileExists(atPath: grouped.ipaURL.path))
        XCTAssertEqual(try Data(contentsOf: sibling), Data([9]))
        try fm.removeItem(at: sibling)
        try storage.removeFile(for: grouped)
        XCTAssertFalse(fm.fileExists(atPath: dir.path))

        try fm.createSymbolicLink(at: dir, withDestinationURL: unmanaged.ipaURL.deletingLastPathComponent())
        XCTAssertThrowsError(try storage.removeFile(for: grouped))
        XCTAssertEqual(try Data(contentsOf: unmanaged.ipaURL), Data([1]))
    }

    @MainActor
    func testRemovalFailureLeavesLibraryRecordForRetry() throws {
        let root = try temporaryDirectory()
        let store = SignaStateStore(baseDirectory: root.appendingPathComponent("Support"), documentsDirectory: root.appendingPathComponent("Documents"))
        let keys = InMemoryKeychainStore()
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: store)
        let path = store.documentsDirectory.appendingPathComponent("Signed/file.ipa")
        let fm = FileManager.default
        try fm.createDirectory(at: path, withIntermediateDirectories: true)
        let app = ImportedAppItem(
            displayName: "Demo", bundleIdentifier: "example.demo", version: "2", fileSizeBytes: 3, ipaURL: path, isSigned: true
        )
        model.apps = [app]
        model.removeApp(id: app.id)
        XCTAssertNotNil(model.lastBannerError)
        XCTAssertEqual(model.apps, [app])
        XCTAssertTrue(fm.fileExists(atPath: path.path))
        try fm.removeItem(at: path)
        try Data([1, 2, 3]).write(to: path)
        model.removeApp(id: app.id)
        XCTAssertTrue(model.apps.isEmpty)
        XCTAssertNil(model.lastBannerError)
        XCTAssertFalse(fm.fileExists(atPath: path.path))
        model.flushPersistence()
        XCTAssertEqual(try store.load(keychainStore: keys)?.apps.count, 0)
    }
}
