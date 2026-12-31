#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureHomeCore
#if canImport(UIKit)
import UIKit
#endif

/// The lower-detail metadata block: cast row, plus a studios/tags information
/// strip. Shown beneath the hero on movie and series detail pages so the rich
/// metadata Jellyfin already holds (and the web client shows) is finally
/// surfaced on tvOS — most valuable for anime, where voice cast, studios and
/// tags are the defining metadata.
struct DetailExtrasView: View {
    let item: MediaItem
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings
    @Environment(\.detailInformationRatings) private var detailInformationRatings
    @Environment(\.personalRatingMenu) private var personalRating
    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV
    var selectedSource: MediaSourceRef? = nil
    var selectedVersion: MediaVersion? = nil
    /// Leading inset so the cast row and chip strips align with the hero text
    /// above. Defaults to the standard screen padding.
    var leadingInset: CGFloat = PlozzTheme.Metrics.screenPadding
    var movieReceded: Binding<Bool>?
    var movieHeroReady = false
    var movieTransitionInFlight = false
    var onMovieLoadingUp: (() -> Void)?
    @State private var openingFocus: (row: Row, request: UUID)?
    @State private var loadingRequest: UUID?
    @State private var hasEnteredMovieCast = false
    var onMovieRowEntered: (() -> Void)?
    var seriesReceded: Binding<Bool>?
    /// A series with a definitively empty season/episode browser has no lower
    /// focus target that could trigger recede, so Cast must be available directly.
    var revealsSeriesCastWithoutBrowser = false
    /// Withdraws these rows from the focus system while the page is covered by a
    /// pushed page, or while focus is being restored after one pops. tvOS
    /// re-establishes focus by geometry and would otherwise land here on the way
    /// back, visibly, before the episode rail reclaims it.
    var suppressesFocus = false
    var onCastFocusEntered: (() -> Void)? = nil
    /// Titles related to this one that the viewer actually has. Empty until
    /// resolved, and empty for good on a title no provider covers.
    var relatedEntries: [RelatedEntry] = []
    /// Whether related resolution has finished, so the row can hold its space while loading.
    var relatedHasResolved: Bool = true
    var onSelectRelated: ((MediaItem) -> Void)? = nil
    var onSelectTag: ((String, MediaItem) -> Void)? = nil
    var extrasState: LoadState<[MediaExtra]> = .idle
    var onSelectExtra: ((MediaExtra) -> Void)? = nil
    var onRetryExtras: (() -> Void)? = nil
    var externalAvailability: ExternalTitleAvailability? = nil
    /// The viewer's spoiler protection, forwarded to the Ratings section so it
    /// hides scores on the same terms the hero above it already does.
    var spoilerSettings: SpoilerSettings = .default

    /// Extra gap below the cast row on tvOS so a 3-line name wrapping out
    /// of its circle doesn't overlap the About header below.
    private var castBottomSpacing: CGFloat {
        #if os(tvOS)
        48
        #else
        28
        #endif
    }

    /// Whether the series hero has receded, so the rows beneath it are on screen.
    ///
    /// ``SeriesCastRevealModifier`` hides an unrevealed row with opacity and an
    /// offset, which leaves it occupying its full height. That is deliberate for the
    /// cast — the episode browser's scroll runway is sized assuming the cast is
    /// there (see `trailingRunwayHeight`) — but it means every additional row costs
    /// its height in dead space on a route where the hero starts full-screen.
    ///
    /// Opening a season goes straight into the browser, so the hero is already
    /// receded and everything reads correctly. Arriving from search or the hero's
    /// info button leaves focus on the hero, and that is where the reserved space
    /// shows up as a void.
    private var seriesContentRevealed: Binding<Bool> {
        revealsSeriesCastWithoutBrowser ? .constant(true) : seriesReceded ?? .constant(true)
    }

    /// Related now stays in the layout and is revealed in place like the cast.
    /// Removing it meant it could only ever pop in and out — it had no position
    /// to travel from, so it stood still while the episode row slid away. The
    /// reserved height costs nothing visually now that the whole column rides
    /// off the bottom of the screen for the resting page.
    private var showsRelated: Bool {
        guard onSelectRelated != nil else { return false }
        return !relatedEntries.isEmpty || !relatedHasResolved
    }

    private var hasContent: Bool {
        movieReceded != nil && waitsForExtras
            || showsExtras
            || personalRating != nil
            || showsRelated
            || !item.cast.isEmpty
            || item.overview != nil
            || !(detailInformationRatings ?? item.ratings).isEmpty
            || item.familyGuidance?.hasContent == true
            || item.productionYear != nil
            || item.releaseDate != nil
            || item.runtime != nil
            || (showsContentRatings && item.ratingBadge != nil)
            || item.originalTitle != nil
            || !item.genres.isEmpty
            || !item.studios.isEmpty
            || !item.tags.isEmpty
            || item.people.contains { !$0.isCast }
            || selectedSource != nil
            || selectedVersion != nil
            || externalAvailability?.isEmpty == false
    }

    private var showsExtras: Bool {
        guard onSelectExtra != nil else { return false }
        if reservesLoadingFocus { return true }
        switch extrasState {
        case .loading, .failed:
            return true
        case .loaded(let extras):
            return !extras.isEmpty
        case .idle, .empty:
            return false
        }
    }

    private enum Row { case extras, cast, related }

    private func suppressesEntry(to row: Row?, firstRow: Row?, hasCast: Bool) -> Bool {
        guard !suppressesFocus, let movieReceded else { return suppressesFocus }
        if loadingRequest != nil && movieReceded.wrappedValue { return row != firstRow }
        if let openingFocus { return openingFocus.row != row }
        // While the column is offscreen, tvOS can skip a newly mounted
        // leading rail. Only that rail may receive the first Down.
        if !movieReceded.wrappedValue { return firstRow != row }
        // The lazy Cast viewport can still be materializing its first card
        // on the second Down. Related must not win that move by geometry.
        return !hasEnteredMovieCast && (row == .related || row == nil)
            && firstRow == .extras && hasCast
    }

    private func entryHandler(for row: Row) -> (() -> Void)? {
        guard movieReceded != nil else { return row == .related ? nil : onCastFocusEntered }
        return {
            if row == .cast { hasEnteredMovieCast = true }
            if loadingRequest != nil { loadingRequest = nil }
            if openingFocus?.row == row { openingFocus = nil }
        }
    }

    private var waitsForExtras: Bool {
        guard onSelectExtra != nil else { return false }
        // Removing the focused loading card while its column is moving can
        // leave UIKit with no focus at all. Swap it at the landing instead.
        if loadingRequest != nil && movieTransitionInFlight { return true }
        switch extrasState {
        case .idle, .loading: return true
        case .loaded, .empty, .failed: return false
        }
    }

    private var reservesLoadingFocus: Bool {
        loadingRequest != nil && waitsForExtras && movieReceded?.wrappedValue == true
    }

    private func leadingRow(hasCast: Bool) -> Row? {
        if reservesLoadingFocus || (showsExtras && !extrasState.isLoading) { return .extras }
        if hasCast { return .cast }
        if showsRelated && !relatedEntries.isEmpty { return .related }
        return nil
    }

    @ViewBuilder
    private func movieEntry(_ row: Row, firstRow: Row?) -> some View {
        #if os(tvOS)
        if movieReceded != nil {
            SeriesBrowserRevealScrollGuard(isActive: false, movieRow: firstRow == row ? .leading : .lower)
                .padding(.top, MovieDetailStage.headingInset)
        }
        #endif
    }

    var body: some View {
        if hasContent {
            let credits = item.detailCredits
            let firstRow = leadingRow(hasCast: !credits.isEmpty)
            // Pass the pending request to the replacement in the same render
            // that removes Loading. A later request can re-lock a focused row.
            let entry = loadingRequest == nil ? openingFocus?.row : firstRow
            let request = loadingRequest ?? openingFocus?.request
            let clearance = movieReceded != nil ? MovieDetailStage.entryClearance : 0
            // While the loading card owns the opening press, every lower
            // target is disabled. Don't rebuild those offscreen rails for each
            // incoming metadata update on older hardware.
            let loadingOnly = legacyTV && reservesLoadingFocus
            VStack(alignment: .leading, spacing: castBottomSpacing) {
                if showsExtras, let onSelectExtra {
                    ExtrasRowView(
                        state: reservesLoadingFocus ? .loading : extrasState,
                        parent: item,
                        leadingInset: leadingInset,
                        spoilerSettings: spoilerSettings,
                        reservesLoadingFocus: reservesLoadingFocus,
                        onFocusEntered: entryHandler(for: .extras),
                        onSelect: onSelectExtra,
                        onRetry: { onRetryExtras?() }
                    )
                    .environment(\.plozzMetrics, .standard)
                    .background { movieEntry(.extras, firstRow: firstRow) }
                    .environment(\.railTopFocusClearance, firstRow == .extras ? clearance : 0)
                    .environment(\.firstCardFocusRequest, entry == .extras ? request : nil)
                    .modifier(SeriesCastRevealModifier(
                        revealed: seriesContentRevealed,
                        suppressesFocus: suppressesEntry(to: .extras, firstRow: firstRow, hasCast: !credits.isEmpty)
                    ))
                    .id("detail-extras-media")
                }
                if !loadingOnly && !credits.isEmpty {
                    CastRowView(
                        title: credits.contains { !$0.crewRoles.isEmpty } ? "Cast & Crew" : "Cast",
                        credits: credits,
                        leadingInset: leadingInset,
                        topFocusClearance: firstRow == .cast ? clearance : 0,
                        onFocusEntered: entryHandler(for: .cast)
                    )
                        // Detail pages use a fixed composition; profile display
                        // density belongs to browse cards, not this cast rail.
                        .environment(\.plozzMetrics, .standard)
                        #if os(tvOS)
                        // Reach even a single cast member from the far end of Episodes.
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .focusSection()
                        #endif
                        .background { movieEntry(.cast, firstRow: firstRow) }
                        .environment(\.firstCardFocusRequest, entry == .cast ? request : nil)
                        .modifier(SeriesCastRevealModifier(
                            revealed: seriesContentRevealed,
                            suppressesFocus: suppressesEntry(to: .cast, firstRow: firstRow, hasCast: true)
                        ))
                        .id("detail-extras-cast")
                }
                if !loadingOnly, showsRelated, let onSelectRelated {
                    RelatedRowView(
                        entries: relatedEntries,
                        hasResolved: relatedHasResolved,
                        leadingInset: leadingInset,
                        onSelect: onSelectRelated,
                        onFocusEntered: entryHandler(for: .related)
                    )
                    .environment(\.plozzMetrics, .standard)
                    .background { movieEntry(.related, firstRow: firstRow) }
                    .environment(\.railTopFocusClearance, firstRow == .related ? clearance : 0)
                    .environment(\.firstCardFocusRequest, entry == .related ? request : nil)
                    .modifier(SeriesCastRevealModifier(
                        revealed: seriesContentRevealed,
                        suppressesFocus: suppressesEntry(to: .related, firstRow: firstRow, hasCast: !credits.isEmpty)
                    ))
                    .id("detail-extras-related")
                }
                if !loadingOnly {
                    DetailInformationSections(
                        item: item,
                        horizontalInset: leadingInset,
                        selectedSource: selectedSource,
                        selectedVersion: selectedVersion,
                        externalAvailability: externalAvailability,
                        spoilerSettings: spoilerSettings,
                        onSelectTag: onSelectTag
                    )
                    .modifier(SeriesRecedeEnabled(
                        isReceded: seriesContentRevealed, browserHoldsFocus: false,
                        isEligible: !suppressesEntry(to: nil, firstRow: firstRow, hasCast: !credits.isEmpty)
                    ))
                    .id("detail-extras-info")
                }
            }
            .modifier(MovieDetailStage(
                item: item, receded: movieReceded, onEntry: onMovieRowEntered,
                castLeads: firstRow == .cast,
                rowsReady: movieHeroReady && (firstRow != nil || waitsForExtras), waitingForExtras: waitsForExtras,
                returning: movieTransitionInFlight && movieReceded?.wrappedValue == false,
                cancelLoading: {
                    loadingRequest = nil
                    openingFocus = nil
                    onMovieLoadingUp?()
                },
                requestFirstRow: {
                    if waitsForExtras { loadingRequest = UUID() }
                    else if let firstRow { openingFocus = (firstRow, UUID()) }
                }
            ))
            .onChange(of: movieReceded?.wrappedValue) { _, receded in
                if receded != true {
                    loadingRequest = nil
                    openingFocus = nil
                    hasEnteredMovieCast = false
                }
            }
            .onChange(of: firstRow) { _, _ in openingFocus = nil }
        }
    }
}

private struct MovieDetailStage: ViewModifier {
    // Match the normal detail spacing below the full-height hero. Keep the
    // leading scroll viewport reachable without exposing the heading or cards.
    static let entryClearance = SeriesEpisodeBrowserLayout.movieGap + headingInset
    static let headingInset: CGFloat = 44
    let item: MediaItem
    let receded: Binding<Bool>?
    let onEntry: (() -> Void)?
    let castLeads: Bool
    let rowsReady: Bool
    let waitingForExtras: Bool
    let returning: Bool
    let cancelLoading: () -> Void
    let requestFirstRow: () -> Void
    #if os(tvOS)
    @Environment(\.detailEntranceSession) private var entrance
    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV
    @State private var hasOpeningPressMonitor = false
    #endif

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(tvOS)
        if let receded, let onEntry {
            let opening = entrance?.blocksNavigation == true && entrance?.isClosing != true
            let waiting = waitingForExtras && !receded.wrappedValue && hasOpeningPressMonitor
            content
                // Do not let a lower control take focus behind the hero while
                // the opening press is reserved for the unresolved first row.
                .disabled(opening || waiting)
                .background {
                    MovieBrowserInput(
                        item: item, castLeads: castLeads, opening: opening, ready: rowsReady, waitingForExtras: waitingForExtras,
                        receded: receded.wrappedValue, returning: returning,
                        hasOpeningPressMonitor: $hasOpeningPressMonitor,
                        onDown: onEntry, onOpeningDown: requestFirstRow,
                        onUp: cancelLoading,
                        finishEntrance: { entrance?.finishOpeningForPrimaryAction() }
                    )
                    .padding(.top, Self.headingInset)
                }
                .background(alignment: .top) {
                    DetailRecededLogo(item: item, isReceded: receded)
                }
                .padding(.top, -SeriesEpisodeBrowserLayout.heroOverlap)
                .offset(y: receded.wrappedValue ? 0 : SeriesEpisodeBrowserLayout.movieTravel)
                .transaction(value: receded.wrappedValue) { if legacyTV { $0.animation = nil } }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if os(tvOS)
private struct MovieBrowserInput: UIViewRepresentable {
    let item: MediaItem
    let castLeads: Bool
    let opening: Bool
    let ready: Bool
    let waitingForExtras: Bool
    let receded: Bool
    let returning: Bool
    @Binding var hasOpeningPressMonitor: Bool
    let onDown: () -> Void
    let onOpeningDown: () -> Void
    let onUp: () -> Void
    let finishEntrance: () -> Void

    func makeUIView(context: Context) -> Observer {
        let view = Observer()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: Observer, context: Context) {
        if context.environment.plozzPrefersFlatCompositing,
           let previous = view.input, previous.receded != receded {
            view.movePage(receded: receded, reduceMotion: context.environment.accessibilityReduceMotion)
        }
        view.input = self
        view.consumeOpeningDownIfReady()
    }

    final class Observer: UIView {
        var input: MovieBrowserInput?
        private var moveGeneration = 0
        private weak var loadingPress: MovieOpeningPress?

        private var page: UIScrollView? {
            sequence(first: self as UIView, next: \.superview).lazy.compactMap { $0 as? UIScrollView }.first
        }

        // Commit the destination geometry once so native focus can already use it.
        // One additive transform carries the page from its last displayed position,
        // independently of any native scrolling to a lower row during the reveal.
        func movePage(receded: Bool, reduceMotion: Bool) {
            guard let scroll = page else { return }
            let layer = scroll.layer
            let key = "plozz.movie.travel"
            guard !reduceMotion else {
                layer.removeAnimation(forKey: key)
                return
            }
            let timing = receded ? SeriesHeroRevealTransition.arrival : SeriesHeroRevealTransition.departure
            let previous = layer.animation(forKey: key) == nil ? 0
                : (layer.presentation()?.bounds.minY ?? layer.bounds.minY) - layer.bounds.minY
            let animation = CABasicAnimation(keyPath: "bounds.origin.y")
            animation.fromValue = previous + (receded ? -1 : 1) * SeriesEpisodeBrowserLayout.movieTravel
            animation.toValue = 0
            animation.isAdditive = true
            animation.duration = timing.duration
            animation.timingFunction = CAMediaTimingFunction(controlPoints: Float(timing.x1), 0, Float(timing.x2), 1)
            layer.add(animation, forKey: key)
        }

        func consumeOpeningDownIfReady() {
            guard let window, let input,
                  let presses = MovieOpeningPress.matching(input.item, in: window) else { return }
            // Once the page owns the pending row, the push timeout must not
            // expose Cast just because the viewer hasn't pressed Down yet.
            presses.waitingTarget = input.ready && input.waitingForExtras ? self : nil
            if presses.waitingTarget === self { loadingPress = presses }
            if input.receded && !input.waitingForExtras && presses.loadingTarget === self {
                // Keep the transfer protected through the focus update that
                // removes the placeholder, even when there is no next row.
                DispatchQueue.main.async { [weak self, weak presses] in
                    guard let self, let presses, presses.loadingTarget === self,
                          self.input?.waitingForExtras == false else { return }
                    presses.stop()
                }
                return
            }
            if !input.ready || input.opening || input.waitingForExtras || input.returning {
                presses.onDown = { [weak self] in self?.consumeOpeningDownIfReady() }
                presses.onUp = { [weak self, weak presses] in
                    DispatchQueue.main.async {
                        guard let self, let presses, !presses.pendingDown,
                              let input = self.input, input.receded, self.window === presses.view else { return }
                        input.onUp()
                    }
                }
                if !input.hasOpeningPressMonitor {
                    let monitor = input.$hasOpeningPressMonitor
                    presses.onStop = { DispatchQueue.main.async { monitor.wrappedValue = false } }
                    DispatchQueue.main.async { [weak presses] in
                        if presses?.view != nil { monitor.wrappedValue = true }
                    }
                }
                guard presses.pendingDown, input.opening || input.ready else { return }
                if input.waitingForExtras && input.receded { return }
            }
            guard presses.pendingDown else { presses.stop(); return }
            DispatchQueue.main.async { [weak self, weak presses] in
                guard let self, let presses, presses.pendingDown, window === self.window,
                      let input = self.input,
                      MovieOpeningPress.matching(input.item, in: window) === presses else { return }
                if input.opening {
                    input.finishEntrance()
                    return
                }
                guard input.ready else { return }
                if input.waitingForExtras {
                    guard !input.receded else { return }
                    presses.loadingTarget = self
                    self.loadingPress = presses
                } else {
                    presses.stop()
                }
                input.onDown()
                input.onOpeningDown()
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            moveGeneration &+= 1
            NotificationCenter.default.removeObserver(self)
            guard window != nil else {
                // NavigationStack can briefly detach the destination during
                // a push. Only a claimed loading card ends the handoff here.
                if loadingPress?.waitingTarget === self { loadingPress?.waitingTarget = nil }
                if loadingPress?.loadingTarget === self { loadingPress?.stop() }
                return
            }
            consumeOpeningDownIfReady()
            NotificationCenter.default.addObserver(
                self, selector: #selector(focusChanged(_:)), name: UIFocusSystem.didUpdateNotification, object: nil
            )
        }

        @objc private func focusChanged(_ notification: Notification) {
            moveGeneration &+= 1
            guard let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext,
                  let input, let window,
                  NativeFocusRegion.contains(context.nextFocusedItem, in: self) else { return }
            if input.receded {
                correctMovingReveal(context, notification: notification)
                return
            }
            guard context.focusHeading.contains(.down) else { return }
            let presses = MovieOpeningPress.matching(input.item, in: window)
            // A loading placeholder can transfer focus to Cast or a scroll
            // filler before Extras mounts. Keep the original handoff alive.
            if presses?.pendingDown == true, input.waitingForExtras || input.opening || input.ready {
                consumeOpeningDownIfReady()
                return
            }
            presses?.stop()
            input.onDown()
        }

        private func correctMovingReveal(_ context: UIFocusUpdateContext, notification: Notification) {
            // Native reveal uses the moving column's current frame. Once the
            // column lands that would leave the focused card above the screen.
            guard context.focusHeading.isEmpty || !context.focusHeading.intersection([.up, .down]).isEmpty,
                  let frame = NativeFocusRegion.frame(of: context.nextFocusedItem, in: self),
                  let scroll = page,
                  scroll.isScrollEnabled,
                  let coordinator = notification.userInfo?[UIFocusSystem.animationCoordinatorUserInfoKey]
                    as? UIFocusAnimationCoordinator else { return }
            let origin = SeriesEpisodeBrowserLayout.browserColumnTopInset + MovieDetailStage.headingInset
            guard convert(bounds, to: scroll).minY > origin + 1 else { return }
            // A settled Down from Cast leaves the bottom sixth of the screen
            // below the Related poster. Keep that landing during a rapid reveal.
            let downFromCast = input?.castLeads == true && context.focusHeading.contains(.down)
            let destination = downFromCast
                ? frame.maxY - scroll.bounds.height * 5 / 6
                : frame.midY - scroll.bounds.height / 2
            let target = min(scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom,
                             origin + destination)
            guard target > 0 else { return }
            let generation = moveGeneration
            let reveal: @MainActor @Sendable () -> Void = { [weak self, weak scroll] in
                guard let self, let scroll, generation == self.moveGeneration, scroll.isScrollEnabled,
                      self.window != nil, self.input?.receded == true else { return }
                if downFromCast { scroll.stopScrollingAndZooming() }
                UIView.animate(
                    withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.35,
                    delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]
                ) {
                    scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
                }
            }
            if downFromCast {
                // Stop the native reveal before it travels toward the moving poster.
                DispatchQueue.main.async(execute: reveal)
            } else {
                // A virtual Cast target below Extras must materialize before scrolling.
                coordinator.addCoordinatedAnimations { DispatchQueue.main.async(execute: reveal) }
            }
        }
    }
}
#endif

private struct SeriesCastRevealModifier: ViewModifier {
    @Binding var revealed: Bool
    let suppressesFocus: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(revealed ? 1 : 0)
            .disabled(!revealed || suppressesFocus)
            .accessibilityHidden(!revealed)
            // No `.animation` of its own. A 0.16s pop against the column's 0.9s
            // travel is why these rows appeared to stand still while the episode
            // row slid away: an explicit modifier overrides the single ambient
            // transaction the whole transition rides on.
    }
}

/// A labelled, wrapping strip of pill chips (e.g. studios or tags).
private struct InfoChipsRow: View {
    let title: LocalizedStringResource
    let values: [String]
    var leadingInset: CGFloat = PlozzTheme.Metrics.screenPadding
    @Environment(\.plozzMetrics) private var metrics

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: metrics.sectionHeaderFontSize, weight: .bold))
            WrappingHStackLayout(spacing: 12, lineSpacing: 12) {
                ForEach(values, id: \.self) { value in
                    Text(value)
                        .font(.system(size: 22, weight: .medium))
                        .plozzForeground(.secondary)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 18)
                        .background(
                            Capsule().fill(Color.primary.opacity(0.10))
                        )
                }
            }
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, PlozzTheme.Metrics.screenPadding)
    }
}

/// The studios strip. Resolves a TMDb company logo per studio name (works for
/// both Jellyfin and Plex, neither of which serves studio logos reliably), and
/// renders studios that have a logo first — as logo chips — followed by the
/// remaining studios as plain text chips. Falls back to text for every studio
/// when the TMDb token is absent or no logo is found.
private struct StudiosRow: View {
    private let studios: [String]

    @State private var ordered: [Studio]
    @State private var didResolve = false
    @Environment(\.plozzMetrics) private var metrics

    init(studios: [String]) {
        self.studios = studios
        _ordered = State(initialValue: studios.map { Studio(name: $0, logoURL: nil) })
    }

    private struct Studio: Identifiable {
        let id = UUID()
        let name: String
        let logoURL: URL?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Studios")
                .font(.system(size: metrics.sectionHeaderFontSize, weight: .bold))
            if !logoStudios.isEmpty {
                WrappingHStackLayout(spacing: 16, lineSpacing: 16) {
                    ForEach(logoStudios) { studio in
                        if let url = studio.logoURL {
                            StudioLogoChip(url: url, name: studio.name)
                        }
                    }
                }
            }
            // Studios without a logo always wrap onto their own line(s) below.
            if !textStudios.isEmpty {
                WrappingHStackLayout(spacing: 12, lineSpacing: 12) {
                    ForEach(textStudios) { studio in
                        StudioTextChip(name: studio.name)
                    }
                }
            }
        }
        .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
        .task(id: studios) { await resolve() }
    }

    private var logoStudios: [Studio] { ordered.filter { $0.logoURL != nil } }
    private var textStudios: [Studio] { ordered.filter { $0.logoURL == nil } }

    private func resolve() async {
        guard !didResolve else { return }
        let names = studios
        let logos = await withTaskGroup(of: (Int, URL?).self) { group -> [Int: URL?] in
            for (index, name) in names.enumerated() {
                group.addTask {
                    (index, await TMDbArtworkResolver.shared.companyLogoURL(name: name))
                }
            }
            var result: [Int: URL?] = [:]
            for await (index, url) in group { result[index] = url }
            return result
        }

        let resolved = names.enumerated().map { index, name in
            Studio(name: name, logoURL: logos[index] ?? nil)
        }
        // Studios with a logo come first (in original order), then text-only.
        ordered = resolved.filter { $0.logoURL != nil } + resolved.filter { $0.logoURL == nil }
        didResolve = true
    }
}

/// A studio rendered as its TMDb logo on a tile. The tile keeps a fixed height
/// and adapts its width to the logo's aspect ratio (square logos get a near-
/// square tile, wide wordmarks get a wide tile) so every tile reads as the same
/// "size". The background (light or dark) is chosen so the logo stays legible:
/// transparent logos get a tile that contrasts their ink, while logos that ship
/// their own opaque background get a tile that blends with it. Falls back to a
/// text tile if the image can't load.
#if canImport(UIKit)
private struct StudioLogoChip: View {
    let url: URL
    let name: String

    /// Fixed tile height; width is derived from the logo's aspect ratio and
    /// clamped to this range so nothing gets too narrow or runs off the row.
    private let tileHeight: CGFloat = 135
    private let minWidth: CGFloat = 113
    private let maxWidth: CGFloat = 345
    private let corner: CGFloat = 17
    private let inset: CGFloat = 20

    @State private var image: UIImage?
    @State private var tileIsDark = false
    @State private var tileWidth: CGFloat = 180
    @State private var failed = false
    @State private var resolved = false
    @Environment(\.themePalette) private var palette

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(inset)
                    .frame(width: tileWidth, height: tileHeight)
                    .background(
                        RoundedRectangle(cornerRadius: corner, style: .continuous)
                            .fill(tileIsDark ? Color(white: 0.10) : Color(white: 0.96))
                    )
            } else if failed {
                StudioTextTile(name: name, width: tileWidth, height: tileHeight, corner: corner)
            } else {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(palette.fill)
                    .frame(width: tileWidth, height: tileHeight)
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        guard !resolved else { return }
        guard
            let (data, response) = try? await ArtworkSession.data(from: url),
            (response as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) ?? true,
            // Studio tiles are ~180×135pt; a 400px thumbnail is crisp yet a
            // fraction of a full-size company logo's bitmap. Falls back to a full
            // decode only if the thumbnail path fails, so a logo never vanishes.
            let loaded = ArtworkImageCache.downsample(data, maxPixelSize: 400) ?? UIImage(data: data)
        else {
            failed = true
            resolved = true
            return
        }
        tileIsDark = Self.prefersDarkTile(for: loaded)
        tileWidth = tileWidthForAspect(of: loaded)
        image = loaded
        resolved = true
    }

    /// Derives the tile width from the logo's aspect ratio, keeping the inner
    /// content area at the fixed tile height so all tiles share one height and
    /// only differ in width.
    private func tileWidthForAspect(of image: UIImage) -> CGFloat {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return 180 }
        let contentHeight = tileHeight - inset * 2
        let contentWidth = contentHeight * (size.width / size.height)
        return min(maxWidth, max(minWidth, contentWidth + inset * 2))
    }

    /// Decides whether the tile behind a logo should be dark or light.
    ///
    /// Distinguishes two cases by how much of the image is transparent:
    /// - **Opaque/baked-in background** (essentially *no* transparency — a solid
    ///   card, e.g. dark text on a white rectangle): sample the corners (the
    ///   background) and match the tile to them so the logo blends in instead of
    ///   showing as a "box within a box".
    /// - **Transparent logo** (any meaningful transparency — the common case,
    ///   including logos whose ink reaches the image edges like 20th Century
    ///   Fox): pick the tile that *contrasts* the logo's own "ink" so a white
    ///   logo gets a dark tile and a black logo a light one. Corner sampling is
    ///   deliberately *not* used here, because a transparent logo's corners are
    ///   often its own ink, not a background.
    private static func prefersDarkTile(for image: UIImage) -> Bool {
        guard let cg = image.cgImage else { return false }
        let size = 28
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        guard let context = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: size, height: size))

        func luminance(at i: Int, alpha: Double) -> Double {
            let r = Double(pixels[i]) / 255.0 / alpha
            let g = Double(pixels[i + 1]) / 255.0 / alpha
            let b = Double(pixels[i + 2]) / 255.0 / alpha
            return 0.2126 * r + 0.7152 * g + 0.0722 * b
        }

        let lastIndex = size - 1
        var transparentCount = 0.0
        var inkLumSum = 0.0, inkAlphaSum = 0.0
        var cornerLumSum = 0.0, cornerWeight = 0.0
        for y in 0..<size {
            for x in 0..<size {
                let i = (y * size + x) * 4
                let alpha = Double(pixels[i + 3]) / 255.0
                if alpha < 0.05 { transparentCount += 1 }
                if alpha > 0.05 {
                    inkLumSum += luminance(at: i, alpha: alpha) * alpha
                    inkAlphaSum += alpha
                }
                let isCorner = (x == 0 || x == lastIndex) && (y == 0 || y == lastIndex)
                if isCorner, alpha > 0.05 {
                    cornerLumSum += luminance(at: i, alpha: alpha) * alpha
                    cornerWeight += alpha
                }
            }
        }

        let transparentFraction = transparentCount / Double(size * size)
        // Essentially fully opaque ⇒ the logo is a solid card carrying its own
        // background; blend the tile with that background's corner shade.
        if transparentFraction < 0.02, cornerWeight > 0 {
            return (cornerLumSum / cornerWeight) < 0.5
        }
        // Transparent logo ⇒ contrast against the ink.
        let inkLuminance = inkAlphaSum > 0 ? inkLumSum / inkAlphaSum : 0
        return inkLuminance > 0.5
    }
}
#else
private struct StudioLogoChip: View {
    let url: URL
    let name: String

    private let tileHeight: CGFloat = 135
    private let corner: CGFloat = 17

    var body: some View {
        AsyncImage(url: url) { phase in
            if case let .success(image) = phase {
                image.resizable().scaledToFit().padding(20)
            } else {
                Color.clear
            }
        }
        .frame(width: 180, height: tileHeight)
        .background(
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(Color(white: 0.96))
        )
    }
}
#endif

/// A studio with no usable logo, shown as a tile with its name — keeps a
/// failed logo load visually consistent with the logo tiles.
private struct StudioTextTile: View {
    let name: String
    let width: CGFloat
    let height: CGFloat
    let corner: CGFloat

    var body: some View {
        Text(name)
            .font(.system(size: 24, weight: .semibold))
            .plozzForeground(.secondary)
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.7)
            .padding(18)
            .frame(width: width, height: height)
            .background(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(Color.primary.opacity(0.10))
            )
    }
}

/// A studio rendered as a plain text pill (used when no logo is available).
private struct StudioTextChip: View {
    let name: String

    var body: some View {
        Text(name)
            .font(.system(size: 22, weight: .medium))
            .plozzForeground(.secondary)
            .padding(.vertical, 8)
            .padding(.horizontal, 18)
            .background(Capsule().fill(Color.primary.opacity(0.10)))
    }
}

#endif
