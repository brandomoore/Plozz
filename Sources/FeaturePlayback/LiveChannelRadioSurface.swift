#if canImport(SwiftUI) && canImport(UIKit)
import CoreModels
import CoreUI
import SwiftUI
import UIKit

struct LiveChannelRadioSurface: View {
    let station: String // l10n:content — provider-supplied station name
    let program: LiveChannelProgramInfo?
    let logoURL: URL?
    let showsCaption: Bool
    let expanded: Bool

    @Environment(\.gradientBackgroundsEnabled) private var gradientsEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var colors: [Color] = []

    private var programTitle: String? {
        guard let title = program?.title.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        return title
    }

    var body: some View {
        FallbackAsyncImage(
            urls: [program?.artworkURL, logoURL].compactMap { $0 },
            prefersPrimaryReference: true, variant: .posterCard
        ) { EmptyView() }
        .resolvedBitmap { image, _ in
            GeometryReader { geometry in
                let size = geometry.size
                let side = min(420, min(size.width * 0.70, size.height * 0.40))
                ZStack {
                    if gradientsEnabled {
                        LiquidArtworkBackground(
                            palette: colors, animate: expanded && !reduceMotion,
                            paletteCrossfade: reduceMotion ? 0 : 1.2
                        )
                    } else {
                        Color.black
                    }
                    VStack(spacing: side * 0.07) {
                        ZStack {
                            if let image {
                                Image(uiImage: image).resizable().scaledToFit()
                            } else {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .font(.system(size: side * 0.42, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                        }
                        .frame(width: side, height: side)
                        .background(Color(white: image == nil ? 0.22 : 0.46).gradient)
                        .clipShape(RoundedRectangle(cornerRadius: side * 0.04))
                        .shadow(color: .black.opacity(0.28), radius: side * 0.05, y: side * 0.02)
                        .accessibilityHidden(true)

                        VStack(spacing: side * 0.015) {
                            Text(verbatim: programTitle ?? station)
                                .font(expanded ? .title2.weight(.semibold) : .caption.weight(.semibold))
                            if let programTitle, programTitle.caseInsensitiveCompare(station) != .orderedSame {
                                Text(verbatim: station)
                                    .font(expanded ? .headline : .caption2)
                                    .foregroundStyle(.white.opacity(0.78))
                            }
                        }
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .opacity(showsCaption ? 1 : 0)
                        .accessibilityElement(children: .combine)
                        .accessibilityHidden(!showsCaption)
                    }
                    .padding(.horizontal, size.width * 0.07)
                }
                .frame(width: size.width, height: size.height)
                .clipped()
            }
            .task(id: gradientsEnabled ? image.map(ObjectIdentifier.init) : nil) {
                guard gradientsEnabled, let image else {
                    colors = []
                    return
                }
                let palette = await Task.detached(priority: .utility) {
                    ArtworkColorExtractor.palette(from: image)
                }.value
                guard !Task.isCancelled else { return }
                colors = palette
            }
        }
    }
}
#endif
