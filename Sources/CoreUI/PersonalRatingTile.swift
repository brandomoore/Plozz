#if os(iOS) || os(tvOS)
import SharedRendering
import SwiftUI

struct PersonalRatingTile: View {
    let menu: PersonalRatingMenu
    @State private var presented = false
    @Environment(\.themePalette) private var palette

    var body: some View {
        Button { presented = true } label: {
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    if menu.running {
                        ProgressView()
                    } else if menu.failure != nil {
                        Image(systemName: "exclamationmark.circle")
                    } else if let rating = menu.rating {
                        Image(systemName: "star.fill")
                        Text(rating, format: .number)
                    } else {
                        Image(systemName: "star")
                        Text("Rate")
                    }
                }
                .font(.title2.weight(.semibold))
                Text("Your rating").font(.caption).plozzForeground(.secondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(DetailInformationLayout.cellPadding)
        }
        .plozzCardButton(cornerRadius: DetailInformationLayout.cornerRadius,
                         focusedScale: PlozzTheme.Metrics.readOnlyFocusedCardScale)
        .disabled(menu.running)
        .accessibilityLabel("Your rating")
        .accessibilityValue(menu.failure.map(Text.init) ?? menu.rating.map(menu.score) ?? Text("Not rated"))
        .accessibilityIdentifier("detail-personal-rating")
        #if os(tvOS)
        .plozzSheet(isPresented: $presented, style: .floatingCard) {
            ZStack {
                PlozzDialogBackdrop()
                PersonalRatingEditor(menu: menu)
                    .padding(52)
                    .frame(width: 960)
                    .plozzSurface(.overlay, cornerRadius: 28)
            }
            .onExitCommand { presented = false }
        }
        #else
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            PersonalRatingEditor(menu: menu)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(idealWidth: 352)
                .presentationCompactAdaptation(.popover)
                .environment(\.colorScheme, palette.isLight ? .light : .dark)
                .presentationBackground(palette.backgroundBase)
        }
        #endif
    }
}

private struct PersonalRatingEditor: View {
    let menu: PersonalRatingMenu
    @Environment(\.dismiss) private var dismiss
    @Environment(\.layoutDirection) private var direction
    @State private var draft: Double?

    init(menu: PersonalRatingMenu) {
        self.menu = menu
        _draft = State(initialValue: menu.rating)
    }

    var body: some View {
        VStack(spacing: spacing) {
            #if os(tvOS)
            Text("Your rating").font(.headline).plozzForeground(.secondary)
            #endif
            if let failure = menu.failure {
                Text(failure)
                Button("Refresh") { dismiss(); menu.retry() }
            } else {
                #if os(tvOS)
                value.font(.largeTitle.bold()).monospacedDigit()
                #endif
                picker
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Your rating")
                    .accessibilityValue(value)
                    .accessibilityAdjustableAction { adjustment in
                        switch adjustment {
                        case .increment: adjust(increasing: true)
                        case .decrement: adjust(increasing: false)
                        @unknown default: break
                        }
                    }
                    .accessibilityIdentifier("personal-rating-stars")
                #if os(tvOS)
                VStack(spacing: 16) {
                    Button("Save", action: save)
                        .disabled(draft == nil || draft == menu.rating)
                        .accessibilityIdentifier("personal-rating-save")
                    if menu.rating != nil {
                        Button("Remove rating") { dismiss(); menu.setRating(nil) }
                    }
                }
                #else
                if menu.rating != nil {
                    Button { commit(nil) } label: {
                        Text("Clear")
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("personal-rating-clear")
                }
                #endif
                if let watchlisted = menu.watchlisted {
                    Divider()
                    Button(watchlisted ? "Remove from MDBList watchlist" : "Add to MDBList watchlist") {
                        dismiss()
                        menu.toggleWatchlist()
                    }
                    #if os(iOS)
                    .frame(minHeight: 44)
                    #endif
                }
            }
        }
        .multilineTextAlignment(.center)
        #if os(iOS)
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.primary)
        .tint(.primary)
        .disabled(menu.running)
        .onChange(of: menu.rating) { _, rating in draft = rating }
        #endif
    }

    private var spacing: CGFloat {
        #if os(tvOS)
        24
        #else
        0
        #endif
    }

    private var value: Text { draft.map(menu.score) ?? Text("Not rated") }

    #if os(tvOS)
    private func save() {
        guard let draft, draft != menu.rating else { return }
        dismiss()
        menu.setRating(draft)
    }
    #else
    private func commit(_ rating: Double?) {
        draft = rating
        if rating != menu.rating { menu.setRating(rating) }
    }
    #endif

    private func adjust(increasing: Bool) {
        let next = draft.map { min(10, max(1, $0 + (increasing ? 0.5 : -0.5))) } ?? (increasing ? 1 : 10)
        #if os(tvOS)
        draft = next
        #else
        commit(next)
        #endif
    }

    private var picker: some View {
        #if os(tvOS)
        Button(action: save) {
            stars.frame(height: 72)
        }
        .onMoveCommand { move in
            guard move == .left || move == .right else { return }
            adjust(increasing: (move == .right) == (direction == .leftToRight))
        }
        #else
        GeometryReader { geometry in
            stars
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { draft = rating(at: $0.location.x, width: geometry.size.width) }
                    .onEnded { commit(rating(at: $0.location.x, width: geometry.size.width)) })
        }
        .frame(height: 44)
        .sensoryFeedback(.selection, trigger: draft)
        #endif
    }

    private func rating(at x: CGFloat, width: CGFloat) -> Double? {
        let offset = direction == .rightToLeft ? width - x : x
        guard offset >= 0 else { return nil }
        return min(10, max(1, (Double(offset / max(1, width)) * 20).rounded(.up) / 2))
    }

    private var stars: some View {
        HStack(spacing: 0) {
            ForEach(0..<10, id: \.self) { index in
                let fill = (draft ?? 0) - Double(index)
                Image(systemName: fill >= 1 ? "star.fill" : fill > 0 ? "star.leadinghalf.filled" : "star")
                    .resizable()
                    .scaledToFit()
                    .padding(.horizontal, 2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(fill > 0 ? 1 : 0.5)
            }
        }
    }
}
#endif
