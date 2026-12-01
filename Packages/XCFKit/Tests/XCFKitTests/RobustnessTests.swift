import XCTest
@testable import XCFKit

/// Deterministic generator so fuzz failures reproduce.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Untrusted-input hardening: truncated and mutated files must throw or render, never trap.
final class RobustnessTests: XCTestCase {
    private func fixtureData(includeLarge: Bool = false) throws -> [(name: String, data: Data)] {
        let dir = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        return try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "xcf" && (includeLarge || $0.deletingPathExtension().lastPathComponent != "large") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { ($0.deletingPathExtension().lastPathComponent, try Data(contentsOf: $0)) }
    }

    private func limits() -> Limits { Limits(deadline: Date().addingTimeInterval(10)) }

    private enum Outcome { case parseFailed, renderThrew, rendered }

    private struct Tally {
        var parseFailed = 0, renderThrew = 0, rendered = 0
        var total: Int { parseFailed + renderThrew + rendered }
        var renderedFraction: Double { total == 0 ? 0 : Double(rendered) / Double(total) }
        mutating func add(_ o: Outcome) {
            switch o {
            case .parseFailed: parseFailed += 1
            case .renderThrew: renderThrew += 1
            case .rendered: rendered += 1
            }
        }
        func describe(_ label: String) -> String {
            "ROBUSTNESS \(label): total=\(total) parseFailed=\(parseFailed) renderThrew=\(renderThrew) rendered=\(rendered) (\(String(format: "%.1f", renderedFraction * 100))% rendered)"
        }
    }

    private func attempt(_ data: Data) -> Outcome {
        let l = limits()
        guard let doc = try? XCFDocument(data: data, limits: l) else { return .parseFailed }
        guard (try? XCFRenderer(document: doc, limits: l).renderPixels(maxPixelSize: 64)) != nil else {
            return .renderThrew
        }
        return .rendered
    }

    // MARK: - Structural field map

    /// A mutable field: byte offset and width (4, or 8 for XCF 11+ pointers).
    private struct Field { let offset: Int; let size: Int; let isPointer: Bool }

    /// Walks the unmutated file and lists the offsets of structural words: image header, property
    /// list headers and payload words, layer pointer list, layer/mask/hierarchy/level headers and
    /// every tile pointer. Bounds-checked; stops quietly if the walk leaves the file.
    private func structuralFields(of data: Data, version: Int, layerOffsets: [Int]) -> [Field] {
        let bytes = [UInt8](data)
        let ptr = version >= 11 ? 8 : 4
        var fields: [Field] = []
        func u32(_ o: Int) -> Int? {
            guard o >= 0, o + 4 <= bytes.count else { return nil }
            return bytes[o..<(o + 4)].reduce(0) { $0 << 8 | Int($1) }
        }
        func word(_ o: Int) -> Int? { u32(o).map { _ in o } }
        func addWord(_ o: Int) { if word(o) != nil { fields.append(Field(offset: o, size: 4, isPointer: false)) } }
        func addPtr(_ o: Int) -> Int? {
            guard o >= 0, o + ptr <= bytes.count else { return nil }
            fields.append(Field(offset: o, size: ptr, isPointer: true))
            return bytes[o..<(o + ptr)].reduce(0) { $0 << 8 | Int($1) }
        }
        func properties(_ start: Int) -> Int? {
            var o = start
            for _ in 0..<512 {
                guard let type = u32(o), let len = u32(o + 4) else { return nil }
                addWord(o); addWord(o + 4)
                if type == 0 { return o + 8 }
                var q = o + 8
                while q < o + 8 + len && q + 4 <= bytes.count { addWord(q); q += 4 }
                o += 8 + len
            }
            return nil
        }
        func hierarchy(_ at: Int) {
            for i in 0..<3 { addWord(at + 4 * i) }
            guard let level = addPtr(at + 12) else { return }
            addWord(level); addWord(level + 4)
            var o = level + 8
            for _ in 0..<4096 {
                guard let t = addPtr(o), t != 0 else { return }
                o += ptr
            }
        }
        for i in 0..<4 { addWord(14 + 4 * i) }  // width, height, base type, precision
        var o = properties(version >= 4 ? 30 : 26) ?? bytes.count
        for _ in 0..<512 {  // layer pointer list
            guard let p = addPtr(o), p != 0 else { break }
            o += ptr
        }
        for l in layerOffsets {
            for i in 0..<3 { addWord(l + 4 * i) }
            guard let nameLen = u32(l + 12) else { continue }
            addWord(l + 12)
            guard let afterProps = properties(l + 16 + nameLen) else { continue }
            guard let hptr = addPtr(afterProps), let mptr = addPtr(afterProps + ptr) else { continue }
            if hptr != 0 { hierarchy(hptr) }
            if mptr != 0 {
                addWord(mptr); addWord(mptr + 4)
                if let nl = u32(mptr + 8), let after = properties(mptr + 12 + nl), let mh = addPtr(after), mh != 0 {
                    hierarchy(mh)
                }
            }
        }
        return fields
    }

    private func mutate(_ original: [UInt8], fields: [Field], rng: inout SplitMix64) -> [UInt8] {
        var bytes = original
        let size = UInt64(original.count)
        func write(_ value: UInt64, at f: Field) {
            for i in 0..<f.size {
                let shift = UInt64(8 * (f.size - 1 - i))
                bytes[f.offset + i] = UInt8(truncatingIfNeeded: value >> shift)
            }
        }
        let structural = !fields.isEmpty && Int.random(in: 0..<100, using: &rng) < 60
        if structural {
            for _ in 0..<Int.random(in: 1...4, using: &rng) {
                let f = fields[Int.random(in: 0..<fields.count, using: &rng)]
                guard f.offset + f.size <= bytes.count else { continue }
                let old = bytes[f.offset..<(f.offset + f.size)].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                let value: UInt64
                switch Int.random(in: 0..<12, using: &rng) {
                case 0: value = 0
                case 1: value = 1
                case 2: value = 0x7FFF_FFFF
                case 3: value = 0x8000_0000
                case 4: value = 0xFFFF_FFFF
                case 5: value = size
                case 6: value = size &+ 1
                case 7: value = size &- 1
                case 8: value = old &+ 1
                case 9: value = old &- 1
                case 10: value = f.size == 8 ? UInt64.max : UInt64.random(in: 0...0xFFFF_FFFF, using: &rng)
                default: value = f.size == 8 ? 0x8000_0000_0000_0000 : UInt64.random(in: 0...255, using: &rng)
                }
                write(value, at: f)
            }
        }
        if !structural || Int.random(in: 0..<4, using: &rng) == 0 {
            for _ in 0..<Int.random(in: 1...8, using: &rng) {
                // Half the flips land in the first 600 bytes (header, properties, layer pointers).
                let limit = Bool.random(using: &rng) ? min(bytes.count, 600) : bytes.count
                bytes[Int.random(in: 0..<limit, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
            }
        }
        return bytes
    }

    func testUnmutatedFixturesRender() throws {
        for (name, data) in try fixtureData() {
            let l = limits()
            let doc = try XCFDocument(data: data, limits: l)
            XCTAssertNoThrow(try XCFRenderer(document: doc, limits: l).renderPixels(maxPixelSize: 64), name)
        }
    }

    func testTruncationNeverCrashes() throws {
        let files = try fixtureData()
        XCTAssertFalse(files.isEmpty)
        var tally = Tally()
        for (_, data) in files {
            var lengths = Set(stride(from: 0, to: data.count, by: max(1, data.count / 200)))
            lengths.formUnion(0..<min(1_000, data.count))  // every prefix of the header and first structures
            for len in lengths.sorted() {
                tally.add(attempt(data.prefix(len)))
            }
        }
        print(tally.describe("truncation"))
        XCTAssertGreaterThan(tally.total, 0)
    }

    func testMutationFuzz() throws {
        #if DEBUG
        let iterations = 1_000
        #else
        let iterations = 2_000
        #endif
        let files = try fixtureData()
        let maps = try files.map { f -> [Field] in
            let doc = try XCFDocument(data: f.data)
            return structuralFields(of: f.data, version: doc.version, layerOffsets: doc.layerOffsets)
        }
        XCTAssertTrue(maps.allSatisfy { !$0.isEmpty })
        var rng = SplitMix64(seed: 0xC0FFEE)
        var tally = Tally()
        for _ in 0..<iterations {
            let idx = Int.random(in: 0..<files.count, using: &rng)
            let bytes = mutate([UInt8](files[idx].data), fields: maps[idx], rng: &rng)
            tally.add(attempt(Data(bytes)))
        }
        print(tally.describe("mutation"))
        XCTAssertGreaterThanOrEqual(tally.renderedFraction, 0.2, "too few mutants reach rendering")
        XCTAssertGreaterThan(tally.parseFailed + tally.renderThrew, 0, "mutations never produce errors")
    }

    func testHugeDeclaredDimensions() throws {
        var b = XCFBuilder(version: 12, width: 200_000, height: 200_000)
        b.addLayer(LayerSpec(name: "px", width: 1, height: 1, type: 1, pixels: [255, 0, 0, 255]))
        let doc = try XCFDocument(data: b.build())
        XCTAssertEqual(doc.width, 200_000)
        XCTAssertEqual(doc.height, 200_000)
        let start = Date()
        let image = try XCFRenderer(document: doc).renderPixels(maxPixelSize: 256)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
        XCTAssertEqual(max(image.width, image.height), 256)
        XCTAssertGreaterThanOrEqual(min(image.width, image.height), 1)
    }

    func testLargeFixturePerformance() throws {
        #if DEBUG
        throw XCTSkip("large.xcf render runs only in optimized builds")
        #else
        let large = try XCTUnwrap(try fixtureData(includeLarge: true).first { $0.name == "large" })
        let doc = try XCFDocument(data: large.data)
        let start = Date()
        _ = try XCFRenderer(document: doc).renderPixels(maxPixelSize: 512)
        let elapsed = Date().timeIntervalSince(start)
        print("LARGE renderPixels(512) took \(String(format: "%.3f", elapsed)) s")
        XCTAssertLessThan(elapsed, 3.0)
        var failure: Error?
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTMemoryMetric(), XCTClockMetric()], options: options) {
            do { _ = try XCFRenderer(document: doc).renderPixels(maxPixelSize: 512) } catch { failure = error }
        }
        XCTAssertNil(failure)
        #endif
    }
}
