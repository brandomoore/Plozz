#if os(tvOS)
import CoreModels
import CoreUI
import SwiftUI

struct LiveTVGlassTagRow: View {
    enum Size {
        case hero, row
        var factor: CGFloat { self == .hero ? 1 : 0.75 }
    }

    let texts: [String]
    var languages: Set<String> = []
    let size: Size
    let glass: LiveTVGlassLayout
    var onLight = false

    var body: some View {
        let scale = glass.ui(size.factor)
        HStack(spacing: 12 * scale) {
            ForEach(Array(texts.enumerated()), id: \.offset) { _, text in
                MediaBadgeChip(badge: .channelTag(text, isLanguage: languages.contains(text)), adjacentSpacing: 0)
            }
        }
        .environment(\.mediaBadgeScale, scale)
        .environment(\.metadataTextScale, 1)
        .lineLimit(1)
        .fixedSize()
        .modifier(LiveTVGlassTagInversion(isActive: onLight))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: texts.joined(separator: ", ")))
    }
}

private struct LiveTVGlassTagInversion: ViewModifier {
    let isActive: Bool
    func body(content: Content) -> some View {
        if isActive { content.colorInvert() } else { content }
    }
}
#endif
