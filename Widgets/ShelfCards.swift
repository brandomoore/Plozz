import SwiftUI
import WidgetKit

struct ResumeCard: View {
    let item: ShelfItem
    let featured: Bool
    let renderingMode: WidgetRenderingMode
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if featured && renderingMode == .fullColor && !typeSize.isAccessibilitySize {
            ShelfArtworkView(artwork: item.artwork, symbol: WidgetShelf.watching.symbol)
                .overlay { ShelfScrim() }
                .overlay(alignment: .bottomLeading) {
                    ResumeCaption(item: item, featured: true)
                        .foregroundStyle(.white)
                        .padding(16)
                }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if !typeSize.isAccessibilitySize {
                    ShelfArtworkView(artwork: item.artwork, symbol: WidgetShelf.watching.symbol)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .overlay(alignment: .leading) {
                            if renderingMode == .fullColor, case let .thumbnail(mark) = item.wordmark {
                                CardWordmark(image: mark, maxWidth: 90, maxHeight: 34).padding(.leading, 8)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                ResumeCaption(item: item, featured: false)
            }
            .padding(featured ? 14 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

private struct ResumeCaption: View {
    let item: ShelfItem
    let featured: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: featured ? 5 : 3) {
            if featured, case let .thumbnail(mark) = item.wordmark {
                CardWordmark(image: mark, maxWidth: 184, maxHeight: 55)
            } else {
                Text(verbatim: item.title)
                    .font(featured ? .title2.bold() : .subheadline.weight(.semibold))
                    .lineLimit(featured || typeSize.isAccessibilitySize ? 2 : 1)
            }
            HStack(spacing: 5) {
                Image(systemName: "play.fill").font(.caption2.weight(.bold))
                if let progress = item.progress {
                    ShelfProgressTrack(progress: progress).frame(width: featured ? 40 : 25)
                }
                ViewThatFits(in: .horizontal) {
                    if let subtitle = item.subtitle, let remaining = item.remainingTime {
                        Text("\(subtitle) · \(remaining)").fixedSize()
                    }
                    if let text = item.subtitle ?? item.remainingTime {
                        Text(verbatim: text).lineLimit(1)
                    }
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ReleaseCard: View {
    let item: ShelfItem
    let referenceDate: Date
    let compact: Bool
    let renderingMode: WidgetRenderingMode
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if renderingMode == .fullColor && !typeSize.isAccessibilitySize {
            ShelfArtworkView(artwork: item.artwork, symbol: WidgetShelf.upcoming.symbol)
                .overlay { ShelfScrim() }
                .overlay(alignment: .bottomLeading) {
                    caption.foregroundStyle(.white).padding(compact ? 11 : 15)
                }
        } else {
            VStack(spacing: 0) {
                if !typeSize.isAccessibilitySize {
                    ShelfArtworkView(artwork: item.artwork, symbol: WidgetShelf.upcoming.symbol)
                }
                caption.padding(10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private var caption: some View {
        HStack(alignment: .bottom, spacing: compact ? 6 : 12) {
            ReleaseCaption(item: item, prominent: !compact, usesWordmark: renderingMode == .fullColor && !typeSize.isAccessibilitySize)
            if let date = item.releaseDate {
                ReleaseDayMark(date: date, referenceDate: referenceDate, baseSize: compact ? 14 : 20)
            }
        }
    }
}

private struct ReleaseCaption: View {
    let item: ShelfItem
    let prominent: Bool
    var usesWordmark = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if usesWordmark, case let .thumbnail(mark) = item.wordmark {
                CardWordmark(image: mark, maxWidth: prominent ? 157 : 94, maxHeight: prominent ? 49 : 34)
            } else {
                Text(verbatim: item.title)
                    .font(prominent ? .title3.bold() : .subheadline.weight(.semibold))
                    .lineLimit(2)
            }
            if item.hasReleaseTime, let date = item.releaseDate {
                ViewThatFits(in: .horizontal) {
                    if let subtitle = item.subtitle {
                        Text("\(subtitle) · \(date, format: .dateTime.hour().minute())").fixedSize()
                    }
                    Text(date, format: .dateTime.hour().minute())
                }
                .font(.caption)
            } else if let subtitle = item.subtitle {
                Text(verbatim: subtitle).font(.caption).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CardWordmark: View {
    let image: CGImage
    let maxWidth: CGFloat
    let maxHeight: CGFloat

    var body: some View {
        let scale = min(maxWidth / CGFloat(image.width), maxHeight / CGFloat(image.height))
        Image(decorative: image, scale: 1)
            .resizable().scaledToFit()
            .frame(maxWidth: CGFloat(image.width) * scale, maxHeight: CGFloat(image.height) * scale, alignment: .leading)
            .shadow(color: .black.opacity(0.7), radius: 2, y: 1)
            .accessibilityHidden(true)
    }
}

struct ShelfRow: View {
    let shelf: WidgetShelf
    let item: ShelfItem
    let referenceDate: Date
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 11) {
            if !typeSize.isAccessibilitySize {
                ShelfArtworkView(artwork: item.artwork, symbol: shelf.symbol)
                    .frame(width: 78, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            if shelf == .watching {
                ResumeCaption(item: item, featured: false)
            } else {
                ReleaseCaption(item: item, prominent: false)
                if let date = item.releaseDate {
                    ReleaseDayMark(date: date, referenceDate: referenceDate, baseSize: 13)
                }
            }
        }
        .frame(minHeight: 44)
    }
}

private struct ShelfScrim: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        LinearGradient(stops: [
            .init(color: .clear, location: 0.25),
            .init(color: .black.opacity(contrast == .increased ? 0.7 : 0.28), location: 0.60),
            .init(color: .black.opacity(0.94), location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }
}

private struct ShelfProgressTrack: View {
    let progress: Double

    var body: some View {
        GeometryReader { geometry in
            Capsule().opacity(0.34)
                .overlay(alignment: .leading) {
                    Capsule().frame(width: progress > 0 ? max(4, geometry.size.width * progress) : 0)
                }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

struct ShelfItemAccessibility: ViewModifier {
    let shelf: WidgetShelf
    let item: ShelfItem

    func body(content: Content) -> some View {
        content.accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(value)
    }

    private var label: Text {
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            Text("\(item.title), \(subtitle)", comment: "VoiceOver: media title and episode or release description.")
        } else {
            Text(verbatim: item.title)
        }
    }

    private var value: Text {
        if shelf == .upcoming, let date = item.releaseDate {
            return Text(date, format: item.hasReleaseTime ? .dateTime.weekday(.wide).month(.wide).day().hour().minute() : .dateTime.weekday(.wide).month(.wide).day())
        } else if shelf == .watching, let progress = item.progress {
            let watched = Text("\(progress, format: .percent.precision(.fractionLength(0))) watched",
                               comment: "VoiceOver: the proportion of this movie or episode already watched.")
            if let remaining = item.remainingTime {
                return Text("\(watched), \(Text("\(remaining) left"))")
            }
            return watched
        }
        return Text("")
    }
}
