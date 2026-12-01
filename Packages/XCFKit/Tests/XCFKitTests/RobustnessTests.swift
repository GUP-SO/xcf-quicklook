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

    private func tryRender(_ data: Data) {
        let l = limits()
        _ = try? XCFRenderer(document: XCFDocument(data: data, limits: l), limits: l).renderPixels(maxPixelSize: 64)
    }

    func testTruncationNeverCrashes() throws {
        let files = try fixtureData()
        XCTAssertFalse(files.isEmpty)
        for (_, data) in files {
            for len in stride(from: 0, to: data.count, by: max(1, data.count / 200)) {
                tryRender(data.prefix(len))
            }
        }
    }

    func testMutationFuzz() throws {
        #if DEBUG
        let iterations = 1_000
        #else
        let iterations = 2_000
        #endif
        let files = try fixtureData()
        var rng = SplitMix64(seed: 0xC0FFEE)
        for _ in 0..<iterations {
            let original = files[Int.random(in: 0..<files.count, using: &rng)].data
            var bytes = [UInt8](original)
            let flips = Int.random(in: 1...8, using: &rng)
            for _ in 0..<flips {
                // Half the flips land in the first 600 bytes (header, properties, layer pointers).
                let limit = Bool.random(using: &rng) ? min(bytes.count, 600) : bytes.count
                bytes[Int.random(in: 0..<limit, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
            }
            tryRender(Data(bytes))
        }
    }

    func testHugeDeclaredDimensions() throws {
        var b = XCFBuilder(version: 12, width: 200_000, height: 200_000)
        b.addLayer(LayerSpec(name: "px", width: 1, height: 1, type: 1, pixels: [255, 0, 0, 255]))
        let doc = try XCFDocument(data: b.build())
        let start = Date()
        _ = try? XCFRenderer(document: doc).renderPixels(maxPixelSize: 256)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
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
        measure(metrics: [XCTMemoryMetric(), XCTClockMetric()]) {
            _ = try? XCFRenderer(document: doc).renderPixels(maxPixelSize: 512)
        }
        #endif
    }
}
