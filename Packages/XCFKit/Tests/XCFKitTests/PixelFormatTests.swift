import XCTest
@testable import XCFKit

final class PixelFormatTests: XCTestCase {
    private func prec(_ b: Int, float: Bool = false, linear: Bool) -> Precision {
        Precision(bytesPerComponent: b, isFloat: float, isLinear: linear)
    }

    private func close(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ eps: Float = 1e-5,
                       file: StaticString = #filePath, line: UInt = #line) {
        for i in 0..<4 { XCTAssertEqual(a[i], b[i], accuracy: eps, "component \(i)", file: file, line: line) }
    }

    func testSrgbRoundTrip() {
        for v in stride(from: Float(0), through: 1, by: 0.05) {
            XCTAssertEqual(linearToSrgb(srgbToLinear(v)), v, accuracy: 1e-5)
        }
        XCTAssertEqual(srgbToLinear(0.5), 0.214041, accuracy: 1e-5)
    }

    func testHalf() {
        XCTAssertEqual(halfToFloat(0x3C00), 1.0)
        XCTAssertEqual(halfToFloat(0xC000), -2.0)
        XCTAssertEqual(halfToFloat(0x7BFF), 65504)
        XCTAssertEqual(halfToFloat(0x0001), 5.9604645e-8)
        XCTAssertEqual(halfToFloat(0x7C00), .infinity)
        XCTAssertEqual(halfToFloat(0xFC00), -.infinity)
        XCTAssertTrue(halfToFloat(0x7E00).isNaN)
        XCTAssertEqual(halfToFloat(0x0000), 0)
    }

    func testRGB8Gamma() {
        let l = PixelLayout(baseType: .rgb, precision: prec(1, linear: false), hasAlpha: true)
        XCTAssertEqual(l.bpp, 4)
        let out = convertToLinearRGBA([255, 128, 0, 255], pixelCount: 1, layout: l, colormap: [])
        close(out[0], SIMD4(1, srgbToLinear(128.0 / 255), 0, 1))
    }

    func testRGB16Linear() {
        let l = PixelLayout(baseType: .rgb, precision: prec(2, linear: true), hasAlpha: false)
        let out = convertToLinearRGBA([0x80, 0, 0x80, 0, 0x80, 0], pixelCount: 1, layout: l, colormap: [])
        let v: Float = 32768.0 / 65535
        close(out[0], SIMD4(v, v, v, 1))
    }

    func testRGB32IntGamma() {
        let l = PixelLayout(baseType: .rgb, precision: prec(4, linear: false), hasAlpha: false)
        let out = convertToLinearRGBA([UInt8](repeating: 0xFF, count: 12), pixelCount: 1, layout: l, colormap: [])
        close(out[0], SIMD4(1, 1, 1, 1))
    }

    func testFloatLinear() {
        let l = PixelLayout(baseType: .rgb, precision: prec(4, float: true, linear: true), hasAlpha: false)
        let b = Array(Float(0.25).bitPattern.bigEndianBytes) + Array(Float(0.25).bitPattern.bigEndianBytes)
            + Array(Float(0.25).bitPattern.bigEndianBytes)
        let out = convertToLinearRGBA(b, pixelCount: 1, layout: l, colormap: [])
        close(out[0], SIMD4(0.25, 0.25, 0.25, 1))
    }

    func testDoubleGamma() {
        let l = PixelLayout(baseType: .rgb, precision: prec(8, float: true, linear: false), hasAlpha: false)
        let one = Array(Double(0.5).bitPattern.bigEndianBytes)
        let out = convertToLinearRGBA(one + one + one, pixelCount: 1, layout: l, colormap: [])
        let e = srgbToLinear(0.5)
        close(out[0], SIMD4(e, e, e, 1))
    }

    func testHalfPixel() {
        let l = PixelLayout(baseType: .rgb, precision: prec(2, float: true, linear: true), hasAlpha: true)
        let out = convertToLinearRGBA([0x3C, 0x00, 0x00, 0x00, 0x38, 0x00, 0x3C, 0x00], pixelCount: 1, layout: l, colormap: [])
        close(out[0], SIMD4(1, 0, 0.5, 1))
    }

    func testGrayAlpha8() {
        let l = PixelLayout(baseType: .gray, precision: prec(1, linear: false), hasAlpha: true)
        XCTAssertEqual(l.bpp, 2)
        let out = convertToLinearRGBA([64, 255], pixelCount: 1, layout: l, colormap: [])
        let v = srgbToLinear(64.0 / 255)
        close(out[0], SIMD4(v, v, v, 1))
    }

    func testIndexedAlphaThreshold() {
        let l = PixelLayout(baseType: .indexed, precision: prec(1, linear: false), hasAlpha: true)
        let cm: [SIMD3<UInt8>] = [SIMD3(255, 0, 0)]
        XCTAssertEqual(convertToLinearRGBA([0, 127], pixelCount: 1, layout: l, colormap: cm)[0].w, 0)
        close(convertToLinearRGBA([0, 128], pixelCount: 1, layout: l, colormap: cm)[0], SIMD4(1, 0, 0, 1))
    }

    func testIndexedOutOfRange() {
        let l = PixelLayout(baseType: .indexed, precision: prec(1, linear: false), hasAlpha: false)
        XCTAssertEqual(l.bpp, 1)
        close(convertToLinearRGBA([5], pixelCount: 1, layout: l, colormap: [SIMD3(255, 0, 0)])[0], SIMD4(0, 0, 0, 1))
    }

    func testIndexedBppIgnoresPrecision() {
        let l = PixelLayout(baseType: .indexed, precision: prec(4, linear: true), hasAlpha: true)
        XCTAssertEqual(l.bpp, 2)
    }

    func testFloatNaNAndAlphaClamp() {
        let l = PixelLayout(baseType: .gray, precision: prec(4, float: true, linear: true), hasAlpha: true)
        let b = Array(Float.nan.bitPattern.bigEndianBytes) + Array(Float(2).bitPattern.bigEndianBytes)
        let out = convertToLinearRGBA(b, pixelCount: 1, layout: l, colormap: [])
        close(out[0], SIMD4(0, 0, 0, 1))
    }

    func testMask16() {
        let p = prec(2, linear: true)
        XCTAssertEqual(convertMask([0xFF, 0xFF, 0, 0], pixelCount: 2, precision: p), [1.0, 0.0])
    }

    func testShortBufferDoesNotTrap() {
        let l = PixelLayout(baseType: .rgb, precision: prec(2, linear: true), hasAlpha: true)
        let out = convertToLinearRGBA([1, 2, 3], pixelCount: 3, layout: l, colormap: [])
        XCTAssertEqual(out.count, 3)
        XCTAssertEqual(out[2], SIMD4<Float>(0, 0, 0, 0))
        let m = convertMask([1], pixelCount: 4, precision: prec(4, float: true, linear: true))
        XCTAssertEqual(m.count, 4)
        XCTAssertEqual(convertToLinearRGBA([], pixelCount: -1, layout: l, colormap: []).count, 0)
    }
}

private extension FixedWidthInteger {
    var bigEndianBytes: [UInt8] {
        withUnsafeBytes(of: self.bigEndian) { Array($0) }
    }
}
