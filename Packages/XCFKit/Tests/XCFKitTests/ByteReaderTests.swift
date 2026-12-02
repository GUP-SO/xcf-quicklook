import XCTest
import Foundation
@testable import XCFKit

final class ByteReaderTests: XCTestCase {
    private func reader(_ b: [UInt8], pointerSize: Int = 4) -> ByteReader {
        ByteReader(data: Data(b), pointerSize: pointerSize)
    }

    func testU32BigEndian() throws {
        var r = reader([0x00, 0x00, 0x01, 0x02])
        XCTAssertEqual(try r.u32(), 258)
    }

    func testI32Negative() throws {
        var r = reader([0xFF, 0xFF, 0xFF, 0xFE])
        XCTAssertEqual(try r.i32(), -2)
    }

    func testF32() throws {
        var r = reader([0x3F, 0x00, 0x00, 0x00])
        XCTAssertEqual(try r.f32(), 0.5)
    }

    func testPointer64() throws {
        var r = reader([0, 0, 0, 1, 0, 0, 0, 0] + [UInt8](repeating: 0, count: 5), pointerSize: 8)
        // Offset 4_294_967_296 exceeds count, so this must throw.
        XCTAssertThrowsError(try r.pointer()) { XCTAssertEqual($0 as? XCFError, .invalidOffset(4_294_967_296)) }
    }

    func testPointer64InRange() throws {
        var r = reader([0, 0, 0, 0, 0, 0, 0, 5, 9, 9], pointerSize: 8)
        XCTAssertEqual(try r.pointer(), 5)
        XCTAssertEqual(r.offset, 8)
    }

    func testPointer32() throws {
        var r = reader([0, 0, 0, 2, 9, 9])
        XCTAssertEqual(try r.pointer(), 2)
    }

    func testStringEmpty() throws {
        var r = reader([0, 0, 0, 0])
        XCTAssertEqual(try r.string(), "")
        XCTAssertEqual(r.offset, 4)
    }

    func testString() throws {
        var r = reader([0, 0, 0, 3, 0x68, 0x69, 0])
        XCTAssertEqual(try r.string(), "hi")
        XCTAssertEqual(r.offset, 7)
    }

    func testStringMissingTerminator() {
        var r = reader([0, 0, 0, 2, 0x68, 0x69])
        XCTAssertThrowsError(try r.string()) {
            guard case .corrupt = $0 as? XCFError else { return XCTFail("\($0)") }
        }
    }

    func testStringInvalidUTF8IsLossy() throws {
        var r = reader([0, 0, 0, 2, 0xFF, 0])
        XCTAssertEqual(try r.string(), "\u{FFFD}")
    }

    func testStringPrefixDecodesOnlyFirstBytes() throws {
        var r = reader([0, 0, 0, 5, 0x61, 0x62, 0x63, 0x64, 0, 7])
        XCTAssertEqual(try r.string(maxDecodedBytes: 2), "ab")
        XCTAssertEqual(r.offset, 9)
        var empty = reader([0, 0, 0, 0])
        XCTAssertEqual(try empty.string(maxDecodedBytes: 2), "")
        XCTAssertEqual(empty.offset, 4)
        var unterminated = reader([0, 0, 0, 3, 0x61, 0x62, 0x63])
        XCTAssertThrowsError(try unterminated.string(maxDecodedBytes: 1)) {
            guard case .corrupt = $0 as? XCFError else { return XCTFail("\($0)") }
        }
    }

    func testStringPrefixNeverSplitsUTF8Character() throws {
        // "aé" + "b" = 61 C3 A9 62; cutting after 2 bytes would split "é" (C3 A9).
        var r = reader([0, 0, 0, 5, 0x61, 0xC3, 0xA9, 0x62, 0])
        XCTAssertEqual(try r.string(maxDecodedBytes: 2), "a")
        XCTAssertEqual(r.offset, 9)
        // A cut that lands on a character boundary keeps the whole character.
        var whole = reader([0, 0, 0, 5, 0x61, 0xC3, 0xA9, 0x62, 0])
        XCTAssertEqual(try whole.string(maxDecodedBytes: 3), "aé")
        // A 4-byte character (U+1F600, F0 9F 98 80) cut after 2 or 3 bytes is dropped entirely.
        var emoji = reader([0, 0, 0, 6, 0x41, 0xF0, 0x9F, 0x98, 0x80, 0])
        XCTAssertEqual(try emoji.string(maxDecodedBytes: 4), "A")
    }

    func testSkipString() throws {
        var r = reader([0, 0, 0, 3, 0x68, 0x69, 0, 0, 0, 0, 0, 7])
        try r.skipString()
        XCTAssertEqual(r.offset, 7)
        try r.skipString()
        XCTAssertEqual(r.offset, 11)
        var huge = reader([0xFF, 0xFF, 0xFF, 0xFF, 0x41])
        XCTAssertThrowsError(try huge.skipString()) { XCTAssertEqual($0 as? XCFError, .truncated) }
        var unterminated = reader([0, 0, 0, 2, 0x68, 0x69])
        XCTAssertThrowsError(try unterminated.skipString()) {
            guard case .corrupt = $0 as? XCFError else { return XCTFail("\($0)") }
        }
    }

    func testTruncated() {
        var r = reader([1, 2, 3])
        XCTAssertThrowsError(try r.u32()) { XCTAssertEqual($0 as? XCFError, .truncated) }
    }

    func testHugeStringLength() {
        var r = reader([0xFF, 0xFF, 0xFF, 0xFF, 0x41])
        XCTAssertThrowsError(try r.string()) { XCTAssertEqual($0 as? XCFError, .truncated) }
    }

    func testSeekOutOfRange() throws {
        var r = reader([1, 2, 3])
        XCTAssertNoThrow(try r.seek(to: r.count))
        XCTAssertThrowsError(try r.seek(to: r.count + 1)) {
            XCTAssertEqual($0 as? XCFError, .invalidOffset(4))
        }
        XCTAssertThrowsError(try r.seek(to: -1)) {
            XCTAssertEqual($0 as? XCFError, .invalidOffset(-1))
        }
    }

    func testNegativePointer64() {
        var r = reader([0x80, 0, 0, 0, 0, 0, 0, 0], pointerSize: 8)
        XCTAssertThrowsError(try r.pointer()) {
            guard case .invalidOffset = $0 as? XCFError else { return XCTFail("\($0)") }
        }
    }

    func testSkipAndBytes() throws {
        var r = reader([1, 2, 3, 4, 5])
        try r.skip(2)
        XCTAssertEqual(try r.bytes(2), Data([3, 4]))
        XCTAssertThrowsError(try r.skip(2)) { XCTAssertEqual($0 as? XCFError, .truncated) }
        XCTAssertThrowsError(try r.skip(-1)) { XCTAssertEqual($0 as? XCFError, .truncated) }
        XCTAssertThrowsError(try r.bytes(Int.max)) { XCTAssertEqual($0 as? XCFError, .truncated) }
    }

    func testSliceIndexing() throws {
        let base = Data([9, 9, 9, 9, 9, 0, 0, 1, 2, 7])
        var r = ByteReader(data: base[5...])
        XCTAssertEqual(r.count, 5)
        XCTAssertEqual(try r.u32(), 258)
        XCTAssertEqual(try r.u8(), 7)
        try r.seek(to: 0)
        XCTAssertEqual(try r.u8(), 0)
        XCTAssertThrowsError(try r.seek(to: 6))
    }

    func testLimitsDefaults() {
        let l = Limits.default
        XCTAssertEqual(l.maxDimension, 262_144)
        XCTAssertEqual(l.maxLayers, 10_000)
        XCTAssertEqual(l.maxGroupDepth, 64)
        XCTAssertEqual(l.maxWorkingBytes, 256 * 1024 * 1024)
    }

    func testLimitsLabeledInit() {
        let a = Limits(maxLayers: 2)
        XCTAssertEqual(a.maxLayers, 2)
        XCTAssertEqual(a.maxDimension, 262_144)
        XCTAssertEqual(a.maxGroupDepth, 64)
        XCTAssertEqual(a.maxWorkingBytes, 256 * 1024 * 1024)
        let b = Limits(maxWorkingBytes: 1_000_000)
        XCTAssertEqual(b.maxWorkingBytes, 1_000_000)
        XCTAssertEqual(b.maxLayers, 10_000)
        XCTAssertEqual(b.maxDimension, 262_144)
        XCTAssertEqual(b.maxGroupDepth, 64)
    }
}
