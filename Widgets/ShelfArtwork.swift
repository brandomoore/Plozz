import ImageIO
import SwiftUI
import WidgetKit

enum ShelfArtwork {
    case thumbnail(CGImage)
    case unavailable

    init(thumbnail data: Data?) {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            self = .unavailable
            return
        }
        self.init(source: source)
    }

    private init(source: CGImageSource) {
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640
        ] as CFDictionary)
        self = image.map(Self.thumbnail) ?? .unavailable
    }

    static let brand = bundled("brand", extension: "png")

    static func bundled(_ name: String, extension ext: String = "jpg") -> Self {
        guard let url = Bundle(for: GalleryBundle.self).url(forResource: "widget-\(name)", withExtension: ext),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return .unavailable }
        return Self(source: source)
    }

    private final class GalleryBundle {}
}

struct ShelfArtworkView: View {
    let artwork: ShelfArtwork
    let symbol: String

    var body: some View {
        GeometryReader { proxy in
            switch artwork {
            case .thumbnail(let image):
                Image(decorative: image, scale: 1)
                    .resizable()
                    .widgetAccentedRenderingMode(.desaturated)
                    .scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
            case .unavailable:
                Rectangle().fill(.quaternary)
                    .overlay {
                        Image(systemName: symbol)
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}
