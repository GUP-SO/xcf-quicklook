import XCTest
@testable import XCFKit

final class LayerTreeTests: XCTestCase {
    private func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }

    private func spec(_ name: String, w: Int = 4, h: Int = 4, type: Int = 1, path: [UInt32]? = nil,
                      group: Bool = false) -> LayerSpec {
        let comps = [3, 4, 1, 2, 1, 2][type]
        var s = LayerSpec(name: name, width: w, height: h, type: type,
                          pixels: [UInt8](repeating: 1, count: w * h * comps))
        if group { s.extraProperties.append((29, [])) }
        if let path { s.extraProperties.append((30, path.flatMap { be32($0) })) }
        return s
    }

    private func doc(_ specs: [LayerSpec], version: Int = 12, limits: Limits = .default) throws -> XCFDocument {
        var b = XCFBuilder(version: version, width: 200, height: 200)
        for s in specs { b.addLayer(s) }
        return try XCFDocument(data: b.build(), limits: limits)
    }

    func testSingleLayerProperties() throws {
        var s = LayerSpec(name: "bg", width: 10, height: 8, type: 1, pixels: [UInt8](repeating: 0, count: 320))
        s.offset = (-3, 4)
        s.opacity = 128
        s.mode = 28
        let l = try doc([s]).layers[0]
        XCTAssertEqual(l.name, "bg")
        XCTAssertEqual(l.width, 10)
        XCTAssertEqual(l.height, 8)
        XCTAssertEqual(l.x, -3)
        XCTAssertEqual(l.y, 4)
        XCTAssertEqual(l.opacity, 128.0 / 255.0, accuracy: 0.001)
        XCTAssertEqual(l.mode, 28)
        XCTAssertTrue(l.visible)
        XCTAssertTrue(l.hasAlpha)
        XCTAssertFalse(l.isGroup)
        XCTAssertEqual(l.hierarchy?.tileOffsets.count, 1)
        XCTAssertNil(l.mask)
    }

    func testFloatOpacityWins() throws {
        var s = spec("a")
        s.opacity = 128
        s.extraProperties.append((33, be32(Float(0.25).bitPattern)))
        XCTAssertEqual(try doc([s]).layers[0].opacity, 0.25, accuracy: 0.0001)
    }

    func testDefaultsWhenPropertiesMissing() throws {
        var s = spec("a")
        s.omitStandardProperties = true
        let l = try doc([s]).layers[0]
        XCTAssertTrue(l.visible)
        XCTAssertEqual(l.opacity, 1)
        XCTAssertEqual(l.x, 0)
        XCTAssertEqual(l.y, 0)
        XCTAssertEqual(l.mode, 0)
        XCTAssertTrue(l.applyMask)
        XCTAssertNil(l.compositeMode)
    }

    func testTileCount() throws {
        let d = try doc([spec("a", w: 150, h: 100)])
        let l = d.layers[0]
        XCTAssertEqual(l.hierarchy?.tileOffsets.count, 6)
        XCTAssertEqual(l.hierarchy?.bpp, 4)
        let h = try XCTUnwrap(l.hierarchy)
        XCTAssertEqual(h.tileDataEnd, min(d.data.count, try XCTUnwrap(h.tileOffsets.last) + 64 * 64 * h.bpp * 2))
    }

    func testMaskParsed() throws {
        var s = spec("a", w: 10, h: 9)
        s.mask = [UInt8](repeating: 5, count: 90)
        let l = try doc([s]).layers[0]
        XCTAssertEqual(l.mask?.width, l.width)
        XCTAssertEqual(l.mask?.height, l.height)
        XCTAssertEqual(l.mask?.hierarchy.bpp, 1)
        XCTAssertTrue(l.applyMask)
    }

    func testMaskDimensionMismatchCorrupt() throws {
        var s = spec("a", w: 10, h: 9)
        s.mask = [UInt8](repeating: 5, count: 90)
        var raw = Array(try buildRaw([s]))
        // Mask header is the second occurrence of (10, 9); patch its width.
        let pattern = be32(10) + be32(9)
        var hits: [Int] = []
        for i in 0..<(raw.count - 8) where Array(raw[i..<i + 8]) == pattern { hits.append(i) }
        XCTAssertGreaterThanOrEqual(hits.count, 3)
        // layer header, hierarchy (w,h,bpp), level, mask header, mask hierarchy..; the mask header is followed by the name "mask".
        let maskHeader = try XCTUnwrap(hits.first { raw[$0 + 8..<$0 + 12].elementsEqual(be32(5)) })
        raw.replaceSubrange(maskHeader..<maskHeader + 4, with: be32(11))
        XCTAssertThrowsError(try XCFDocument(data: Data(raw))) {
            guard case XCFError.corrupt = $0 else { return XCTFail("\($0)") }
        }
    }

    private func buildRaw(_ specs: [LayerSpec], version: Int = 12) throws -> Data {
        var b = XCFBuilder(version: version, width: 200, height: 200)
        for s in specs { b.addLayer(s) }
        return b.build()
    }

    func testGroupTree() throws {
        let d = try doc([
            spec("G", path: [0], group: true), spec("A", path: [0, 0]),
            spec("B", path: [0, 1]), spec("C", path: [1]),
        ])
        XCTAssertEqual(d.layers.map(\.name), ["G", "C"])
        XCTAssertTrue(d.layers[0].isGroup)
        XCTAssertEqual(d.layers[0].children.map(\.name), ["A", "B"])
        XCTAssertTrue(d.layers[1].children.isEmpty)
    }

    func testNestedGroups() throws {
        let d = try doc([
            spec("G", path: [0], group: true), spec("H", path: [0, 0], group: true),
            spec("X", path: [0, 0, 0]),
        ])
        XCTAssertEqual(d.layers.count, 1)
        XCTAssertEqual(d.layers[0].children[0].children.map(\.name), ["X"])
    }

    func testTopLevelGroupWithoutItemPath() throws {
        // GIMP omits the item path on top-level layers; children refer to the implicit position.
        let d = try doc([
            spec("G", group: true), spec("A", path: [0, 0]), spec("H", path: [0, 1], group: true),
            spec("B", path: [0, 1, 0]), spec("bg"),
        ])
        XCTAssertEqual(d.layers.map(\.name), ["G", "bg"])
        XCTAssertEqual(d.layers[0].children.map(\.name), ["A", "H"])
        XCTAssertEqual(d.layers[0].children[1].children.map(\.name), ["B"])
    }

    func testOrphanItemPathBecomesRoot() throws {
        let d = try doc([spec("G", path: [0], group: true), spec("O", path: [5, 0])])
        XCTAssertEqual(d.layers.map(\.name), ["G", "O"])
    }

    func testGroupDepthLimit() throws {
        XCTAssertNoThrow(try doc([spec("ok", path: [UInt32](repeating: 0, count: 64))]))
        XCTAssertThrowsError(try doc([spec("deep", path: [UInt32](repeating: 0, count: 65))])) {
            guard case XCFError.limitExceeded = $0 else { return XCTFail("\($0)") }
        }
    }

    func testLayerCountLimit() {
        XCTAssertThrowsError(try doc([spec("1"), spec("2"), spec("3")], limits: Limits(maxLayers: 2))) {
            guard case XCFError.limitExceeded = $0 else { return XCTFail("\($0)") }
        }
    }

    func testV20EffectListSkipped() throws {
        let d = try doc([spec("a"), spec("b")], version: 20)
        XCTAssertEqual(d.layers.map(\.name), ["a", "b"])
    }

    func testAllPointerSizesAndTypes() throws {
        for v in [3, 11, 20] {
            for t in 0..<6 {
                var b = XCFBuilder(version: v, width: 20, height: 20,
                                   baseType: [.rgb, .rgb, .gray, .gray, .indexed, .indexed][t],
                                   compression: .zlib)
                b.addLayer(spec("a", w: 70, h: 5, type: t))
                let l = try XCFDocument(data: b.build()).layers[0]
                XCTAssertEqual(l.hasAlpha, t % 2 == 1, "v\(v) t\(t)")
                XCTAssertEqual(l.hierarchy?.tileOffsets.count, 2)
            }
        }
    }

    func testSharedHierarchyAmplificationRejected() throws {
        // Layer 0 has 100 tiles; 59 tiny layers get their header size and hptr patched to share it.
        var b = XCFBuilder(version: 3, width: 6400, height: 1, baseType: .gray, compression: .none)
        b.addLayer(spec("big", w: 6400, h: 1, type: 2))
        for i in 1..<60 { b.addLayer(spec("l\(i)", w: 1, h: 1, type: 2)) }
        var raw = Array(b.build())
        let offsets = try XCFDocument(data: Data(raw)).layerOffsets
        func hierarchyOffset(_ layer: Int, _ pat: [UInt8]) throws -> Int {
            try XCTUnwrap((offsets[layer]..<raw.count - 12).first { Array(raw[$0..<$0 + 12]) == pat })
        }
        let shared = try hierarchyOffset(0, be32(6400) + be32(1) + be32(1))
        for i in 1..<60 {
            let h = try hierarchyOffset(i, be32(1) + be32(1) + be32(1))
            let at = try XCTUnwrap((offsets[i]..<raw.count - 4).first { Array(raw[$0..<$0 + 4]) == be32(UInt32(h)) })
            raw.replaceSubrange(at..<at + 4, with: be32(UInt32(shared)))
            raw.replaceSubrange(offsets[i]..<offsets[i] + 4, with: be32(6400))
        }
        XCTAssertThrowsError(try XCFDocument(data: Data(raw))) {
            XCTAssertEqual($0 as? XCFError, .limitExceeded("tile pointers"))
        }
    }

    func testZeroSizeLayerAccepted() throws {
        let l = try doc([spec("z", w: 0, h: 5)]).layers[0]
        XCTAssertEqual(l.hierarchy?.tileOffsets.count, 0)
    }

    func testLayerPointerPastEnd() throws {
        var b = XCFBuilder(version: 3, width: 4, height: 4)
        b.addLayer(spec("a"))
        var raw = Array(b.build())
        let off = try XCFDocument(data: Data(raw)).layerOffsets[0]
        let old = be32(UInt32(off))
        let at = try XCTUnwrap((0..<raw.count - 4).first { Array(raw[$0..<$0 + 4]) == old })
        raw.replaceSubrange(at..<at + 4, with: be32(UInt32(raw.count + 10)))
        XCTAssertThrowsError(try XCFDocument(data: Data(raw))) {
            guard case XCFError.invalidOffset = $0 else { return XCTFail("\($0)") }
        }
    }

    func testHierarchyBppMismatch() throws {
        var raw = Array(try buildRaw([spec("a", w: 9, h: 7)], version: 3))
        let pattern = be32(9) + be32(7) + be32(4)
        let at = try XCTUnwrap((0..<raw.count - 12).first { Array(raw[$0..<$0 + 12]) == pattern })
        raw[at + 11] = 3
        XCTAssertThrowsError(try XCFDocument(data: Data(raw))) {
            guard case XCFError.corrupt = $0 else { return XCTFail("\($0)") }
        }
    }

    func testLayerTypeMustMatchImageBase() {
        var b = XCFBuilder(version: 12, width: 4, height: 4, baseType: .gray)
        b.addLayer(spec("a", type: 1))
        XCTAssertThrowsError(try XCFDocument(data: b.build())) {
            guard case XCFError.corrupt = $0 else { return XCTFail("\($0)") }
        }
    }

    func testFloatingSelectionFlagged() throws {
        var s = spec("fs")
        s.extraProperties.append((5, be32(0) + be32(0)))  // pointer (v12 -> 8 bytes)
        XCTAssertTrue(try doc([s]).layers[0].isFloatingSelection)
    }

    private var fixtureURLs: [URL] {
        guard let dir = Bundle.module.resourceURL?.appendingPathComponent("Fixtures") else { return [] }
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.pathExtension == "xcf" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func fixture(_ name: String) throws -> XCFDocument {
        guard let url = fixtureURLs.first(where: { $0.lastPathComponent == "\(name).xcf" }) else {
            throw XCTSkip("fixture \(name) missing")
        }
        return try XCFDocument(data: Data(contentsOf: url))
    }

    func testFixturesParse() throws {
        let urls = fixtureURLs
        XCTAssertFalse(urls.isEmpty)
        for url in urls {
            XCTAssertNoThrow(try XCFDocument(data: Data(contentsOf: url)), url.lastPathComponent)
        }
    }

    func testRGB8TwoLayersFixture() throws {
        let d = try fixture("rgb8-two-layers")
        XCTAssertEqual(d.layers.count, 2)
        XCTAssertEqual(d.layers[0].x, -20)
        XCTAssertEqual(d.layers[0].y, 50)
    }

    func testGroupNestedFixture() throws {
        let d = try fixture("group-nested")
        func hasNestedGroup(_ ls: [XCFLayer], inGroup: Bool) -> Bool {
            for l in ls {
                if l.isGroup && inGroup { return true }
                if hasNestedGroup(l.children, inGroup: inGroup || l.isGroup) { return true }
            }
            return false
        }
        XCTAssertTrue(hasNestedGroup(d.layers, inGroup: false))
    }
}
