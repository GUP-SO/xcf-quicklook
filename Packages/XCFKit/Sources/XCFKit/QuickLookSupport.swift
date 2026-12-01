import Foundation
import CoreGraphics
import ImageIO

/// Convenience entry points used by the Quick Look extensions.
public enum XCFQuickLook {
    /// Files on volumes that are not local may not be memory-mapped and are read into memory instead,
    /// so they are limited to this size.
    static let maxNonLocalFileBytes = 256 << 20

    /// Reads and renders an XCF file, fitted into `maxPixelSize` on its longest side. Throws
    /// `.limitExceeded("file size")` for files over `limits.maxFileBytes`, and for files over 256 MiB
    /// on volumes that are not local (or not known to be).
    public static func image(
        contentsOf url: URL,
        maxPixelSize: Int,
        limits: Limits = .default
    ) throws -> CGImage {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .volumeIsLocalKey])
        if let size = values.fileSize {
            try checkFileSize(size, isLocal: values.volumeIsLocal, limits: limits)
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let document = try XCFDocument(data: data, limits: limits)
        return try XCFRenderer(document: document, limits: limits).render(maxPixelSize: maxPixelSize)
    }

    /// Rejects files that are too large to read: over `limits.maxFileBytes`, or over
    /// `maxNonLocalFileBytes` unless the volume is known to be local.
    static func checkFileSize(_ size: Int, isLocal: Bool?, limits: Limits) throws {
        guard size <= limits.maxFileBytes, isLocal == true || size <= maxNonLocalFileBytes else {
            throw XCFError.limitExceeded("file size")
        }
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
