// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
#if os(iOS)
import SwiftUI
import CoreModels
import CoreUI

struct ArtworkPlaceholder: View {
    var iconScale: CGFloat = 0.32
    var cornerRadius: CGFloat = 0
    var circular: Bool = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.musicPlayerBlackout) private var blackout

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            Color.mozzArtworkPlaceholder
                .overlay(
                    Image(mozz: "music.note")
                        .resizable().scaledToFit()
                        .frame(width: side * iconScale, height: side * iconScale)
                        .foregroundStyle(.secondary)
                        .opacity(0.35)
                )
                .overlay {
                    if blackout { border }
                }
                .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    @ViewBuilder private var border: some View {
        if circular {
            Circle().strokeBorder(Color.mozzHairline, lineWidth: 1)
        } else {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.mozzHairline, lineWidth: 1)
        }
    }

}

struct ArtworkView: View {
    let track: Track
    let seed: String
    var size: CGFloat = 48
    var cornerRadius: CGFloat = 6
    var circular: Bool = false

    @EnvironmentObject private var env: MusicPlayerEnvironment
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Group {
            if let url = resolvedURL {
                CachedArtworkImage(url: url) { placeholder }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .task(id: "\(track.id)|\(artworkPolicy.forArea(.music).identity)") {
            await env.loadArtwork(for: track, policy: artworkPolicy.forArea(.music))
        }
    }

    private var shape: AnyShape {
        circular
            ? AnyShape(Circle())
            : AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var resolvedURL: URL? {
        guard let artwork = env.playback.track(track.source).artwork,
              let backend = env.active?.backend else { return nil }
        let pixels = ArtworkResolution.rung(forPoints: size, scale: displayScale)
        return backend.artworkURL(for: artwork, size: pixels)
    }

    private var placeholder: some View {
        ArtworkPlaceholder(cornerRadius: cornerRadius, circular: circular)
    }
}

#endif
