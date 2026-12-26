import Foundation
import Observation
import SignaCore
import XCTest

extension SignaAppTests {
    @MainActor
    func testMigrationKeepsCollidingOriginalAndItsRecord() async throws {
        let fm = FileManager.default
        let root = try temporaryDirectory()
        let store = SignaStateStore(baseDirectory: root.appendingPathComponent("Support"), documentsDirectory: root.appendingPathComponent("Documents"))
        let storage = try ManagedIPAStorage(store: store)
        let keys = InMemoryKeychainStore()
        for dir in [storage.legacySigned, storage.legacyLibrary, storage.library] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let original = storage.legacyLibrary.appendingPathComponent("same-name.ipa")
        let other = storage.library.appendingPathComponent("same-name.ipa")
        try Data([1, 2]).write(to: original)
        try Data([3]).write(to: other)
        try Data([4, 5, 6]).write(to: storage.legacySigned.appendingPathComponent("demo.ipa"))
        let old = ImportedAppItem(displayName: "Demo", bundleIdentifier: "demo.app", version: "1", fileSizeBytes: 2, ipaURL: original)
        saveSnapshot(to: store, apps: [old])
        storage.prepareAndMigrate()
        XCTAssertEqual(try Data(contentsOf: original), Data([1, 2]))
        XCTAssertEqual(try Data(contentsOf: other), Data([3]))
        XCTAssertFalse(fm.fileExists(atPath: storage.legacySigned.path))
        XCTAssertEqual(try Data(contentsOf: storage.signed.appendingPathComponent("demo.ipa")), Data([4, 5, 6]))

        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: keys, stateStore: store)
        XCTAssertEqual(model.apps.first?.ipaURL, original)
        let size = await storage.measure(activeJobID: nil, includeStalePicks: false)
        XCTAssertEqual(size.libraryBytes, 3)
        XCTAssertEqual(size.signedBytes, 3)
    }

    @MainActor
    func testStorageBurstPublishesLatestSizesWithoutCreatingFolders() async throws {
        let root = try temporaryDirectory()
        let store = SignaStateStore(baseDirectory: root.appendingPathComponent("Support"), documentsDirectory: root.appendingPathComponent("Documents"))
        let storage = try ManagedIPAStorage(store: store)
        storage.prepareAndMigrate()
        try Data([1, 2, 3]).write(to: storage.signed.appendingPathComponent("signed.ipa"))
        let model = SignaAppViewModel(signingEngine: PendingSigningEngine(), keychainStore: InMemoryKeychainStore(), stateStore: store)
        let published = expectation(description: "current size published")
        withObservationTracking { _ = model.storageBreakdown } onChange: { published.fulfill() }
        model.refreshStorageUsage()
        try Data([7, 8, 9, 10]).write(to: storage.library.appendingPathComponent("another.ipa"))
        for _ in 0..<20 { model.refreshStorageUsage() }
        await fulfillment(of: [published], timeout: 2)
        XCTAssertEqual(model.storageBreakdown.libraryBytes, 4)
        XCTAssertEqual(model.storageBreakdown.signedBytes, 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.downloads.path))
    }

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
    func testMigrationDoesNotExposeLegacyPartialInFilesBeforeCleanup() throws {
        let root = try temporaryDirectory()
        let storage = try ManagedIPAStorage(
            store: SignaStateStore(baseDirectory: root.appendingPathComponent("Support"), documentsDirectory: root.appendingPathComponent("Documents")),
            temporary: temporaryDirectory()
        )
        let fm = FileManager.default
        try fm.createDirectory(at: storage.legacySigned, withIntermediateDirectories: true)
        let partial = storage.legacySigned.appendingPathComponent(".\(UUID().uuidString).partial")
        try Data([0]).write(to: partial)
        try Data([5]).write(to: storage.legacySigned.appendingPathComponent("released.ipa"))
        storage.prepareAndMigrate()
        XCTAssertTrue(fm.fileExists(atPath: partial.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: storage.signed.path), ["released.ipa"])
        XCTAssertEqual(storage.removeAbandonedFiles(
            before: Date().addingTimeInterval(10), activeJobID: nil, includeStalePicks: true
        ), 1)
        XCTAssertFalse(fm.fileExists(atPath: partial.path))
        XCTAssertEqual(try Data(contentsOf: storage.signed.appendingPathComponent("released.ipa")), Data([5]))
    }

    @MainActor
    func testColdScanCleansOnlyOwnedAbandonedDirectoriesAndPartialArchives() throws {
        let fm = FileManager.default
        let root = try temporaryDirectory()
        let tmp = try temporaryDirectory()
        let store = SignaStateStore(baseDirectory: root.appendingPathComponent("Support"), documentsDirectory: root.appendingPathComponent("Documents"))
        let storage = try ManagedIPAStorage(store: store, temporary: tmp)
        let active = UUID()
        let abandoned = UUID()
        let outside = try temporaryDirectory()
        let target = outside.appendingPathComponent("user.ipa")
        try Data([1, 2]).write(to: target)
        let staleWork = tmp.appendingPathComponent("SignaWork-\(abandoned.uuidString)")
        let activeWork = tmp.appendingPathComponent("SignaWork-\(active.uuidString)")
        let picks = ["SignaCertPick", "SignaIPAPick", "SignaDylibPick"].map {
            tmp.appendingPathComponent("\($0)-\(UUID().uuidString)")
        }
        let lookalike = tmp.appendingPathComponent("SignaWork-\(UUID().uuidString)-backup")
        let linked = tmp.appendingPathComponent("SignaWork-\(UUID().uuidString)")
        try fm.createSymbolicLink(at: linked, withDestinationURL: outside)
        for dir in [storage.signed, storage.legacySigned, storage.downloads, staleWork, activeWork, lookalike] + picks {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(at: staleWork.appendingPathComponent("child"), withDestinationURL: outside)
        let old = storage.signed.appendingPathComponent(".\(abandoned.uuidString).partial")
        let oldLegacy = storage.legacySigned.appendingPathComponent(".\(UUID().uuidString).partial")
        let protected = [
            storage.signed.appendingPathComponent(".\(active.uuidString).partial"),
            storage.signed.appendingPathComponent(".backup.partial"),
            storage.signed.appendingPathComponent("signed-\(abandoned.uuidString).ipa"),
            storage.downloads.appendingPathComponent("\(UUID().uuidString).ipa"),
            tmp.appendingPathComponent("SignaIPAPick-\(UUID().uuidString)")
        ]
        for file in protected + [old, oldLegacy] { try Data([5]).write(to: file) }
        let link = storage.signed.appendingPathComponent(".\(UUID().uuidString).partial")
        let hardLink = storage.signed.appendingPathComponent(".\(UUID().uuidString).partial")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        try fm.linkItem(at: target, to: hardLink)
        let folder = storage.signed.appendingPathComponent(".\(UUID().uuidString).partial")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)

        XCTAssertEqual(storage.removeAbandonedFiles(before: .distantPast, activeJobID: nil, includeStalePicks: true), 0)
        let cutoff = Date().addingTimeInterval(10)
        XCTAssertEqual(storage.removeAbandonedFiles(before: cutoff, activeJobID: active, includeStalePicks: false), 3)
        for item in [old, oldLegacy, staleWork] { XCTAssertFalse(fm.fileExists(atPath: item.path)) }
        for pick in picks { XCTAssertTrue(fm.fileExists(atPath: pick.path)) }
        XCTAssertEqual(storage.removeAbandonedFiles(before: cutoff, activeJobID: active, includeStalePicks: true), 3)
        for pick in picks { XCTAssertFalse(fm.fileExists(atPath: pick.path)) }
        XCTAssertEqual(storage.removeAbandonedFiles(before: cutoff, activeJobID: active, includeStalePicks: true), 0)
        for item in [linked, activeWork, lookalike, link, hardLink, target, folder] + protected {
            XCTAssertTrue(fm.fileExists(atPath: item.path), item.lastPathComponent)
        }
        XCTAssertEqual(try Data(contentsOf: target), Data([1, 2]))
    }

    func testCacheClearLeavesPendingIPAsAndRefusesLinkedRoots() throws {
        let root = try temporaryDirectory()
        let tmp = try temporaryDirectory()
        let fm = FileManager.default
        let store = SignaStateStore(baseDirectory: root.appendingPathComponent("Support"), documentsDirectory: root.appendingPathComponent("Documents"))
        let storage = try ManagedIPAStorage(store: store, temporary: tmp)
        let outside = try temporaryDirectory()
        let foreign = outside.appendingPathComponent(".\(UUID().uuidString).partial")
        try Data([1]).write(to: foreign)
        try fm.createDirectory(at: storage.documents, withIntermediateDirectories: true)
        try fm.createDirectory(at: storage.downloads, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: storage.signed, withDestinationURL: outside)
        try fm.createSymbolicLink(at: storage.legacySigned, withDestinationURL: outside)
        storage.prepareAndMigrate()
        let pending = PendingIPADownload(in: storage.downloads)
        try pending.save()
        try Data([5, 6]).write(to: pending.stagedURL)
        try fm.createDirectory(at: storage.cacheDirectory, withIntermediateDirectories: false)
        try Data([3]).write(to: storage.cacheDirectory.appendingPathComponent("cached"))
        storage.clearDisposableCache(before: Date().addingTimeInterval(10), activeJobID: nil, includeStalePicks: true)
        XCTAssertFalse(fm.fileExists(atPath: storage.cacheDirectory.path))
        XCTAssertEqual(try Data(contentsOf: pending.stagedURL), Data([5, 6]))
        XCTAssertTrue(fm.fileExists(atPath: pending.ticketURL.path))
        XCTAssertEqual(try Data(contentsOf: foreign), Data([1]))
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
