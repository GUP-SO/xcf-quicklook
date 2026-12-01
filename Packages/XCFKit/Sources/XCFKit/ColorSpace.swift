import Foundation

/// sRGB electro-optical transfer function (gamma-encoded to linear light).
func srgbToLinear(_ v: Float) -> Float {
    if v <= 0.04045 { return v / 12.92 }
    return powf((v + 0.055) / 1.055, 2.4)
}

/// Inverse sRGB transfer function (linear light to gamma-encoded).
func linearToSrgb(_ v: Float) -> Float {
    if v <= 0.0031308 { return v * 12.92 }
    return 1.055 * powf(v, 1.0 / 2.4) - 0.055
}

/// Decodes an IEEE 754 binary16 value without using `Float16`.
func halfToFloat(_ bits: UInt16) -> Float {
    let sign: UInt32 = UInt32(bits >> 15) << 31
    let exp = UInt32((bits >> 10) & 0x1F)
    let man = UInt32(bits & 0x3FF)
    if exp == 0 {
        if man == 0 { return Float(bitPattern: sign) }
        // Subnormal: man * 2^-24
        let f = Float(man) * Float(sign: .plus, exponent: -24, significand: 1)
        return sign == 0 ? f : -f
    }
    if exp == 0x1F {
        return Float(bitPattern: sign | 0x7F80_0000 | (man << 13))
    }
    return Float(bitPattern: sign | ((exp + 112) << 23) | (man << 13))
}
