import Foundation
import CoreGraphics

/// A rendered image: straight alpha, sRGB-encoded (perceptual) components in 0...1, row-major.
public struct RenderedImage {
    public let width: Int
    public let height: Int
    public let pixels: [SIMD4<Float>]
}

/// One layer resampled to target space. Covers only the layer's target-space bounding box.
struct LayerBuffer {
    /// Target-space origin of the covered rectangle.
    let x: Int
    let y: Int
    let width: Int
    let height: Int
    /// Width of the target canvas this buffer is placed on (row stride of the canvas).
    let canvasWidth: Int
    /// Premultiplied linear-light RGBA, row-major; transparent where the layer is absent.
    var pixels: [SIMD4<Float>]
}

/// Composites the layer tree of a document into a downsampled image.
public struct XCFRenderer {
    public let document: XCFDocument
    public let limits: Limits

    public init(document: XCFDocument, limits: Limits = .default) {
        self.document = document
        self.limits = limits
    }

    // MARK: - Target size

    /// Size that fits within `maxPixelSize` (never upscaling, at least 1 per side), shrunk by repeated
    /// ×0.75 steps until the working buffers (`(2 + group depth)` canvases of 16 bytes per pixel)
    /// fit `limits.maxWorkingBytes`.
    public func targetSize(maxPixelSize: Int) -> (width: Int, height: Int) {
        let w = document.width, h = document.height
        guard w > 0, h > 0 else { return (1, 1) }
        var scale = min(1, Double(max(1, maxPixelSize)) / Double(max(w, h)))
        func size(_ s: Double) -> (Int, Int) {
            (max(1, Int((Double(w) * s).rounded())), max(1, Int((Double(h) * s).rounded())))
        }
        let buffers = Double(2 + Self.groupDepth(document.layers))
        var (tw, th) = size(scale)
        while buffers * Double(tw) * Double(th) * 16 > Double(limits.maxWorkingBytes), tw > 1 || th > 1 {
            scale *= 0.75
            (tw, th) = size(scale)
        }
        return (tw, th)
    }

    /// Deepest group nesting (0 when there are no groups). The parser bounds it by `maxGroupDepth`.
    static func groupDepth(_ layers: [XCFLayer]) -> Int {
        layers.reduce(0) { deepest, layer in
            layer.isGroup ? max(deepest, 1 + groupDepth(layer.children)) : deepest
        }
    }

    // MARK: - Rendering

    public func renderPixels(maxPixelSize: Int) throws -> RenderedImage {
        let (tw, th) = targetSize(maxPixelSize: maxPixelSize)
        let grid = SampleGrid(canvasWidth: document.width, canvasHeight: document.height,
                              targetWidth: tw, targetHeight: th)
        let canvas = try renderStack(document.layers, grid: grid)
        let pixels = canvas.map { p -> SIMD4<Float> in
            let a = clamp01(p.w)
            guard a > 0 else { return SIMD4(0, 0, 0, 0) }
            let c = p / p.w
            return SIMD4(linearToSrgb(clamp01(c.x)), linearToSrgb(clamp01(c.y)), linearToSrgb(clamp01(c.z)), a)
        }
        return RenderedImage(width: tw, height: th, pixels: pixels)
    }

    /// Renders and packs the result into an 8-bit RGBA, premultiplied-last, sRGB `CGImage`.
    public func render(maxPixelSize: Int) throws -> CGImage {
        let image = try renderPixels(maxPixelSize: maxPixelSize)
        var bytes = [UInt8](repeating: 0, count: image.pixels.count * 4)
        for (i, p) in image.pixels.enumerated() {
            let a = clamp01(p.w)
            bytes[i * 4] = UInt8((clamp01(p.x) * a * 255).rounded())
            bytes[i * 4 + 1] = UInt8((clamp01(p.y) * a * 255).rounded())
            bytes[i * 4 + 2] = UInt8((clamp01(p.z) * a * 255).rounded())
            bytes[i * 4 + 3] = UInt8((a * 255).rounded())
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let cg = CGImage(
                width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: image.width * 4, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw XCFError.corrupt("could not create CGImage") }
        return cg
    }

    /// Composites `layers` (top-to-bottom) onto a fresh transparent target-size canvas
    /// (premultiplied, linear light).
    private func renderStack(_ layers: [XCFLayer], grid: SampleGrid) throws -> [SIMD4<Float>] {
        var canvas = [SIMD4<Float>](repeating: .zero, count: grid.targetWidth * grid.targetHeight)
        var bottommost = true
        for layer in layers.reversed() {
            guard layer.visible, !layer.isFloatingSelection else { continue }
            let buffer: LayerBuffer
            if layer.isGroup {
                // Group masks and modes are handled by later tasks; the group's own pixels are not used.
                guard !layer.children.isEmpty else { continue }
                buffer = LayerBuffer(x: 0, y: 0, width: grid.targetWidth, height: grid.targetHeight,
                                     canvasWidth: grid.targetWidth,
                                     pixels: try renderStack(layer.children, grid: grid))
            } else {
                guard let b = try rasterize(layer, grid: grid) else { continue }
                buffer = b
            }
            compositeLayer(buffer, onto: &canvas, layer: layer, isBottommost: bottommost)
            bottommost = false
        }
        return canvas
    }

    /// Decodes a pixel layer tile by tile and area-averages it into a target-space buffer covering the
    /// layer's clipped bounding box. Returns nil for zero-size, off-canvas or hierarchy-less layers.
    private func rasterize(_ layer: XCFLayer, grid: SampleGrid) throws -> LayerBuffer? {
        guard let hierarchy = layer.hierarchy, layer.width > 0, layer.height > 0,
              hierarchy.width == layer.width, hierarchy.height == layer.height else { return nil }
        // Offsets are Int32 and sizes at most `maxDimension`, so these sums cannot overflow Int.
        let cx0 = max(0, layer.x), cx1 = min(document.width, layer.x + layer.width)
        let cy0 = max(0, layer.y), cy1 = min(document.height, layer.y + layer.height)
        guard cx0 < cx1, cy0 < cy1 else { return nil }

        let bx0 = grid.column(cx0), bx1 = grid.column(cx1 - 1) + 1
        let by0 = grid.row(cy0), by1 = grid.row(cy1 - 1) + 1
        let bw = bx1 - bx0, bh = by1 - by0
        // Bounded by the target canvas, which the working-bytes limit already sized.
        var acc = [SIMD4<Float>](repeating: .zero, count: bw * bh)

        let layout = PixelLayout(baseType: document.baseType, precision: document.precision,
                                 hasAlpha: layer.hasAlpha)
        let mask = layer.applyMask ? layer.mask?.hierarchy : nil
        if let mask, mask.width != layer.width || mask.height != layer.height {
            throw XCFError.corrupt("mask size differs from layer")
        }

        for index in 0..<hierarchy.tileOffsets.count {
            let rect = tileRect(index: index, hierarchy: hierarchy)
            guard rect.width > 0, rect.height > 0 else { continue }
            let tx0 = layer.x + rect.x, ty0 = layer.y + rect.y
            // Skip tiles entirely outside the canvas without decoding them.
            guard tx0 < cx1, tx0 + rect.width > cx0, ty0 < cy1, ty0 + rect.height > cy0 else { continue }

            let count = rect.width * rect.height  // at most 64 * 64
            let pixels = convertToLinearRGBA(
                try decodeTile(index: index, hierarchy: hierarchy, in: document),
                pixelCount: count, layout: layout, colormap: document.colormap)
            let maskValues = try mask.map {
                convertMask(try decodeTile(index: index, hierarchy: $0, in: document),
                            pixelCount: count, precision: document.precision)
            }

            for ly in 0..<rect.height {
                let cy = ty0 + ly
                guard cy >= cy0, cy < cy1 else { continue }
                let rowBase = (grid.row(cy) - by0) * bw - bx0
                for lx in 0..<rect.width {
                    let cx = tx0 + lx
                    guard cx >= cx0, cx < cx1 else { continue }
                    let i = ly * rect.width + lx
                    let p = pixels[i]
                    var a = clamp01(p.w)
                    if let maskValues { a *= maskValues[i] }
                    guard a > 0 else { continue }
                    let rgb = SIMD3(finite(p.x), finite(p.y), finite(p.z)) * a
                    acc[rowBase + grid.column(cx)] += SIMD4(rgb, a)
                }
            }
        }

        for by in 0..<bh {
            let rowCount = grid.rowCounts[by0 + by]
            for bx in 0..<bw {
                acc[by * bw + bx] /= Float(grid.columnCounts[bx0 + bx] * rowCount)
            }
        }
        return LayerBuffer(x: bx0, y: by0, width: bw, height: bh, canvasWidth: grid.targetWidth, pixels: acc)
    }

    // MARK: - Compositing

    /// Composites one layer buffer onto `canvas` (both premultiplied, linear light). Task 10 replaces
    /// the per-pixel call with blend-mode and composite-mode dispatch.
    func compositeLayer(_ layerBuf: LayerBuffer, onto canvas: inout [SIMD4<Float>], layer: XCFLayer,
                        isBottommost: Bool) {
        let opacity = clamp01(layer.opacity)
        guard opacity > 0 else { return }
        // GIMP stores "auto" as the negated resolved space; 1 is linear RGB. Compared without `abs`,
        // which would trap on Int32.min.
        let linear = layer.compositeSpace.map { $0 == 1 || $0 == -1 } ?? false
        for row in 0..<layerBuf.height {
            let canvasRow = (layerBuf.y + row) * layerBuf.canvasWidth + layerBuf.x
            let bufferRow = row * layerBuf.width
            for col in 0..<layerBuf.width {
                let src = layerBuf.pixels[bufferRow + col]
                guard src.w > 0 else { continue }  // union with a transparent layer pixel is a no-op
                let i = canvasRow + col
                canvas[i] = Self.compositeNormal(layer: src, backdrop: canvas[i], opacity: opacity, linear: linear)
            }
        }
    }

    /// Normal mode with union compositing. Inputs and result are premultiplied linear light; the
    /// colours are mixed in linear or perceptual (sRGB-encoded) space.
    static func compositeNormal(layer src: SIMD4<Float>, backdrop dst: SIMD4<Float>,
                                opacity: Float, linear: Bool) -> SIMD4<Float> {
        let la = min(src.w, 1) * opacity
        let ia = dst.w
        var b = SIMD3(src.x, src.y, src.z) / src.w
        var a = ia > 0 ? SIMD3(dst.x, dst.y, dst.z) / ia : .zero
        if !linear {
            b = toPerceptual(b)
            a = toPerceptual(a)
        }
        let oa = la + ia - la * ia
        guard oa > 0 else { return .zero }
        var out = (la * b + ia * (1 - la) * a) / oa
        if !linear { out = toLinear(out) }
        return SIMD4(out * oa, oa)
    }
}

// MARK: - Helpers

/// Maps canvas columns/rows to target pixels and counts the canvas pixels behind each target pixel.
private struct SampleGrid {
    let targetWidth: Int
    let targetHeight: Int
    let sx: Double
    let sy: Double
    let columnCounts: [Int]
    let rowCounts: [Int]

    init(canvasWidth: Int, canvasHeight: Int, targetWidth: Int, targetHeight: Int) {
        self.targetWidth = targetWidth
        self.targetHeight = targetHeight
        sx = Double(targetWidth) / Double(canvasWidth)
        sy = Double(targetHeight) / Double(canvasHeight)
        func counts(_ n: Int, _ target: Int, _ s: Double) -> [Int] {
            var c = [Int](repeating: 0, count: target)
            for i in 0..<n { c[min(target - 1, Int(Double(i) * s))] += 1 }
            return c
        }
        columnCounts = counts(canvasWidth, targetWidth, sx)
        rowCounts = counts(canvasHeight, targetHeight, sy)
    }

    @inline(__always) func column(_ cx: Int) -> Int { min(targetWidth - 1, Int(Double(cx) * sx)) }
    @inline(__always) func row(_ cy: Int) -> Int { min(targetHeight - 1, Int(Double(cy) * sy)) }
}

@inline(__always) private func clamp01(_ v: Float) -> Float { v.isNaN ? 0 : min(max(v, 0), 1) }

@inline(__always) private func finite(_ v: Float) -> Float { v.isFinite ? v : 0 }

@inline(__always) private func toPerceptual(_ c: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(linearToSrgb(c.x), linearToSrgb(c.y), linearToSrgb(c.z))
}

@inline(__always) private func toLinear(_ c: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(srgbToLinear(c.x), srgbToLinear(c.y), srgbToLinear(c.z))
}
