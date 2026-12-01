import XCTest
import CoreGraphics
@testable import XCFKit

final class RendererTests: XCTestCase {
    private func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]
    }

    /// RGBA layer filled with one 8-bit colour.
    private func solid(_ name: String, w: Int, h: Int, _ rgba: [UInt8]) -> LayerSpec {
        LayerSpec(name: name, width: w, height: h, type: 1,
                  pixels: (0..<(w * h)).flatMap { _ in rgba })
    }

    private func document(_ w: Int, _ h: Int, _ specs: [LayerSpec]) throws -> XCFDocument {
        var b = XCFBuilder(version: 12, width: w, height: h)
        for s in specs { b.addLayer(s) }
        return try XCFDocument(data: b.build())
    }

    private func render(_ w: Int, _ h: Int, _ specs: [LayerSpec], max: Int = 1024) throws -> RenderedImage {
        try XCFRenderer(document: document(w, h, specs)).renderPixels(maxPixelSize: max)
    }

    private func assertPixel(_ p: SIMD4<Float>, _ e: SIMD4<Float>, accuracy: Float = 0.002,
                             file: StaticString = #filePath, line: UInt = #line) {
        for i in 0..<4 {
            XCTAssertEqual(p[i], e[i], accuracy: accuracy, "component \(i) of \(p)", file: file, line: line)
        }
    }

    private let red = SIMD4<Float>(1, 0, 0, 1)
    private let white = SIMD4<Float>(1, 1, 1, 1)
    private let black = SIMD4<Float>(0, 0, 0, 1)

    // MARK: - Target size

    func testTargetSize() throws {
        func size(_ w: Int, _ h: Int, _ m: Int) throws -> (Int, Int) {
            let r = XCFRenderer(document: try document(w, h, []))
            let s = r.targetSize(maxPixelSize: m)
            return (s.width, s.height)
        }
        XCTAssertTrue(try size(4000, 2000, 1024) == (1024, 512))
        XCTAssertTrue(try size(100, 50, 1024) == (100, 50))
        XCTAssertTrue(try size(20000, 3, 256) == (256, 1))
    }

    func testWorkingBytesShrink() throws {
        func size(_ specs: [LayerSpec], budget: Int, depth: Int) throws -> (Int, Int) {
            let r = XCFRenderer(document: try document(1000, 1000, specs), limits: Limits(maxWorkingBytes: budget))
            let s = r.targetSize(maxPixelSize: 1000)
            XCTAssertLessThanOrEqual((2 + depth) * s.width * s.height * 16, budget)
            // One fewer ×0.75 step would not have fitted.
            let prev = Int((Double(s.width) / 0.75).rounded())
            XCTAssertGreaterThan((2 + depth) * prev * prev * 16, budget)
            return (s.width, s.height)
        }
        // 1000 × 0.75^7 = 133.48 -> 133; 0.75^6 gives 178, whose 2*178*178*16 = 1_013_888 does not fit.
        XCTAssertTrue(try size([], budget: 1_000_000, depth: 0) == (133, 133))
        // One group level needs one more canvas buffer.
        var group = solid("g", w: 1, h: 1, [0, 0, 0, 0])
        group.extraProperties.append((29, []))
        var child = solid("c", w: 1, h: 1, [0, 0, 0, 255])
        child.extraProperties.append((30, be32(0) + be32(0)))
        XCTAssertTrue(try size([], budget: 1_500_000, depth: 0) == (178, 178))
        XCTAssertTrue(try size([group, child], budget: 1_500_000, depth: 1) == (133, 133))
    }

    // MARK: - Layer selection and placement

    func testHiddenLayerIgnored() throws {
        var green = solid("green", w: 2, h: 1, [0, 255, 0, 255])
        green.visible = false
        let img = try render(2, 1, [green, solid("bg", w: 2, h: 1, [255, 0, 0, 255])])
        XCTAssertEqual(img.width, 2)
        XCTAssertEqual(img.height, 1)
        assertPixel(img.pixels[0], red)
        assertPixel(img.pixels[1], red)
    }

    func testOpacity() throws {
        var top = solid("top", w: 1, h: 1, [0, 0, 0, 255])
        top.opacity = 128
        let img = try render(1, 1, [top, solid("bg", w: 1, h: 1, [255, 255, 255, 255])])
        // Legacy Normal without composite properties composites in perceptual space.
        let expected: Float = 1 - 128.0 / 255.0
        XCTAssertEqual(img.pixels[0].x, expected, accuracy: 0.01)
        XCTAssertEqual(img.pixels[0].x, 0.498, accuracy: 0.01)
        XCTAssertEqual(img.pixels[0].w, 1, accuracy: 0.0001)
    }

    func testOpacityLinearCompositeSpace() throws {
        var top = solid("top", w: 1, h: 1, [0, 0, 0, 255])
        top.opacity = 128
        top.mode = 28
        top.extraProperties.append((36, be32(UInt32(bitPattern: -1))))  // composite space: auto (linear)
        let img = try render(1, 1, [top, solid("bg", w: 1, h: 1, [255, 255, 255, 255])])
        let expected = linearToSrgb(1 - 128.0 / 255.0)
        XCTAssertEqual(img.pixels[0].x, expected, accuracy: 0.002)
    }

    func testOffsetsClip() throws {
        var top = solid("top", w: 2, h: 1, [0, 255, 0, 255])
        top.offset = (-1, 0)
        let img = try render(2, 1, [top, solid("bg", w: 2, h: 1, [255, 0, 0, 255])])
        assertPixel(img.pixels[0], SIMD4(0, 1, 0, 1))
        assertPixel(img.pixels[1], red)
    }

    func testOffCanvasAndZeroSizeLayersSkipped() throws {
        var far = solid("far", w: 2, h: 2, [0, 255, 0, 255])
        far.offset = (500, 500)
        let empty = LayerSpec(name: "empty", width: 0, height: 5, type: 1, pixels: [])
        let img = try render(2, 1, [far, empty, solid("bg", w: 2, h: 1, [255, 0, 0, 255])])
        assertPixel(img.pixels[0], red)
        assertPixel(img.pixels[1], red)
    }

    func testNoVisibleLayersTransparent() throws {
        var a = solid("a", w: 2, h: 2, [255, 0, 0, 255])
        a.visible = false
        var b = solid("b", w: 2, h: 2, [0, 0, 255, 255])
        b.visible = false
        for img in [try render(2, 2, [a, b]), try render(2, 2, [])] {
            XCTAssertEqual(img.pixels.count, 4)
            XCTAssertTrue(img.pixels.allSatisfy { $0.w == 0 })
        }
    }

    // MARK: - Masks

    func testMaskApplied() throws {
        var top = solid("top", w: 2, h: 1, [0, 0, 0, 255])
        top.mask = [0, 255]
        let img = try render(2, 1, [top, solid("bg", w: 2, h: 1, [255, 255, 255, 255])])
        assertPixel(img.pixels[0], white)
        assertPixel(img.pixels[1], black)
    }

    func testMaskDisabled() throws {
        var top = solid("top", w: 2, h: 1, [0, 0, 0, 255])
        top.mask = [0, 255]
        top.extraProperties.append((11, be32(0)))
        XCTAssertFalse(try document(2, 1, [top]).layers[0].applyMask)
        let img = try render(2, 1, [top, solid("bg", w: 2, h: 1, [255, 255, 255, 255])])
        assertPixel(img.pixels[0], black)
        assertPixel(img.pixels[1], black)
    }

    // MARK: - Downsampling

    func testDownsampleAverage() throws {
        let layer = LayerSpec(name: "l", width: 2, height: 2, type: 1,
                              pixels: [255, 255, 255, 255, 0, 0, 0, 255, 0, 0, 0, 0, 0, 0, 0, 0])
        let img = try render(2, 2, [layer], max: 1)
        XCTAssertEqual(img.width, 1)
        XCTAssertEqual(img.height, 1)
        // Premultiplied average: alpha (1+1+0+0)/4, colour (1+0)/2 in linear light.
        let c = linearToSrgb(0.5)
        assertPixel(img.pixels[0], SIMD4(c, c, c, 0.5))
    }

    func testDownsamplePartialCoverage() throws {
        // A 1x1 opaque layer covering one of the four canvas pixels behind one target pixel.
        let img = try render(2, 2, [solid("l", w: 1, h: 1, [255, 255, 255, 255])], max: 1)
        assertPixel(img.pixels[0], SIMD4(1, 1, 1, 0.25))
    }

    // MARK: - Groups

    func testGroupChildrenCompositedWithGroupOpacity() throws {
        // Group pixels (green) must not be used; only the child (black) at group opacity.
        var group = solid("g", w: 1, h: 1, [0, 255, 0, 255])
        group.extraProperties.append((29, []))
        group.opacity = 128
        var child = solid("c", w: 1, h: 1, [0, 0, 0, 255])
        child.extraProperties.append((30, be32(0) + be32(0)))
        let bg = solid("bg", w: 1, h: 1, [255, 255, 255, 255])
        let doc = try document(1, 1, [group, child, bg])
        XCTAssertEqual(doc.layers.count, 2)
        XCTAssertEqual(doc.layers[0].children.count, 1)
        let img = try XCFRenderer(document: doc).renderPixels(maxPixelSize: 16)
        assertPixel(img.pixels[0], SIMD4(0.498, 0.498, 0.498, 1), accuracy: 0.01)
    }

    func testHiddenGroupSkipsChildren() throws {
        var group = solid("g", w: 1, h: 1, [0, 255, 0, 255])
        group.extraProperties.append((29, []))
        group.visible = false
        var child = solid("c", w: 1, h: 1, [0, 0, 0, 255])
        child.extraProperties.append((30, be32(0) + be32(0)))
        let img = try render(1, 1, [group, child, solid("bg", w: 1, h: 1, [255, 0, 0, 255])])
        assertPixel(img.pixels[0], red)
    }

    // MARK: - Robustness

    func testNonFiniteValuesSanitized() throws {
        func f(_ v: Float) -> [UInt8] { be32(v.bitPattern) }
        var b = XCFBuilder(version: 12, width: 3, height: 1, precisionCode: 600)  // float linear
        b.addLayer(LayerSpec(name: "l", width: 3, height: 1, type: 1,
                             pixels: f(.infinity) + f(0.5) + f(-.infinity) + f(1)
                                 + f(.nan) + f(2) + f(-1) + f(.infinity)
                                 + f(1) + f(1) + f(1) + f(.nan)))
        let img = try XCFRenderer(document: XCFDocument(data: b.build())).renderPixels(maxPixelSize: 16)
        assertPixel(img.pixels[0], SIMD4(0, linearToSrgb(0.5), 0, 1))
        assertPixel(img.pixels[1], SIMD4(0, 1, 0, 1))
        XCTAssertEqual(img.pixels[2].w, 0)
        for p in img.pixels { XCTAssertTrue([p.x, p.y, p.z, p.w].allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 }) }
    }

    func testTileDecodeErrorPropagates() throws {
        var b = XCFBuilder(version: 12, width: 4, height: 4)
        b.addLayer(solid("l", w: 4, h: 4, [10, 20, 30, 255]))
        let data = b.build()
        let doc = try XCFDocument(data: data.prefix(data.count - 3))
        XCTAssertThrowsError(try XCFRenderer(document: doc).renderPixels(maxPixelSize: 16))
    }

    // MARK: - CGImage

    func testRenderCGImageFormat() throws {
        var top = solid("top", w: 2, h: 1, [255, 0, 0, 255])
        top.mask = [255, 0]
        let doc = try document(2, 1, [top])
        let image = try XCFRenderer(document: doc).render(maxPixelSize: 64)
        XCTAssertEqual(image.width, 2)
        XCTAssertEqual(image.height, 1)
        XCTAssertEqual(image.bitsPerComponent, 8)
        XCTAssertEqual(image.bitsPerPixel, 32)
        XCTAssertEqual(image.alphaInfo, .premultipliedLast)
        XCTAssertEqual(image.colorSpace?.name, CGColorSpace.sRGB)
        let bytes = try XCTUnwrap(image.dataProvider?.data as Data?)
        XCTAssertEqual(Array(bytes.prefix(8)), [255, 0, 0, 255, 0, 0, 0, 0])
    }
}
