import ImageIO
import SwiftUI
import WidgetKit

enum ShelfArtwork {
    case thumbnail(CGImage)
    case unavailable

    init(thumbnail data: Data?) {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 640
              ] as CFDictionary) else {
            self = .unavailable
            return
        }
        self = .thumbnail(image)
    }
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

extension ShelfArtwork {
    /// Original gallery art follows the same cropping and tinted-image path
    /// as a real thumbnail. It is never substituted for missing library art.
    static func illustration(_ seed: Int) -> Self {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return .unavailable }
        let palettes = [
            [0x576E7A, 0xF5A866, 0xFFDE9C, 0xA65E40, 0x472E30],
            [0x1F3B59, 0x80BAB8, 0xD4EDDE, 0x3B757A, 0x1C3B47],
            [0x4D3866, 0xD6918F, 0xFFD9BD, 0x7A5275, 0x3B304D]
        ]
        let colors = palettes[seed % palettes.count].map { rgb in
            CGColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        guard let sky = CGGradient(colorsSpace: space, colors: [colors[0], colors[1]] as CFArray, locations: nil) else {
            return .unavailable
        }
        context.drawLinearGradient(sky, start: CGPoint(x: 0, y: 180), end: .zero, options: [])
        if !seed.isMultiple(of: 2) {
            context.translateBy(x: 320, y: 0)
            context.scaleBy(x: -1, y: 1)
        }
        context.setFillColor(colors[2])
        context.fillEllipse(in: CGRect(x: 194, y: 98, width: 48, height: 48))
        func ridge(_ heights: [CGFloat], color: CGColor) {
            context.beginPath()
            context.move(to: .zero)
            for (index, height) in heights.enumerated() {
                context.addLine(to: CGPoint(x: CGFloat(index) * 64, y: height))
            }
            context.addLine(to: CGPoint(x: 320, y: 0))
            context.closePath()
            context.setFillColor(color)
            context.fillPath()
        }
        ridge([52, 88, 77, 115, 68, 95], color: colors[3])
        ridge([79, 56, 74, 36, 58, 65], color: colors[4])
        return context.makeImage().map(Self.thumbnail) ?? .unavailable
    }
}
