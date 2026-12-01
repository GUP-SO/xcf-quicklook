import AppKit
import QuickLookThumbnailing

// Spike: paints a solid orange thumbnail to prove the extension is loaded for .xcf.
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        let size = request.maximumSize
        let reply = QLThumbnailReply(contextSize: size, currentContextDrawing: { () -> Bool in
            NSColor.systemOrange.setFill()
            NSRect(origin: .zero, size: size).fill()
            return true
        })
        handler(reply, nil)
    }
}
