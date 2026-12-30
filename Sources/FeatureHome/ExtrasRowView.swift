#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

struct ExtrasRowView: View {
    let state: LoadState<[MediaExtra]>
    let parent: MediaItem
    var leadingInset: CGFloat = PlozzTheme.Metrics.screenPadding
    var spoilerSettings: SpoilerSettings = .default
    var reservesLoadingFocus = false
    var onFocusEntered: (() -> Void)?
    var onSelect: (MediaExtra) -> Void
    var onRetry: () -> Void

    @Environment(\.plozzMetrics) private var metrics
    @State private var showsLoadingPlaceholders = false

    var body: some View {
        content
            .environment(\.plozzCardCaptionView, .extras)
            .padding(.top, -metrics.railTopPadding)
            .padding(.bottom, -metrics.railVerticalPadding)
            .task(id: state.diagnosticName) {
                showsLoadingPlaceholders = false
                guard state.isLoading else { return }
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, state.isLoading else { return }
                showsLoadingPlaceholders = true
            }
    }

    @ViewBuilder
    private var content: some View {
        let extras = state.value ?? []
        if !extras.isEmpty || reservesLoadingFocus {
            MediaRowView(
                title: Text("Extras"),
                items: extras.map { Self.cardItem(for: $0, parent: parent) },
                style: .landscape,
                artworkPolicy: .extra,
                spoilerSettings: spoilerSettings,
                leadingInset: leadingInset,
                onFocusEntered: extras.isEmpty ? nil : onFocusEntered,
                loadingPlaceholderCount: extras.isEmpty ? 5 : 0,
                reservesLoadingFocus: reservesLoadingFocus,
                playsOnSelect: true,
                onSelect: { item in
                    guard let extra = extras.first(where: {
                        $0.item.stablePresentationID == item.stablePresentationID
                    }) else { return }
                    onSelect(extra)
                }
            )
        } else if state.isLoading && showsLoadingPlaceholders {
            MediaRowView(title: Text("Extras"), items: [], style: .landscape, leadingInset: leadingInset,
                         loadingPlaceholderCount: 5, onSelect: { _ in })
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else if case .failed(let error) = state {
            ExtrasFailureRow(
                message: error.userMessage,
                leadingInset: leadingInset,
                onFocusEntered: onFocusEntered,
                onRetry: onRetry
            )
        }
    }

    // Use only the active library item's artwork, never a title search for
    // generic clip names such as "Official Trailer". Playback uses the original.
    static func cardItem(for extra: MediaExtra, parent: MediaItem) -> MediaItem {
        var card = extra.item
        guard parent.kind == .movie || parent.kind == .series,
              card.sourceAccountID == nil || parent.sourceAccountID == nil
                || card.sourceAccountID == parent.sourceAccountID else { return card }
        let fallback = parent.artworkReferences(for: .landscapeCard)
            + parent.artworkReferences(for: .detailBackdrop)
            + parent.artworkReferences(for: .poster)
        guard !fallback.isEmpty else { return card }
        let native = card.artworkReferences(for: .landscapeCard) + card.artworkReferences(for: .detailBackdrop)
        card.artworkSelections.removeAll { $0.placement == .detailBackdrop }
        card.artworkSelections.append(.init(placement: .detailBackdrop, references: native + fallback))
        return card
    }
}

private struct ExtrasFailureRow: View {
    @Environment(\.firstCardFocusRequest) private var firstCardFocusRequest
    @FocusState private var retryFocused: Bool
    let message: LocalizedStringResource
    let leadingInset: CGFloat
    let onFocusEntered: (() -> Void)?
    let onRetry: () -> Void

    @Environment(\.plozzMetrics) private var metrics

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Extras")
                .font(PlozzRailTitle.font(
                    sectionHeaderFontSize: metrics.sectionHeaderFontSize
                ))
            Text(message)
                .foregroundStyle(.secondary)
            Button("Try Again", action: onRetry)
                .focused($retryFocused)
                .onChange(of: retryFocused) { _, focused in
                    if focused { onFocusEntered?() }
                }
                .onChange(of: firstCardFocusRequest, initial: true) { _, request in
                    if request != nil { retryFocused = true }
                }
        }
        .padding(.leading, leadingInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
