#if os(tvOS)
import CoreModels
import CoreNetworking
import SwiftUI
import UIKit

/// tvOS stops sending repeats when the view that received pressesBegan
/// disappears. Retain just that card, even across multiple window shifts.
struct MediaRowFocusWindow {
    let indices: [Int]
    let leading: Int
    let trailing: Int
    let gap: Int
    let beforeGap: Int?

    init(range: Range<Int>, count: Int, origin: Int?) {
        var indices = Array(range)
        var beforeGap: Int?
        var gap = 0
        if let origin, origin < range.lowerBound {
            beforeGap = origin
            indices.insert(origin, at: 0)
            gap = range.lowerBound - origin - 1
        } else if let origin, origin >= range.upperBound {
            beforeGap = range.last
            indices.append(origin)
            gap = origin - range.upperBound
        }
        self.indices = indices
        self.beforeGap = beforeGap
        self.gap = gap
        leading = indices.first ?? 0
        trailing = count - (indices.last.map { $0 + 1 } ?? 0)
    }
}

struct MediaRowPressOrigin: UIViewRepresentable {
    let activity: MediaRowActivity

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: Anchor, context: Context) { view.observer.activity = activity }
    static func dismantleUIView(_ view: Anchor, coordinator: ()) { view.detach() }

    final class Anchor: UIView {
        let observer = Monitor()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            ancestor?.addGestureRecognizer(observer)
        }

        func detach() {
            observer.view?.removeGestureRecognizer(observer)
            observer.activity?.pressOriginID = nil
        }
    }

    final class Monitor: UIGestureRecognizer {
        weak var activity: MediaRowActivity?

        init() {
            super.init(target: nil, action: nil)
            allowedTouchTypes = []
            allowedPressTypes = [UIPress.PressType.leftArrow, .rightArrow].map { NSNumber(value: $0.rawValue) }
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
            guard let activity else { return }
            activity.pressOriginID = activity.focusedPosterID ?? activity.focus?.wrappedValue ?? activity.lastFocusedID
        }

        override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent) {}
        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) { state = .failed }
        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) { state = .failed }
        override func reset() {
            super.reset()
            activity?.pressOriginID = nil
        }
        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    }
}

/// One layout participant in the existing horizontal ScrollView. The next
/// shelf needs real focusable posters before their artwork has arrived.
struct ShowcasePosterStrip: UIViewRepresentable {
    let items: [MediaItem]
    let slotWidth: CGFloat
    let viewportWidth: CGFloat
    let spoilers: SpoilerSettings
    let activity: MediaRowActivity
    let onSelect: (MediaItem) -> Void
    @Environment(\.isEnabled) private var isEnabled

    func makeUIView(context: Context) -> Strip { Strip() }

    func updateUIView(_ view: Strip, context: Context) {
        var environment = context.environment
        environment.isEnabled = isEnabled
        view.update(self, environment: environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Strip, context: Context) -> CGSize? {
        uiView.contentSize
    }

    static func dismantleUIView(_ view: Strip, coordinator: ()) { view.stop() }

    final class Strip: UIView {
        private var row: ShowcasePosterStrip?
        private var environment = EnvironmentValues()
        private var appearance: Appearance?
        private var cards: [String: Card] = [:]
        private var anchor: String?
        private var windowCenterIndex = 0
        private var pitch: CGFloat = 0
        private var artworkSize = CGSize.zero
        private(set) var contentSize = CGSize.zero
        private var radius = 0

        private struct Appearance: Equatable {
            let chrome: NativeLibraryPosterBitmap.Presentation
            let artwork: ArtworkPresentationPolicy
            let ready: Bool
            let captionsHidden: Bool
            let reduceMotion: Bool
            let scale: CGFloat
        }

        func update(_ row: ShowcasePosterStrip, environment: EnvironmentValues) {
            // Shell updates carry new action closures even when no poster changed.
            // Refresh routing unconditionally, but don't restart layout or image work.
            let next = Appearance(
                chrome: .init(item: nil, spoilerSettings: row.spoilers, environment: environment),
                artwork: environment.plozzArtworkPolicy, ready: environment.plozzArtworkSourceReady,
                captionsHidden: environment.plozzCardCaptionsHidden, reduceMotion: environment.accessibilityReduceMotion,
                scale: environment.displayScale
            )
            let changed = appearance != next || self.row?.slotWidth != row.slotWidth
                || self.row?.spoilers != row.spoilers
                || self.environment.plozzStagedPosterShelf !== environment.plozzStagedPosterShelf
            appearance = next
            self.row = row
            self.environment = environment
            let metrics = environment.plozzMetrics
            pitch = row.slotWidth + metrics.cardSpacing
            let width = row.slotWidth - 2 * metrics.borderlessCardSideMargin
            artworkSize = CGSize(width: ceil(width), height: ceil(width * 1.5))
            let caption = environment.plozzCardCaptionsHidden ? 0 : metrics.nativePosterCaptionSpacing
                + ceil(UIFont.systemFont(ofSize: metrics.cardTitleFontSize, weight: .semibold).lineHeight) + 2
                + ceil(UIFont.systemFont(ofSize: metrics.cardSubtitleFontSize).lineHeight) + metrics.nativePosterCaptionFocusTravel
            contentSize = CGSize(width: CGFloat(row.items.count) * pitch - metrics.cardSpacing,
                                 height: artworkSize.height + caption)
            radius = max(1, Int(ceil(row.viewportWidth / pitch)))
            let index = anchor.flatMap { id in row.items.firstIndex { $0.stablePresentationID == id } } ?? 0
            showWindow(around: index, updatingRow: true, appearanceChanged: changed)
        }

        private func showWindow(around index: Int, updatingRow: Bool = false, appearanceChanged: Bool = false) {
            guard let row, updatingRow || windowCenterIndex != index else { return }
            windowCenterIndex = index
            let range = max(0, index - radius)..<min(row.items.count, index + radius + 1)
            let origin = row.activity.pressOriginID.flatMap { id in row.items.firstIndex { $0.stablePresentationID == id } }
            let slots = MediaRowFocusWindow(range: range, count: row.items.count, origin: origin)
            let ids = Set(slots.indices.map { row.items[$0].stablePresentationID })
            for (id, card) in cards where !ids.contains(id) {
                card.stop()
                card.removeFromSuperview()
                cards[id] = nil
            }
            row.activity.visibleIDs = ids
            for i in slots.indices {
                let item = row.items[i]
                let id = item.stablePresentationID
                guard updatingRow || cards[id] == nil else { continue }
                let card = cards[id] ?? Card()
                let column = environment.layoutDirection == .rightToLeft ? row.items.count - i - 1 : i
                let x = CGFloat(column) * pitch + (row.slotWidth - artworkSize.width) / 2
                let frame = CGRect(x: x, y: 0, width: artworkSize.width, height: contentSize.height)
                if card.frame != frame { card.frame = frame }
                card.configure(item, size: artworkSize, environment: environment, spoilers: row.spoilers,
                               appearanceChanged: appearanceChanged, select: row.onSelect) { [weak self] focused in
                    guard let self else { return }
                    self.environment.mediaRowPosterFocus?(id, focused)
                    if focused {
                        self.anchor = id
                        self.showWindow(around: i)
                    }
                }
                if card.superview == nil {
                    cards[id] = card
                    addSubview(card)
                }
            }
        }

        func stop() {
            for card in cards.values { card.stop() }
            row?.activity.visibleIDs.subtract(cards.keys)
            row = nil
        }
    }

    private final class Card: UIView, UIContextMenuInteractionDelegate, DetailTransitionFocusRequesting {
        private let poster = NativePosterButton(
            image: NativePosterArtworkBitmap.placeholder, masksFocusEffectToContents: LegacyTVFocusShape.needsExplicitCorners
        )
        private let marker = DetailTransitionSourceView()
        private let source = DetailTransitionSourceReference()
        private let presentation = NativeTVPoster<EmptyView>.Presentation()
        private let menu = TVMediaMenu()
        private var caption: SystemPosterCaption.CaptionView?
        private var item: MediaItem?
        private var spoilers: SpoilerSettings = .default
        private var select: ((MediaItem) -> Void)?
        private var environment = EnvironmentValues()
        private var title = NativePosterText.content("")
        private var subtitle: String? // l10n:content — provider metadata and preformatted runtime
        private var indicators: NativePosterIndicators?
        private var artworkKey: String?
        private var artwork: UIImage?
        private var load: Task<Void, Never>?

        override init(frame: CGRect) {
            super.init(frame: frame)
            addSubview(poster)
            marker.reference = source
            marker.isUserInteractionEnabled = false
            marker.accessibilityElementsHidden = true
            addSubview(marker)
            source.view = marker
            source.nativeArtworkView = poster.artworkView
            source.focusRequester = self
            poster.usesRailFocus = true
            poster.accessibilityTraits.insert(.button)
            poster.isAccessibilityElement = true
            poster.addAction(UIAction { [weak self] _ in
                guard let self, let item = self.item, self.poster.isEnabled else { return }
                self.source.prepare(for: item)
                self.select?(item)
            }, for: .primaryActionTriggered)
            poster.onFocus = { [weak self] focused in
                self?.source.isFocused = focused
                self?.configureCaption(focused: focused)
            }
            addInteraction(UIContextMenuInteraction(delegate: self))
        }

        required init?(coder: NSCoder) { nil }
        deinit { load?.cancel() }

        func configure(
            _ item: MediaItem, size: CGSize, environment: EnvironmentValues, spoilers: SpoilerSettings,
            appearanceChanged: Bool, select: @escaping (MediaItem) -> Void, focus: @escaping (Bool) -> Void
        ) {
            self.environment = environment
            self.select = select
            poster.onRailFocus = focus
            poster.artworkView.shelfFocus = environment.showcasePosterFocus
            if poster.isEnabled != environment.isEnabled { poster.isEnabled = environment.isEnabled }
            guard appearanceChanged || self.item != item else { return }
            self.item = item
            self.spoilers = spoilers
            let metrics = environment.plozzMetrics
            source.itemKey = item.stablePresentationID
            source.cornerRadius = metrics.borderlessPosterCornerRadius
            source.artworkPolicy = environment.plozzArtworkPolicy.forArea(.details)
            marker.frame = bounds
            poster.frame = CGRect(origin: .zero, size: size)
            poster.contentSize = size
            title = item.posterCaptionTitle(spoilerSettings: spoilers)
            subtitle = item.posterCaptionSubtitle(locale: environment.locale)
            poster.accessibilityLabel = title.resolve(locale: environment.locale)
            let status = MediaPlaybackIndicatorState(item)
            let hidden = spoilers.shouldHideThumbnail(for: item)
            poster.accessibilityValue = subtitle
            if var count = status.episodeCountAccessibilityLabel(
                enabled: environment.plozzShowsUnwatchedEpisodeCount, hidesStatus: hidden
            ) {
                count.locale = environment.locale
                let label = String(localized: count) // l10n:content — UIKit accessibility boundary
                poster.accessibilityValue = [subtitle, label].compactMap { $0 }.joined(separator: ", ")
            }
            if environment.plozzCardCaptionsHidden {
                caption?.removeFromSuperview()
                caption = nil
            } else {
                if caption == nil {
                    let view = SystemPosterCaption.CaptionView()
                    view.isUserInteractionEnabled = false
                    view.accessibilityElementsHidden = true
                    addSubview(view)
                    caption = view
                }
                configureCaption(focused: poster.isFocused)
                let y = size.height + metrics.nativePosterCaptionSpacing
                caption?.frame = CGRect(x: 0, y: y, width: size.width, height: bounds.height - y)
            }
            let radius = metrics.borderlessPosterCornerRadius
            let inset = max(radius - metrics.progressBarHeight / 2, 12)
            let chrome = MediaCardPlaybackIndicators(
                playback: status, hidesStatus: hidden, showsProgressBar: environment.plozzShowsProgressBars,
                badgeInset: max(radius - metrics.watchedBadgeSize / 2, 8),
                progressHeight: metrics.progressBarHeight, progressHorizontalInset: inset, progressBottomInset: inset,
                downloadState: nil, artworkCornerRadius: PlozzTheme.Metrics.nativePosterArtworkCornerRadius
            )
            indicators = .media(chrome.hasBottomChrome(showsProgressBars: environment.plozzShowsProgressBars)
                ? chrome : chrome.statusOnly)
            resolveArtwork(item)
        }

        private func configureCaption(focused: Bool) {
            guard let caption else { return }
            SystemPosterCaption(title: title, subtitle: subtitle, reservesSubtitleSpace: true, isFocused: focused)
                .configure(caption, environment: environment)
        }

        private func resolveArtwork(_ item: MediaItem) {
            let policy = environment.plozzArtworkPolicy
            let card = CardArtworkPolicy.standard
            let protected = spoilers.shouldHideThumbnail(for: item)
            let refs = protected ? item.protectedSeriesArtworkReferences(prefersPortrait: true)
                : card.references(for: item, style: .poster, policy: policy)
            let aspect = PosterCardPresentation.maximumAspectRatio(for: item, style: .poster)
            let pin = card.pinIdentity(for: item) + (protected ? "|protected" : "")
            let key = ArtworkResolveKey.make(references: refs, variant: .posterCard, maxAspectRatio: aspect,
                                            pinIdentity: pin, providerPolicyIdentity: policy.identity)
            if environment.plozzArtworkSourceReady, artworkKey == key {
                display(artwork)
                return
            }
            load?.cancel()
            presentation.cancelPresentation()
            poster.artworkView.layer.removeAnimation(forKey: PosterArtworkReveal.animationKey)
            artworkKey = environment.plozzArtworkSourceReady ? key : nil
            artwork = nil
            guard artworkKey != nil else { display(nil); return }
            let fallback = card.limitedArtworkFallback(for: item, style: .poster, policy: policy)
            if let prepared = ArtworkSeedMemo.prepared(for: key, variant: .posterCard),
               case .remote = prepared.reference {
                display(prepared.image)
                return
            }
            if !(policy.prefersOnlineArtwork && fallback != nil), case let .remote(url)? = refs.first,
               let cached = ArtworkImageCache.shared.cachedImage(for: url, variant: .posterCard),
               cached.size.height > 0, cached.size.width / cached.size.height <= (aspect ?? .infinity) {
                display(cached)
                return
            }
            display(nil)
            let shelf = environment.plozzStagedPosterShelf
            load = Task { [weak self] in
                do { try await shelf?.waitUntilNearby() } catch { return }
                if let preview = await ArtworkFirstPaintResolver.resolve(
                    references: refs, variant: .posterPreview, maxAspectRatio: aspect,
                    asyncOnlineURL: fallback, prefersOnlineArtwork: policy.prefersOnlineArtwork
                ) {
                    guard !Task.isCancelled else { return }
                    self?.display(preview.image)
                    // The selected source is already visible. Avoid a second
                    // decode and full-size composition for each passing shelf.
                    do { try await shelf?.waitForUpgrade() }
                    catch is CancellationError { return }
                    catch { PlozzLog.app.error("Unable to schedule poster upgrade"); return }
                    if let image = await ArtworkImageCache.shared.image(for: preview.reference, variant: .posterCard),
                       !Task.isCancelled, image.size.height > 0,
                       image.size.width / image.size.height <= (aspect ?? .infinity) {
                        ArtworkSeedMemo.store(image, reference: preview.reference, for: key)
                        self?.display(image)
                    }
                    return
                }
                for attempt in 0..<ArtworkResolveRetry.maxAttempts {
                    guard !Task.isCancelled else { return }
                    if attempt > 0 {
                        do { try await Task.sleep(nanoseconds: ArtworkResolveRetry.delayNanoseconds) }
                        catch { return }
                    }
                    if let full = await ArtworkFirstPaintResolver.resolve(
                        references: refs, variant: .posterCard, maxAspectRatio: aspect,
                        asyncOnlineURL: fallback, prefersOnlineArtwork: policy.prefersOnlineArtwork
                    ) {
                        guard !Task.isCancelled else { return }
                        ArtworkSeedMemo.store(full, for: key)
                        self?.display(full.image)
                        return
                    }
                }
                guard !Task.isCancelled, let self else { return }
                let missing = NativeLibraryPosterBitmap.Key(
                    image: nil, presentation: .init(item: item, spoilerSettings: self.spoilers, environment: environment),
                    size: poster.bounds.size, scale: environment.displayScale
                )
                if let image = await NativeLibraryPosterBitmap.composite(source: nil, key: missing, environment: environment),
                   !Task.isCancelled { poster.updateImage(image) }
            }
        }

        private func display(_ image: UIImage?) {
            let reveal = artwork == nil && image != nil && poster.window != nil
            artwork = image
            let current = presentation.presentationImage(
                image, identity: artworkKey, treatment: .original, size: poster.bounds.size, indicators: indicators,
                artworkBackground: .init(), environment: environment
            ) { [weak self] prepared in
                guard let self else { return }
                if reveal {
                    PosterArtworkReveal.animate(poster.artworkView, reduceMotion: environment.accessibilityReduceMotion)
                }
                poster.updateImage(prepared)
                poster.artworkView.updateIndicator(presentation.displayedOverlay, focused: poster.isFocused)
            }
            poster.updateImage(current)
            poster.artworkView.updateIndicator(presentation.displayedOverlay, focused: poster.isFocused)
        }

        func stop() {
            load?.cancel()
            presentation.cancelPresentation()
            menu.cancel()
            poster.onRailFocus = nil
            select = nil
            item = nil
        }

        func requestFocus() -> Bool {
            guard poster.canBecomeFocused, let system = UIFocusSystem.focusSystem(for: poster) else { return false }
            system.requestFocusUpdate(to: poster)
            system.updateFocusIfNeeded()
            return poster.isFocused
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard poster.isEnabled, window != nil, let item else { return nil }
            return menu.configuration(for: item, environment: environment) { [weak self] in
                guard let self, self.item != nil, self.window != nil else { return nil }
                return self.environment
            }
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            menu.finish(animator: animator)
        }
    }
}
#endif
