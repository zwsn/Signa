import Foundation
import SignaCore
import XCTest
@testable import SignaEngine

extension SignaEngineTests {
    func testFastIPAArchivePreservesSymlinksPermissionsAndStoreVsDeflate() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("SignaZipTest-\(UUID().uuidString)")
        let srcDir = root.appendingPathComponent("src", isDirectory: true)
        let fwCurrent = srcDir.appendingPathComponent("Payload/Demo.app/Frameworks/Foo.framework/Versions/A", isDirectory: true)
        try fm.createDirectory(at: fwCurrent, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let execURL = srcDir.appendingPathComponent("Payload/Demo.app/Demo")
        try Data("executable-bytes".utf8).write(to: execURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)

        let binURL = fwCurrent.appendingPathComponent("Foo")
        try Data("framework-binary".utf8).write(to: binURL)

        let symURL = srcDir.appendingPathComponent("Payload/Demo.app/Frameworks/Foo.framework/Foo")
        try fm.createSymbolicLink(atPath: symURL.path, withDestinationPath: "Versions/A/Foo")

        for mode in [FastArchiveCompression.store, FastArchiveCompression.standard] {
            let zipURL = root.appendingPathComponent("out-\(mode.rawValue).ipa")
            let outDir = root.appendingPathComponent("extract-\(mode.rawValue)", isDirectory: true)
            try FastIPAArchive.archive(directory: srcDir, to: zipURL, compression: mode)
            try FastIPAArchive.extract(zipURL: zipURL, to: outDir)

            let extractedSym = outDir.appendingPathComponent("Payload/Demo.app/Frameworks/Foo.framework/Foo")
            let target = try fm.destinationOfSymbolicLink(atPath: extractedSym.path)
            XCTAssertEqual(target, "Versions/A/Foo")

            let extractedExec = outDir.appendingPathComponent("Payload/Demo.app/Demo")
            let attrs = try fm.attributesOfItem(atPath: extractedExec.path)
            let perm = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            XCTAssertNotEqual(perm & 0o111, 0, "Executable permission bit must survive zip/unzip")
            XCTAssertEqual(try Data(contentsOf: extractedExec), Data("executable-bytes".utf8))
        }
    }

    func testSigningExtractionAddsOwnerWriteWithoutChangingOrdinaryExtraction() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let input = root.appendingPathComponent("source")
        let ipa = root.appendingPathComponent("demo.ipa")
        let files = ["Payload/Demo.app/Frameworks/Bin": 0o555, "Payload/Demo.app/PlugIns/Widget.appex/Info.plist": 0o444]
        for (relative, mode) in files {
            let file = input.appendingPathComponent(relative)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1, 2]).write(to: file)
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
        }
        try FastIPAArchive.archive(directory: input, to: ipa)
        for signing in [false, true] {
            let output = root.appendingPathComponent("extracted-\(signing)")
            try FastIPAArchive.extract(zipURL: ipa, to: output, writableForSigning: signing)
            for (relative, mode) in files {
                let file = output.appendingPathComponent(relative)
                let attrs = try fm.attributesOfItem(atPath: file.path)
                XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, signing ? (mode | 0o600) : mode)
                XCTAssertEqual(try Data(contentsOf: file), Data([1, 2]))
            }
        }
    }

    func testArchivePublicationCleansUpFailuresAndPreservesExistingOutput() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let final = root.appendingPathComponent("demo.ipa")
        XCTAssertThrowsError(try SignaSigningEngine.publishArchive(to: final, jobID: UUID()) { partial in
            try Data([1]).write(to: partial)
            XCTAssertFalse(fm.fileExists(atPath: final.path))
            throw CocoaError(.fileWriteOutOfSpace)
        })
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: root.path).isEmpty)

        try SignaSigningEngine.publishArchive(to: final, jobID: UUID()) { partial in
            try Data([2]).write(to: partial)
            XCTAssertFalse(fm.fileExists(atPath: final.path))
        }
        XCTAssertThrowsError(try SignaSigningEngine.publishArchive(to: final, jobID: UUID()) { partial in
            try Data([3]).write(to: partial)
        })
        XCTAssertEqual(try Data(contentsOf: final), Data([2]))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), ["demo.ipa"])
    }

    func testArchiveProgressBatchesAndStopsAtCancellation() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let input = root.appendingPathComponent("input")
        let output = root.appendingPathComponent("output")
        let zip = root.appendingPathComponent("demo.ipa")
        try fm.createDirectory(at: input, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for index in 0..<51 {
            try Data([1]).write(to: input.appendingPathComponent(String(index)))
        }
        var counts: [UInt64] = []
        try FastIPAArchive.archive(directory: input, to: zip, progressInterval: 25) { processed, _ in
            counts.append(processed)
        }
        XCTAssertEqual(counts, [25, 50, 51])
        XCTAssertThrowsError(try FastIPAArchive.extract(zipURL: zip, to: output, progressInterval: 25) { processed, _ in
            XCTAssertEqual(processed, 25)
            throw SigningEngineError.cancelled
        }) { XCTAssertEqual($0 as? SigningEngineError, .cancelled) }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: output.path).count, 25)
        XCTAssertThrowsError(try FastIPAArchive.archive(directory: input, to: zip) { processed, _ in
            XCTAssertEqual(processed, 1)
            throw CancellationError()
        }) { XCTAssertTrue($0 is CancellationError) }
    }

    func testAPFSCloneOrCopy() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("SignaCloneTest-\(UUID().uuidString)")
        let src = root.appendingPathComponent("src", isDirectory: true)
        let dst = root.appendingPathComponent("dst", isDirectory: true)
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let payload = Data("hello-apfs-cow".utf8)
        try payload.write(to: src.appendingPathComponent("a.bin"))
        try APFSFileOps.cloneOrCopy(from: src, to: dst)
        XCTAssertEqual(try Data(contentsOf: dst.appendingPathComponent("a.bin")), payload)
    }
}
