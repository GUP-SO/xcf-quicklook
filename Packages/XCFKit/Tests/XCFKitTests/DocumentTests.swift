import XCTest
@testable import XCFKit

final class DocumentTests: XCTestCase {
    private func u32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }

    private func assertThrows(_ expected: XCFError, _ data: Data, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try XCFDocument(data: data), file: file, line: line) {
            XCTAssertEqual($0 as? XCFError, expected, file: file, line: line)
        }
    }

    func testRejectsNonXCF() {
        assertThrows(.notXCF, Data("hello world!!".utf8))
    }

    func testVersionTags() throws {
        for (v, expected) in [(0, 0), (3, 3), (11, 11), (26, 26)] {
            let doc = try XCFDocument(data: XCFBuilder(version: v, width: 4, height: 4).build())
            XCTAssertEqual(doc.version, expected)
        }
        var raw = Array(XCFBuilder(version: 3, width: 4, height: 4).build())
        raw.replaceSubrange(9..<13, with: Array("v101".utf8))
        assertThrows(.unsupportedVersion(101), Data(raw))
        raw.replaceSubrange(9..<13, with: Array("vabc".utf8))
        XCTAssertThrowsError(try XCFDocument(data: Data(raw))) {
            guard case XCFError.corrupt = $0 else { return XCTFail("\($0)") }
        }
    }

    func testHeaderV0() throws {
        let doc = try XCFDocument(data: XCFBuilder(version: 0, width: 100, height: 50).build())
        XCTAssertEqual(doc.width, 100)
        XCTAssertEqual(doc.height, 50)
        XCTAssertEqual(doc.baseType, .rgb)
        XCTAssertEqual(doc.precision, Precision(bytesPerComponent: 1, isFloat: false, isLinear: false))
        XCTAssertEqual(doc.compression, .rle)
        XCTAssertTrue(doc.layers.isEmpty)
    }

    func testPrecisionCodes() throws {
        let table: [(UInt32, Int, Bool, Bool)] = [
            (100, 1, false, true), (150, 1, false, false), (200, 2, false, true), (250, 2, false, false),
            (300, 4, false, true), (350, 4, false, false), (500, 2, true, true), (550, 2, true, false),
            (600, 4, true, true), (650, 4, true, false), (700, 8, true, true), (750, 8, true, false),
        ]
        for (code, b, f, l) in table {
            let doc = try XCFDocument(data: XCFBuilder(version: 12, width: 4, height: 4, precisionCode: code).build())
            XCTAssertEqual(doc.precision, Precision(bytesPerComponent: b, isFloat: f, isLinear: l), "code \(code)")
        }
        let v4: [(UInt32, Int, Bool, Bool)] = [(0, 1, false, false), (1, 2, false, false), (2, 4, false, true), (3, 2, true, true), (4, 4, true, true)]
        for (code, b, f, l) in v4 {
            XCTAssertEqual(try Precision.from(code: code, version: 4), Precision(bytesPerComponent: b, isFloat: f, isLinear: l))
        }
        let v5: [(UInt32, Int, Bool, Bool)] = [(400, 2, true, true), (450, 2, true, false), (500, 4, true, true), (550, 4, true, false)]
        for (code, b, f, l) in v5 {
            XCTAssertEqual(try Precision.from(code: code, version: 5), Precision(bytesPerComponent: b, isFloat: f, isLinear: l))
        }
        XCTAssertThrowsError(try Precision.from(code: 999, version: 12)) {
            XCTAssertEqual($0 as? XCFError, .unsupportedPrecision(999))
        }
    }

    func testHighBitDevVersionRejected() {
        assertThrows(.unsupportedPrecision(250), XCFBuilder(version: 9, width: 4, height: 4, precisionCode: 250).build())
    }

    func testCompressionZlib() throws {
        var b = XCFBuilder(version: 12, width: 4, height: 4)
        b.addImageProperty(type: 17, payload: [2])
        XCTAssertEqual(try XCFDocument(data: b.build()).compression, .zlib)
        var c = XCFBuilder(version: 12, width: 4, height: 4)
        c.addImageProperty(type: 17, payload: [3])
        assertThrows(.unsupportedCompression(3), c.build())
    }

    func testColormapWrongLength() throws {
        var b = XCFBuilder(version: 3, width: 4, height: 4, baseType: .indexed)
        b.addImageProperty(type: 1, payload: u32(2) + [1, 2, 3, 4, 5, 6], declaredLength: 2 + 4)
        b.addImageProperty(type: 17, payload: [2])
        let doc = try XCFDocument(data: b.build())
        XCTAssertEqual(doc.colormap, [SIMD3<UInt8>(1, 2, 3), SIMD3<UInt8>(4, 5, 6)])
        XCTAssertEqual(doc.compression, .zlib)
    }

    func testColormapTooLarge() {
        var b = XCFBuilder(version: 3, width: 4, height: 4, baseType: .indexed)
        b.addImageProperty(type: 1, payload: u32(1_000_000))
        XCTAssertThrowsError(try XCFDocument(data: b.build())) {
            guard case XCFError.corrupt = $0 else { return XCTFail("\($0)") }
        }
    }

    func testUnknownPropertySkipped() throws {
        var b = XCFBuilder(version: 12, width: 4, height: 4)
        b.addImageProperty(type: 999, payload: [1, 2, 3, 4, 5])
        b.addImageProperty(type: 17, payload: [0])
        XCTAssertEqual(try XCFDocument(data: b.build()).compression, .none)
    }

    func testUnknownPropertyHugeLengthIsTruncated() {
        var b = XCFBuilder(version: 12, width: 4, height: 4)
        b.addImageProperty(type: 999, payload: [1], declaredLength: 0xFFFF_FFF0)
        assertThrows(.truncated, b.build())
    }

    func testDuplicatePropertyLaterWins() throws {
        var b = XCFBuilder(version: 12, width: 4, height: 4)
        b.addImageProperty(type: 17, payload: [1])
        b.addImageProperty(type: 17, payload: [2])
        XCTAssertEqual(try XCFDocument(data: b.build()).compression, .zlib)
    }

    func testDimensionLimit() {
        XCTAssertThrowsError(try XCFDocument(data: XCFBuilder(version: 12, width: 300_000, height: 4).build())) {
            guard case XCFError.limitExceeded = $0 else { return XCTFail("\($0)") }
        }
    }

    func testZeroDimension() {
        XCTAssertThrowsError(try XCFDocument(data: XCFBuilder(version: 12, width: 0, height: 4).build())) {
            guard case XCFError.corrupt = $0 else { return XCTFail("\($0)") }
        }
    }

    func testLayerOffsetsRecordedForAllPointerSizes() throws {
        for v in [3, 11, 20] {
            var b = XCFBuilder(version: v, width: 70, height: 70, compression: v == 3 ? .none : .rle)
            let spec = LayerSpec(name: "L", width: 70, height: 70, type: 1,
                                 pixels: [UInt8](repeating: 7, count: 70 * 70 * 4), mask: [UInt8](repeating: 1, count: 70 * 70))
            b.addLayer(spec)
            b.addLayer(spec)
            let doc = try XCFDocument(data: b.build())
            XCTAssertEqual(doc.layerOffsets.count, 2, "v\(v)")
            XCTAssertLessThan(doc.layerOffsets[0], doc.layerOffsets[1])
        }
    }

    func testTooManyLayersRejected() {
        var b = XCFBuilder(version: 3, width: 1, height: 1)
        for _ in 0..<3 { b.addLayer(LayerSpec(name: "L", width: 1, height: 1, type: 1, pixels: [0, 0, 0, 0])) }
        XCTAssertThrowsError(try XCFDocument(data: b.build(), limits: Limits(maxLayers: 2))) {
            guard case XCFError.limitExceeded = $0 else { return XCTFail("\($0)") }
        }
    }

    func testTruncatedHeader() {
        let full = XCFBuilder(version: 12, width: 4, height: 4).build()
        for n in [9, 13, 20, full.count - 17] {
            XCTAssertThrowsError(try XCFDocument(data: full.prefix(n)), "prefix \(n)")
        }
    }

    private func str(_ s: String) -> [UInt8] {
        let count: UInt32 = UInt32(s.utf8.count + 1)
        let chars: [UInt8] = Array(s.utf8)
        return concat(u32(count), chars, [0])
    }

    func testUserUnitWrongLengthPre21() throws {
        var b = XCFBuilder(version: 20, width: 4, height: 4)
        let payload: [UInt8] = concat(u32(0x3F80_0000), u32(2), str("id"), str("sym"), str("abb"), str("single"), str("plural"))
        b.addImageProperty(type: 24, payload: payload, declaredLength: 3)
        b.addImageProperty(type: 17, payload: [2])
        XCTAssertEqual(try XCFDocument(data: b.build()).compression, .zlib)
    }

    func testUserUnitV21() throws {
        var b = XCFBuilder(version: 21, width: 4, height: 4)
        let payload: [UInt8] = concat(u32(0x3F80_0000), u32(2), str("name"), str("sym"), str("abb"))
        b.addImageProperty(type: 24, payload: payload, declaredLength: 100)
        b.addImageProperty(type: 17, payload: [2])
        XCTAssertEqual(try XCFDocument(data: b.build()).compression, .zlib)
    }

    func testPathsWrongLength() throws {
        var b = XCFBuilder(version: 12, width: 4, height: 4)
        let point: [UInt8] = concat(u32(0), u32(0x3F80_0000), u32(0x4000_0000))
        let path: [UInt8] = concat(str("p"), u32(0), [4], u32(1), u32(2), u32(3), u32(1), u32(0), point, point)
        let payload: [UInt8] = concat(u32(0), u32(1), path)
        b.addImageProperty(type: 23, payload: payload, declaredLength: 5)
        b.addImageProperty(type: 17, payload: [2])
        XCTAssertEqual(try XCFDocument(data: b.build()).compression, .zlib)
    }

    func testPathsHugeCountTruncated() {
        var b = XCFBuilder(version: 12, width: 4, height: 4)
        b.addImageProperty(type: 23, payload: u32(0) + u32(0xFFFF_FFFF))
        assertThrows(.truncated, b.build())
    }

    func testPathsBadVersionCorrupt() {
        var b = XCFBuilder(version: 12, width: 4, height: 4)
        let path: [UInt8] = concat(str("p"), u32(0), [4], u32(1), u32(0), u32(9))
        let payload: [UInt8] = concat(u32(0), u32(1), path)
        b.addImageProperty(type: 23, payload: payload)
        XCTAssertThrowsError(try XCFDocument(data: b.build())) {
            guard case XCFError.corrupt = $0 else { return XCTFail("\($0)") }
        }
    }

    func testBuilderZlibTilesAreValid() {
        var b = XCFBuilder(version: 12, width: 2, height: 2, compression: .zlib)
        b.addLayer(LayerSpec(name: "L", width: 2, height: 2, type: 1, pixels: [UInt8](repeating: 9, count: 16)))
        XCTAssertNoThrow(try XCFDocument(data: b.build()))
    }

    // Property-level tests

    private func parse(_ bytes: [UInt8], _ ctx: PropertyContext) throws -> [Property] {
        var r = ByteReader(data: Data(bytes), pointerSize: 4)
        return try PropertyList.parse(&r, context: ctx)
    }

    func testItemPathAndOffsets() throws {
        let item: [UInt8] = concat(u32(30), u32(8), u32(1), u32(2))
        let negFive: UInt32 = UInt32(bitPattern: -5)
        let off: [UInt8] = concat(u32(15), u32(8), u32(negFive), u32(9))
        let input: [UInt8] = concat(item, off, u32(29), u32(0), u32(0), u32(0))
        let props = try parse(input, .layer)
        guard case .itemPath(let p) = props[0], case .offsets(let x, let y) = props[1], case .groupItem = props[2] else {
            return XCTFail("\(props)")
        }
        XCTAssertEqual(p, [1, 2])
        XCTAssertEqual(x, -5)
        XCTAssertEqual(y, 9)
    }

    func testItemPathBadLength() {
        let badItem: [UInt8] = concat(u32(30), u32(6), [0, 0, 0, 1, 0, 0], u32(0), u32(0))
        XCTAssertThrowsError(try parse(badItem, .layer)) {
            guard case XCFError.corrupt = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try parse(u32(30) + u32(0x4000_0000), .layer)) {
            XCTAssertEqual($0 as? XCFError, .truncated)
        }
    }
}
