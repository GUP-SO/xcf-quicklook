import XCTest
import CZlib
@testable import XCFKit

private extension Array where Element == UInt8 {
    func repeated(_ n: Int) -> [UInt8] { (0..<n).flatMap { _ in self } }
}

final class TileDecoderTests: XCTestCase {
    private func hierarchy(_ w: Int, _ h: Int, bpp: Int = 1) -> XCFHierarchy {
        XCFHierarchy(width: w, height: h, bpp: bpp, tileOffsets: [], tileDataEnd: 0)
    }

    func testTileRects() {
        let h = hierarchy(150, 100)
        let r2 = tileRect(index: 2, hierarchy: h)
        XCTAssertEqual([r2.x, r2.y, r2.width, r2.height], [128, 0, 22, 64])
        let r5 = tileRect(index: 5, hierarchy: h)
        XCTAssertEqual([r5.x, r5.y, r5.width, r5.height], [128, 64, 22, 36])
    }

    func testRLEShortRun() throws {
        XCTAssertEqual(try decodeRLE([3, 0x7F], pixels: 4, bpp: 1), [0x7F, 0x7F, 0x7F, 0x7F])
    }

    func testRLELongRun() throws {
        XCTAssertEqual(try decodeRLE([127, 0x01, 0x2C, 0x09], pixels: 300, bpp: 1), [UInt8](repeating: 9, count: 300))
    }

    func testRLELiteralShort() throws {
        XCTAssertEqual(try decodeRLE([254, 1, 2], pixels: 2, bpp: 1), [1, 2])
    }

    func testRLELiteralLong() throws {
        XCTAssertEqual(try decodeRLE([128, 0, 3, 7, 8, 9], pixels: 3, bpp: 1), [7, 8, 9])
    }

    func testRLEPlanarToInterleaved() throws {
        XCTAssertEqual(try decodeRLE([1, 0xAA, 1, 0xBB], pixels: 2, bpp: 2), [0xAA, 0xBB, 0xAA, 0xBB])
    }

    func testRLEOverrun() {
        XCTAssertThrowsError(try decodeRLE([5, 1], pixels: 4, bpp: 1)) {
            guard case XCFError.corrupt = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try decodeRLE([128, 0, 9, 1, 2, 3, 4, 5, 6, 7, 8, 9], pixels: 4, bpp: 1)) {
            guard case XCFError.corrupt = $0 else { return XCTFail("\($0)") }
        }
    }

    func testRLETruncated() {
        XCTAssertThrowsError(try decodeRLE([3], pixels: 4, bpp: 1)) { XCTAssertEqual($0 as? XCFError, .truncated) }
        XCTAssertThrowsError(try decodeRLE([3, 1], pixels: 4, bpp: 2)) { XCTAssertEqual($0 as? XCFError, .truncated) }
        XCTAssertThrowsError(try decodeRLE([128, 0, 3, 7], pixels: 3, bpp: 1)) { XCTAssertEqual($0 as? XCFError, .truncated) }
        XCTAssertThrowsError(try decodeRLE([], pixels: 3, bpp: 1)) { XCTAssertEqual($0 as? XCFError, .truncated) }
    }

    private func compress(_ input: [UInt8]) -> [UInt8] {
        var len = uLongf(input.count + input.count / 1000 + 64)
        var out = [UInt8](repeating: 0, count: Int(len))
        XCTAssertEqual(compress2(&out, &len, input, uLong(input.count), 6), Z_OK)
        return Array(out.prefix(Int(len)))
    }

    func testZlib() throws {
        let raw = (0..<(64 * 64 * 4)).map { UInt8(truncatingIfNeeded: $0 &* 7 >> 2) }
        XCTAssertEqual(try decodeZlib(compress(raw), expected: raw.count), raw)
    }

    func testZlibWrongSize() {
        let raw = [UInt8](repeating: 5, count: 100)
        XCTAssertThrowsError(try decodeZlib(compress(raw), expected: 99)) {
            guard case XCFError.corrupt = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try decodeZlib(compress(raw), expected: 101)) {
            guard case XCFError.corrupt = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try decodeZlib([], expected: 10)) { XCTAssertEqual($0 as? XCFError, .truncated) }
    }

    func testRaw() throws {
        XCTAssertEqual(try decodeRaw([1, 2, 3, 4, 5], expected: 4), [1, 2, 3, 4])
        XCTAssertThrowsError(try decodeRaw([1, 2, 3], expected: 4)) { XCTAssertEqual($0 as? XCFError, .truncated) }
    }

    private func roundTrip(_ compression: Compression) throws {
        let w = 70, h = 65
        let pixels = (0..<(w * h * 4)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) }
        var b = XCFBuilder(version: 11, width: w, height: h, compression: compression)
        b.addLayer(LayerSpec(name: "L", width: w, height: h, type: 1, pixels: pixels))
        let doc = try XCFDocument(data: b.build())
        let hier = try XCTUnwrap(doc.layers[0].hierarchy)
        XCTAssertEqual(hier.tileOffsets.count, 4)
        for i in 0..<4 {
            let r = tileRect(index: i, hierarchy: hier)
            var expected: [UInt8] = []
            for row in 0..<r.height {
                let s = ((r.y + row) * w + r.x) * 4
                expected += pixels[s..<(s + r.width * 4)]
            }
            XCTAssertEqual(try decodeTile(index: i, hierarchy: hier, in: doc), expected, "tile \(i)")
        }
    }

    func testZlibBuilderRoundTrip() throws { try roundTrip(.zlib) }
    func testRawBuilderRoundTrip() throws { try roundTrip(.none) }
    func testRLEBuilderRoundTrip() throws { try roundTrip(.rle) }

    func testIndexOutOfRange() throws {
        var b = XCFBuilder(version: 11, width: 4, height: 4, compression: .rle)
        b.addLayer(LayerSpec(name: "L", width: 4, height: 4, type: 1, pixels: [UInt8](repeating: 1, count: 64)))
        let doc = try XCFDocument(data: b.build())
        let hier = try XCTUnwrap(doc.layers[0].hierarchy)
        for i in [-1, 1, 99] {
            XCTAssertThrowsError(try decodeTile(index: i, hierarchy: hier, in: doc)) {
                guard case XCFError.corrupt = $0 else { return XCTFail("\($0)") }
            }
        }
    }

    func testEmptyTileRangeThrowsTruncated() throws {
        var b = XCFBuilder(version: 11, width: 4, height: 4, compression: .rle)
        b.addLayer(LayerSpec(name: "L", width: 4, height: 4, type: 1, pixels: [UInt8](repeating: 1, count: 64)))
        let doc = try XCFDocument(data: b.build())
        let h = try XCTUnwrap(doc.layers[0].hierarchy)
        let bad = XCFHierarchy(width: 4, height: 4, bpp: h.bpp, tileOffsets: [doc.data.count], tileDataEnd: doc.data.count)
        XCTAssertThrowsError(try decodeTile(index: 0, hierarchy: bad, in: doc)) { XCTAssertEqual($0 as? XCFError, .truncated) }
        let beyond = XCFHierarchy(width: 4, height: 4, bpp: h.bpp, tileOffsets: [doc.data.count + 50], tileDataEnd: doc.data.count)
        XCTAssertThrowsError(try decodeTile(index: 0, hierarchy: beyond, in: doc)) { XCTAssertEqual($0 as? XCFError, .truncated) }
    }

    func testFixtureTilesDecode() throws {
        let dir = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "xcf" && $0.deletingPathExtension().lastPathComponent != "large" }
        XCTAssertFalse(files.isEmpty)
        func walk(_ layers: [XCFLayer], _ doc: XCFDocument) throws -> Int {
            var n = 0
            for l in layers {
                for h in [l.hierarchy, l.mask?.hierarchy].compactMap({ $0 }) {
                    for i in 0..<h.tileOffsets.count {
                        let t = try decodeTile(index: i, hierarchy: h, in: doc)
                        let r = tileRect(index: i, hierarchy: h)
                        XCTAssertEqual(t.count, r.width * r.height * h.bpp)
                        n += 1
                    }
                }
                n += try walk(l.children, doc)
            }
            return n
        }
        var total = 0
        for f in files {
            let doc = try XCFDocument(data: Data(contentsOf: f))
            total += try walk(doc.layers, doc)
        }
        XCTAssertGreaterThan(total, 0)
    }

    private func docWithTail(_ tail: [UInt8]) throws -> (XCFDocument, Int) {
        var b = XCFBuilder(version: 11, width: 4, height: 4, compression: .rle)
        b.addLayer(LayerSpec(name: "L", width: 4, height: 4, type: 1, pixels: [UInt8](repeating: 1, count: 64)))
        var data = b.build()
        let start = data.count
        data.append(contentsOf: tail)
        return (try XCFDocument(data: data), start)
    }

    func testRLEZeroLengthOpsBounded() throws {
        // 64-byte tile (4x4, bpp 4): cap is 192 bytes; valid data only after 300 bytes of no-op ops.
        let noops: [UInt8] = [UInt8]([128, 0, 0]).repeated(100)
        let plane: [UInt8] = [240] + [UInt8](repeating: 9, count: 16)
        let tail: [UInt8] = noops + plane.repeated(4)
        let (doc, start) = try docWithTail(tail)
        let h = XCFHierarchy(width: 4, height: 4, bpp: 4, tileOffsets: [start], tileDataEnd: doc.data.count)
        let t0 = Date()
        XCTAssertThrowsError(try decodeTile(index: 0, hierarchy: h, in: doc)) { XCTAssertEqual($0 as? XCFError, .truncated) }
        XCTAssertLessThan(Date().timeIntervalSince(t0), 1)
    }

    func testNonMonotonicOffsetsCapped() throws {
        // 128x64 bpp 1: two tiles, expected 4096, cap 8256 bytes past the start.
        let tail: [UInt8] = [UInt8]([128, 0, 0]).repeated(9000) + [UInt8]([127, 0, 128, 7]).repeated(32)
        let (doc, start) = try docWithTail(tail)
        let h = XCFHierarchy(width: 128, height: 64, bpp: 1, tileOffsets: [start, start - 10], tileDataEnd: doc.data.count)
        XCTAssertThrowsError(try decodeTile(index: 0, hierarchy: h, in: doc)) { XCTAssertEqual($0 as? XCFError, .truncated) }
    }

    func testTileRectHugeIndexDoesNotTrap() {
        let h = hierarchy(150, 100)
        for i in [Int.max, Int.min, 6, -1] {
            XCTAssertEqual(tileRect(index: i, hierarchy: h).width, 0)
        }
    }
}
