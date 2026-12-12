import SwiftUI
import WidgetKit

struct ShelfPoster: View {
    let shelf: WidgetShelf
    let item: ShelfItem
    let renderingMode: WidgetRenderingMode
    let edgeToEdge: Bool
    let prominent: Bool

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if renderingMode == .fullColor && !typeSize.isAccessibilitySize {
            ZStack(alignment: .bottomLeading) {
                art
                captions(onArt: true)
                    .padding(.horizontal, edgeToEdge ? 14 : 10)
                    .padding(.bottom, edgeToEdge ? 14 : 9)
                    .padding(.top, 22)
                    .background {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black.opacity(contrast == .increased ? 0.90 : 0.77), location: 0.32),
                            .init(color: .black.opacity(0.94), location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                    }
            }
            .overlay(alignment: .topLeading) {
                if edgeToEdge && typeSize < .xxLarge {
                    Text(shelf.title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.72), in: Capsule())
                        .padding(11)
                }
            }
        } else {
            // Tinted and vibrant hosts may flatten a scrim into an opaque
            // shape. Keep text on the native surface rather than over imagery.
            VStack(alignment: .leading, spacing: 0) {
                if !typeSize.isAccessibilitySize {
                    art
                }
                captions(onArt: false)
                    .padding(edgeToEdge ? 12 : 7)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5))
        }
    }

    private var art: some View {
        ShelfArtworkView(artwork: item.artwork, symbol: shelf.symbol)
    }

    private func captions(onArt: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if shelf == .upcoming, let date = item.releaseDate {
                ReleaseStamp(date: date, hasTime: item.hasReleaseTime)
                    .font(.caption.weight(.semibold))
            }
            Text(verbatim: item.title)
                .font(prominent ? .headline : .subheadline.weight(.semibold))
                .lineLimit(prominent || typeSize.isAccessibilitySize ? 2 : 1)
                .layoutPriority(1)
            if let subtitle = item.subtitle, !subtitle.isEmpty,
               !typeSize.isAccessibilitySize || (shelf == .watching && item.progress == nil) {
                Text(verbatim: subtitle)
                    .font(.caption)
                    .lineLimit(1)
            }
            if shelf == .watching, let progress = item.progress {
                ShelfProgressTrack(progress: progress, color: onArt ? .white : .primary)
                    .padding(.top, 4)
            }
        }
        .foregroundStyle(onArt ? Color.white : Color.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ShelfRow: View {
    let shelf: WidgetShelf
    let item: ShelfItem
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 10) {
            if !typeSize.isAccessibilitySize {
                ShelfArtworkView(artwork: item.artwork, symbol: shelf.symbol)
                    .frame(width: 68, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let subtitle = item.subtitle, !subtitle.isEmpty, !typeSize.isAccessibilitySize {
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if typeSize.isAccessibilitySize, shelf == .upcoming, let date = item.releaseDate {
                    ReleaseStamp(date: date, hasTime: item.hasReleaseTime)
                        .font(.caption)
                }
                if shelf == .watching, let progress = item.progress {
                    ShelfProgressTrack(progress: progress, color: .primary)
                        .frame(maxWidth: 96)
                }
            }
            Spacer(minLength: 0)
            if !typeSize.isAccessibilitySize, shelf == .upcoming, let date = item.releaseDate {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(date, format: .dateTime.month(.abbreviated).day())
                        .font(.subheadline.weight(.semibold))
                    if item.hasReleaseTime {
                        Text(date, format: .dateTime.hour().minute())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .frame(minHeight: 44)
    }
}

private struct ShelfProgressTrack: View {
    let progress: Double
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.45))
                Capsule().fill(color)
                    .frame(width: geometry.size.width * CGFloat(progress))
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

private struct ReleaseStamp: View {
    let date: Date
    let hasTime: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if hasTime {
                Text(date, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .fixedSize()
            }
            Text(date, format: .dateTime.month(.abbreviated).day())
                .lineLimit(1)
        }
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
            Text(date, format: item.hasReleaseTime ? .dateTime.weekday(.wide).month(.wide).day().hour().minute() : .dateTime.weekday(.wide).month(.wide).day())
        } else if shelf == .watching, let progress = item.progress {
            Text("\(progress, format: .percent.precision(.fractionLength(0))) watched",
                 comment: "VoiceOver: the proportion of this movie or episode already watched.")
        } else {
            Text("")
        }
    }
}
