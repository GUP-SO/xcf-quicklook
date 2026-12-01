import AppKit
import QuickLookThumbnailing
import XCFKit

final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        let maxPoints = max(request.maximumSize.width, request.maximumSize.height)
        let maxPixelSize = Int(maxPoints * request.scale)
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

    private static func aspectFit(_ size: CGSize, into box: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0, box.width > 0, box.height > 0 else { return box }
        let scale = min(box.width / size.width, box.height / size.height)
        return CGSize(width: max(1, (size.width * scale).rounded()),
                      height: max(1, (size.height * scale).rounded()))
    }
}
