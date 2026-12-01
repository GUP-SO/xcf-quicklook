import XCTest
@testable import XCFKit

/// Renders GIMP-generated fixtures at full size and compares them with GIMP's own projection.
final class FixtureTests: XCTestCase {
    private func url(_ name: String, _ ext: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures")
    }

    private func check(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        guard let xcf = url(name, "xcf"), let png = url(name, "png") else {
            // GIMP 3.2 cannot write zlib-compressed XCF, so that fixture may legitimately be absent.
            if name == "zlib" { throw XCTSkip("fixture zlib missing") }
            XCTFail("fixture \(name) missing", file: file, line: line)
            return
        }
        let doc = try XCFDocument(data: Data(contentsOf: xcf))
        let renderer = XCFRenderer(document: doc)
        let image = try renderer.renderPixels(maxPixelSize: max(doc.width, doc.height))
        XCTAssertEqual(image.width, doc.width, file: file, line: line)
        XCTAssertEqual(image.height, doc.height, file: file, line: line)
        let (mae, maxDelta) = ImageCompare.compare(image, referencePNG: png)
        print("FIXTURE \(name): mae=\(String(format: "%.4f", mae)) maxDelta=\(maxDelta)")
        if mae > 0.5 || maxDelta > 3 {
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("xcfkit-\(name).png")
            ImageCompare.writePNG(image, to: out)
            print("FIXTURE \(name): rendered image written to \(out.path)")
        }
        XCTAssertLessThanOrEqual(mae, 0.5, "\(name) MAE", file: file, line: line)
        XCTAssertLessThanOrEqual(maxDelta, 3, "\(name) maxDelta", file: file, line: line)
    }

    func testRGB8Opaque() throws { try check("rgb8-opaque") }
    func testRGB8TwoLayers() throws { try check("rgb8-two-layers") }
    func testRGB8Hidden() throws { try check("rgb8-hidden") }
    func testRGB8Mask() throws { try check("rgb8-mask") }
    func testRGB8MaskDisabled() throws { try check("rgb8-mask-disabled") }
    func testGray8() throws { try check("gray8") }
    func testIndexed() throws { try check("indexed") }
    func testZlib() throws { try check("zlib") }
    func testRGB16Linear() throws { try check("rgb16-linear") }
    func testRGB16Gamma() throws { try check("rgb16-gamma") }
    func testRGB32IntLinear() throws { try check("rgb32int-linear") }
    func testHalfLinear() throws { try check("half-linear") }
    func testFloatLinear() throws { try check("float-linear") }
    func testFloatGamma() throws { try check("float-gamma") }
    func testDoubleLinear() throws { try check("double-linear") }
    func testModeNormal() throws { try check("mode-normal") }
    func testModeNormalLegacy() throws { try check("mode-normal-legacy") }

    func testLargeRendersAtPreviewCap() throws {
        #if DEBUG
        // Unoptimized builds take ~40 s here (mostly tile decoding and pixel conversion); release takes
        // well under a second. Run with: swift test -c release -Xswiftc -enable-testing --filter testLarge
        throw XCTSkip("large.xcf render runs only in optimized builds")
        #else
        let xcf = try XCTUnwrap(url("large", "xcf"), "fixture large missing")
        let doc = try XCFDocument(data: Data(contentsOf: xcf))
        let start = Date()
        let image = try XCFRenderer(document: doc).render(maxPixelSize: 2048)
        print("LARGE render(maxPixelSize: 2048) took \(String(format: "%.3f", Date().timeIntervalSince(start))) s")
        XCTAssertEqual(image.width, 2048)
        XCTAssertEqual(image.height, 1638)
        #endif
    }
}
