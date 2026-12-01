import XCTest
@testable import XCFKit

final class BlendModeTests: XCTestCase {
    private func layer(mode: UInt32, compositeMode: Int32? = nil, compositeSpace: Int32? = nil,
                       blendSpace: Int32? = nil) -> XCFLayer {
        XCFLayer(name: "l", width: 1, height: 1, hasAlpha: true, x: 0, y: 0, opacity: 1, visible: true,
                 mode: mode, compositeMode: compositeMode, compositeSpace: compositeSpace,
                 blendSpace: blendSpace, isGroup: false, isFloatingSelection: false, applyMask: true,
                 mask: nil, hierarchy: nil, children: [])
    }

    private func resolved(_ mode: UInt32, bottommost: Bool = false) -> ResolvedMode {
        resolveMode(layer: layer(mode: mode), isBottommost: bottommost)
    }

    // MARK: - Mode resolution

    func testModeMapping() {
        let table: [(BlendFunction, [UInt32])] = [
            (.normal, [0, 28, 1, 2, 29, 24, 61]),
            (.multiply, [3, 30]), (.screen, [4, 31]),
            (.softLight, [5, 19, 45]), (.overlay, [23]),
            (.difference, [6, 32]), (.addition, [7, 33]), (.subtract, [8, 34]),
            (.darken, [9, 35]), (.lighten, [10, 36]), (.hardLight, [18, 44]),
        ]
        for (f, modes) in table {
            for m in modes { XCTAssertEqual(resolved(m).blend, f, "mode \(m)") }
        }
        for m in UInt32(0)...22 { XCTAssertTrue(resolved(m).isLegacy, "mode \(m)") }
        for m in [UInt32(23), 28, 30, 45, 61] { XCTAssertFalse(resolved(m).isLegacy, "mode \(m)") }
    }

    func testStoredPropsWin() {
        let r = resolveMode(layer: layer(mode: 30, compositeMode: -2, compositeSpace: -1, blendSpace: -1),
                            isBottommost: false)
        XCTAssertEqual(r.composite, .clipToBackdrop)
        XCTAssertEqual(r.compositeSpace, .linear)
        XCTAssertEqual(r.blendSpace, .linear)
        // Values that differ from the mode's defaults must be taken from the file.
        let s = resolveMode(layer: layer(mode: 30, compositeMode: 3, compositeSpace: -4, blendSpace: 4),
                            isBottommost: false)
        XCTAssertEqual(s.composite, .clipToLayer)
        XCTAssertEqual(s.compositeSpace, .perceptual)
        XCTAssertEqual(s.blendSpace, .perceptual)
        XCTAssertEqual(resolveMode(layer: layer(mode: 0, compositeMode: -4), isBottommost: false).composite,
                       .intersection)
        XCTAssertEqual(resolveMode(layer: layer(mode: 3, compositeMode: 1), isBottommost: false).composite,
                       .union)
    }

    func testLegacyDefaultsWithoutProps() {
        let m = resolved(3)
        XCTAssertEqual(m.composite, .clipToBackdrop)
        XCTAssertEqual(m.compositeSpace, .perceptual)
        XCTAssertEqual(m.blendSpace, .perceptual)
        let n = resolved(0)
        XCTAssertEqual(n.composite, .union)
        XCTAssertEqual(n.compositeSpace, .perceptual)
    }

    func testNonLegacyDefaultsWithoutProps() {
        // GIMP's "auto" values as stored in the fixtures: union for Normal, clip to backdrop for the
        // others; linear compositing; perceptual blending for screen/overlay/light modes/difference.
        XCTAssertEqual(resolved(28).composite, .union)
        XCTAssertEqual(resolved(28).compositeSpace, .linear)
        for m in [UInt32(30), 33, 34, 35, 36] {
            XCTAssertEqual(resolved(m).composite, .clipToBackdrop, "mode \(m)")
            XCTAssertEqual(resolved(m).compositeSpace, .linear, "mode \(m)")
            XCTAssertEqual(resolved(m).blendSpace, .linear, "mode \(m)")
        }
        for m in [UInt32(23), 31, 32, 44, 45] {
            XCTAssertEqual(resolved(m).composite, .clipToBackdrop, "mode \(m)")
            XCTAssertEqual(resolved(m).compositeSpace, .linear, "mode \(m)")
            XCTAssertEqual(resolved(m).blendSpace, .perceptual, "mode \(m)")
        }
    }

    func testBottommostForcedNormal() {
        XCTAssertEqual(resolved(30, bottommost: true).blend, .normal)
        XCTAssertEqual(resolved(30, bottommost: true).composite, .union)
        XCTAssertEqual(resolved(1, bottommost: true).blend, .normal)
        XCTAssertEqual(resolved(1, bottommost: false).blend, .normal)
    }

    func testSpaceCodes() {
        for (code, space) in [(Int32(1), Space.linear), (2, .perceptual), (3, .perceptual), (4, .perceptual)] {
            for c in [code, -code] {
                // Mode 3 defaults to perceptual and mode 30 to linear, so both directions are observed.
                for mode in [UInt32(3), 30] {
                    let r = resolveMode(layer: layer(mode: mode, compositeSpace: c, blendSpace: c), isBottommost: false)
                    XCTAssertEqual(r.blendSpace, space, "code \(c) mode \(mode)")
                    XCTAssertEqual(r.compositeSpace, space, "code \(c) mode \(mode)")
                }
            }
        }
        // 0 ("not applicable", stored by GIMP for Normal/Darken/Lighten) and junk fall back to defaults.
        for c in [Int32(0), 5, -5, .min, .max] {
            let r = resolveMode(layer: layer(mode: 30, compositeMode: c, compositeSpace: c, blendSpace: c),
                                isBottommost: false)
            XCTAssertEqual(r.blendSpace, .linear)
            XCTAssertEqual(r.compositeSpace, .linear)
            XCTAssertEqual(r.composite, .clipToBackdrop)
        }
    }

    // MARK: - Blend formulas

    func testBlendFormulas() {
        let a: Float = 0.6, b: Float = 0.3
        let cases: [(BlendFunction, Float)] = [
            (.normal, 0.3), (.multiply, 0.18), (.screen, 0.72), (.difference, 0.3), (.addition, 0.9),
            (.subtract, 0.3), (.darken, 0.3), (.lighten, 0.6), (.overlay, 0.44), (.softLight, 0.504),
            (.hardLight, 0.36),
        ]
        for (f, e) in cases { XCTAssertEqual(blend(f, backdrop: a, layer: b), e, accuracy: 1e-5, "\(f)") }
        XCTAssertEqual(blend(.hardLight, backdrop: 0.6, layer: 0.8), 0.84, accuracy: 1e-5)
        // Overlay below the midpoint: 2ab.
        XCTAssertEqual(blend(.overlay, backdrop: 0.3, layer: 0.6), 0.36, accuracy: 1e-5)
        // Difference is symmetric; subtract is backdrop minus layer.
        XCTAssertEqual(blend(.difference, backdrop: 0.3, layer: 0.6), 0.3, accuracy: 1e-5)
        XCTAssertEqual(blend(.subtract, backdrop: 0.3, layer: 0.6), -0.3, accuracy: 1e-5)
    }

    // MARK: - Composite modes

    func testCompositeModes() {
        let backdrop = SIMD4<Float>(0.2, 0.2, 0.2, 0.5)
        let layer = SIMD4<Float>(0.8, 0.8, 0.8, 0.4)
        let blended = SIMD3<Float>(repeating: 0.5)
        func check(_ m: CompositeMode, rgb: Float, alpha: Float, line: UInt = #line) {
            let r = composite(m, backdrop: backdrop, layer: layer, blended: blended)
            for i in 0..<3 { XCTAssertEqual(r[i], rgb, accuracy: 1e-4, "\(m) c\(i)", line: line) }
            XCTAssertEqual(r.w, alpha, accuracy: 1e-5, "\(m) alpha", line: line)
        }
        check(.union, rgb: 0.4571, alpha: 0.7)
        check(.clipToBackdrop, rgb: 0.32, alpha: 0.5)
        check(.clipToLayer, rgb: 0.65, alpha: 0.4)
        check(.intersection, rgb: 0.5, alpha: 0.2)
    }

    func testCompositeZeroAlpha() {
        let r = composite(.union, backdrop: SIMD4(0.3, 0.4, 0.5, 0), layer: SIMD4(0.6, 0.7, 0.8, 0),
                          blended: SIMD3(0.1, 0.2, 0.3))
        XCTAssertEqual(r, SIMD4<Float>(0, 0, 0, 0))
        XCTAssertFalse([r.x, r.y, r.z, r.w].contains { $0.isNaN })
    }

    // MARK: - Rendering

    private func be32(_ v: Int32) -> [UInt8] {
        let u = UInt32(bitPattern: v)
        return [UInt8(u >> 24 & 0xFF), UInt8(u >> 16 & 0xFF), UInt8(u >> 8 & 0xFF), UInt8(u & 0xFF)]
    }

    private func solid(_ name: String, w: Int, h: Int, _ rgba: [UInt8]) -> LayerSpec {
        LayerSpec(name: name, width: w, height: h, type: 1, pixels: (0..<(w * h)).flatMap { _ in rgba })
    }

    private func render(_ w: Int, _ h: Int, _ specs: [LayerSpec]) throws -> RenderedImage {
        var b = XCFBuilder(version: 12, width: w, height: h)
        for s in specs { b.addLayer(s) }
        return try XCFRenderer(document: XCFDocument(data: b.build())).renderPixels(maxPixelSize: 1024)
    }

    private func withProps(_ s: LayerSpec, mode: UInt32, composite: Int32, space: Int32, blend: Int32) -> LayerSpec {
        var s = s
        s.mode = mode
        s.extraProperties += [(35, be32(composite)), (36, be32(space)), (37, be32(blend))]
        return s
    }

    private func assertPixel(_ p: SIMD4<Float>, _ e: SIMD4<Float>, accuracy: Float = 0.003,
                             file: StaticString = #filePath, line: UInt = #line) {
        for i in 0..<4 {
            XCTAssertEqual(p[i], e[i], accuracy: accuracy, "component \(i) of \(p)", file: file, line: line)
        }
    }

    func testMultiplyLinearRendered() throws {
        // Multiply (linear blend and composite) of sRGB 0.5 grey over sRGB 0.6 grey.
        let top = withProps(solid("top", w: 1, h: 1, [128, 128, 128, 255]), mode: 30, composite: -2, space: -1, blend: -1)
        let img = try render(1, 1, [top, solid("bg", w: 1, h: 1, [153, 153, 153, 255])])
        let e = linearToSrgb(srgbToLinear(128.0 / 255) * srgbToLinear(153.0 / 255))
        assertPixel(img.pixels[0], SIMD4(e, e, e, 1))
    }

    func testScreenPerceptualBlendLinearComposite() throws {
        // Screen in perceptual space at 50 % opacity, mixed with the backdrop in linear light.
        var top = withProps(solid("top", w: 1, h: 1, [128, 128, 128, 255]), mode: 31, composite: -2, space: -1, blend: -4)
        top.opacity = 128
        let img = try render(1, 1, [top, solid("bg", w: 1, h: 1, [153, 153, 153, 255])])
        let a: Float = 153.0 / 255, b: Float = 128.0 / 255, la: Float = 128.0 / 255
        let c = srgbToLinear(1 - (1 - a) * (1 - b))
        let e = linearToSrgb(la * c + (1 - la) * srgbToLinear(a))
        assertPixel(img.pixels[0], SIMD4(e, e, e, 1))
    }

    func testLegacyAdditionClamped() throws {
        let top = withProps(solid("top", w: 1, h: 1, [200, 100, 0, 255]), mode: 7, composite: -2, space: -2, blend: -2)
        let img = try render(1, 1, [top, solid("bg", w: 1, h: 1, [100, 100, 100, 255])])
        assertPixel(img.pixels[0], SIMD4(1, 200.0 / 255, 100.0 / 255, 1))
    }

    func testBottommostLayerModeIgnored() throws {
        // A lone multiply layer with clip-to-backdrop would vanish; GIMP draws it as Normal.
        let only = withProps(solid("only", w: 1, h: 1, [10, 20, 30, 255]), mode: 30, composite: -2, space: -1, blend: -1)
        let img = try render(1, 1, [only])
        assertPixel(img.pixels[0], SIMD4(10.0 / 255, 20.0 / 255, 30.0 / 255, 1))
    }

    func testBottommostIsLowestVisibleLayer() throws {
        // The hidden background does not count: the multiply layer is the bottommost visible one.
        let mid = withProps(solid("mid", w: 1, h: 1, [10, 20, 30, 255]), mode: 30, composite: -2, space: -1, blend: -1)
        var bg = solid("bg", w: 1, h: 1, [255, 0, 0, 255])
        bg.visible = false
        let img = try render(1, 1, [mid, bg])
        assertPixel(img.pixels[0], SIMD4(10.0 / 255, 20.0 / 255, 30.0 / 255, 1))
    }

    func testClipToBackdropKeepsBackdropAlpha() throws {
        // Normal mode, clip to backdrop: the layer only shows where the backdrop is opaque.
        let top = withProps(solid("top", w: 2, h: 1, [0, 0, 255, 255]), mode: 28, composite: 2, space: 1, blend: 0)
        var bg = LayerSpec(name: "bg", width: 2, height: 1, type: 1, pixels: [255, 0, 0, 255, 255, 0, 0, 0])
        bg.mode = 28
        let img = try render(2, 1, [top, bg])
        assertPixel(img.pixels[0], SIMD4(0, 0, 1, 1))
        XCTAssertEqual(img.pixels[1].w, 0, accuracy: 1e-6)
    }

    func testClipToLayerClearsOutsideLayer() throws {
        // A 1x1 clip-to-layer layer at (1, 0) on a 3x1 opaque background: everything outside the
        // layer's extent becomes transparent, and inside the result takes the layer's alpha.
        var top = withProps(solid("top", w: 1, h: 1, [0, 0, 255, 128]), mode: 28, composite: 3, space: 1, blend: 0)
        top.offset = (1, 0)
        let img = try render(3, 1, [top, solid("bg", w: 3, h: 1, [255, 0, 0, 255])])
        XCTAssertEqual(img.pixels[0].w, 0, accuracy: 1e-6)
        XCTAssertEqual(img.pixels[2].w, 0, accuracy: 1e-6)
        // Normal blend: c = layer colour; clip to layer: rgb = ia*c + (1-ia)*b = blue, alpha = la.
        assertPixel(img.pixels[1], SIMD4(0, 0, 1, 128.0 / 255))
    }

    func testClipToLayerTransparentPixelClears() throws {
        // A fully transparent layer pixel inside the layer also clears the backdrop.
        let top = withProps(LayerSpec(name: "top", width: 2, height: 1, type: 1,
                                      pixels: [0, 255, 0, 255, 0, 255, 0, 0]),
                            mode: 28, composite: 3, space: 1, blend: 0)
        let img = try render(2, 1, [top, solid("bg", w: 2, h: 1, [255, 0, 0, 255])])
        assertPixel(img.pixels[0], SIMD4(0, 1, 0, 1))
        XCTAssertEqual(img.pixels[1].w, 0, accuracy: 1e-6)
    }

    func testIntersectionZeroOpacityClears() throws {
        var top = withProps(solid("top", w: 1, h: 1, [0, 255, 0, 255]), mode: 28, composite: 4, space: 1, blend: 0)
        top.opacity = 0
        let img = try render(1, 1, [top, solid("bg", w: 1, h: 1, [255, 0, 0, 255])])
        XCTAssertEqual(img.pixels[0].w, 0, accuracy: 1e-6)
    }

    func testIntersection() throws {
        var top = withProps(solid("top", w: 1, h: 1, [0, 255, 0, 255]), mode: 28, composite: 4, space: 1, blend: 0)
        top.opacity = 128
        let img = try render(1, 1, [top, solid("bg", w: 1, h: 1, [255, 0, 0, 255])])
        assertPixel(img.pixels[0], SIMD4(0, 1, 0, 128.0 / 255))
    }
}
