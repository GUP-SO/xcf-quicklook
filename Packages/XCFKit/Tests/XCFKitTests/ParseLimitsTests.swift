import XCTest
import Darwin
@testable import XCFKit

/// Parse-time work and memory must stay bounded by the file size: shared or overlapping structures
/// must not let a small file make the parser repeat work, and the deadline applies while parsing.
final class ParseLimitsTests: XCTestCase {
    private func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }

    private func ptr(_ v: Int, _ size: Int) -> [UInt8] {
        size == 8 ? be32(UInt32(v >> 32)) + be32(UInt32(v & 0xFFFF_FFFF)) : be32(UInt32(v))
    }

    private func prop(_ type: UInt32, _ payload: [UInt8] = []) -> [UInt8] {
        be32(type) + be32(UInt32(payload.count)) + payload
    }

    private func string(_ bytes: [UInt8]) -> [UInt8] {
        let count: UInt32 = UInt32(bytes.count + 1)
        return concat(be32(count), bytes, [0])
    }

    /// RGB image header with RLE compression, ending after the image property list.
    private func header(version: Int, width: Int = 64, height: Int = 64) -> [UInt8] {
        var b: [UInt8] = concat(Array("gimp xcf ".utf8), Array(String(format: "v%03d", version).utf8), [0])
        b += concat(be32(UInt32(width)), be32(UInt32(height)), be32(0))
        if version >= 4 { b += be32(150) }
        return b + prop(17, [1]) + prop(0)
    }

    /// `count` layer pointers that all refer to one layer record (built for the pointer size).
    private func sharedLayers(version: Int, count: Int, record: (Int) -> [UInt8]) -> Data {
        let ps = version >= 11 ? 8 : 4
        let hdr = header(version: version)
        let at = hdr.count + (count + 2) * ps  // layer pointers, layer terminator, channel terminator
        let ptrs: [UInt8] = (0..<count).flatMap { _ in ptr(at, ps) }
        return Data(concat(hdr, ptrs, ptr(0, ps), ptr(0, ps), record(ps)))
    }

    /// Lifetime peak resident size of this process.
    private func peakResidentBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let rc = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return rc == KERN_SUCCESS ? info.resident_size_max : 0
    }

    /// Parsing `data` throws `expected` within `seconds`, without raising the process's peak
    /// resident size by more than 64 MB (a coarse guard: the peak only ever grows).
    private func assertFailsFast(_ data: Data, limits: Limits = .default, _ expected: XCFError,
                                 seconds: Double = 1, file: StaticString = #filePath, line: UInt = #line) {
        let peakBefore = peakResidentBytes()
        let start = Date()
        XCTAssertThrowsError(try XCFDocument(data: data, limits: limits), file: file, line: line) {
            XCTAssertEqual($0 as? XCFError, expected, file: file, line: line)
        }
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, seconds, "parse took \(elapsed) s", file: file, line: line)
        let growth = peakResidentBytes() &- peakBefore
        XCTAssertLessThan(growth, 64 << 20, "peak resident size grew by \(growth >> 20) MB", file: file, line: line)
    }

    // MARK: - Shared structure offsets

    func testSharedLayerOffsetsWithLongInvalidNameFailFast() {
        let data = sharedLayers(version: 3, count: 200) { ps in
            let name: [UInt8] = self.string([UInt8](repeating: 0xFF, count: 1_024))
            return concat(self.be32(1), self.be32(1), self.be32(1), name,
                          self.prop(8, self.be32(1)), self.prop(0), self.ptr(0, ps), self.ptr(0, ps))
        }
        assertFailsFast(data, .corrupt("shared structure"))
    }

    func testSharedLayerOffsetsWithManyUnknownPropertiesFailFast() {
        let data = sharedLayers(version: 3, count: 2_000) { ps in
            let unknown: [UInt8] = (0..<10_000).flatMap { _ in self.prop(99) }
            return concat(self.be32(1), self.be32(1), self.be32(1), self.string([]),
                          unknown, self.prop(0), self.ptr(0, ps), self.ptr(0, ps))
        }
        assertFailsFast(data, .corrupt("shared structure"))
    }

    func testSharedLayerOffsetsWithEffectPointerStormFailFast() {
        let data = sharedLayers(version: 22, count: 2_000) { ps in
            let storm: [UInt8] = (0..<10_000).flatMap { _ in self.ptr(64, ps) }
            return concat(self.be32(1), self.be32(1), self.be32(1), self.string([]), self.prop(0),
                          self.ptr(0, ps), self.ptr(0, ps), storm, self.ptr(0, ps))
        }
        assertFailsFast(data, .corrupt("shared structure"))
    }

    /// Two same-size layers with masks; returns the file and the offsets of both mask records.
    private func twoMaskedLayers() throws -> (raw: [UInt8], layers: [Int], masks: [Int]) {
        var b = XCFBuilder(version: 3, width: 8, height: 8)
        for name in ["a", "b"] {
            b.addLayer(LayerSpec(name: name, width: 8, height: 8, type: 1,
                                 pixels: [UInt8](repeating: 9, count: 8 * 8 * 4),
                                 mask: [UInt8](repeating: 200, count: 8 * 8)))
        }
        let raw = Array(b.build())
        let layers = try XCFDocument(data: Data(raw)).layerOffsets
        let pattern = be32(8) + be32(8) + string(Array("mask".utf8))
        let masks = (0...(raw.count - pattern.count)).filter { Array(raw[$0..<$0 + pattern.count]) == pattern }
        XCTAssertEqual(masks.count, 2)
        return (raw, layers, masks)
    }

    /// Replaces the only occurrence of pointer `old` after `from` with `new` (4-byte pointers).
    private func repoint(_ raw: inout [UInt8], from: Int, old: Int, new: Int) throws {
        let at = try XCTUnwrap((from..<(raw.count - 4)).first { Array(raw[$0..<$0 + 4]) == be32(UInt32(old)) })
        raw.replaceSubrange(at..<at + 4, with: be32(UInt32(new)))
    }

    func testSharedMaskOffsetRejected() throws {
        var (raw, layers, masks) = try twoMaskedLayers()
        try repoint(&raw, from: layers[1], old: masks[1], new: masks[0])
        assertFailsFast(Data(raw), .corrupt("shared structure"))
    }

    func testMaskAtLayerOffsetRejected() throws {
        var (raw, layers, masks) = try twoMaskedLayers()
        try repoint(&raw, from: layers[1], old: masks[1], new: layers[0])
        assertFailsFast(Data(raw), .corrupt("shared structure"))
    }

    func testSharedHierarchyOffsetRejected() throws {
        var (raw, layers, _) = try twoMaskedLayers()
        let hierarchy = be32(8) + be32(8) + be32(4)
        let h = (0...(raw.count - 12)).filter { Array(raw[$0..<$0 + 12]) == hierarchy }
        XCTAssertEqual(h.count, 2)
        try repoint(&raw, from: layers[1], old: h[1], new: h[0])
        assertFailsFast(Data(raw), .corrupt("shared structure"))
    }

    // MARK: - Parse work budget

    /// Layers at distinct but overlapping offsets: a run of `(type 1, length 0)` property headers
    /// reads, from any 8-aligned position, as a 1x0 RGBA layer with an empty name whose property list
    /// is the rest of the run. Without a document-wide budget each layer re-parses the run.
    func testOverlappingLayersExhaustParseWorkBudget() {
        let layerCount = 2_000, runLength = 10_000
        let hdr = header(version: 3)
        let start = hdr.count + (layerCount + 2) * 4
        let props: [UInt8] = (0..<runLength).flatMap { _ in self.prop(1) }
        let run: [UInt8] = concat(props, prop(0), ptr(0, 4), ptr(0, 4))
        let layerPtrs: [UInt8] = (0..<layerCount).flatMap { ptr(start + 8 * $0, 4) }
        let data = Data(concat(hdr, layerPtrs, ptr(0, 4), ptr(0, 4), run))
        assertFailsFast(data, .limitExceeded("parse work"))
    }

    func testSharedLevelExhaustsParseWorkBudget() throws {
        // Layer 0 has 100 tiles; 59 tiny layers keep their own hierarchy but are patched to its size
        // and to share its level (and so its tile pointer list).
        var b = XCFBuilder(version: 3, width: 6400, height: 1, baseType: .gray, compression: .none)
        b.addLayer(LayerSpec(name: "big", width: 6400, height: 1, type: 2, pixels: [UInt8](repeating: 1, count: 6400)))
        for i in 1..<60 { b.addLayer(LayerSpec(name: "l\(i)", width: 1, height: 1, type: 2, pixels: [1])) }
        var raw = Array(b.build())
        let offsets = try XCFDocument(data: Data(raw)).layerOffsets
        func find(_ pattern: [UInt8], after: Int) throws -> Int {
            try XCTUnwrap((after..<(raw.count - pattern.count)).first { Array(raw[$0..<$0 + pattern.count]) == pattern })
        }
        let bigHierarchy = try find(be32(6400) + be32(1) + be32(1), after: offsets[0])
        let bigLevel = Array(raw[(bigHierarchy + 12)..<(bigHierarchy + 16)])
        for i in 1..<60 {
            let h = try find(be32(1) + be32(1) + be32(1), after: offsets[i])
            raw.replaceSubrange(h..<h + 4, with: be32(6400))
            raw.replaceSubrange((h + 12)..<(h + 16), with: bigLevel)
            raw.replaceSubrange(offsets[i]..<offsets[i] + 4, with: be32(6400))
        }
        assertFailsFast(Data(raw), .limitExceeded("parse work"))
    }

    func testHonestLayerWithManyUnknownPropertiesParses() throws {
        var b = XCFBuilder(version: 12, width: 4, height: 4)
        var spec = LayerSpec(name: "weird", width: 4, height: 4, type: 1, pixels: [UInt8](repeating: 255, count: 64))
        spec.extraProperties = [(UInt32, [UInt8])](repeating: (99, []), count: 50_000)
        b.addLayer(spec)
        let doc = try XCFDocument(data: b.build(), limits: Limits(deadline: Date().addingTimeInterval(30)))
        XCTAssertEqual(doc.layers.map(\.name), ["weird"])
        XCTAssertNoThrow(try XCFRenderer(document: doc).renderPixels(maxPixelSize: 4))
    }

    // MARK: - Names

    func testLongLayerNamesKeepFirst256Bytes() throws {
        var b = XCFBuilder(version: 12, width: 4, height: 4)
        for name in [String(repeating: "a", count: 300), String(repeating: "é", count: 50_000), "short"] {
            b.addLayer(LayerSpec(name: name, width: 1, height: 1, type: 1, pixels: [0, 0, 0, 255]))
        }
        let names = try XCFDocument(data: b.build()).layers.map(\.name)
        XCTAssertEqual(names, [String(repeating: "a", count: 256), String(repeating: "é", count: 128), "short"])
    }

    // MARK: - Deadline

    func testPastDeadlineStopsParsing() {
        var b = XCFBuilder(version: 12, width: 4, height: 4)
        b.addLayer(LayerSpec(name: "a", width: 1, height: 1, type: 1, pixels: [0, 0, 0, 255]))
        XCTAssertThrowsError(try XCFDocument(data: b.build(), limits: Limits(deadline: .distantPast))) {
            XCTAssertEqual($0 as? XCFError, .limitExceeded("time"))
        }
        XCTAssertNoThrow(try XCFDocument(data: b.build(), limits: Limits(deadline: .distantFuture)))
    }
}
