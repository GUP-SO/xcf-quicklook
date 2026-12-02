import Foundation

/// Describes how pixels are laid out in a decoded tile buffer (pixel-interleaved, big-endian components).
struct PixelLayout {
    let baseType: BaseType
    let precision: Precision
    let hasAlpha: Bool

    var componentCount: Int {
        let color: Int
        switch baseType {
        case .rgb: color = 3
        case .gray, .indexed: color = 1
        }
        return color + (hasAlpha ? 1 : 0)
    }

    var bytesPerComponent: Int {
        baseType == .indexed ? 1 : max(1, precision.bytesPerComponent)
    }

    var bpp: Int { componentCount * bytesPerComponent }
}

private let gammaLUT8: [Float] = (0..<256).map { srgbToLinear(Float($0) / 255) }

/// Reads one big-endian component at `offset` as a raw normalized value (no transfer curve).
/// Bytes beyond the end of the buffer read as zero.
private func readComponent(_ bytes: [UInt8], _ offset: Int, _ precision: Precision, size: Int) -> Float {
    @inline(__always) func byte(_ i: Int) -> UInt64 {
        let idx = offset + i
        return idx >= 0 && idx < bytes.count ? UInt64(bytes[idx]) : 0
    }
    var raw: UInt64 = 0
    for i in 0..<size { raw = (raw << 8) | byte(i) }
    if precision.isFloat {
        switch size {
        case 2: return halfToFloat(UInt16(truncatingIfNeeded: raw))
        case 4: return Float(bitPattern: UInt32(truncatingIfNeeded: raw))
        case 8: return Float(Double(bitPattern: raw))
        default: return 0
        }
    }
    switch size {
    case 1: return Float(raw) / 255
    case 2: return Float(raw) / 65535
    case 4: return Float(Double(raw) / 4294967295.0)
    default: return 0
    }
}

private func sanitize(_ v: Float) -> Float { v.isNaN ? 0 : v }

private func clamp01(_ v: Float) -> Float { v.isNaN ? 0 : min(max(v, 0), 1) }

/// Converts a tile buffer to linear-light RGBA with straight alpha in 0...1.
/// Always returns exactly `max(0, pixelCount)` pixels; missing bytes read as zero.
func convertToLinearRGBA(_ bytes: [UInt8], pixelCount: Int, layout: PixelLayout,
                         colormap: [SIMD3<UInt8>]) -> [SIMD4<Float>] {
    let count = max(0, pixelCount)
    var out = [SIMD4<Float>](repeating: SIMD4<Float>(0, 0, 0, 0), count: count)
    let size = layout.bytesPerComponent
    let bpp = layout.bpp
    let precision = layout.precision
    let useLUT = size == 1 && !precision.isFloat && !precision.isLinear

    @inline(__always) func color(_ offset: Int) -> Float {
        if useLUT {
            let idx = offset >= 0 && offset < bytes.count ? Int(bytes[offset]) : 0
            return gammaLUT8[idx]
        }
        let v = sanitize(readComponent(bytes, offset, precision, size: size))
        return precision.isLinear ? v : srgbToLinear(v)
    }

    for i in 0..<count {
        let base = i &* bpp
        switch layout.baseType {
        case .rgb:
            let r = color(base), g = color(base + size), b = color(base + 2 * size)
            let a = layout.hasAlpha ? clamp01(readComponent(bytes, base + 3 * size, precision, size: size)) : 1
            out[i] = SIMD4(r, g, b, a)
        case .gray:
            let l = color(base)
            let a = layout.hasAlpha ? clamp01(readComponent(bytes, base + size, precision, size: size)) : 1
            out[i] = SIMD4(l, l, l, a)
        case .indexed:
            let index = base >= 0 && base < bytes.count ? Int(bytes[base]) : 0
            var alpha: Float = 1
            if layout.hasAlpha {
                let av = base + 1 < bytes.count ? bytes[base + 1] : 0
                alpha = av < 128 ? 0 : 1
            }
            if index < colormap.count {
                let c = colormap[index]
                out[i] = SIMD4(gammaLUT8[Int(c.x)], gammaLUT8[Int(c.y)], gammaLUT8[Int(c.z)], alpha)
            } else {
                out[i] = SIMD4(0, 0, 0, alpha)
            }
        }
    }
    return out
}

/// Converts a mask/channel tile buffer to 0...1 values. No transfer curve is applied.
/// Always returns exactly `max(0, pixelCount)` values; missing bytes read as zero.
func convertMask(_ bytes: [UInt8], pixelCount: Int, precision: Precision) -> [Float] {
    let count = max(0, pixelCount)
    let size = max(1, precision.bytesPerComponent)
    var out = [Float](repeating: 0, count: count)
    for i in 0..<count {
        out[i] = clamp01(readComponent(bytes, i &* size, precision, size: size))
    }
    return out
}
