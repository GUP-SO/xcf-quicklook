import Quartz
import UniformTypeIdentifiers
import XCFKit

final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let limits = Limits(deadline: Date().addingTimeInterval(15))
        let image = try XCFQuickLook.image(contentsOf: request.fileURL, maxPixelSize: 2048, limits: limits)
        let size = CGSize(width: image.width, height: image.height)
        return QLPreviewReply(dataOfContentType: .png, contentSize: size) { _ in
            try XCFQuickLook.pngData(image)
        }
    }
}
