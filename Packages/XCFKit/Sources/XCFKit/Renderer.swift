import Foundation
import CoreGraphics

/// A rendered image: straight alpha, sRGB-encoded (perceptual) components in 0...1, row-major.
public struct RenderedImage {
    public let width: Int
    public let height: Int
    public let pixels: [SIMD4<Float>]
}

/// A rectangle in target (output) pixel space.
struct TargetRect: Equatable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int

    func union(_ o: TargetRect) -> TargetRect {
        let x0 = min(x, o.x), y0 = min(y, o.y)
        let x1 = max(x + width, o.x + o.width), y1 = max(y + height, o.y + o.height)
        return TargetRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

/// One layer (or rendered group) resampled to target space, covering only its target-space bounding box.
struct LayerBuffer {
    /// Target-space rectangle covered by `pixels`.
    let rect: TargetRect
    /// Target-space rectangle of the canvas this buffer is composited onto (origin and row stride).
    let destination: TargetRect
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
        let context = RenderContext(
            grid: SampleGrid(canvasWidth: document.width, canvasHeight: document.height,
                             targetWidth: tw, targetHeight: th),
            budget: DecodeBudget(maxTiles: limits.maxDecodedTiles, deadline: limits.deadline))
        let full = TargetRect(x: 0, y: 0, width: tw, height: th)
        let canvas = try renderStack(document.layers, region: full, context: context)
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

    /// Composites `layers` (top-to-bottom) onto a fresh transparent canvas covering `region`
    /// (premultiplied, linear light). Exact pass-through groups are first replaced by their children.
    /// In every stack (the image and each isolated group) the lowest visible layer is drawn as Normal.
    private func renderStack(_ stack: [XCFLayer], region: TargetRect,
                             context: RenderContext) throws -> [SIMD4<Float>] {
        let layers = Self.inliningPassThrough(stack)
        var canvas = [SIMD4<Float>](repeating: .zero, count: region.width * region.height)
        // GIMP picks the bottommost *visible* layer even when it has no pixels on the canvas.
        let bottommostIndex = layers.lastIndex { $0.visible && !$0.isFloatingSelection }
        for (index, layer) in layers.enumerated().reversed() {
            // Every layer costs work (at least a canvas-sized pass when it clears), even one without tiles.
            try context.budget.step()
            let isBottommost = index == bottommostIndex
            guard let rect = targetRect(of: layer, grid: context.grid) else {
                // A visible layer without pixels on the canvas is fully transparent; with clip to layer
                // or intersection that still clears the backdrop.
                if layer.visible, !layer.isFloatingSelection {
                    let composite = resolveMode(layer: layer, isBottommost: isBottommost).composite
                    if composite == .clipToLayer || composite == .intersection {
                        canvas.withUnsafeMutableBufferPointer { $0.update(repeating: .zero) }
                    }
                }
                continue
            }
            var pixels: [SIMD4<Float>]
            if layer.isGroup {
                // The group's own pixels are not used. A pass-through group that was not inlined (opacity
                // below 100% or an applied mask) renders as an isolated Normal group (approximation).
                pixels = try renderStack(layer.children, region: rect, context: context)
                if layer.applyMask, let mask = layer.mask {
                    try applyGroupMask(mask, of: layer, to: &pixels, rect: rect, context: context)
                }
            } else {
                pixels = try rasterize(layer, rect: rect, context: context)
            }
            let buffer = LayerBuffer(rect: rect, destination: region, pixels: pixels)
            compositeLayer(buffer, onto: &canvas, layer: layer, isBottommost: isBottommost)
        }
        return canvas
    }

    /// Replaces each visible pass-through group (mode 61) at full opacity without an applied mask by its
    /// children, recursively: GIMP then composites them directly onto the stack below the group. Other
    /// pass-through groups stay and are rendered as isolated Normal groups.
    private static func inliningPassThrough(_ layers: [XCFLayer]) -> [XCFLayer] {
        func isExactPassThrough(_ l: XCFLayer) -> Bool {
            l.isGroup && l.mode == 61 && l.visible && !l.isFloatingSelection && l.opacity == 1
                && !(l.applyMask && l.mask != nil)
        }
        guard layers.contains(where: isExactPassThrough) else { return layers }
        return layers.flatMap { isExactPassThrough($0) ? inliningPassThrough($0.children) : [$0] }
    }

    /// Multiplies a rendered group buffer covering `rect` by the group's mask. The mask has the group
    /// layer's stored size and sits at its offsets; outside that area the group contributes nothing.
    /// Each target pixel is scaled by the mean mask value over the canvas pixels it covers.
    private func applyGroupMask(_ mask: XCFChannel, of layer: XCFLayer, to pixels: inout [SIMD4<Float>],
                                rect: TargetRect, context: RenderContext) throws {
        let hierarchy = mask.hierarchy
        guard hierarchy.width == layer.width, hierarchy.height == layer.height else {
            throw XCFError.corrupt("mask size differs from layer")
        }
        let grid = context.grid
        var coverage = [Float](repeating: 0, count: rect.width * rect.height)
        // Canvas area of the group buffer and of the mask; zero coverage outside their intersection.
        let x0 = max(0, layer.x, grid.firstColumn(rect.x)), x1 = min(document.width, layer.x + layer.width,
                                                                       grid.firstColumn(rect.x + rect.width))
        let y0 = max(0, layer.y, grid.firstRow(rect.y)), y1 = min(document.height, layer.y + layer.height,
                                                                   grid.firstRow(rect.y + rect.height))
        if x0 < x1, y0 < y1 {
            let tilesX = (hierarchy.width + 63) / 64
            let col0 = (x0 - layer.x) / 64, col1 = (x1 - 1 - layer.x) / 64
            let row0 = (y0 - layer.y) / 64, row1 = (y1 - 1 - layer.y) / 64
            for tileRow in row0...row1 {
                for tileCol in col0...col1 {
                    let index = tileRow * tilesX + tileCol
                    guard index < hierarchy.tileOffsets.count else { throw XCFError.corrupt("tile index out of range") }
                    let tile = tileRect(index: index, hierarchy: hierarchy)
                    guard tile.width > 0, tile.height > 0 else { continue }
                    try context.budget.charge()
                    let values = convertMask(try decodeTile(index: index, hierarchy: hierarchy, in: document),
                                             pixelCount: tile.width * tile.height, precision: document.precision)
                    let ox = layer.x + tile.x, oy = layer.y + tile.y
                    let lx0 = max(0, x0 - ox), lx1 = min(tile.width, x1 - ox)
                    let ly0 = max(0, y0 - oy), ly1 = min(tile.height, y1 - oy)
                    guard lx0 < lx1, ly0 < ly1 else { continue }
                    for ly in ly0..<ly1 {
                        let rowBase = (grid.rowIndex[oy + ly] - rect.y) * rect.width - rect.x
                        for lx in lx0..<lx1 {
                            coverage[rowBase + grid.columnIndex[ox + lx]] += values[ly * tile.width + lx]
                        }
                    }
                }
            }
        }
        for by in 0..<rect.height {
            let rowCount = grid.rowCounts[rect.y + by]
            for bx in 0..<rect.width {
                let i = by * rect.width + bx
                pixels[i] *= coverage[i] / Float(grid.columnCounts[rect.x + bx] * rowCount)
            }
        }
    }

    /// Canvas-space rectangle `[x0, x1) × [y0, y1)` of a pixel layer, clipped to the canvas. Nil for
    /// zero-size, off-canvas or hierarchy-less layers.
    private func canvasClip(_ layer: XCFLayer) -> (x0: Int, x1: Int, y0: Int, y1: Int)? {
        guard let hierarchy = layer.hierarchy, layer.width > 0, layer.height > 0,
              hierarchy.width == layer.width, hierarchy.height == layer.height else { return nil }
        // Offsets are Int32 and sizes at most `maxDimension`, so these sums cannot overflow Int.
        let x0 = max(0, layer.x), x1 = min(document.width, layer.x + layer.width)
        let y0 = max(0, layer.y), y1 = min(document.height, layer.y + layer.height)
        guard x0 < x1, y0 < y1 else { return nil }
        return (x0, x1, y0, y1)
    }

    /// Target-space bounding box of what `layer` contributes, or nil when it is skipped: hidden,
    /// floating selection, no visible pixels on the canvas, or a group without rendered children.
    /// A group's box is the union of its children's boxes.
    private func targetRect(of layer: XCFLayer, grid: SampleGrid) -> TargetRect? {
        guard layer.visible, !layer.isFloatingSelection else { return nil }
        if layer.isGroup {
            return layer.children.reduce(nil) { (acc: TargetRect?, child) in
                guard let r = targetRect(of: child, grid: grid) else { return acc }
                return acc.map { $0.union(r) } ?? r
            }
        }
        guard let clip = canvasClip(layer) else { return nil }
        let x0 = grid.columnIndex[clip.x0], x1 = grid.columnIndex[clip.x1 - 1] + 1
        let y0 = grid.rowIndex[clip.y0], y1 = grid.rowIndex[clip.y1 - 1] + 1
        return TargetRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Decodes the tiles of a pixel layer that overlap the canvas and area-averages them into a
    /// premultiplied buffer covering `rect` (the layer's target-space bounding box).
    private func rasterize(_ layer: XCFLayer, rect: TargetRect, context: RenderContext) throws -> [SIMD4<Float>] {
        guard let hierarchy = layer.hierarchy, let clip = canvasClip(layer) else {
            return [SIMD4<Float>](repeating: .zero, count: rect.width * rect.height)
        }
        let grid = context.grid
        // Bounded by the target canvas, which the working-bytes limit already sized.
        var acc = [SIMD4<Float>](repeating: .zero, count: rect.width * rect.height)

        let layout = PixelLayout(baseType: document.baseType, precision: document.precision,
                                 hasAlpha: layer.hasAlpha)
        let mask = layer.applyMask ? layer.mask?.hierarchy : nil
        if let mask, mask.width != layer.width || mask.height != layer.height {
            throw XCFError.corrupt("mask size differs from layer")
        }

        // Only the tile rows and columns that overlap the canvas.
        let tilesX = (hierarchy.width + 63) / 64
        let col0 = (clip.x0 - layer.x) / 64, col1 = (clip.x1 - 1 - layer.x) / 64
        let row0 = (clip.y0 - layer.y) / 64, row1 = (clip.y1 - 1 - layer.y) / 64

        for tileRow in row0...row1 {
            for tileCol in col0...col1 {
                let index = tileRow * tilesX + tileCol
                guard index < hierarchy.tileOffsets.count else { throw XCFError.corrupt("tile index out of range") }
                let tile = tileRect(index: index, hierarchy: hierarchy)
                guard tile.width > 0, tile.height > 0 else { continue }
                let count = tile.width * tile.height  // at most 64 * 64

                try context.budget.charge()
                let pixels = convertToLinearRGBA(
                    try decodeTile(index: index, hierarchy: hierarchy, in: document),
                    pixelCount: count, layout: layout, colormap: document.colormap)
                var maskValues: [Float]?
                if let mask {
                    try context.budget.charge()
                    maskValues = convertMask(try decodeTile(index: index, hierarchy: mask, in: document),
                                             pixelCount: count, precision: document.precision)
                }

                // Canvas-space origin of the tile and the part of it inside the canvas.
                let ox = layer.x + tile.x, oy = layer.y + tile.y
                let lx0 = max(0, clip.x0 - ox), lx1 = min(tile.width, clip.x1 - ox)
                let ly0 = max(0, clip.y0 - oy), ly1 = min(tile.height, clip.y1 - oy)
                guard lx0 < lx1, ly0 < ly1 else { continue }
                for ly in ly0..<ly1 {
                    let rowBase = (grid.rowIndex[oy + ly] - rect.y) * rect.width - rect.x
                    for lx in lx0..<lx1 {
                        let i = ly * tile.width + lx
                        let p = pixels[i]
                        var a = clamp01(p.w)
                        if let maskValues { a *= maskValues[i] }
                        guard a > 0 else { continue }
                        let rgb = SIMD3(finite(p.x), finite(p.y), finite(p.z)) * a
                        acc[rowBase + grid.columnIndex[ox + lx]] += SIMD4(rgb, a)
                    }
                }
            }
        }

        for by in 0..<rect.height {
            let rowCount = grid.rowCounts[rect.y + by]
            for bx in 0..<rect.width {
                acc[by * rect.width + bx] /= Float(grid.columnCounts[rect.x + bx] * rowCount)
            }
        }
        return acc
    }

    // MARK: - Compositing

    /// Composites one layer buffer onto `canvas` (both premultiplied, linear light) with the layer's
    /// blend mode, composite mode and spaces.
    func compositeLayer(_ layerBuf: LayerBuffer, onto canvas: inout [SIMD4<Float>], layer: XCFLayer,
                        isBottommost: Bool) {
        let mode = resolveMode(layer: layer, isBottommost: isBottommost)
        let opacity = clamp01(layer.opacity)
        let src = layerBuf.rect, dst = layerBuf.destination
        guard canvas.count >= dst.width * dst.height, layerBuf.pixels.count >= src.width * src.height else { return }
        // Union and clip-to-backdrop leave the backdrop untouched where the layer is transparent; clip to
        // layer and intersection make it transparent there (result alpha is la or ia·la).
        let transparentIsNoOp = mode.composite == .union || mode.composite == .clipToBackdrop
        if transparentIsNoOp, opacity <= 0 { return }
        // Clip to the destination (children always lie inside their group's box; this is defensive).
        let x0 = max(src.x, dst.x), x1 = min(src.x + src.width, dst.x + dst.width)
        let y0 = max(src.y, dst.y), y1 = min(src.y + src.height, dst.y + dst.height)
        if !transparentIsNoOp {
            // Outside the layer's extent the layer alpha is 0, so the result is transparent.
            for y in 0..<dst.height {
                let row = y * dst.width
                let gy = y + dst.y
                for x in 0..<dst.width where !(gy >= y0 && gy < y1 && x + dst.x >= x0 && x + dst.x < x1) {
                    canvas[row + x] = .zero
                }
            }
        }
        guard x0 < x1, y0 < y1 else { return }
        let normalUnion = mode.blend == .normal && mode.composite == .union
        for y in y0..<y1 {
            let canvasRow = (y - dst.y) * dst.width - dst.x
            let bufferRow = (y - src.y) * src.width - src.x
            for x in x0..<x1 {
                let s = layerBuf.pixels[bufferRow + x]
                if transparentIsNoOp, s.w <= 0 { continue }
                let i = canvasRow + x
                if normalUnion {
                    canvas[i] = Self.compositeNormal(layer: s, backdrop: canvas[i], opacity: opacity,
                                                     linear: mode.compositeSpace == .linear)
                } else {
                    canvas[i] = Self.compositePixel(layer: s, backdrop: canvas[i], opacity: opacity, mode: mode)
                }
            }
        }
    }

    /// General blend + composite of one pixel. Inputs and result are premultiplied linear light.
    static func compositePixel(layer src: SIMD4<Float>, backdrop dst: SIMD4<Float>, opacity: Float,
                               mode: ResolvedMode) -> SIMD4<Float> {
        let la = min(max(src.w, 0), 1) * opacity
        let ia = dst.w
        let b = src.w > 0 ? SIMD3(src.x, src.y, src.z) / src.w : .zero
        let a = ia > 0 ? SIMD3(dst.x, dst.y, dst.z) / ia : .zero

        // 1. Blend in the blend space.
        let perceptualBlend = mode.blendSpace == .perceptual
        let ab = perceptualBlend ? toPerceptual(a) : a
        let bb = perceptualBlend ? toPerceptual(b) : b
        var c = blend(mode.blend, backdrop: ab, layer: bb)
        if mode.isLegacy { c = c.clamped(lowerBound: .zero, upperBound: .one) }

        // 2. Composite in the composite space; only convert what is not already there.
        let perceptualComposite = mode.compositeSpace == .perceptual
        let ac, bc, cc: SIMD3<Float>
        switch (perceptualBlend, perceptualComposite) {
        case (false, false), (true, true): (ac, bc, cc) = (ab, bb, c)
        case (true, false): (ac, bc, cc) = (a, b, toLinear(c))
        case (false, true): (ac, bc, cc) = (toPerceptual(a), toPerceptual(b), toPerceptual(c))
        }
        let r = composite(mode.composite, backdrop: SIMD4(ac, ia), layer: SIMD4(bc, la), blended: cc)

        // 3. Back to linear light, premultiplied.
        guard r.w > 0 else { return .zero }
        var out = SIMD3(r.x, r.y, r.z)
        if perceptualComposite { out = toLinear(out) }
        return SIMD4(out * r.w, r.w)
    }

    /// Normal mode with union compositing. Inputs and result are premultiplied linear light; the
    /// colours are mixed in linear or perceptual (sRGB-encoded) space.
    static func compositeNormal(layer src: SIMD4<Float>, backdrop dst: SIMD4<Float>,
                                opacity: Float, linear: Bool) -> SIMD4<Float> {
        let la = min(src.w, 1) * opacity
        guard la > 0 else { return dst }
        let lb = SIMD3(src.x, src.y, src.z) / src.w
        let ia = dst.w
        // Exact shortcuts: nothing underneath, or a fully opaque layer pixel, need no space conversion.
        if ia <= 0 { return SIMD4(lb * la, la) }
        if la >= 1 { return SIMD4(lb, 1) }
        var b = lb
        var a = SIMD3(dst.x, dst.y, dst.z) / ia
        if !linear {
            b = toPerceptual(b)
            a = toPerceptual(a)
        }
        let oa = la + ia - la * ia
        var out = (la * b + ia * (1 - la) * a) / oa
        if !linear { out = toLinear(out) }
        return SIMD4(out * oa, oa)
    }
}

// MARK: - Helpers

private struct RenderContext {
    let grid: SampleGrid
    let budget: DecodeBudget
}

/// Counts decoded tiles (layers and masks) against `Limits.maxDecodedTiles` and rendered layers,
/// and checks the deadline for each.
private final class DecodeBudget {
    private var decoded = 0
    private(set) var layerSteps = 0
    private let maxTiles: Int
    private let deadline: Date?

    init(maxTiles: Int, deadline: Date?) {
        self.maxTiles = maxTiles
        self.deadline = deadline
    }

    func charge() throws {
        guard decoded < maxTiles else { throw XCFError.limitExceeded("decoded tiles") }
        decoded += 1
        try checkDeadline()
    }

    /// Counts one layer of a stack and checks the deadline.
    func step() throws {
        layerSteps += 1
        try checkDeadline()
    }

    private func checkDeadline() throws {
        if let deadline, Date() >= deadline { throw XCFError.limitExceeded("time") }
    }
}

/// Maps canvas columns/rows to target pixels (`Int(Double(c) * scale)`) and counts the canvas pixels
/// behind each target pixel.
private struct SampleGrid {
    let targetWidth: Int
    let targetHeight: Int
    /// Target column of every canvas column; target row of every canvas row.
    let columnIndex: [Int]
    let rowIndex: [Int]
    let columnCounts: [Int]
    let rowCounts: [Int]

    init(canvasWidth: Int, canvasHeight: Int, targetWidth: Int, targetHeight: Int) {
        self.targetWidth = targetWidth
        self.targetHeight = targetHeight
        func map(_ n: Int, _ target: Int) -> (index: [Int], counts: [Int]) {
            let s = Double(target) / Double(n)
            var counts = [Int](repeating: 0, count: target)
            let index = (0..<n).map { i -> Int in
                let t = min(target - 1, Int(Double(i) * s))
                counts[t] += 1
                return t
            }
            return (index, counts)
        }
        (columnIndex, columnCounts) = map(canvasWidth, targetWidth)
        (rowIndex, rowCounts) = map(canvasHeight, targetHeight)
    }

    /// First canvas column that maps to target column `t` (the canvas width when `t` is past the end).
    func firstColumn(_ t: Int) -> Int { Self.firstIndex(of: t, in: columnIndex) }
    /// First canvas row that maps to target row `t` (the canvas height when `t` is past the end).
    func firstRow(_ t: Int) -> Int { Self.firstIndex(of: t, in: rowIndex) }

    /// `index` is non-decreasing, so this is a lower-bound binary search.
    private static func firstIndex(of t: Int, in index: [Int]) -> Int {
        var lo = 0, hi = index.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if index[mid] < t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}

@inline(__always) private func clamp01(_ v: Float) -> Float { v.isNaN ? 0 : min(max(v, 0), 1) }

@inline(__always) private func finite(_ v: Float) -> Float { v.isFinite ? v : 0 }

@inline(__always) private func toPerceptual(_ c: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(linearToSrgb(c.x), linearToSrgb(c.y), linearToSrgb(c.z))
}

@inline(__always) private func toLinear(_ c: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(srgbToLinear(c.x), srgbToLinear(c.y), srgbToLinear(c.z))
}
