import AppKit
import Quartz
import UniformTypeIdentifiers

enum SpikePreviewError: Error {
    case encodingFailed
}

// Spike: returns a 512x512 orange PNG to prove the extension is loaded for .xcf.
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let size = CGSize(width: 512, height: 512)
        return QLPreviewReply(dataOfContentType: .png, contentSize: size) { _ in
            try Self.orangeSquarePNG(side: Int(size.width))
        }
    }

    private static func orangeSquarePNG(side: Int) throws -> Data {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: side,
            pixelsHigh: side,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else {
            throw SpikePreviewError.encodingFailed
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.systemOrange.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw SpikePreviewError.encodingFailed
        }
        return data
    }
}
