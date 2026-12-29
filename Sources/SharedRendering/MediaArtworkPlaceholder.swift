#if canImport(SwiftUI)
import SwiftUI
import CoreModels

/// The neutral stand-in for media artwork that is missing or failed to load.
///
/// Shared by the native Mac, TV and mobile artwork loaders.
///
/// Normally text-free when a caption names the item. Surfaces that hide their
/// captions supply a spoiler-safe title so missing artwork remains identifiable
/// without changing the card's footprint.
///
/// Marked decorative so VoiceOver reads the card's real label instead of
/// announcing an image.
public struct MediaArtworkPlaceholder: View {
    package nonisolated static let revealDuration = 0.36

    public enum Symbol: String, Sendable {
        case playback = "play.rectangle"
        case media = "rectangle.dashed"
        case folder = "folder.fill"

        public init(for item: MediaItem) {
            if item.kind == .folder {
                self = .folder
                return
            }
            self = item.scheduledAirDate != nil || TitleClassifier.isNotOwnedForBadge(item)
                ? .media : .playback
        }
    }

    private let tint: Color
    private let glyphSize: CGFloat
    private let symbol: Symbol
    private let cornerRadius: CGFloat
    private let cornerStyle: RoundedCornerStyle
    private let title: Text?
    private let titleColor: Color
    private let titleFont: Font

    /// - Parameters:
    ///   - tint: colour the wash and glyph derive from. Defaults to `.secondary`
    ///     so the placeholder tracks the theme; pass an explicit colour where the
    ///     backdrop isn't theme-controlled (e.g. over video).
    ///   - glyphSize: point size of the glyph, so a small episode thumbnail
    ///     and a full poster stay visually proportionate.
    ///   - symbol: use `.media` when no playable content is represented. It
    ///     draws an empty dashed box, without a fill or center glyph.
    ///   - cornerRadius: matches the enclosing artwork's clipping radius.
    ///   - title: identifying text only when no visible caption names the item.
    public init(
        tint: Color = .secondary,
        glyphSize: CGFloat = 40,
        symbol: Symbol = .playback,
        cornerRadius: CGFloat = 6,
        cornerStyle: RoundedCornerStyle = .continuous,
        title: Text? = nil,
        titleColor: Color = .primary,
        titleFont: Font = .headline
    ) {
        self.tint = tint
        self.glyphSize = glyphSize
        self.symbol = symbol
        self.cornerRadius = cornerRadius
        self.cornerStyle = cornerStyle
        self.title = title
        self.titleColor = titleColor
        self.titleFont = titleFont
    }

    public var body: some View {
        ZStack {
            if symbol == .media {
                RoundedRectangle(cornerRadius: cornerRadius, style: cornerStyle)
                    .strokeBorder(
                        tint.opacity(0.55),
                        style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [4, 3])
                    )
            } else {
                tint.opacity(0.08)
            }
            ArtworkPlaceholderContent(
                title: title, foreground: titleColor, titleFont: titleFont,
                symbol: Group {
                    if symbol != .media {
                        Image(systemName: symbol.rawValue)
                            .font(.system(size: glyphSize))
                            .foregroundStyle(tint)
                    }
                }
            )
        }
        .accessibilityHidden(true)
    }
}

public extension View {
    func missingLibraryArtwork() -> some View {
        MediaArtworkPlaceholder(symbol: .media).opacity(0.92)
            .background { saturation(0).opacity(0.25) }
    }
}

package struct ArtworkPlaceholderContent<Symbol: View>: View {
    let title: Text?
    let foreground: Color
    let titleFont: Font
    let symbol: Symbol

    package init(title: Text?, foreground: Color, titleFont: Font, symbol: Symbol) {
        self.title = title
        self.foreground = foreground
        self.titleFont = titleFont
        self.symbol = symbol
    }

    package var body: some View {
        if let title {
            ViewThatFits(in: .vertical) {
                VStack(spacing: 8) {
                    symbol
                    label(title)
                }
                .fixedSize(horizontal: false, vertical: true)
                label(title)
            }
            .padding(12)
        } else {
            symbol
        }
    }

    private func label(_ title: Text) -> some View {
        title
            .font(titleFont)
            .foregroundStyle(foreground)
            .multilineTextAlignment(.center)
            .lineLimit(3)
    }
}

/// A pending image has no failure glyph or title, including during its first fade.
package struct MediaArtworkSkeleton: View {
    @Environment(\.themePalette) private var palette
    let cornerRadius: CGFloat

    package init(cornerRadius: CGFloat = 0) { self.cornerRadius = cornerRadius }

    package var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(palette.fill)
            .accessibilityHidden(true)
    }
}
#endif
