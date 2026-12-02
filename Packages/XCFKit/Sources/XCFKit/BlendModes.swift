import Foundation

/// Per-channel blend functions of the supported layer modes. Modes outside this set render as Normal.
enum BlendFunction {
    case normal, multiply, screen, overlay, softLight, hardLight, darken, lighten, addition, subtract, difference
}

/// How the blended colour is combined with the backdrop (XCF `PROP_COMPOSITE_MODE` 1…4).
enum CompositeMode {
    case union, clipToBackdrop, clipToLayer, intersection
}

/// Colour space in which blending or compositing happens. LAB and "RGB from color profile" are
/// treated as perceptual (sRGB-encoded).
enum Space {
    case linear, perceptual
}

/// A layer's mode with GIMP's "auto" choices resolved.
struct ResolvedMode {
    let blend: BlendFunction
    /// Modes 0…22 (GIMP's pre-2.10 modes): blend results are clamped to 0…1.
    let isLegacy: Bool
    let composite: CompositeMode
    let blendSpace: Space
    let compositeSpace: Space
}

/// Resolves the layer's mode, composite mode and spaces. Stored properties win (GIMP stores "auto" as
/// the negated resolved value); without them the mode's defaults apply. GIMP ignores the mode of the
/// bottommost visible layer of the image, which is drawn as Normal.
func resolveMode(layer: XCFLayer, isBottommost: Bool) -> ResolvedMode {
    let mode = layer.mode
    let isLegacy = mode <= 22
    let blend = isBottommost ? .normal : blendFunction(mode)

    let defaultComposite: CompositeMode
    switch mode {
    case 3...27, 30...60: defaultComposite = .clipToBackdrop
    default: defaultComposite = .union  // Normal, Dissolve, Behind, Pass through, unknown
    }
    let defaultBlendSpace: Space
    let defaultCompositeSpace: Space
    if isLegacy {
        defaultBlendSpace = .perceptual
        defaultCompositeSpace = .perceptual
    } else {
        switch mode {
        case 23, 31, 32, 44, 45: defaultBlendSpace = .perceptual  // overlay, screen, difference, hard/soft light
        default: defaultBlendSpace = .linear
        }
        defaultCompositeSpace = .linear
    }

    let composite = isBottommost ? .union : (compositeMode(code: layer.compositeMode) ?? defaultComposite)
    return ResolvedMode(
        blend: blend, isLegacy: isLegacy, composite: composite,
        blendSpace: space(code: layer.blendSpace) ?? defaultBlendSpace,
        compositeSpace: space(code: layer.compositeSpace) ?? defaultCompositeSpace)
}

private func blendFunction(_ mode: UInt32) -> BlendFunction {
    switch mode {
    case 3, 30: return .multiply
    case 4, 31: return .screen
    case 5, 19, 45: return .softLight  // 5 (old broken Overlay) equals legacy Soft light
    case 23: return .overlay
    case 6, 32: return .difference
    case 7, 33: return .addition
    case 8, 34: return .subtract
    case 9, 35: return .darken
    case 10, 36: return .lighten
    case 18, 44: return .hardLight
    default: return .normal  // Normal, Dissolve, Behind, Pass through and unsupported modes
    }
}

/// `abs(code)` 1…4; anything else (0 = not applicable, junk) is nil. Avoids `abs`, which traps on
/// `Int32.min`.
private func magnitude(_ code: Int32?) -> Int32? {
    guard let code, code >= -4, code <= 4, code != 0 else { return nil }
    return code < 0 ? -code : code
}

private func compositeMode(code: Int32?) -> CompositeMode? {
    switch magnitude(code) {
    case 1: return .union
    case 2: return .clipToBackdrop
    case 3: return .clipToLayer
    case 4: return .intersection
    default: return nil
    }
}

private func space(code: Int32?) -> Space? {
    switch magnitude(code) {
    case 1: return .linear
    case 2, 3, 4: return .perceptual  // RGB from profile (sRGB assumed), LAB (approximated), perceptual
    default: return nil
    }
}

/// Blends one channel of the layer colour `b` onto the backdrop colour `a` (straight, same space).
@inline(__always)
func blend(_ f: BlendFunction, backdrop a: Float, layer b: Float) -> Float {
    switch f {
    case .normal: return b
    case .multiply: return a * b
    case .screen: return 1 - (1 - a) * (1 - b)
    case .overlay: return a < 0.5 ? 2 * a * b : 1 - 2 * (1 - a) * (1 - b)
    case .softLight: return (1 - a) * (a * b) + a * (1 - (1 - a) * (1 - b))
    case .hardLight: return b <= 0.5 ? 2 * a * b : 1 - (1 - a) * (1 - 2 * (b - 0.5))
    case .darken: return min(a, b)
    case .lighten: return max(a, b)
    case .addition: return a + b
    case .subtract: return a - b
    case .difference: return abs(a - b)
    }
}

@inline(__always)
func blend(_ f: BlendFunction, backdrop a: SIMD3<Float>, layer b: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(blend(f, backdrop: a.x, layer: b.x), blend(f, backdrop: a.y, layer: b.y),
          blend(f, backdrop: a.z, layer: b.z))
}

/// Combines backdrop, layer and blended colour. Straight alpha in and out; `layer.w` already includes
/// opacity and mask. A result with zero alpha is all zeros.
@inline(__always)
func composite(_ m: CompositeMode, backdrop: SIMD4<Float>, layer: SIMD4<Float>,
               blended c: SIMD3<Float>) -> SIMD4<Float> {
    let ia = backdrop.w, la = layer.w
    let a = SIMD3(backdrop.x, backdrop.y, backdrop.z), b = SIMD3(layer.x, layer.y, layer.z)
    let oa: Float
    let out: SIMD3<Float>
    switch m {
    case .union:
        oa = la + ia - la * ia
        guard oa > 0 else { return .zero }
        out = (la * (1 - ia) * b + ia * (1 - la) * a + la * ia * c) / oa
    case .clipToBackdrop:
        oa = ia
        out = la * c + (1 - la) * a
    case .clipToLayer:
        oa = la
        out = ia * c + (1 - ia) * b
    case .intersection:
        oa = ia * la
        out = c
    }
    guard oa > 0 else { return .zero }
    return SIMD4(out, oa)
}
