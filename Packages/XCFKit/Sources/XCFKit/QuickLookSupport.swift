import Foundation
import CoreGraphics
import ImageIO

/// Convenience entry points used by the Quick Look extensions.
public enum XCFQuickLook {
    /// Reads and renders an XCF file, fitted into `maxPixelSize` on its longest side.
    public static func image(
        contentsOf url: URL,
        maxPixelSize: Int,
        limits: Limits = .default
    ) throws -> CGImage {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let document = try XCFDocument(data: data, limits: limits)
        return try XCFRenderer(document: document, limits: limits).render(maxPixelSize: maxPixelSize)
    }

    /// Encodes an image as PNG.
    public static func pngData(_ image: CGImage) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            throw XCFError.corrupt("PNG encoder unavailable")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw XCFError.corrupt("PNG encoding failed")
        }
        return output as Data
    }
}
