// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
#if os(iOS)
import SwiftUI
import CoreModels

struct PlayerLikeControl: View {
    @EnvironmentObject private var env: MusicPlayerEnvironment
    let track: Track
    var glyphSize: CGFloat = PlayerControlMetrics.utilityGlyph

    @State private var isFavorite: Bool

    init(track: Track) {
        self.track = track
        _isFavorite = State(initialValue: track.isFavorite)
    }

    var body: some View {
        heart
            .onChange(of: track.id) { _, _ in isFavorite = track.isFavorite }
            .onChange(of: track.isFavorite) { _, new in isFavorite = new }
    }

    private var heart: some View {
        Button {
            isFavorite.toggle()
            let snapshot = track
            let liked = isFavorite
            Task { await env.setLiked(liked, track: snapshot) }
        } label: {
            Image(mozz: isFavorite ? "heart.fill" : "heart")
                .resizable().scaledToFit()
                .frame(width: glyphSize, height: glyphSize)
                .foregroundStyle(Color.primary)
                .playerHitTarget()
        }
        .buttonStyle(PlayerButtonStyle(washDiameter: glyphSize + 20))
        .accessibilityLabel(isFavorite ? "Unlike" : "Like")
    }
}

#endif
