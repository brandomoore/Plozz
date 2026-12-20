import CoreModels
import Foundation
import ImageIO

package extension ArtworkNetworkFileService {
    static let maximumBytes = 32 * 1024 * 1024

    static func stillImageFailure(_ data: Data) -> ArtworkNetworkFileFailure? {
        guard !data.isEmpty else { return .empty }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let type = CGImageSourceGetType(source) as String?
        else { return .malformed }
        guard ["public.jpeg", "public.png", "org.webmproject.webp"].contains(type) else {
            return .unsupported
        }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { return .malformed }
        guard width <= 16_384, height <= 16_384, width <= 64_000_000 / height else {
            return .unsafeDimensions
        }
        return nil
    }
}
