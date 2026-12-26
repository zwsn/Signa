import Foundation
import XCTest
@testable import SignaCore

final class DERParserBoundaryTests: XCTestCase {
    private func assertRejected(
        _ bytes: [UInt8], as expected: DERError? = nil, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertThrowsError(try DERParser.parseRoot(Data(bytes)), "\(bytes)", file: file, line: line) { error in
            XCTAssertTrue(error is DERError, file: file, line: line)
            if let expected { XCTAssertEqual(error as? DERError, expected, file: file, line: line) }
        }
    }

    func testTruncatedTagLengthAndContentAreRejectedAtEveryCut() throws {
        let complete = DERParser.encodeOctetString(Data(repeating: 7, count: 256))
        for end in 0..<complete.count {
            XCTAssertThrowsError(try DERParser.parseRoot(complete.prefix(end))) {
                XCTAssertEqual($0 as? DERError, .truncated)
            }
        }
        let sequence = try DERParser.parseRoot(Data([0x30, 0x03, 0x04, 0x02, 0x01]))
        XCTAssertThrowsError(try sequence.children()) { XCTAssertEqual($0 as? DERError, .truncated) }
    }

    func testIllegalLongLengthsAndIndefiniteEncodingsAreRejected() {
        assertRejected([0x04, 0x80, 0, 0], as: .unsupportedIndefiniteLength)
        assertRejected([0x30, 0x80, 0x05, 0, 0, 0], as: .unsupportedIndefiniteLength)
        assertRejected([0x04, 0xFF], as: .invalidLength)
        assertRejected([0x04, 0x89] + Array(repeating: 0, count: 9), as: .invalidLength)
        assertRejected([0x04, 0x88] + Array(repeating: 0xFF, count: 8), as: .invalidLength)
    }

    func testNonMinimalLengthEncodingsAndUnsupportedTagsAreNotMisreadAsValues() {
        assertRejected([0x04, 0x81, 0x01, 0xAA], as: .invalidLength)
        assertRejected([0x04, 0x82, 0, 0x80] + Array(repeating: 0, count: 128), as: .invalidLength)
        assertRejected([0, 0]) // End-of-contents is not a DER element.
        assertRejected([0x20, 0])
        assertRejected([0x1F, 0]) // High-tag-number marker without a valid tag.
        assertRejected([0xBF, 1, 0])
    }

    func testMaximumRepresentableLengthDoesNotOverflowTheEndOffset() {
        assertRejected([0x04, 0x88, 0x7F] + Array(repeating: 0xFF, count: 7), as: .truncated)
    }

    func testLengthBoundariesNonzeroIndicesAndTrailingBytes() throws {
        for length in [0, 1, 127, 128, 255, 256, 65_535, 65_536] {
            let bytes = Data(repeating: 3, count: length)
            let encoded = DERParser.encodeOctetString(bytes)
            let slice = (Data([9, 8, 7]) + encoded).dropFirst(3)
            XCTAssertEqual(try DERParser.parseRoot(slice).value, bytes)
            XCTAssertThrowsError(try DERParser.parseNode(in: slice, at: slice.startIndex - 1))
            XCTAssertThrowsError(try DERParser.parseNode(in: slice, at: slice.endIndex))
        }
        let pair = DERParser.encodeNull() + DERParser.encodeNull()
        XCTAssertThrowsError(try DERParser.parseRoot(pair)) { XCTAssertEqual($0 as? DERError, .invalidLength) }
        assertRejected([0x05, 0, 0xFF], as: .invalidLength)
        let (_, offset) = try DERParser.parseNode(in: pair, at: pair.startIndex)
        XCTAssertEqual(try DERParser.parseNode(in: pair, at: offset).1, pair.endIndex)
    }

    func testObjectIdentifiersRequireCompleteMinimalArcsIncludingTheFirst() throws {
        let invalid: [[UInt8]] = [[], [0x81], [0x80, 1], [42, 0x81], [42, 0x80, 1], Array(repeating: 0xFF, count: 12) + [0]]
        for bytes in invalid {
            let node = try DERParser.parseRoot(DERParser.encodeTLV(tag: 0x06, content: Data(bytes)))
            XCTAssertThrowsError(try node.decodeOID()) { XCTAssertEqual($0 as? DERError, .invalidOID) }
        }
        let encoded = Data([6, 3, 0x88, 0x37, 3]) // Combined first subidentifier: 2*40 + 999
        XCTAssertEqual(try DERParser.parseRoot(encoded).decodeOID(), "2.999.3")
        XCTAssertEqual(DERParser.encodeOID("2.999.3"), encoded)
    }
}
