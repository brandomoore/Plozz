#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct PrototypeGuideLoadingStatus: View {
    let preparation: LiveTVGuidePreparationModel.Status?
    private let activity = ServerCatalogImportActivity.shared
    @State private var isShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let revealDelay: Duration = .seconds(1.5)

    var body: some View {
        ZStack {
            if isShown {
                card
                    .frame(maxWidth: Self.maxWidth)
                    .padding(Self.margin)
                    .transition(.opacity)
                    .accessibilityIdentifier("live-tv-guide-loading-status")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .task {
            try? await LiveTVTimer.sleep(for: Self.revealDelay)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { isShown = true }
        }
    }

    @ViewBuilder
    private var card: some View {
        if let current = activity.current {
            SetupProgressCard(
                title: current.stage.title,
                detail: "Keep Plozz open while your channels and titles are organized.",
                symbol: current.stage == .saving ? "square.and.arrow.down" : "text.badge.plus",
                count: current.stage == .connecting ? nil : current.entries,
                countLabel: current.stage.countLabel
            )
        } else if let preparation, preparation.phase == .loading {
            LiveTVGuidePreparationStatus(status: preparation)
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .settingsGroupSurface(cornerRadius: PlozzTheme.Metrics.Radius.card)
        } else {
            SetupProgressCard(
                title: "Loading channels and guide",
                detail: "Keep Plozz open while your channels and titles are organized.",
                symbol: "antenna.radiowaves.left.and.right"
            )
        }
    }

    private static let maxWidth: CGFloat = 760
    private static let margin: CGFloat = 48
}

private extension ServerCatalogImportActivity.Import.Stage {
    var title: LocalizedStringResource {
        switch self {
        case .connecting: "Connecting to your provider"
        case .playlist: "Reading your playlist"
        case .channels: "Reading live channels"
        case .movies: "Reading movies"
        case .series: "Reading TV shows"
        case .saving: "Saving your library"
        }
    }

    var countLabel: LocalizedStringResource {
        switch self {
        case .connecting, .playlist: "Playlist entries read"
        case .channels: "Live channels read"
        case .movies: "Movies read"
        case .series: "TV shows read"
        case .saving: "Library records saved"
        }
    }
}
#endif
