import AppKit
import QuickLookThumbnailing
import XCFKit

final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        let maxPixelSize = Self.pixelSize(
            points: max(request.maximumSize.width, request.maximumSize.height), scale: request.scale)
        let limits = Limits(deadline: Date().addingTimeInterval(8))
        do {
            let image = try XCFQuickLook.image(
                contentsOf: request.fileURL, maxPixelSize: maxPixelSize, limits: limits)
            let contextSize = Self.aspectFit(
                CGSize(width: image.width, height: image.height), into: request.maximumSize)
            let reply = QLThumbnailReply(contextSize: contextSize, currentContextDrawing: { () -> Bool in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(origin: .zero, size: contextSize))
                return true
            })
            handler(reply, nil)
        } catch {
            handler(nil, error)
        }
    }

    /// Requested pixel size, clamped to 1...16384; non-finite (NaN, infinite) requests fall back to 1
    /// instead of trapping in the `Int` conversion.
    private static func pixelSize(points: CGFloat, scale: CGFloat) -> Int {
        let pixels = points * scale
        guard pixels.isFinite else { return 1 }
        return Int(min(max(pixels, 1), 16_384))
    }

    private static func aspectFit(_ size: CGSize, into box: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0, box.width > 0, box.height > 0 else { return box }
        let scale = min(box.width / size.width, box.height / size.height)
        return CGSize(width: max(1, (size.width * scale).rounded()),
                      height: max(1, (size.height * scale).rounded()))
    }
}
