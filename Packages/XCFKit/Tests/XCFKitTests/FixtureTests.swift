import XCTest
@testable import XCFKit

/// Renders GIMP-generated fixtures at full size and compares them with GIMP's own projection.
final class FixtureTests: XCTestCase {
    private func url(_ name: String, _ ext: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures")
    }

    private func check(_ name: String, maxMAE: Double = 0.5, maxDelta maxAllowed: Int = 3,
                       file: StaticString = #filePath, line: UInt = #line) throws {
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
        if mae > maxMAE || maxDelta > maxAllowed {
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("xcfkit-\(name).png")
            ImageCompare.writePNG(image, to: out)
            print("FIXTURE \(name): rendered image written to \(out.path)")
        }
        XCTAssertLessThanOrEqual(mae, maxMAE, "\(name) MAE", file: file, line: line)
        XCTAssertLessThanOrEqual(maxDelta, maxAllowed, "\(name) maxDelta", file: file, line: line)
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

    // MARK: - Blend modes (GIMP 3.2 stores composite mode/space and blend space for every layer)

    private func checkMode(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        try check(name, maxMAE: 2.0, maxDelta: 16, file: file, line: line)
    }

    func testModeMultiply() throws { try checkMode("mode-multiply") }
    func testModeMultiplyLegacy() throws { try checkMode("mode-multiply-legacy") }
    func testModeMultiply60() throws { try checkMode("mode-multiply-60") }
    func testModeScreen() throws { try checkMode("mode-screen") }
    func testModeScreenLegacy() throws { try checkMode("mode-screen-legacy") }
    func testModeOverlay() throws { try checkMode("mode-overlay") }
    /// GIMP writes legacy Overlay as mode 19 (legacy Soft light), so this is a soft-light fixture.
    func testModeOverlayLegacy() throws { try checkMode("mode-overlay-legacy") }
    func testModeSoftLight() throws { try checkMode("mode-softlight") }
    func testModeSoftLightLegacy() throws { try checkMode("mode-softlight-legacy") }
    func testModeHardLight() throws { try checkMode("mode-hardlight") }
    func testModeHardLightLegacy() throws { try checkMode("mode-hardlight-legacy") }
    func testModeDarken() throws { try checkMode("mode-darken") }
    func testModeDarkenLegacy() throws { try checkMode("mode-darken-legacy") }
    func testModeLighten() throws { try checkMode("mode-lighten") }
    func testModeLightenLegacy() throws { try checkMode("mode-lighten-legacy") }
    func testModeAddition() throws { try checkMode("mode-addition") }
    func testModeAdditionLegacy() throws { try checkMode("mode-addition-legacy") }
    func testModeSubtract() throws { try checkMode("mode-subtract") }
    func testModeSubtractLegacy() throws { try checkMode("mode-subtract-legacy") }
    func testModeDifference() throws { try checkMode("mode-difference") }
    func testModeDifferenceLegacy() throws { try checkMode("mode-difference-legacy") }

    // MARK: - Groups

    func testGroupBasic() throws { try checkMode("group-basic") }
    func testGroupNested() throws { try checkMode("group-nested") }
    func testGroupMask() throws { try checkMode("group-mask") }
    func testGroupBottomMultiply() throws { try checkMode("group-bottom-multiply") }
    /// Pass-through renders as a Normal isolated group (a documented approximation), so it is only
    /// required to be close.
    func testGroupPassthrough() throws { try check("group-passthrough", maxMAE: 6.0, maxDelta: 64) }

    /// Hue (LCH) is not implemented and falls back to Normal; only checked to render.
    func testModeUnsupportedRenders() throws {
        let xcf = try XCTUnwrap(url("mode-unsupported", "xcf"), "fixture mode-unsupported missing")
        let doc = try XCFDocument(data: Data(contentsOf: xcf))
        let image = try XCFRenderer(document: doc).renderPixels(maxPixelSize: max(doc.width, doc.height))
        XCTAssertEqual(image.width, doc.width)
        XCTAssertEqual(image.height, doc.height)
    }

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
