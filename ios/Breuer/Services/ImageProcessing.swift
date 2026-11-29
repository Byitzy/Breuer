import UIKit

/// Downscales picked photos to JPEG with the longest side ≤ 2048 px.
/// Thread-safe; call off the main actor.
enum ImageProcessing {
    nonisolated static func uploadJPEG(
        from data: Data,
        maxDimension: CGFloat = ImageSizing.maxDimension,
        compressionQuality: CGFloat = 0.8
    ) -> Data? {
        // UIImage(data:) has scale 1, so `size` is in pixels; drawing applies
        // the EXIF orientation, so the output is upright.
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else {
            return nil
        }
        let target = ImageSizing.fittedSize(for: image.size, maxDimension: maxDimension)

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: compressionQuality)
    }
}
