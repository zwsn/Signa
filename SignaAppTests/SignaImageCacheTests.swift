import Darwin
import Foundation
import XCTest

final class SignaImageCacheTests: XCTestCase {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var directory: URL { root.appendingPathComponent("SignaImages", isDirectory: true) }
    private var store: SignaDiskImageCacheStore!
    private let a = URL(string: "https://cdn.example.org/a")!
    private let b = URL(string: "https://cdn.example.org/b")!
    private let c = URL(string: "https://cdn.example.org/c")!
    private let d = URL(string: "https://cdn.example.org/d")!
    private let image = Data([1, 2, 3, 4])

    override func setUpWithError() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        store = SignaDiskImageCacheStore(diskDirectory: directory, maxDiskBytes: 12, targetDiskBytes: 8)
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: root)
    }

    private func file(_ url: URL) -> URL { directory.appendingPathComponent(store.fileName(for: url)) }

    private func setAge(_ seconds: TimeInterval, for url: URL) throws {
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -seconds)], ofItemAtPath: file(url).path)
    }

    private func modified(_ url: URL) throws -> Date {
        try XCTUnwrap(fm.attributesOfItem(atPath: file(url).path)[.modificationDate] as? Date)
    }

    func testDefaultBudgetAndHysteresisAcrossColdStart() throws {
        let defaults = SignaDiskImageCacheStore(diskDirectory: directory)
        XCTAssertEqual(defaults.maxDiskBytes, 150 * 1024 * 1024)
        XCTAssertEqual(defaults.targetDiskBytes, 120 * 1024 * 1024)
        store.write(image, for: a)
        store.write(image, for: b)
        store.write(image, for: c)
        XCTAssertEqual(store.sizeBytes(), 12, "Do not trim at the high-water mark")
        try setAge(300, for: a)
        try setAge(200, for: b)
        try setAge(100, for: c)
        var reopened = SignaDiskImageCacheStore(diskDirectory: directory, maxDiskBytes: 12, targetDiskBytes: 8)
        reopened.write(image, for: d)
        XCTAssertEqual(reopened.sizeBytes(), 8)
        XCTAssertNil(reopened.read(for: a))
        XCTAssertNil(reopened.read(for: b))
        XCTAssertEqual(reopened.read(for: c), image)
        XCTAssertEqual(reopened.read(for: d), image)
    }

    func testHitPromotesColdEntryWithoutTouchingEveryRead() throws {
        store.write(image, for: a)
        store.write(image, for: b)
        store.write(image, for: c)
        try setAge(300, for: a)
        try setAge(200, for: b)
        try setAge(100, for: c)
        XCTAssertEqual(store.read(for: a), image)
        XCTAssertGreaterThan(try modified(a), try modified(c))
        try setAge(5, for: a)
        let recent = try modified(a)
        XCTAssertEqual(store.read(for: a), image)
        XCTAssertEqual(try modified(a), recent)
        store.write(image, for: d)
        XCTAssertEqual(store.read(for: a), image)
        XCTAssertEqual(store.read(for: d), image)
        XCTAssertNil(store.read(for: b))
        XCTAssertNil(store.read(for: c))
    }

    func testReplacementIsAtomicAndDoesNotDoubleCount() throws {
        store.write(image, for: a)
        let first = try FileHandle(forReadingFrom: file(a))
        defer { try? first.close() }
        store.write(image, for: b)
        let replacement = Data(repeating: 5, count: 7)
        store.write(replacement, for: a)
        XCTAssertEqual(try first.readToEnd(), image)
        XCTAssertEqual(store.read(for: a), replacement)
        XCTAssertEqual(store.read(for: b), image)
        XCTAssertEqual(store.sizeBytes(), 11)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path).count, 2)
        store.write(Data(repeating: 1, count: 13), for: c)
        XCTAssertNil(store.read(for: c))
        XCTAssertEqual(store.sizeBytes(), 11)
    }

    func testRecreatedDirectoryInvalidatesCachedBudget() throws {
        store.write(image, for: a)
        let previous = root.appendingPathComponent("previous")
        try fm.moveItem(at: directory, to: previous)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data(repeating: 1, count: 12).write(to: file(b))
        try setAge(300, for: b)
        store.write(image, for: c)
        XCTAssertEqual(store.sizeBytes(), 4)
        XCTAssertNil(store.read(for: b))
        XCTAssertEqual(store.read(for: c), image)
        XCTAssertEqual(try Data(contentsOf: previous.appendingPathComponent(store.fileName(for: a))), image)
    }

    func testTrimAndClearNeverFollowLinksOrRemoveOtherEntries() throws {
        let outside = root.appendingPathComponent("outside")
        try image.write(to: outside)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: file(a), withDestinationURL: outside)
        try fm.linkItem(at: outside, to: file(b))
        try fm.createDirectory(at: file(c), withIntermediateDirectories: false)
        let nested = file(c).appendingPathComponent("nested.img")
        try image.write(to: nested)
        let unrelated = directory.appendingPathComponent("unrelated.txt")
        try image.write(to: unrelated)
        XCTAssertEqual(mkfifo(file(d).path, 0o600), 0)
        for key in [a, b, c, d] {
            XCTAssertNil(store.read(for: key))
            store.write(Data([9]), for: key)
        }
        XCTAssertEqual(store.sizeBytes(), 0)
        let old = directory.appendingPathComponent("old.img")
        try Data(repeating: 0, count: 12).write(to: old)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: old.path)
        let fresh = try XCTUnwrap(URL(string: "https://cdn.example.org/fresh"))
        store.write(image, for: fresh)
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertEqual(store.sizeBytes(), 4)
        store.clear()
        XCTAssertEqual(store.sizeBytes(), 0)
        XCTAssertNil(store.read(for: fresh))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: file(a).path), outside.path)
        for url in [outside, file(b), nested, unrelated] { XCTAssertEqual(try Data(contentsOf: url), image) }
        var info = stat()
        XCTAssertEqual(lstat(file(d).path, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFIFO)
        store.write(image, for: fresh)
        XCTAssertEqual(store.read(for: fresh), image)
    }

    func testLinkedCacheDirectoryCannotRedirectOperations() throws {
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        let original = outside.appendingPathComponent(store.fileName(for: a))
        try image.write(to: original)
        try fm.createSymbolicLink(at: directory, withDestinationURL: outside)
        XCTAssertNil(store.read(for: a))
        store.write(Data([9]), for: a)
        store.write(image, for: b)
        XCTAssertEqual(store.sizeBytes(), 0)
        store.clear()
        XCTAssertEqual(try Data(contentsOf: original), image)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path), [original.lastPathComponent])
    }
}
