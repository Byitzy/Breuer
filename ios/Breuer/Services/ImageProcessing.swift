import UIKit

/// Downscales picked photos to JPEG: the full image with the longest side at
/// most 2048 px and a thumbnail at most 400 px, both upright (EXIF
/// orientation applied). Thread-safe; call off the main actor.
enum ImageProcessing {
    nonisolated static func prepare(from data: Data, compressionQuality: CGFloat = 0.8) -> PreparedImage? {
        // UIImage(data:) has scale 1, so `size` is in pixels.
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0,
              let full = jpeg(image, maxDimension: ImageSizing.maxDimension, quality: compressionQuality),
              let thumb = jpeg(image, maxDimension: ImageSizing.thumbnailDimension, quality: 0.7)
        else { return nil }
        return PreparedImage(full: full.data, width: full.width, height: full.height,
                             thumbnail: thumb.data, thumbnailWidth: thumb.width, thumbnailHeight: thumb.height)
    }

    private nonisolated static func jpeg(_ image: UIImage, maxDimension: CGFloat,
                                         quality: CGFloat) -> (data: Data, width: Int, height: Int)? {
        let target = ImageSizing.fittedSize(for: image.size, maxDimension: maxDimension)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        guard let data = resized.jpegData(compressionQuality: quality) else { return nil }
        return (data, Int(target.width), Int(target.height))
    }
}
