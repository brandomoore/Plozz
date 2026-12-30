#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureHomeCore
#if canImport(UIKit)
import UIKit
#endif

struct DetailExtrasView: View {
    let item: MediaItem
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings
    @Environment(\.detailInformationRatings) private var detailInformationRatings
    @Environment(\.personalRatingMenu) private var personalRating
    var selectedSource: MediaSourceRef? = nil
    var selectedVersion: MediaVersion? = nil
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
    /// An empty episode browser has no lower focus target to trigger the hero's retreat, so
    /// Cast must be reachable directly.
    var revealsSeriesCastWithoutBrowser = false
    var suppressesFocus = false
    var onCastFocusEntered: (() -> Void)? = nil
    var relatedEntries: [RelatedEntry] = []
    var relatedHasResolved: Bool = true
    var onSelectRelated: ((MediaItem) -> Void)? = nil
    var onSelectTag: ((String, MediaItem) -> Void)? = nil
    var extrasState: LoadState<[MediaExtra]> = .idle
    var onSelectExtra: ((MediaExtra) -> Void)? = nil
    var onRetryExtras: (() -> Void)? = nil
    var externalAvailability: ExternalTitleAvailability? = nil
    var spoilerSettings: SpoilerSettings = .default

    private var castBottomSpacing: CGFloat {
        #if os(tvOS)
        48
        #else
        28
        #endif
    }

    private var seriesContentRevealed: Binding<Bool> {
        revealsSeriesCastWithoutBrowser ? .constant(true) : seriesReceded ?? .constant(true)
    }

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

    private func suppressesEntry(to row: Row?) -> Bool {
        guard !suppressesFocus, let movieReceded else { return suppressesFocus }
        if reservesLoadingFocus { return row != .extras }
        if let openingFocus { return openingFocus.row != row }
        if !movieReceded.wrappedValue { return firstRow != row }
        return !hasEnteredMovieCast && (row == .related || row == nil)
            && firstRow == .extras && !item.detailCredits.isEmpty
    }

    private func entryHandler(for row: Row) -> (() -> Void)? {
        guard movieReceded != nil else { return row == .related ? nil : onCastFocusEntered }
        return {
            if row == .cast { hasEnteredMovieCast = true }
            if openingFocus?.row == row { openingFocus = nil }
        }
    }

    private var waitsForExtras: Bool {
        guard onSelectExtra != nil else { return false }
        // Removing the focused loading card during column movement can leave UIKit without
        // focus. Replace it on landing.
        if loadingRequest != nil && movieTransitionInFlight { return true }
        switch extrasState {
        case .idle, .loading: return true
        case .loaded, .empty, .failed: return false
        }
    }

    private var reservesLoadingFocus: Bool {
        movieReceded?.wrappedValue == true && waitsForExtras && loadingRequest != nil
    }

    private var firstRow: Row? {
        if reservesLoadingFocus || (showsExtras && !extrasState.isLoading) { return .extras }
        if !item.detailCredits.isEmpty { return .cast }
        if showsRelated && !relatedEntries.isEmpty { return .related }
        return nil
    }

    @ViewBuilder
    private func movieEntry(_ row: Row) -> some View {
        #if os(tvOS)
        if movieReceded != nil {
            SeriesBrowserRevealScrollGuard(isActive: false, movieRow: firstRow == row ? .leading : .lower)
                .padding(.top, MovieDetailStage.headingInset)
        }
        #endif
    }

    private func focusClearance(for row: Row) -> CGFloat {
        movieReceded != nil && firstRow == row ? MovieDetailStage.entryClearance : 0
    }

    var body: some View {
        if hasContent {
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
                    .background { movieEntry(.extras) }
                    .environment(\.railTopFocusClearance, focusClearance(for: .extras))
                    .environment(\.firstCardFocusRequest, reservesLoadingFocus ? loadingRequest :
                                    (openingFocus?.row == .extras ? openingFocus?.request : nil))
                    .modifier(SeriesCastRevealModifier(
                        revealed: seriesContentRevealed,
                        suppressesFocus: suppressesEntry(to: .extras)
                    ))
                    .id("detail-extras-media")
                }
                if !item.detailCredits.isEmpty {
                    CastRowView(
                        title: item.detailCredits.contains { !$0.crewRoles.isEmpty } ? "Cast & Crew" : "Cast",
                        people: item.people,
                        leadingInset: leadingInset,
                        topFocusClearance: focusClearance(for: .cast),
                        onFocusEntered: entryHandler(for: .cast)
                    )
                        .environment(\.plozzMetrics, .standard)
                        #if os(tvOS)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .focusSection()
                        #endif
                        .background { movieEntry(.cast) }
                        .environment(\.firstCardFocusRequest, openingFocus?.row == .cast ? openingFocus?.request : nil)
                        .modifier(SeriesCastRevealModifier(
                            revealed: seriesContentRevealed,
                            suppressesFocus: suppressesEntry(to: .cast)
                        ))
                        .id("detail-extras-cast")
                }
                if showsRelated, let onSelectRelated {
                    RelatedRowView(
                        entries: relatedEntries,
                        hasResolved: relatedHasResolved,
                        leadingInset: leadingInset,
                        onSelect: onSelectRelated,
                        onFocusEntered: entryHandler(for: .related)
                    )
                    .environment(\.plozzMetrics, .standard)
                    .background { movieEntry(.related) }
                    .environment(\.railTopFocusClearance, focusClearance(for: .related))
                    .environment(\.firstCardFocusRequest, openingFocus?.row == .related ? openingFocus?.request : nil)
                    .modifier(SeriesCastRevealModifier(
                        revealed: seriesContentRevealed,
                        suppressesFocus: suppressesEntry(to: .related)
                    ))
                    .id("detail-extras-related")
                }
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
                    isReceded: seriesContentRevealed, browserHoldsFocus: false, isEligible: !suppressesEntry(to: nil)
                ))
                .id("detail-extras-info")
            }
            .modifier(MovieDetailStage(
                item: item, receded: movieReceded, onEntry: onMovieRowEntered,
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
    private static let gap: CGFloat = 32
    static let entryClearance = gap + headingInset
    static let headingInset: CGFloat = 44
    let item: MediaItem
    let receded: Binding<Bool>?
    let onEntry: (() -> Void)?
    let rowsReady: Bool
    let waitingForExtras: Bool
    let returning: Bool
    let cancelLoading: () -> Void
    let requestFirstRow: () -> Void
    #if os(tvOS)
    @Environment(\.detailEntranceSession) private var entrance
    @State private var hasOpeningPressMonitor = false
    #endif

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(tvOS)
        if let receded, let onEntry {
            let opening = entrance?.blocksNavigation == true && entrance?.isClosing != true
            let waiting = waitingForExtras && !receded.wrappedValue && hasOpeningPressMonitor
            content
                .disabled(opening || waiting)
                .background {
                    MovieBrowserInput(
                        item: item, opening: opening, ready: rowsReady, waitingForExtras: waitingForExtras,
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
                .modifier(SeriesRecedeOffset(
                    isReceded: receded, restingOffset: SeriesEpisodeBrowserLayout.heroOverlap + Self.gap
                ))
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
        view.input = self
        view.consumeOpeningDownIfReady()
    }

    final class Observer: UIView {
        var input: MovieBrowserInput?
        private var moveGeneration = 0
        private weak var loadingPress: MovieOpeningPress?

        func consumeOpeningDownIfReady() {
            guard let window, let input,
                  let presses = MovieOpeningPress.matching(input.item, in: window) else { return }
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
                guard presses.pendingDown, input.ready else { return }
                if input.waitingForExtras && input.receded { return }
            }
            guard presses.pendingDown else { presses.stop(); return }
            DispatchQueue.main.async { [weak self, weak presses] in
                guard let self, let presses, presses.pendingDown, window === self.window,
                      let input = self.input, input.ready,
                      MovieOpeningPress.matching(input.item, in: window) === presses else { return }
                if input.opening {
                    input.finishEntrance()
                    return
                }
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
            if presses?.pendingDown == true, input.waitingForExtras || input.opening || input.ready {
                consumeOpeningDownIfReady()
                return
            }
            presses?.stop()
            input.onDown()
        }

        private func correctMovingReveal(_ context: UIFocusUpdateContext, notification: Notification) {
            guard context.focusHeading.isEmpty || !context.focusHeading.intersection([.up, .down]).isEmpty,
                  let frame = NativeFocusRegion.frame(of: context.nextFocusedItem, in: self),
                  let scroll = sequence(first: self as UIView, next: \.superview)
                    .lazy.compactMap({ $0 as? UIScrollView }).first,
                  scroll.isScrollEnabled,
                  let coordinator = notification.userInfo?[UIFocusSystem.animationCoordinatorUserInfoKey]
                    as? UIFocusAnimationCoordinator else { return }
            let origin = SeriesEpisodeBrowserLayout.browserColumnTopInset + MovieDetailStage.headingInset
            guard convert(bounds, to: scroll).minY > origin + 1 else { return }
            let target = min(scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom,
                             origin + frame.midY - scroll.bounds.height / 2)
            guard target > 0 else { return }
            let generation = moveGeneration
            coordinator.addCoordinatedAnimations { [weak self, weak scroll] in
                DispatchQueue.main.async {
                    guard let self, let scroll, generation == self.moveGeneration, scroll.isScrollEnabled,
                          self.window != nil, self.input?.receded == true else { return }
                    UIView.animate(
                        withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.35,
                        delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]
                    ) {
                        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
                    }
                }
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
    }
}

#if canImport(UIKit)
private struct StudioLogoChip: View {
    let url: URL
    let name: String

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

    private func tileWidthForAspect(of image: UIImage) -> CGFloat {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return 180 }
        let contentHeight = tileHeight - inset * 2
        let contentWidth = contentHeight * (size.width / size.height)
        return min(maxWidth, max(minWidth, contentWidth + inset * 2))
    }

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
        if transparentFraction < 0.02, cornerWeight > 0 {
            return (cornerLumSum / cornerWeight) < 0.5
        }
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
#endif
