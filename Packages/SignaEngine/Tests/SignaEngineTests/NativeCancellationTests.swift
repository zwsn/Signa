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

    func testCancelledSigningDoesNotOpenCredentialsOrAffectNextCall() throws {
        let (input, missing, _) = try fixture()
        let invocation = ZSignInvocation(
            appFolderURL: input, p12URL: missing, p12Password: "", mobileProvisionURL: missing
        )
        XCTAssertThrowsError(try ZSignBridge.signFolder(invocation) { throw CancellationError() }) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertThrowsError(try ZSignBridge.signFolder(invocation)) {
            XCTAssertTrue($0 is ZSignBridgeError)
        }
    }
}

extension SignaEngineTests {
    /// Reuse the offline identity and app already generated by the full signing test.
    /// Work only on disposable copies, just like the engine does.
    func assertCanInterruptNativeSigning(app: URL, p12: URL, profile: Data) throws {
        let fm = FileManager.default
        let root = p12.deletingLastPathComponent()
        let provisioning = root.appendingPathComponent("test.mobileprovision")
        try profile.write(to: provisioning)
        for inResources in [false, true] {
            let copy = root.appendingPathComponent("Cancelled.app", isDirectory: true)
            try fm.copyItem(at: app, to: copy)
            defer { try? fm.removeItem(at: copy) }
            let deep = copy.appendingPathComponent("a/b/c")
            try fm.createDirectory(at: deep, withIntermediateDirectories: true)
            for n in 0..<160 { try Data([1]).write(to: deep.appendingPathComponent("resource\(n)")) }
            let embedded = copy.appendingPathComponent("embedded.mobileprovision")
            let signature = copy.appendingPathComponent("_CodeSignature")
            let codeResources = signature.appendingPathComponent("CodeResources")
            let invocation = ZSignInvocation(
                appFolderURL: copy, p12URL: p12, p12Password: "testpass", mobileProvisionURL: provisioning,
                bundleID: "org.signa.signeddemo", removeExtensions: true
            )
            // In the second case, get past enumeration into the resource loop.
            let threshold = inResources ? 16 : 3
            var reached = 0
            XCTAssertThrowsError(try ZSignBridge.signFolder(invocation) {
                // Only stop after native work has actually reached the selected stage.
                guard fm.fileExists(atPath: embedded.path),
                      fm.fileExists(atPath: signature.path) == inResources else { return }
                reached += 1
                if reached == threshold { throw SigningEngineError.cancelled }
            }) { XCTAssertEqual($0 as? SigningEngineError, .cancelled) }
            XCTAssertEqual(reached, threshold)
            XCTAssertFalse(fm.fileExists(atPath: codeResources.path))
            XCTAssertEqual(fm.fileExists(atPath: signature.path), inResources)
        }
    }

    func assertCancellationLeavesNoWorkOrNewOutput(
        engine: SignaSigningEngine, request: SigningRequest, signed: URL
    ) async throws {
        let fm = FileManager.default
        let initial = try fm.contentsOfDirectory(atPath: signed.path).sorted()
        for phase in [SigningPhase.sign, .package] {
            let id = UUID()
            let task = Task {
                try await engine.sign(request, jobID: id) { snapshot in
                    if snapshot.phase == phase {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                    XCTAssertNil(snapshot.signedIPAURL)
                    if phase == .sign {
                        XCTAssertNotEqual(snapshot.phase, .verify)
                        XCTAssertNotEqual(snapshot.phase, .package)
                    }
                }
            }
            do {
                _ = try await task.value
                XCTFail("A cancelled job must not publish")
            } catch {
                XCTAssertEqual(error as? SigningEngineError, .cancelled)
            }
            let work = fm.temporaryDirectory.appendingPathComponent("SignaWork-\(id.uuidString)")
            XCTAssertFalse(fm.fileExists(atPath: work.path))
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: signed.path).sorted(), initial)
        }
    }
}
