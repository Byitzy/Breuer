#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

enum ImageSizing {
    /// Longest side allowed for uploaded photos (spec: ≤ 2048 px).
    static let maxDimension: CGFloat = 2048

    /// Scales `size` down (never up) so its longest side is at most `maxDimension`,
    /// preserving aspect ratio. Results are rounded to whole pixels.
    static func fittedSize(for size: CGSize, maxDimension: CGFloat = maxDimension) -> CGSize {
        let longest = max(size.width, size.height)
        guard longest > maxDimension, longest > 0 else {
            return CGSize(width: size.width.rounded(), height: size.height.rounded())
        }
        let scale = maxDimension / longest
        return CGSize(
            width: max(1, (size.width * scale).rounded()),
            height: max(1, (size.height * scale).rounded())
        )
    }

    /// Storage object path for a post image: `<family_id>/posts/<uuid>.jpg`.
    static func postImagePath(familyId: UUID, imageId: UUID = UUID()) -> String {
        "\(familyId.uuidString.lowercased())/posts/\(imageId.uuidString.lowercased()).jpg"
    }
}
