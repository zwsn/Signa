import Foundation
import SignaCore
import XCTest
@testable import SignaEngine

final class NativeCancellationTests: XCTestCase {
    private let fm = FileManager.default

    private func fixture() throws -> (input: URL, ipa: URL, output: URL) {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let input = root.appendingPathComponent("input", isDirectory: true)
        try fm.createDirectory(at: input, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return (input, root.appendingPathComponent("test.ipa"), root.appendingPathComponent("output"))
    }

    func testCancellationInOneLargeEntryClosesFilesAndDoesNotReportCompletion() throws {
        let (input, ipa, output) = try fixture()
        let length = 6 * 1024 * 1024
        let file = input.appendingPathComponent("large")
        let extracted = output.appendingPathComponent("large")
        try Data(repeating: 7, count: length).write(to: file)
        for mode in [FastArchiveCompression.store, .standard] {
            var checks = 0
            XCTAssertThrowsError(try FastIPAArchive.archive(
                directory: input, to: ipa, compression: mode, progressInterval: 25,
                checkCancellation: {
                    checks += 1
                    if checks == 3 { throw SigningEngineError.cancelled }
                }
            ) { _, _ in XCTFail("Reported a completed entry after cancellation") }) {
                XCTAssertEqual($0 as? SigningEngineError, .cancelled)
            }
            XCTAssertFalse(fm.fileExists(atPath: ipa.path))
            XCTAssertEqual(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, length)

            var events: [UInt64] = []
            try FastIPAArchive.archive(directory: input, to: ipa, compression: mode, checkCancellation: {}) { n, _ in
                events.append(n)
            }
            XCTAssertEqual(events, [1])
            var stoppedAt = 0
            XCTAssertThrowsError(try FastIPAArchive.extract(
                zipURL: ipa, to: output, progressInterval: 25, checkCancellation: {
                    if let size = try? extracted.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 {
                        stoppedAt = size
                        throw CancellationError()
                    }
                }
            ) { _, _ in XCTFail("Reported a completed entry after cancellation") }) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertGreaterThan(stoppedAt, 0)
            XCTAssertLessThan(stoppedAt, length)
            XCTAssertFalse(fm.fileExists(atPath: extracted.path))
            try FastIPAArchive.extract(zipURL: ipa, to: output, checkCancellation: {}) { n, _ in events.append(n) }
            XCTAssertEqual(events, [1, 1])
            XCTAssertEqual(try Data(contentsOf: extracted), try Data(contentsOf: file))
            try fm.removeItem(at: output)
        }
    }

    func testCancellationDuringRecursiveEnumerationStopsBeforeOpeningOutput() throws {
        let (input, ipa, _) = try fixture()
        let nested = input.appendingPathComponent("a/b/c", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        for n in 0..<300 { try Data().write(to: nested.appendingPathComponent(String(n))) }
        var checks = 0
        XCTAssertThrowsError(try FastIPAArchive.archive(
            directory: input, to: ipa, checkCancellation: {
                checks += 1
                XCTAssertFalse(self.fm.fileExists(atPath: ipa.path))
                if checks == 2 { throw CancellationError() }
            }
        )) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(checks, 2)
        XCTAssertFalse(fm.fileExists(atPath: ipa.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: nested.path).count, 300)
    }

    func testAlreadyCancelledArchiveLeavesExistingDestinationIntact() throws {
        let (input, ipa, output) = try fixture()
        try Data([42]).write(to: ipa)
        XCTAssertThrowsError(try FastIPAArchive.archive(
            directory: input, to: ipa, checkCancellation: { throw CancellationError() }
        )) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try Data(contentsOf: ipa), Data([42]))
        XCTAssertThrowsError(try FastIPAArchive.extract(
            zipURL: ipa, to: output, checkCancellation: { throw CancellationError() }
        )) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertFalse(fm.fileExists(atPath: output.path))
    }

    func testTinyEntriesCanStopWithoutAProgressObserver() throws {
        let (input, ipa, output) = try fixture()
        for n in 0..<150 { try Data([9]).write(to: input.appendingPathComponent(String(n))) }
        XCTAssertThrowsError(try FastIPAArchive.archive(
            directory: input, to: ipa, checkCancellation: {
                if self.fm.fileExists(atPath: ipa.path) { throw CancellationError() }
            }
        )) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertFalse(fm.fileExists(atPath: ipa.path))

        try FastIPAArchive.archive(directory: input, to: ipa)
        XCTAssertThrowsError(try FastIPAArchive.extract(
            zipURL: ipa, to: output, checkCancellation: {
                if self.fm.fileExists(atPath: output.path) { throw CancellationError() }
            }
        )) { XCTAssertTrue($0 is CancellationError) }
        let completed = try fm.contentsOfDirectory(atPath: output.path)
        XCTAssertGreaterThan(completed.count, 0)
        XCTAssertLessThan(completed.count, 150)
        XCTAssertTrue(fm.fileExists(atPath: ipa.path))
    }
}
