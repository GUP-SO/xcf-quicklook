import XCTest
import CoreGraphics
@testable import XCFKit

private extension LayerSpec {
    func withPath(_ path: [UInt32]) -> LayerSpec {
        var s = self
        s.extraProperties.append((30, path.flatMap { v in
            [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }))
        return s
    }
}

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

    func testHiddenGroupHidesChildren() throws {
        var group = solid("g", w: 1, h: 1, [0, 255, 0, 255])
        group.extraProperties.append((29, []))
        group.visible = false
        var child = solid("c", w: 1, h: 1, [0, 0, 0, 255])
        child.extraProperties.append((30, be32(0) + be32(0)))
        let img = try render(1, 1, [group, child, solid("bg", w: 1, h: 1, [255, 0, 0, 255])])
        assertPixel(img.pixels[0], red)
    }

    /// Group layer spec (its own pixels are ignored) with an optional item path.
    private func group(_ name: String, w: Int, h: Int, path: [UInt32] = []) -> LayerSpec {
        var g = solid(name, w: w, h: h, [0, 255, 0, 255])
        g.extraProperties.append((29, []))
        if !path.isEmpty { g.extraProperties.append((30, path.flatMap { be32($0) })) }
        return g
    }

    private func child(_ spec: LayerSpec, path: [UInt32]) -> LayerSpec {
        var c = spec
        c.extraProperties.append((30, path.flatMap { be32($0) }))
        return c
    }

    func testGroupOpacityAppliesOnce() throws {
        var g = group("g", w: 1, h: 1)
        g.opacity = 128
        let img = try render(1, 1, [g, child(solid("c", w: 1, h: 1, [0, 0, 0, 255]), path: [0, 0]),
                                    solid("bg", w: 1, h: 1, [255, 255, 255, 255])])
        // 0.5 mix of black over white in the (perceptual) composite space, not 0.25.
        XCTAssertEqual(img.pixels[0].x, 1 - 128.0 / 255.0, accuracy: 0.01)
        XCTAssertEqual(img.pixels[0].w, 1, accuracy: 0.0001)
    }

    func testGroupMask() throws {
        var g = group("g", w: 2, h: 1)
        g.mask = [0, 255]
        let img = try render(2, 1, [g, child(solid("c", w: 2, h: 1, [0, 0, 0, 255]), path: [0, 0]),
                                    solid("bg", w: 2, h: 1, [255, 255, 255, 255])])
        assertPixel(img.pixels[0], white)
        assertPixel(img.pixels[1], black)
    }

    func testGroupMaskDisabled() throws {
        var g = group("g", w: 2, h: 1)
        g.mask = [0, 255]
        g.extraProperties.append((11, be32(0)))
        let img = try render(2, 1, [g, child(solid("c", w: 2, h: 1, [0, 0, 0, 255]), path: [0, 0]),
                                    solid("bg", w: 2, h: 1, [255, 255, 255, 255])])
        assertPixel(img.pixels[0], black)
        assertPixel(img.pixels[1], black)
    }

    func testGroupMaskPositionedAtGroupOffsets() throws {
        // The mask covers the group's stored rectangle (x 1..<3); the child spans the whole canvas.
        // Outside the mask's area the group contributes nothing.
        var g = group("g", w: 2, h: 1)
        g.offset = (1, 0)
        g.mask = [255, 0]
        let img = try render(4, 1, [g, child(solid("c", w: 4, h: 1, [0, 0, 0, 255]), path: [0, 0]),
                                    solid("bg", w: 4, h: 1, [255, 255, 255, 255])])
        assertPixel(img.pixels[0], white)
        assertPixel(img.pixels[1], black)
        assertPixel(img.pixels[2], white)
        assertPixel(img.pixels[3], white)
    }

    func testGroupMaskDownsampled() throws {
        // Half of the canvas pixels behind the single target pixel are masked out.
        var g = group("g", w: 2, h: 2)
        g.mask = [0, 255, 255, 0]
        let img = try render(2, 2, [g, child(solid("c", w: 2, h: 2, [255, 255, 255, 255]), path: [0, 0])],
                             max: 1)
        assertPixel(img.pixels[0], SIMD4(1, 1, 1, 0.5))
    }

    func testGroupMaskTilesCountTowardsDecodedTiles() throws {
        var g = group("g", w: 2, h: 1)
        g.mask = [0, 255]
        let doc = try document(2, 1, [g, child(solid("c", w: 2, h: 1, [0, 0, 0, 255]), path: [0, 0])])
        XCTAssertNoThrow(try XCFRenderer(document: doc, limits: Limits(maxDecodedTiles: 2)).renderPixels(maxPixelSize: 8))
        XCTAssertThrowsError(try XCFRenderer(document: doc, limits: Limits(maxDecodedTiles: 1)).renderPixels(maxPixelSize: 8)) {
            XCTAssertEqual($0 as? XCFError, .limitExceeded("decoded tiles"))
        }
    }

    func testNestedDepthRecursion() throws {
        var g1 = group("g1", w: 3, h: 1)
        g1.opacity = 128
        let g2 = group("g2", w: 3, h: 1, path: [0, 0])
        let g3 = group("g3", w: 3, h: 1, path: [0, 0, 0])
        var black = solid("black", w: 1, h: 1, [0, 0, 0, 255])
        black.offset = (1, 0)
        let doc = try document(3, 1, [g1, g2, g3, child(black, path: [0, 0, 0, 0]),
                                      solid("bg", w: 3, h: 1, [255, 255, 255, 255])])
        XCTAssertEqual(doc.layers[0].children[0].children[0].children.count, 1)
        let img = try XCFRenderer(document: doc).renderPixels(maxPixelSize: 16)
        assertPixel(img.pixels[0], white)
        XCTAssertEqual(img.pixels[1].x, 1 - 128.0 / 255.0, accuracy: 0.01)
        assertPixel(img.pixels[2], white)
    }

    func testGroupBottomChildDrawnAsNormal() throws {
        // The lowest visible child of a group ignores its mode, as in the root stack: a multiply child
        // at the bottom of a group is drawn as Normal into the group instead of clipping to nothing.
        var mult = solid("mult", w: 1, h: 1, [255, 0, 0, 255])
        mult.mode = 30
        let img = try render(1, 1, [group("g", w: 1, h: 1), child(mult, path: [0, 0]),
                                    solid("bg", w: 1, h: 1, [0, 0, 255, 255])])
        assertPixel(img.pixels[0], red)
    }

    func testClipToLayerWithoutPixelsClearsBackdrop() throws {
        // A visible clip-to-layer layer that lies off the canvas still makes the backdrop transparent.
        var off = solid("off", w: 1, h: 1, [0, 0, 0, 255])
        off.offset = (10, 10)
        off.mode = 28
        off.extraProperties.append((35, be32(3)))  // composite mode: clip to layer
        let img = try render(1, 1, [off, solid("bg", w: 1, h: 1, [255, 0, 0, 255])])
        XCTAssertEqual(img.pixels[0].w, 0)
    }

    // MARK: - Pass-through groups

    private func passThrough(_ name: String, w: Int, h: Int, path: [UInt32] = []) -> LayerSpec {
        var g = group(name, w: w, h: h, path: path)
        g.mode = 61
        return g
    }

    private func screen(_ rgba: [UInt8], path: [UInt32]) -> LayerSpec {
        var s = solid("screen", w: 1, h: 1, rgba)
        s.mode = 31
        return path.isEmpty ? s : child(s, path: path)
    }

    func testPassThroughInlinesChildren() throws {
        // Screen over the backdrop below the group, exactly as if the child sat in the parent stack.
        let bg = solid("bg", w: 1, h: 1, [0, 0, 255, 255])
        let inlined = try render(1, 1, [passThrough("pt", w: 1, h: 1), screen([255, 0, 0, 255], path: [0, 0]), bg])
        let direct = try render(1, 1, [screen([255, 0, 0, 255], path: []), bg])
        assertPixel(inlined.pixels[0], SIMD4(1, 0, 1, 1))
        assertPixel(inlined.pixels[0], direct.pixels[0], accuracy: 0)
    }

    func testPassThroughNestedInlines() throws {
        let bg = solid("bg", w: 1, h: 1, [0, 0, 255, 255])
        let img = try render(1, 1, [passThrough("outer", w: 1, h: 1), passThrough("inner", w: 1, h: 1, path: [0, 0]),
                                    screen([255, 0, 0, 255], path: [0, 0, 0]), bg])
        assertPixel(img.pixels[0], SIMD4(1, 0, 1, 1))
    }

    func testPassThroughWithOpacityUsesIsolatedGroup() throws {
        // Below 100% the group is isolated: the Screen child is the group's lowest layer, drawn as Normal
        // red, and the group is mixed 50% over blue in linear light.
        var pt = passThrough("pt", w: 1, h: 1)
        pt.opacity = 128
        var normal = group("g", w: 1, h: 1)
        normal.opacity = 128
        normal.mode = 28  // Normal (non-legacy): linear composite space, like pass-through
        let bg = solid("bg", w: 1, h: 1, [0, 0, 255, 255])
        let img = try render(1, 1, [pt, screen([255, 0, 0, 255], path: [0, 0]), bg])
        let reference = try render(1, 1, [normal, solid("red", w: 1, h: 1, [255, 0, 0, 255]).withPath([0, 0]), bg])
        assertPixel(img.pixels[0], reference.pixels[0], accuracy: 0)
        XCTAssertEqual(img.pixels[0].x, linearToSrgb(128.0 / 255.0), accuracy: 0.002)
        XCTAssertEqual(img.pixels[0].z, linearToSrgb(1 - 128.0 / 255.0), accuracy: 0.002)
    }

    func testPassThroughWithMaskUsesIsolatedGroup() throws {
        var pt = passThrough("pt", w: 1, h: 1)
        pt.mask = [255]
        let img = try render(1, 1, [pt, screen([255, 0, 0, 255], path: [0, 0]), solid("bg", w: 1, h: 1, [0, 0, 255, 255])])
        assertPixel(img.pixels[0], red)
    }

    func testPassThroughLowestInRootStack() throws {
        // The group is the lowest element of the root stack, so its lowest visible child (Multiply green)
        // is the image's bottommost layer and drawn as Normal; the Screen child then screens onto it.
        var mult = child(solid("mult", w: 1, h: 1, [0, 255, 0, 255]), path: [0, 1])
        mult.mode = 30
        var hidden = child(solid("hidden", w: 1, h: 1, [0, 0, 255, 255]), path: [0, 2])
        hidden.visible = false
        let img = try render(1, 1, [passThrough("pt", w: 1, h: 1), screen([255, 0, 0, 255], path: [0, 0]), mult, hidden])
        assertPixel(img.pixels[0], SIMD4(1, 1, 0, 1))
    }

    func testLayerAboveEmptyPassThroughIsNotBottommost() throws {
        // A pass-through group with no visible children contributes nothing; the multiply layer above
        // it still multiplies onto the background below.
        var hidden = child(solid("hidden", w: 1, h: 1, [0, 0, 0, 255]), path: [1, 0])
        hidden.visible = false
        var mult = solid("mult", w: 1, h: 1, [255, 0, 0, 255])
        mult.mode = 30
        let img = try render(1, 1, [mult, passThrough("pt", w: 1, h: 1, path: [1]), hidden,
                                    solid("bg", w: 1, h: 1, [255, 255, 0, 255])])
        assertPixel(img.pixels[0], red)
    }

    // MARK: - Robustness

    func testNonFiniteValuesSanitized() throws {
        func f(_ v: Float) -> [UInt8] { be32(v.bitPattern) }
        let values: [Float] = [.infinity, 0.5, -.infinity, 1, .nan, 2, -1, .infinity, 1, 1, 1, .nan]
        var pixels: [UInt8] = []
        for v in values { pixels.append(contentsOf: f(v)) }
        var b = XCFBuilder(version: 12, width: 3, height: 1, precisionCode: 600)  // float linear
        b.addLayer(LayerSpec(name: "l", width: 3, height: 1, type: 1,
                             pixels: pixels))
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

    func testGroupBufferPlacedAtChildBounds() throws {
        // Nested groups whose children cover only part of the canvas must land at the right place.
        var outer = solid("outer", w: 1, h: 1, [0, 0, 0, 0])
        outer.extraProperties.append((29, []))
        var inner = solid("inner", w: 1, h: 1, [0, 0, 0, 0])
        inner.extraProperties.append((29, []))
        inner.extraProperties.append((30, be32(0) + be32(0)))
        var green = solid("green", w: 1, h: 1, [0, 255, 0, 255])
        green.offset = (2, 1)
        green.extraProperties.append((30, be32(0) + be32(0) + be32(0)))
        var blue = solid("blue", w: 2, h: 1, [0, 0, 255, 255])
        blue.offset = (3, 2)
        blue.extraProperties.append((30, be32(0) + be32(1)))
        let doc = try document(5, 3, [outer, inner, green, blue, solid("bg", w: 5, h: 3, [255, 0, 0, 255])])
        XCTAssertEqual(doc.layers[0].children.count, 2)
        let img = try XCFRenderer(document: doc).renderPixels(maxPixelSize: 64)
        for y in 0..<3 {
            for x in 0..<5 {
                let expected: SIMD4<Float>
                if (x, y) == (2, 1) { expected = SIMD4(0, 1, 0, 1) }
                else if y == 2, x >= 3 { expected = SIMD4(0, 0, 1, 1) }
                else { expected = red }
                assertPixel(img.pixels[y * 5 + x], expected)
            }
        }
    }

    /// Multi-tile masked layer at an offset, compared with a naive full-resolution reference that is
    /// box-averaged in premultiplied linear light with the same column/row mapping.
    func testDownsampleMultiTileMatchesNaiveReference() throws {
        let cw = 141, ch = 97, lw = 150, lh = 100, ox = -7, oy = 13
        var seed: UInt32 = 12345
        func next() -> UInt8 {
            seed = seed &* 1_103_515_245 &+ 12345
            return UInt8(truncatingIfNeeded: seed >> 16)
        }
        var px = [UInt8](repeating: 0, count: lw * lh * 4)
        for i in 0..<(lw * lh) {
            px[i * 4] = next(); px[i * 4 + 1] = next(); px[i * 4 + 2] = next()
            px[i * 4 + 3] = i % 7 == 0 ? 0 : next()
        }
        let mask = (0..<(lw * lh)).map { _ in next() }
        var spec = LayerSpec(name: "l", width: lw, height: lh, type: 1, pixels: px)
        spec.offset = (ox, oy)
        spec.mask = mask
        let renderer = XCFRenderer(document: try document(cw, ch, [spec]))
        XCTAssertEqual(renderer.document.layers[0].hierarchy?.tileOffsets.count, 6)

        for maxSize in [141, 97, 64, 33, 1] {
            let img = try renderer.renderPixels(maxPixelSize: maxSize)
            let tw = img.width, th = img.height
            let sx = Double(tw) / Double(cw), sy = Double(th) / Double(ch)
            var acc = [SIMD4<Double>](repeating: .zero, count: tw * th)
            var colCount = [Int](repeating: 0, count: tw), rowCount = [Int](repeating: 0, count: th)
            for cx in 0..<cw { colCount[Int(Double(cx) * sx)] += 1 }
            for cy in 0..<ch { rowCount[Int(Double(cy) * sy)] += 1 }
            for cy in 0..<ch {
                for cx in 0..<cw {
                    let lx = cx - ox, ly = cy - oy
                    guard lx >= 0, lx < lw, ly >= 0, ly < lh else { continue }
                    let i = ly * lw + lx
                    let a = Double(px[i * 4 + 3]) / 255 * Double(mask[i]) / 255
                    let rgb = (0..<3).map { Double(srgbToLinear(Float(px[i * 4 + $0]) / 255)) * a }
                    acc[Int(Double(cy) * sy) * tw + Int(Double(cx) * sx)] += SIMD4(rgb[0], rgb[1], rgb[2], a)
                }
            }
            for ty in 0..<th {
                for tx in 0..<tw {
                    let p = acc[ty * tw + tx] / Double(colCount[tx] * rowCount[ty])
                    let expected: SIMD4<Float> = p.w > 0
                        ? SIMD4(linearToSrgb(Float(min(1, p.x / p.w))), linearToSrgb(Float(min(1, p.y / p.w))),
                                linearToSrgb(Float(min(1, p.z / p.w))), Float(p.w))
                        : .zero
                    let got = img.pixels[ty * tw + tx]
                    // Colour is meaningless where alpha is (almost) zero.
                    let tol: Float = p.w > 0.01 ? 0.001 : 0.05
                    for c in 0..<3 where p.w > 0.001 {
                        XCTAssertEqual(got[c], expected[c], accuracy: tol, "max \(maxSize) (\(tx),\(ty)) c\(c)")
                    }
                    XCTAssertEqual(got.w, expected.w, accuracy: 0.0005, "max \(maxSize) (\(tx),\(ty)) alpha")
                }
            }
        }
    }

    // MARK: - Limits

    func testLimitsDefaults() {
        XCTAssertEqual(Limits.default.maxDecodedTiles, 1_000_000)
        XCTAssertNil(Limits.default.deadline)
        let l = Limits(maxDecodedTiles: 5, deadline: .distantFuture)
        XCTAssertEqual(l.maxDecodedTiles, 5)
        XCTAssertEqual(l.deadline, .distantFuture)
        XCTAssertEqual(l.maxWorkingBytes, 256 * 1024 * 1024)
    }

    func testMaxDecodedTiles() throws {
        let doc = try document(2, 1, [solid("a", w: 2, h: 1, [0, 255, 0, 255]), solid("b", w: 2, h: 1, [255, 0, 0, 255])])
        XCTAssertNoThrow(try XCFRenderer(document: doc, limits: Limits(maxDecodedTiles: 2)).renderPixels(maxPixelSize: 8))
        XCTAssertThrowsError(try XCFRenderer(document: doc, limits: Limits(maxDecodedTiles: 1)).renderPixels(maxPixelSize: 8)) {
            XCTAssertEqual($0 as? XCFError, .limitExceeded("decoded tiles"))
        }
    }

    func testMaskTilesCountTowardsDecodedTiles() throws {
        var top = solid("top", w: 2, h: 1, [0, 0, 0, 255])
        top.mask = [0, 255]
        let doc = try document(2, 1, [top])
        XCTAssertNoThrow(try XCFRenderer(document: doc, limits: Limits(maxDecodedTiles: 2)).renderPixels(maxPixelSize: 8))
        XCTAssertThrowsError(try XCFRenderer(document: doc, limits: Limits(maxDecodedTiles: 1)).renderPixels(maxPixelSize: 8)) {
            XCTAssertEqual($0 as? XCFError, .limitExceeded("decoded tiles"))
        }
    }

    func testOnlyTilesOverlappingCanvasDecoded() throws {
        // 300x130 layer = 5x3 tiles at (-250, -100): the 10x10 canvas shows layer x 250..<260
        // (tile columns 3 and 4) and y 100..<110 (tile row 1), so only 2 of 15 tiles are needed.
        var big = solid("big", w: 300, h: 130, [0, 0, 255, 255])
        big.offset = (-250, -100)
        let doc = try document(10, 10, [big])
        XCTAssertEqual(doc.layers[0].hierarchy?.tileOffsets.count, 15)
        let img = try XCFRenderer(document: doc, limits: Limits(maxDecodedTiles: 2)).renderPixels(maxPixelSize: 10)
        for p in img.pixels { assertPixel(p, SIMD4(0, 0, 1, 1)) }
        XCTAssertThrowsError(try XCFRenderer(document: doc, limits: Limits(maxDecodedTiles: 1)).renderPixels(maxPixelSize: 10))
    }

    func testDeadline() throws {
        let doc = try document(2, 1, [solid("a", w: 2, h: 1, [0, 255, 0, 255])])
        XCTAssertThrowsError(try XCFRenderer(document: doc, limits: Limits(deadline: .distantPast)).renderPixels(maxPixelSize: 8)) {
            XCTAssertEqual($0 as? XCFError, .limitExceeded("time"))
        }
        XCTAssertNoThrow(try XCFRenderer(document: doc, limits: Limits(deadline: .distantFuture)).renderPixels(maxPixelSize: 8))
    }

    func testDeadlineCheckedForLayersWithoutPixels() throws {
        // 10,000 off-canvas clip-to-layer layers decode no tiles but each clears the canvas (a full
        // render takes several seconds even in optimized builds, so the deadline always trips).
        var b = XCFBuilder(version: 3, width: 4096, height: 4096)
        var spec = solid("clip", w: 1, h: 1, [255, 0, 0, 255])
        spec.offset = (-100, -100)
        spec.extraProperties.append((35, be32(3)))
        for _ in 0..<10_000 { b.addLayer(spec) }
        let doc = try XCFDocument(data: b.build())
        let start = Date()
        XCTAssertThrowsError(try XCFRenderer(document: doc, limits: Limits(deadline: Date().addingTimeInterval(0.5)))
            .renderPixels(maxPixelSize: 2048)) {
            XCTAssertEqual($0 as? XCFError, .limitExceeded("time"))
        }
        // Generous margin for slow CI runners; a full render without the per-layer check takes far longer.
        XCTAssertLessThan(Date().timeIntervalSince(start), 3.0)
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

    // MARK: - QuickLook support

    func testImageFromURL() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "rgb8-two-layers", withExtension: "xcf", subdirectory: "Fixtures"))
        let image = try XCFQuickLook.image(contentsOf: url, maxPixelSize: 64)
        XCTAssertEqual(image.width, 64)
        XCTAssertEqual(image.height, 43)
    }

    func testPNGData() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "rgb8-two-layers", withExtension: "xcf", subdirectory: "Fixtures"))
        let image = try XCFQuickLook.image(contentsOf: url, maxPixelSize: 16)
        let data = try XCFQuickLook.pngData(image)
        XCTAssertEqual(Array(data.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
    }

    func testFileSizeLimit() throws {
        XCTAssertEqual(Limits.default.maxFileBytes, 2 << 30)
        XCTAssertEqual(Limits(maxFileBytes: 7).maxFileBytes, 7)
        let url = try XCTUnwrap(Bundle.module.url(forResource: "rgb8-two-layers", withExtension: "xcf", subdirectory: "Fixtures"))
        let size = try XCTUnwrap(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertThrowsError(try XCFQuickLook.image(contentsOf: url, maxPixelSize: 64, limits: Limits(maxFileBytes: size - 1))) {
            XCTAssertEqual($0 as? XCFError, .limitExceeded("file size"))
        }
        XCTAssertNoThrow(try XCFQuickLook.image(contentsOf: url, maxPixelSize: 64, limits: Limits(maxFileBytes: size)))
        let data = try Data(contentsOf: url)
        XCTAssertThrowsError(try XCFDocument(data: data, limits: Limits(maxFileBytes: size - 1))) {
            XCTAssertEqual($0 as? XCFError, .limitExceeded("file size"))
        }
    }

    func testFileSizePolicy() {
        let limits = Limits(maxFileBytes: 1 << 30)
        func check(_ size: Int, local: Bool?) -> XCFError? {
            do { try XCFQuickLook.checkFileSize(size, isLocal: local, limits: limits); return nil } catch {
                return error as? XCFError ?? .corrupt("\(error)")
            }
        }
        XCTAssertNil(check(1 << 30, local: true))
        XCTAssertEqual(check((1 << 30) + 1, local: true), .limitExceeded("file size"))
        // Files on volumes that may not be memory-mapped are read into memory: at most 256 MiB.
        XCTAssertNil(check(256 << 20, local: false))
        XCTAssertEqual(check((256 << 20) + 1, local: false), .limitExceeded("file size"))
        XCTAssertEqual(check((256 << 20) + 1, local: nil), .limitExceeded("file size"))
    }

    func testMissingFileThrows() {
        let url = URL(fileURLWithPath: "/nonexistent/definitely-missing.xcf")
        XCTAssertThrowsError(try XCFQuickLook.image(contentsOf: url, maxPixelSize: 64))
    }
}
