import Foundation
import CoreGraphics
import ImageIO
@testable import XCFKit

/// Compares rendered images with 8-bit straight-alpha reference PNGs.
enum ImageCompare {
    /// Quantizes a rendered image to 8-bit straight RGBA.
    static func bytes(_ image: RenderedImage) -> [UInt8] {
        image.pixels.flatMap { p -> [UInt8] in
            [p.x, p.y, p.z, p.w].map { UInt8((min(max($0.isNaN ? 0 : $0, 0), 1) * 255).rounded()) }
        }
    }

    /// Loads a PNG as 8-bit straight RGBA. Returns nil for unsupported layouts.
    static func loadRGBA8(_ url: URL) -> (width: Int, height: Int, bytes: [UInt8])? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
              img.bitsPerComponent == 8,
              let data = img.dataProvider?.data as Data? else { return nil }
        let w = img.width, h = img.height, stride = img.bytesPerRow
        let channels = img.bitsPerPixel / 8
        let alpha = img.alphaInfo
        guard channels == 4 || channels == 3 else { return nil }
        let order = img.bitmapInfo.intersection(.byteOrderMask)
        guard order.isEmpty || order == .byteOrder32Big else { return nil }
        guard [.last, .premultipliedLast, .none, .noneSkipLast].contains(alpha) else { return nil }
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let s = y * stride + x * channels
                let o = (y * w + x) * 4
                var r = Int(data[s]), g = Int(data[s + 1]), b = Int(data[s + 2])
                var a = 255
                if channels == 4, alpha == .last || alpha == .premultipliedLast { a = Int(data[s + 3]) }
                if alpha == .premultipliedLast, a > 0 {
                    r = min(255, (r * 255 + a / 2) / a)
                    g = min(255, (g * 255 + a / 2) / a)
                    b = min(255, (b * 255 + a / 2) / a)
                }
                out[o] = UInt8(r); out[o + 1] = UInt8(g); out[o + 2] = UInt8(b); out[o + 3] = UInt8(a)
            }
        }
        return (w, h, out)
    }

    /// Mean absolute error and largest per-channel difference, in 8-bit units. RGB is ignored where
    /// both alphas are 0. A size mismatch or unreadable PNG yields `(.infinity, 255)`.
    static func compare(_ a: RenderedImage, referencePNG: URL) -> (mae: Double, maxDelta: Int) {
        guard let ref = loadRGBA8(referencePNG), ref.width == a.width, ref.height == a.height else {
            return (.infinity, 255)
        }
        let mine = bytes(a)
        var sum = 0, count = 0, maxDelta = 0
        for i in 0..<(a.width * a.height) {
            let o = i * 4
            let channels = mine[o + 3] == 0 && ref.bytes[o + 3] == 0 ? [3] : [0, 1, 2, 3]
            for c in channels {
                let d = abs(Int(mine[o + c]) - Int(ref.bytes[o + c]))
                sum += d
                count += 1
                maxDelta = max(maxDelta, d)
            }
        }
        return (count > 0 ? Double(sum) / Double(count) : 0, maxDelta)
    }

    /// Debug aid: writes a rendered image as an 8-bit straight-alpha PNG.
    static func writePNG(_ image: RenderedImage, to url: URL) {
        let data = Data(bytes(image))
        guard let provider = CGDataProvider(data: data as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let cg = CGImage(width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: image.width * 4, space: space,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(dest, cg, nil)
        CGImageDestinationFinalize(dest)
    }
}
