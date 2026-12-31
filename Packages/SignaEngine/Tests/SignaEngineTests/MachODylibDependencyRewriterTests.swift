import Foundation
import XCTest
@testable import SignaEngine

final class MachODylibDependencyRewriterTests: XCTestCase {
    private func appendU32LE(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendU64LE(_ value: UInt64, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendU32BE(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private func makeDylibCommand(cmd: UInt32, path: String, alignment: Int = 8) -> Data {
        let utf8 = Array(path.utf8)
        let raw = 24 + utf8.count + 1
        let aligned = ((raw + alignment - 1) / alignment) * alignment
        var out = Data(count: aligned)
        var c = cmd.littleEndian
        var sz = UInt32(aligned).littleEndian
        var off = UInt32(24).littleEndian
        var ts = UInt32(2).littleEndian
        var cur = UInt32(0x0001_0000).littleEndian
        var compat = UInt32(0x0001_0000).littleEndian
        out.replaceSubrange(0..<4, with: withUnsafeBytes(of: &c) { Data($0) })
        out.replaceSubrange(4..<8, with: withUnsafeBytes(of: &sz) { Data($0) })
        out.replaceSubrange(8..<12, with: withUnsafeBytes(of: &off) { Data($0) })
        out.replaceSubrange(12..<16, with: withUnsafeBytes(of: &ts) { Data($0) })
        out.replaceSubrange(16..<20, with: withUnsafeBytes(of: &cur) { Data($0) })
        out.replaceSubrange(20..<24, with: withUnsafeBytes(of: &compat) { Data($0) })
        out.replaceSubrange(24..<(24 + utf8.count), with: utf8)
        return out
    }

    private func makeSegment64(textOffset: UInt32, payloadSize: Int) -> Data {
        // LC_SEGMENT_64 (72 bytes) + 1 section_64 (80 bytes)
        let cmdsize: UInt32 = 72 + 80
        var out = Data(count: Int(cmdsize))
        func writeU32(_ v: UInt32, at idx: Int) {
            var le = v.littleEndian
            out.replaceSubrange(idx..<(idx + 4), with: withUnsafeBytes(of: &le) { Data($0) })
        }
        func writeU64(_ v: UInt64, at idx: Int) {
            var le = v.littleEndian
            out.replaceSubrange(idx..<(idx + 8), with: withUnsafeBytes(of: &le) { Data($0) })
        }
        writeU32(0x19, at: 0) // LC_SEGMENT_64
        writeU32(cmdsize, at: 4)
        out.replaceSubrange(8..<14, with: Array("__TEXT".utf8))
        writeU64(0x4000, at: 32) // vmsize
        writeU64(0, at: 40) // fileoff
        writeU64(UInt64(textOffset) + UInt64(payloadSize), at: 48) // filesize
        writeU32(1, at: 64) // nsects

        // section_64 starts at 72
        out.replaceSubrange(72..<78, with: Array("__text".utf8))
        out.replaceSubrange(88..<94, with: Array("__TEXT".utf8))
        writeU64(UInt64(payloadSize), at: 72 + 40) // size
        writeU32(textOffset, at: 72 + 48) // offset
        return out
    }

    private func makeMachO64(
        commands: [Data],
        textOffset: UInt32 = 0x1000,
        trailingMarker: Data = Data([0xDE, 0xAD, 0xBE, 0xEF, 0xCA, 0xFE, 0xBA, 0xBE]),
        cpuSubtype: UInt32 = 0
    ) -> Data {
        var allCmds = Data()
        for cmd in commands { allCmds.append(cmd) }
        var data = Data()
        appendU32LE(0xFEED_FACF, to: &data)
        appendU32LE(0x0100_000C, to: &data)
        appendU32LE(cpuSubtype, to: &data)
        appendU32LE(6, to: &data) // MH_DYLIB
        appendU32LE(UInt32(commands.count), to: &data)
        appendU32LE(UInt32(allCmds.count), to: &data)
        appendU32LE(0, to: &data)
        appendU32LE(0, to: &data)
        data.append(allCmds)
        if data.count < Int(textOffset) {
            data.append(Data(count: Int(textOffset) - data.count))
        }
        data.append(trailingMarker)
        return data
    }

    private func readCommandTypesAndPaths(from data: Data, sliceOffset: Int = 0) -> [(UInt32, String)] {
        func u32(_ idx: Int) -> UInt32 {
            UInt32(data[idx]) | (UInt32(data[idx + 1]) << 8) | (UInt32(data[idx + 2]) << 16) | (UInt32(data[idx + 3]) << 24)
        }
        let ncmds = Int(u32(sliceOffset + 16))
        var cursor = sliceOffset + 32
        var result: [(UInt32, String)] = []
        for _ in 0..<ncmds {
            let cmd = u32(cursor)
            let cmdsize = Int(u32(cursor + 4))
            if [0x0C, 0x8000_0018, 0x8000_001F, 0x20].contains(cmd) {
                let nameOffset = Int(u32(cursor + 8))
                let raw = data[(cursor + nameOffset)..<(cursor + cmdsize)]
                let str = String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
                result.append((cmd, str))
            }
            cursor += cmdsize
        }
        return result
    }

    private func makeFat(slices: [Data]) -> Data {
        let headerSize = 8 + slices.count * 20
        var offset = UInt32((headerSize + 15) & ~15)
        var fat = Data()
        appendU32BE(0xCAFE_BABE, to: &fat)
        appendU32BE(UInt32(slices.count), to: &fat)
        var body = Data()
        for slice in slices {
            appendU32BE(0x0100_000C, to: &fat)
            appendU32BE(0, to: &fat)
            appendU32BE(offset, to: &fat)
            appendU32BE(UInt32(slice.count), to: &fat)
            appendU32BE(0, to: &fat)
            body.append(slice)
            let pad = (16 - (slice.count % 16)) % 16
            if pad > 0 { body.append(Data(count: pad)) }
            offset += UInt32(slice.count + pad)
        }
        let pad = Int((headerSize + 15) & ~15) - headerSize
        if pad > 0 { fat.append(Data(count: pad)) }
        fat.append(body)
        return fat
    }

    private func tempFile(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SignaRewriter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent(name)
    }

    func testShorterReplacementOverwritesInPlaceIncludingMultipleOfEightLength() throws {
        let url = try tempFile("Short.dylib")
        let oldPath = "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"
        // Length 56 (exact multiple of 8) verifies trailing NUL termination is preserved.
        let exactMultipleOfEight = "@executable_path/Frameworks/libExactLengthSubstrate.dyli"
        XCTAssertEqual(exactMultipleOfEight.utf8.count % 8, 0)

        let binary = makeMachO64(commands: [
            makeSegment64(textOffset: 0x1000, payloadSize: 8),
            makeDylibCommand(cmd: 0x0C, path: oldPath),
            makeDylibCommand(cmd: 0x8000_0018, path: "/usr/lib/libSystem.B.dylib"),
        ])
        try binary.write(to: url)

        let count = try MachODylibDependencyRewriter.rewriteDependencies(at: url) { path in
            path == oldPath ? exactMultipleOfEight : nil
        }
        XCTAssertEqual(count, 1)

        let updated = try Data(contentsOf: url)
        XCTAssertEqual(updated.count, binary.count)
        let deps = try MachODylibDependencyRewriter.listDependencies(at: url)
        XCTAssertEqual(deps, [exactMultipleOfEight, "/usr/lib/libSystem.B.dylib"])
        XCTAssertEqual(updated.suffix(8), binary.suffix(8))
    }

    func testLongerReplacementExpandsLoadCommandsWithoutCorruptingSubsequentCommandsOrSections() throws {
        let url = try tempFile("Expand.dylib")
        let oldPath = "/usr/lib/libsubstrate.dylib"
        let newPath = "@executable_path/Frameworks/libSignaSubstrate.dylib"
        XCTAssertGreaterThan(newPath.utf8.count, oldPath.utf8.count)

        let marker = Data([0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88])
        let binary = makeMachO64(
            commands: [
                makeSegment64(textOffset: 0x1000, payloadSize: marker.count),
                makeDylibCommand(cmd: 0x8000_0018, path: oldPath), // LC_LOAD_WEAK_DYLIB
                makeDylibCommand(cmd: 0x8000_001F, path: "/usr/lib/libobjc.A.dylib"), // LC_REEXPORT_DYLIB
            ],
            trailingMarker: marker
        )
        try binary.write(to: url)

        let rewritten = try MachODylibDependencyRewriter.rewriteDependencies(at: url) { path in
            path == oldPath ? newPath : nil
        }
        XCTAssertEqual(rewritten, 1)

        let updated = try Data(contentsOf: url)
        let entries = readCommandTypesAndPaths(from: updated)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].0, 0x8000_0018)
        XCTAssertEqual(entries[0].1, newPath)
        XCTAssertEqual(entries[1].0, 0x8000_001F)
        XCTAssertEqual(entries[1].1, "/usr/lib/libobjc.A.dylib")
        XCTAssertEqual(updated.suffix(marker.count), marker)
    }

    func testFatMultiSliceRewriteUpdatesAllSlices() throws {
        let url = try tempFile("Fat.dylib")
        let oldPath = "/usr/lib/libsubstrate.dylib"
        let newPath = "@executable_path/Frameworks/libSignaSubstrate.dylib"
        let slice1 = makeMachO64(
            commands: [
                makeSegment64(textOffset: 0x400, payloadSize: 8),
                makeDylibCommand(cmd: 0x0C, path: oldPath),
            ],
            textOffset: 0x400,
            cpuSubtype: 0
        )
        let slice2 = makeMachO64(
            commands: [
                makeSegment64(textOffset: 0x400, payloadSize: 8),
                makeDylibCommand(cmd: 0x8000_0018, path: oldPath),
            ],
            textOffset: 0x400,
            cpuSubtype: 2
        )
        try makeFat(slices: [slice1, slice2]).write(to: url)

        let rewritten = try MachODylibDependencyRewriter.rewriteDependencies(at: url) { path in
            path == oldPath ? newPath : nil
        }
        XCTAssertEqual(rewritten, 2)
        XCTAssertEqual(try MachODylibDependencyRewriter.listDependencies(at: url), [newPath])
    }

    func testInsufficientHeaderFreeSpaceFailsWithoutCorruptingBinary() throws {
        let url = try tempFile("Tight.dylib")
        let seg = makeSegment64(textOffset: 0x00D0, payloadSize: 8)
        let load = makeDylibCommand(cmd: 0x0C, path: "/usr/lib/libsubstrate.dylib")
        // Leave zero slack before __text (32 + 152 + 56 = 240 = 0xF0).
        let exactOffset = UInt32(32 + seg.count + load.count)
        let tightSeg = makeSegment64(textOffset: exactOffset, payloadSize: 8)
        let original = makeMachO64(commands: [tightSeg, load], textOffset: exactOffset)
        try original.write(to: url)

        XCTAssertThrowsError(try MachODylibDependencyRewriter.rewriteDependencies(at: url) { _ in
            "@executable_path/Frameworks/libSignaSubstrate.dylib"
        })
        XCTAssertEqual(try Data(contentsOf: url), original)
    }
}
