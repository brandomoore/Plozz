#if os(tvOS)
import SwiftUI
import UIKit
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import HeroUI
import MetadataKit

#if DEBUG
private struct ShowcaseInputDiagnostics: UIViewRepresentable {
    let motion: FocusHeroRowMotion

    func makeUIView(context: Context) -> ShowcaseTimingProbe { ShowcaseTimingProbe(motion: motion) }
    func updateUIView(_ view: ShowcaseTimingProbe, context: Context) {}
}

/// Opt-in, numeric-only telemetry. Do not format data or query accessibility during a burst.
private final class ShowcaseTimingProbe: UIView, UIGestureRecognizerDelegate {
    // Retain a full warmup plus five 56-press passes, including the first stall.
    private static let capacity = 384
    private struct Move {
        let focus: TimeInterval
        let heading: UIFocusHeading
        let row: Int
        let start: CGFloat
        let target: CGFloat
        let entryTarget: Int?
        var commit: TimeInterval = 0
        var movement: TimeInterval = 0
        var arrival: TimeInterval = 0
        var longestPause: TimeInterval = 0
    }

    private weak var motion: FocusHeroRowMotion?
    private var presses: [(TimeInterval, UInt, TimeInterval, UInt16, UInt16)] = []
    private var events: [Move] = []
    private var pendingEntry: Int?
    private var lastProgress: (time: TimeInterval, y: CGFloat)?
    private let observer = UITapGestureRecognizer()
    private var link: UIUpdateLink?

    init(motion: FocusHeroRowMotion) {
        self.motion = motion
        super.init(frame: CGRect(x: 100, y: 100, width: 1, height: 1))
        isAccessibilityElement = true
        accessibilityIdentifier = "showcase-input-diagnostics"
        accessibilityLabel = accessibilityIdentifier // l10n:content — opt-in diagnostic identifier
        accessibilityTraits = .staticText
        isUserInteractionEnabled = false
        observer.allowedTouchTypes = []
        observer.cancelsTouchesInView = false
        observer.delaysTouchesBegan = false
        observer.delaysTouchesEnded = false
        observer.allowedPressTypes = [UIPress.PressType.upArrow, .downArrow, .leftArrow, .rightArrow]
            .map { NSNumber(value: $0.rawValue) }
        observer.delegate = self
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        observer.view?.removeGestureRecognizer(observer)
        NotificationCenter.default.removeObserver(self)
        link?.isEnabled = false
        link = nil
        guard let window, let scene = window.windowScene else { return }
        window.addGestureRecognizer(observer)
        NotificationCenter.default.addObserver(
            self, selector: #selector(focus(_:)), name: UIFocusSystem.didUpdateNotification, object: nil
        )
        let update = UIUpdateLink(windowScene: scene)
        update.addAction(to: .afterCATransactionCommit) { [weak self] link, _ in
            if self?.sample() != true { link.isEnabled = false }
        }
        update.requiresContinuousUpdates = true
        link = update
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
        let heading: UIFocusHeading
        switch press.type {
        case .upArrow: heading = .up
        case .downArrow: heading = .down
        case .leftArrow: heading = .left
        case .rightArrow: heading = .right
        default: return false
        }
        let received = ProcessInfo.processInfo.systemUptime
        var ready: UInt16 = 0
        var attached: UInt16 = 0
        if let motion, let position = motion.position {
            for (i, row) in position.rows.prefix(UInt16.bitWidth).enumerated() {
                if row.hasUsableContent { ready |= 1 << i }
                if motion.isRowAttached(row.id) { attached |= 1 << i }
            }
        }
        if presses.count == Self.capacity { presses.removeFirst(32) }
        presses.append((press.timestamp, heading.rawValue, received, ready, attached))
        return false
    }

    override var accessibilityValue: String? { // l10n:content — opt-in timing data
        get {
            let inputs = presses.map { "\($0.0) \($0.1) \($0.2)" }.joined(separator: ";")
            let moves = events.map {
                let target = $0.entryTarget.map { " \($0)" } ?? ""
                return "\($0.focus) \($0.heading.rawValue) \($0.commit) \($0.row) \($0.start) \($0.target) \($0.movement) \($0.arrival) \($0.longestPause)\(target)"
            }.joined(separator: ";")
            let shelves = presses.map { "\($0.3) \($0.4)" }.joined(separator: ";")
            return "\(moves)|\(inputs)|\(shelves)"
        }
        set {}
    }

    @objc private func focus(_ event: Notification) {
        guard let context = event.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext,
              let motion, let position = motion.position,
              let viewport = position.viewport, let id = motion.sourceRow(of: context.nextFocusedItem),
              let row = position.rowIDs.firstIndex(of: id) else { return }
        // The hero handoff requests focus programmatically. Its motion is on
        // the stage, not the shelf scroller, and its native heading is empty.
        let entry = context.focusHeading.isEmpty
        if entry {
            guard presses.last?.1 == UIFocusHeading.down.rawValue,
                  motion.sourceRow(of: context.previouslyFocusedItem) == nil,
                  let stage = position.showcaseMotion, stage.distance > 0 else { return }
        }
        if events.count == Self.capacity {
            events.removeFirst(32)
            pendingEntry = pendingEntry.flatMap { $0 >= 32 ? $0 - 32 : nil }
        }
        let now = ProcessInfo.processInfo.systemUptime
        let start = entry ? -(position.showcaseMotion?.distance ?? 0) : viewport.layer.presentation()?.bounds.minY ?? .nan
        if entry { pendingEntry = events.count }
        let vertical = context.focusHeading == .up || context.focusHeading == .down
        if !vertical || events.last?.heading != context.focusHeading || events.last?.arrival != 0 {
            lastProgress = vertical ? (now, start) : nil
        }
        events.append(Move(focus: now, heading: context.focusHeading, row: row,
                           start: start, target: entry ? 0 : viewport.contentOffset.y,
                           entryTarget: entry ? position.showcaseMotion?.firstUsableRow : nil))
        link?.isEnabled = true
    }

    private func sample() -> Bool {
        guard let last = events.indices.last else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        for i in events.indices.reversed() {
            if events[i].commit > 0 { break }
            events[i].commit = now
        }
        // The stage and viewport animate independently. A second Down can pin
        // the next shelf before the first frame of stage travel is observable.
        if let index = pendingEntry {
            let entry = events[index]
            if let offset = motion?.position?.showcaseMotion?.presentedRowsOffset {
                if entry.movement == 0 {
                    events[index].longestPause = now - entry.focus
                    if -offset - entry.start > 2 { events[index].movement = now }
                }
                if abs(offset) < 2 {
                    events[index].arrival = now
                    pendingEntry = nil
                }
            }
            if now - entry.focus >= 5 { pendingEntry = nil }
        }
        let move = events[last]
        guard move.arrival == 0, move.heading == .up || move.heading == .down else { return pendingEntry != nil }
        // A later press supersedes this destination. An unfinished move stays
        // explicitly unmeasured; a commit alone is not evidence of movement.
        if let y = motion?.position?.viewport?.layer.presentation()?.bounds.minY {
            let direction: CGFloat = move.heading == .up ? -1 : 1
            // A run of new logical targets must not reset a stalled presentation.
            if let progress = lastProgress {
                events[last].longestPause = max(move.longestPause, now - progress.time)
                if !progress.y.isFinite || (y - progress.y) * direction > 0.5 {
                    lastProgress = (now, y)
                }
            }
            if move.movement == 0, (y - move.start) * direction > 2 { events[last].movement = now }
            if abs(move.target - y) < 2 {
                events[last].arrival = now
            }
        }
        return pendingEntry != nil || (events[last].arrival == 0 && now - move.focus < 5)
    }
}
#endif

/// One row of the Home that follows focus, as the hero needs to know it.
struct FocusHeroRow: Identifiable {
    let id: String
    /// Item ids in on-screen order.
    let itemIDs: [String]
    /// What the hero shows before anything in the row has been focused.
    let leadItem: MediaItem?
    /// The row's titles, so their details can load before focus reaches them.
    var items: [MediaItem] = []
    var isPlaceholder: Bool = false
    var hasFocusableControls = false
    /// The wide picture a card in this row leads with, for rows whose cards show
    /// wide art. The hero steers its backdrop off it. `nil` for poster rows.
    var cardArtwork: ((MediaItem) -> [ArtworkReference])? = nil
    var liveChannels: [HomeLiveTVChannel] = []
    var releases: [UpcomingRelease] = []
    var libraries: [AggregatedLibrary] = []
    var homeInput: HomeView.ShowcaseShelfInput?

    func refreshed(_ subject: FocusHeroSubject) -> FocusHeroSubject? {
        switch subject {
        case .item(let item):
            items.first { $0.stablePresentationID == item.stablePresentationID }.map(FocusHeroSubject.item)
        case .library(let library):
            libraries.first { $0.key == library.key }.map(FocusHeroSubject.library)
        case .liveChannel(let channel):
            liveChannels.first { $0.id == channel.id }.map(FocusHeroSubject.liveChannel)
        }
    }

    func acceptsEntry(at index: Int) -> Bool {
        (index == 0 && isPlaceholder) || hasUsableContent
    }

    var hasUsableContent: Bool { !itemIDs.isEmpty || !liveChannels.isEmpty || hasFocusableControls }

    static let initialShelfCount = 4

    static func nearbyShelves(in rows: [Self], active: Int, adjacentOnly: Bool = false) -> Set<String> {
        let next = rows.indices.dropFirst(active).lazy.filter { rows[$0].acceptsEntry(at: $0) }
        var ids = Set(next.prefix(adjacentOnly ? 2 : initialShelfCount).map { rows[$0].id })
        // A previously loading shelf can become the next Up destination before
        // idle preparation reaches it. Keep native targets on both sides.
        if let prior = rows.indices.prefix(active).last(where: { rows[$0].acceptsEntry(at: $0) }) {
            ids.insert(rows[prior].id)
        }
        return ids
    }

    static func idleShelfIDs(in rows: [Self], nearby: Set<String>) -> [String] {
        rows.dropFirst(initialShelfCount).compactMap { nearby.contains($0.id) ? nil : $0.id }
    }

    /// Likely destinations of one remote press. Warm full details, not the
    /// base shelf or its posters, only for these neighbors.
    static func metadataNeighbors(in rows: [Self], active: Int, subject: MediaItem?) -> [MediaItem] {
        guard rows.indices.contains(active) else { return [] }
        let row = rows[active]
        let id = subject?.stablePresentationID
        let column = row.items.firstIndex { $0.stablePresentationID == id } ?? 0
        var neighbors = [column + 1, column - 1].compactMap {
            row.items.indices.contains($0) ? row.items[$0] : nil
        }
        let next = rows.indices.dropFirst(active + 1).first { rows[$0].acceptsEntry(at: $0) }
        let previous = rows.indices.prefix(active).last { rows[$0].acceptsEntry(at: $0) }
        for index in [next, previous].compactMap({ $0 }) {
            let items = rows[index].items
            if !items.isEmpty { neighbors.append(items[min(column, items.count - 1)]) }
        }
        return neighbors
    }

    /// The picture a focused card in this row is most likely showing.
    func shownArtwork(for item: MediaItem) -> [ArtworkReference] {
        cardArtwork.map { Array($0(item).prefix(1)) } ?? []
    }
}

/// What a row reports as focus moves through it.
struct FocusHeroRowReporter {
    /// Focus reached the row. Synchronous, so the row pins without waiting.
    let entered: () -> Void
    /// Focus landed on a card. Pin the row synchronously, even when its
    /// hero content waits for settled focus.
    let cardFocused: (MediaItem) -> Void
    let focusedItem: (MediaItem) -> Void
    let focusedLibrary: (AggregatedLibrary) -> Void
    let focusedLiveChannel: (HomeLiveTVChannel) -> Void
}

/// Geometry and timing for ``FocusHeroHomeView``.
enum FocusHeroLayout {
    static var screenHeight: CGFloat { HomeHeroLayout.screenHeight }
    static var screenWidth: CGFloat { HomeHeroLayout.screenWidth }
    /// What shows of the next row under the pinned one: its title and the top
    /// edge of its cards. Keep real artwork visible below the heading and its
    /// spacing so the native focus engine can reach it with Down.
    static let nextRowPeek: CGFloat = 96
    /// Keeps the hero column usable if a row ever measures unexpectedly tall.
    static let lowestSlotTop: CGFloat = 360
    /// A backdrop's own shape. The art is sized to it rather than cropped to the
    /// screen, so the whole picture shows above the rows.
    static let artAspectRatio: CGFloat = 16.0 / 9.0
    /// How far the rows' vertical mask reaches past their layout bounds sideways,
    /// covering the safe area and a focused card's bloom at either edge.
    static let maskHorizontalOverhang: CGFloat = 160
    /// The gap between rows. Tighter than the classic Home's: rows here are
    /// read one at a time, and every point saved lets the rows sit lower and
    /// leaves the art more room.
    static let rowSpacing: CGFloat = 16
    static let rowBottomTightening: CGFloat = 12
    static let activeTitleLift: CGFloat = 20
    /// How much of the screen's width the art takes.
    static let artWidthFraction: CGFloat = 2.0 / 3.0
    /// The soft edge above the pinned row's title that a leaving row slides
    /// under. Narrow, so that edge stays clear of the hero's details above it.
    static let fadeBand: CGFloat = 24
    /// The extra rise that carries a row above the pinned one clear of the
    /// stack mask's edge: from its resting bottom, beside the pinned title,
    /// past the fade band above it.
    static let rowTuck: CGFloat = 110
    /// Over how much of its own climb a leaving row gains that extra rise.
    static let rowTuckRamp: CGFloat = 300
    /// Ignores sub-point measurement noise so a row settling can't re-lay itself out.
    static let measurementTolerance: CGFloat = 0.5
    /// Clear space between the hero's last line and the pinned row's title.
    static let columnGap: CGFloat = 40
    static let columnTop: CGFloat = 56
    static var detailsFootprintHeight: CGFloat {
        lowestSlotTop - columnGap - columnTop
    }
    /// Smaller than the carousel's wordmark box: the column above a pinned poster
    /// row is short, and the description needs its lines more than the logo needs
    /// the extra size.
    static let logoBox = HeroLogoSizing.Layout.showcase.budget
    static let logoPresentationPolicy = HeroLogoPresentationPolicy.whenResolved
    /// How much closer a row's title sits to its cards than on the classic Home.
    static let rowTitleTightening: CGFloat = 22
    /// Reserve the initial top-bar clearance without relaying scrolling into column layout.
    static let columnTopUnderTabBar: CGFloat = 150
    static let columnWidth: CGFloat = 900
    /// The viewport, headings, mask and featured handoff share the original timing.
    static let rowSpring = PlozzRowTitlePosition.spring
    static let stageSpring = rowSpring
    static let rowAnimation = Animation.interpolatingSpring(rowSpring)
    /// Row changes closer together than this are passing through: the hero
    /// waits for the row focus stops on.
    static let rowPassInterval: TimeInterval = 0.3
    static let legacyRowPassInterval: TimeInterval = 0.55
    /// Quick enough to read as immediate as focus moves card to card, but not a cut.
    static let foregroundTransitionDuration: TimeInterval = 0.15
    static let foregroundAnimation = Animation.easeOut(duration: foregroundTransitionDuration)

    /// Where every pinned row's cards end: low on the screen, with just the next
    /// row's peek beneath. Rows are anchored by this edge, so a shorter row gets
    /// room above its title instead of sitting higher than the others.
    static func rowsBottom(rowSpacing: CGFloat) -> CGFloat {
        screenHeight - rowSpacing - nextRowPeek
    }

    static func columnTop(for style: NavigationStyle) -> CGFloat {
        style == .tabBar ? columnTopUnderTabBar : columnTop
    }

    static func columnOffset(rowHeight: CGFloat) -> CGFloat {
        max(lowestSlotTop, rowsBottom(rowSpacing: rowSpacing) - rowHeight) - lowestSlotTop
    }

    static func availableDetailsHeight(columnOffset: CGFloat, minimumTop: CGFloat) -> CGFloat {
        max(0, lowestSlotTop + columnOffset - columnGap - minimumTop)
    }

    /// Reserve growth for a certificate and two synopsis lines before fitting
    /// the rail. This budget is independent of which item's metadata has arrived.
    static func additionalMetadataHeight(scale: CGFloat, metadataScale: CGFloat) -> CGFloat {
        guard scale > 1 else { return 0 }
        let style = PlozzTypography.heroDescription
        let baseline = UIFont.systemFont(ofSize: style.pointSize).lineHeight
        let enlarged = UIFont.systemFont(ofSize: style.scaled(by: scale).pointSize).lineHeight
        return 36 * (metadataScale - 1) + style.scaled(by: scale).height(lineHeight: enlarged, lines: 2)
            - style.height(lineHeight: baseline, lines: 2)
    }
}

private struct FocusHeroMinimumDetailsTopKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

private struct FocusHeroVisibleDetailsTopKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var focusHeroMinimumDetailsTop: CGFloat? {
        get { self[FocusHeroMinimumDetailsTopKey.self] }
        set { self[FocusHeroMinimumDetailsTopKey.self] = newValue }
    }

    var focusHeroVisibleDetailsTop: CGFloat? {
        get { self[FocusHeroVisibleDetailsTopKey.self] }
        set { self[FocusHeroVisibleDetailsTopKey.self] = newValue }
    }
}

/// What the hero shows.
enum FocusHeroSubject: Equatable {
    case item(MediaItem)
    case library(AggregatedLibrary)
    case liveChannel(HomeLiveTVChannel)

    var id: String {
        switch self {
        case .item(let item): "item-\(item.stablePresentationID)"
        case .library(let library): "library-\(library.key)"
        case .liveChannel(let channel): "live-\(channel.route.channelID)"
        }
    }

    var item: MediaItem? {
        if case .item(let item) = self { return item }
        return nil
    }
}

/// Which row is pinned and what the hero shows.
///
/// Kept out of the view that builds the rows, so moving from row to row
/// re-renders only what moves — the scroll destination, mask, hero column
/// and the backdrop — and never the rows themselves. Rebuilding every row on
/// each press is what made quick presses stutter.
@Observable
@MainActor
final class FocusHeroModel {
    private(set) var hasFocusedUsableContent = false
    private(set) var activeRowID: String?
    private(set) var preparedShelves: Set<String> = []
    /// Artwork lookahead and schedule details follow the displayed title,
    /// not each intermediate row that the native viewport passes through.
    private(set) var subjectRowID: String?
    private(set) var subject: FocusHeroSubject?
    /// The picture the focused card shows, which the backdrop avoids.
    private(set) var shownArtwork: [ArtworkReference] = []
    /// What the details block shows: the subject, except that it swaps outright
    /// when the title changes with the row. The block slides with the row then,
    /// and crossfading as it slides would show both titles at different heights.
    private(set) var details: FocusHeroSubject?
    private(set) var detailsSwapWithRow = false
    /// Until the viewer focuses a title the hero stands in with the first row's
    /// first, and has to follow it as Home swaps cached rows for live ones.
    @ObservationIgnored private var hasFocusedTitle = false
    /// When the pinned row last changed, and whether that change came hard on
    /// the heels of another: moving quickly through rows, the hero holds its
    /// title until the viewer stops, instead of rebuilding for every row passed.
    @ObservationIgnored private var lastRowChange = -CFTimeInterval.infinity
    @ObservationIgnored private var deferTitleUntil = -CFTimeInterval.infinity
    @ObservationIgnored private var focusedShelf: FocusHeroRow?
    @ObservationIgnored private var pendingShow: (work: DispatchWorkItem, row: FocusHeroRow, subject: FocusHeroSubject)?
    @ObservationIgnored let motion: FocusHeroRowMotion
    @ObservationIgnored private var shelfLayouts: [String: ShelfLayout] = [:]
    @ObservationIgnored private var activeHeading: ShelfLayout?

    init(navigationActivity: HomeNavigationActivity = HomeNavigationActivity()) {
        motion = FocusHeroRowMotion(navigationActivity: navigationActivity)
    }

    @Observable fileprivate final class ShelfLayout {
        var lifted = false
        var height: CGFloat?
    }

    // The scroll stops need every height. The stage and details hosts only
    // depend on their own shelf, not on measurements arriving below it.
    private func layout(for id: String) -> ShelfLayout {
        if let layout = shelfLayouts[id] { return layout }
        let layout = ShelfLayout()
        shelfLayouts[id] = layout
        return layout
    }

    func measuredHeight(for id: String) -> CGFloat? {
        layout(for: id).height
    }

    func headingOffset(for id: String) -> CGFloat {
        layout(for: id).lifted ? -FocusHeroLayout.activeTitleLift : 0
    }

    private func liftHeading(_ id: String?) {
        let next = id.map { layout(for: $0) }
        guard next !== activeHeading else { return }
        activeHeading?.lifted = false
        next?.lifted = true
        activeHeading = next
    }

    func didFocusUsableContent() {
        if !hasFocusedUsableContent { hasFocusedUsableContent = true }
    }

    private func prepareShelves(in rows: [FocusHeroRow], active: Int, adjacentOnly: Bool = false) {
        guard rows.count > FocusHeroRow.initialShelfCount else { return }
        let nearby = FocusHeroRow.nearbyShelves(in: rows, active: active, adjacentOnly: adjacentOnly)
        if !nearby.isSubset(of: preparedShelves) { preparedShelves.formUnion(nearby) }
    }

    func prepareIdleShelf(_ id: String) {
        if !preparedShelves.contains(id) { preparedShelves.insert(id) }
    }

    func activate(_ row: FocusHeroRow, in rows: [FocusHeroRow], legacyTV: Bool = false) {
        if row.hasUsableContent { didFocusUsableContent() }
        if row.isPlaceholder && row.leadItem == nil {
            pendingShow?.work.cancel()
            pendingShow = nil
            hasFocusedTitle = false
            subjectRowID = nil
            subject = nil
            details = nil
            shownArtwork = []
        }
        // Compared with the recorded row, not the resolved one: before anything is
        // recorded the first row stands in, and a row loading in above it must not
        // take the pin from the row that actually holds focus.
        guard activeRowID != row.id else { return }
        pendingShow?.work.cancel()
        pendingShow = nil
        let from = activeIndex(in: rows)
        let to = rows.firstIndex { $0.id == row.id } ?? 0
        let now = CACurrentMediaTime()
        // Only the hero waits for browsing to settle, never the pin.
        let interval = legacyTV ? FocusHeroLayout.legacyRowPassInterval : FocusHeroLayout.rowPassInterval
        deferTitleUntil = now - lastRowChange < interval ? now + interval : -.infinity
        lastRowChange = now
        activeRowID = row.id
        focusedShelf = row
        if motion.position?.pinnedID != row.id {
            motion.position?.pin(row.id)
        }
        // Preserve the initial window, but don't spend the next focus transaction
        // building a shelf three presses away. Both adjacent targets stay live.
        prepareShelves(in: rows, active: to, adjacentOnly: legacyTV)
        if legacyTV, to > from, rows.count > FocusHeroRow.initialShelfCount {
            let ahead = rows.dropFirst(to + 1).lazy.filter(\.hasUsableContent)
            if let next = ahead.dropFirst().first, !preparedShelves.contains(next.id) {
                motion.position?.prepareAfterCommit { [weak self, id = next.id] in
                    guard let self, let position = motion.position, let activeRowID,
                          let active = position.rowIDs.firstIndex(of: activeRowID),
                          position.rows.dropFirst(active + 1).lazy.filter(\.hasUsableContent).prefix(2)
                            .contains(where: { $0.id == id }) else { return }
                    prepareIdleShelf(id)
                }
            }
        }
        liftHeading(row.id)
        HeroFocusDiagnostics.emit("FHOME activate \(from)->\(to) row=\(row.id)")
    }

    func cardFocused(_ item: MediaItem, in rowID: String) {
        guard let pendingShow, pendingShow.row.id == rowID,
              pendingShow.subject.item?.stablePresentationID != item.stablePresentationID else { return }
        pendingShow.work.cancel()
        self.pendingShow = nil
    }

    // A rail can refresh during its focus delay. The callback identifies the
    // card, but cannot revive a departed shelf or supply stale watch state.
    func showSettledItem(_ item: MediaItem, in rowID: String) {
        guard let row = focusedShelf, row.id == rowID,
              let current = row.refreshed(.item(item)) else { return }
        show(current, in: row)
    }

    func show(
        _ next: FocusHeroSubject, in row: FocusHeroRow, withRow: Bool = false,
        waitForFocus: Bool = false
    ) {
        hasFocusedTitle = true
        pendingShow?.work.cancel()
        pendingShow = nil
        let passDelay = deferTitleUntil - CACurrentMediaTime()
        let settleDelay = waitForFocus ? Double(MediaRowView.focusReportMilliseconds(legacyShowcase: true)) / 1000 : 0
        let delay = max(passDelay, settleDelay)
        if delay > 0 {
            // Shown once focus stops, outright, as a title that arrives with its row.
            let work = DispatchWorkItem { [weak self] in
                guard let self, let pendingShow else { return }
                self.pendingShow = nil
                self.apply(pendingShow.subject, in: pendingShow.row, withRow: withRow || passDelay > 0)
            }
            pendingShow = (work, row, next)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return
        }
        apply(next, in: row, withRow: withRow)
    }

    private func apply(_ next: FocusHeroSubject, in row: FocusHeroRow, withRow: Bool) {
        guard next != subject || row.id != subjectRowID else { return }
        // With a row change everything moves on the row's own timing, so the
        // details keep pace with the rows and the edge they slide under.
        withAnimation(withRow ? FocusHeroLayout.rowAnimation : FocusHeroLayout.foregroundAnimation) {
            subjectRowID = row.id
            shownArtwork = next.item.map(row.shownArtwork(for:)) ?? []
            subject = next
            detailsSwapWithRow = withRow
            details = next
        }
    }

    func seed(from rows: [FocusHeroRow]) {
        let ids = Set(rows.map(\.id))
        focusedShelf = rows.first { $0.id == activeRowID }
        shelfLayouts = shelfLayouts.filter { ids.contains($0.key) }
        liftHeading(resolvedActiveRowID(in: rows))
        if !preparedShelves.isSubset(of: ids) { preparedShelves.formIntersection(ids) }
        prepareShelves(in: rows, active: activeIndex(in: rows),
                       adjacentOnly: activeRowID != nil && motion.position?.pacesRowMotion == true)
        // A refresh can replace a title or remove access while focus settles.
        if let pending = pendingShow {
            if let row = rows.first(where: { $0.id == pending.row.id }),
               let updated = row.refreshed(pending.subject) {
                pendingShow = (pending.work, row, updated)
            } else {
                pending.work.cancel()
                pendingShow = nil
            }
        }
        let awaitingCard = !hasFocusedTitle && focusedShelf != nil && lastRowChange.isFinite
            && motion.position?.pacesRowMotion == true
        if hasFocusedTitle || awaitingCard {
            if let subject,
               let row = rows.first(where: { $0.id == subjectRowID && $0.refreshed(subject) != nil })
                    ?? rows.first(where: { $0.refreshed(subject) != nil }),
               let current = row.refreshed(subject) {
                subjectRowID = row.id
                self.subject = current
                details = current
                shownArtwork = current.item.map(row.shownArtwork(for:)) ?? []
                return
            }
        }
        if awaitingCard {
            // A late response during a burst is not a focused-card report.
            subjectRowID = nil
            subject = nil
            details = nil
            shownArtwork = []
            return
        }
        let row = rows.first { $0.id == resolvedActiveRowID(in: rows) } ?? rows.first
        subjectRowID = row?.id
        shownArtwork = row.flatMap { row in row.leadItem.map(row.shownArtwork(for:)) } ?? []
        subject = row?.leadItem.map(FocusHeroSubject.item)
            ?? (row?.isPlaceholder == false ? row?.liveChannels.first.map(FocusHeroSubject.liveChannel) : nil)
        if subject == nil && pendingShow == nil {
            hasFocusedTitle = false
        }
        details = subject
    }

    func record(height: CGFloat, for rowID: String) {
        let shelf = layout(for: rowID)
        guard abs((shelf.height ?? 0) - height) > FocusHeroLayout.measurementTolerance else { return }
        shelf.height = height
        HeroFocusDiagnostics.emit("FHOME row height \(rowID)=\(height)")
    }

    func returnToTop(in rows: [FocusHeroRow]) {
        pendingShow?.work.cancel()
        pendingShow = nil
        deferTitleUntil = -.infinity
        lastRowChange = -.infinity
        hasFocusedTitle = false
        activeRowID = rows.first?.id
        motion.position?.pin(activeRowID)
        seed(from: rows)
    }

    func resolvedActiveRowID(in rows: [FocusHeroRow]) -> String? {
        if let activeRowID, rows.contains(where: { $0.id == activeRowID }) { return activeRowID }
        return rows.first?.id
    }

    func activeIndex(in rows: [FocusHeroRow]) -> Int {
        guard let activeRowID else { return 0 }
        return rows.firstIndex { $0.id == activeRowID } ?? 0
    }

    func subjectIndex(in rows: [FocusHeroRow]) -> Int {
        let id = subjectRowID
        return rows.firstIndex { $0.id == id } ?? 0
    }

    func activeHeight(in rows: [FocusHeroRow]) -> CGFloat {
        let index = activeIndex(in: rows)
        return rows.indices.contains(index) ? measuredHeight(for: rows[index].id) ?? 0 : 0
    }

    /// Local row offset zero is the first row. The hybrid native-sidebar layout
    /// adds its hidden hero above this origin in both spacing and destinations.
    func scrollOrigin(in rows: [FocusHeroRow]) -> CGFloat {
        guard let first = rows.first else { return 0 }
        return min(
            measuredHeight(for: first.id) ?? 0,
            FocusHeroLayout.rowsBottom(rowSpacing: FocusHeroLayout.rowSpacing)
        )
    }

    func heightStops(in rows: [FocusHeroRow]) -> [FocusHeroHeightStop] {
        let origin = scrollOrigin(in: rows)
        var top: CGFloat = 0
        return rows.map { row in
            let height = measuredHeight(for: row.id) ?? 0
            defer { top += height + FocusHeroLayout.rowSpacing }
            return FocusHeroHeightStop(offset: top + height - origin, height: height)
        }
    }

}

/// Apple TV Home where the hero is whatever is focused.
///
/// Every title gets the full-screen treatment the carousel gives its picks: its
/// backdrop fills the screen and its logo, details and description sit top left.
/// There are no hero buttons, because the rows are how you move through it.
///
/// The focused row always sits at the same height. Moving down lifts it up and
/// out while the next one rises into its place. Rows above and below stay laid
/// out where they would be and are only hidden by a mask, never by opacity, so
/// the focus engine still finds them: a click or a swipe moves focus natively,
/// and the row that receives it animates into the pinned position.
struct FocusHeroHomeView<RowContent: View>: View {
    let rows: [FocusHeroRow]
    let settings: HeroSettings
    let spoilerSettings: SpoilerSettings
    let navigationStyle: NavigationStyle
    let isFrontmost: Bool
    let enrich: FocusHeroMetadata.Enrich?
    let minimumDetailsTop: CGFloat?
    let onReturnToTop: () -> Void
    typealias FeaturedHero = (_ suspended: Bool, _ onActionFocused: @escaping () -> Void) -> AnyView
    var featuredHero: FeaturedHero?
    let rowContent: (FocusHeroRow, FocusHeroRowReporter) -> RowContent

    init(
        rows: [FocusHeroRow],
        settings: HeroSettings,
        spoilerSettings: SpoilerSettings,
        navigationStyle: NavigationStyle,
        isFrontmost: Bool,
        enrich: FocusHeroMetadata.Enrich? = nil,
        minimumDetailsTop: CGFloat? = nil,
        navigationActivity: HomeNavigationActivity = HomeNavigationActivity(),
        onReturnToTop: @escaping () -> Void = {},
        featuredHero: FeaturedHero? = nil,
        @ViewBuilder rowContent: @escaping (FocusHeroRow, FocusHeroRowReporter) -> RowContent
    ) {
        self.rows = rows
        self.settings = settings
        self.spoilerSettings = spoilerSettings
        self.navigationStyle = navigationStyle
        self.isFrontmost = isFrontmost
        self.enrich = enrich
        self.minimumDetailsTop = minimumDetailsTop
        _model = State(initialValue: FocusHeroModel(navigationActivity: navigationActivity))
        self.onReturnToTop = onReturnToTop
        self.featuredHero = featuredHero
        self.rowContent = rowContent
    }

    @State private var model: FocusHeroModel
    @State private var metadata = FocusHeroMetadata()
    @State private var featuredState = HeroShowcaseState()
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    // Reads nothing from `model`: this body builds the rows, and must not run
    // again when the pinned row or the hero title changes.
    var body: some View {
        ZStack(alignment: .topLeading) {
            #if DEBUG
            // A lost press can return to Featured, where the shelf host is hidden from XCTest.
            if ProcessInfo.processInfo.arguments.contains("--measure-showcase-input") {
                ShowcaseInputDiagnostics(motion: model.motion)
                    .frame(width: 1, height: 1)
                    .offset(x: 100, y: 100)
            }
            #endif
            if let featuredHero {
                HeroShowcaseStage(
                    state: featuredState, model: model, rows: rows,
                    hero: AnyView(HeroShowcaseFeaturedContent(state: featuredState) { suspended in
                        featuredHero(suspended, model.didFocusUsableContent)
                    }),
                    showcase: AnyView(HeroShowcaseFeaturedContent(state: featuredState) { active in
                        AnyView(showcaseDetails(active: active && isFrontmost))
                    }),
                    rowContent: AnyView(HeroShowcaseNativeRows(
                        state: featuredState, usesNativeSidebar: navigationStyle == .sidebar
                    ) { inset in
                        AnyView(scrollingRows(topInset: inset))
                    }),
                    usesNativeSidebar: navigationStyle == .sidebar
                )
                .overlay(alignment: .topLeading) {
                    HeroShowcaseFeaturedContent(state: featuredState) { active in
                        AnyView(HeroShowcaseReturnCue(
                            model: model, rows: rows,
                            isActive: active && isFrontmost
                        ))
                    }
                    .allowsHitTesting(false)
                }
            } else {
                showcaseDetails(active: isFrontmost)
                scrollingRows()
            }
            FocusHeroArtworkPrefetch(rows: rows, model: model, metadata: metadata, isFrontmost: isFrontmost)
                .environment(\.plozzArtworkArea, artworkPolicy.heroPolicy.area)
            if let enrich, isFrontmost, scenePhase == .active {
                FocusHeroMetadataPrefetch(rows: rows, model: model, metadata: metadata, enrich: enrich)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea(
            .container,
            edges: navigationStyle == .rail ? [.vertical, .trailing] : .vertical
        )
        .onAppear { model.seed(from: rows) }
        .onChange(of: SeedInput(rows: rows)) { _, _ in model.seed(from: rows) }
    }

    // A provider batch can replace placeholders, controls and titles together.
    // Reconcile the displayed title and the shelf window once for the batch.
    private struct SeedInput: Equatable {
        let rows: [FocusHeroRow]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.rows.elementsEqual(rhs.rows) {
                $0.id == $1.id && $0.isPlaceholder == $1.isPlaceholder
                    && $0.hasFocusableControls == $1.hasFocusableControls
                    && $0.itemIDs == $1.itemIDs && $0.items == $1.items
                    && $0.liveChannels == $1.liveChannels && $0.libraries == $1.libraries
            }
        }
    }

    private func showcaseDetails(active: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            FocusHeroBackdropLayer(
                model: model,
                navigationStyle: navigationStyle,
                isFrontmost: active
            )
            .environment(\.plozzArtworkArea, artworkPolicy.heroPolicy.area)
            FocusHeroColumn(
                model: model,
                metadata: metadata,
                enrich: enrich,
                settings: settings,
                spoilerSettings: spoilerSettings,
                navigationStyle: navigationStyle,
                rows: rows,
                minimumDetailsTop: minimumDetailsTop
            )
            .modifier(HeroShowcaseForeground(surface: .showcase))
            .environment(\.plozzArtworkArea, artworkPolicy.heroPolicy.area)
        }
    }

    private func scrollingRows(topInset: CGFloat = 0) -> some View {
        FocusHeroScrollingRows(
            rows: rows, model: model, rowContent: rowContent, topInset: topInset,
            onReturnToTop: {
                if featuredHero != nil { featuredState.returnToHero?(false) }
                onReturnToTop()
            },
            onBackToTop: navigationStyle == .sidebar && isFrontmost ? {
                if featuredHero != nil { featuredState.returnToHero?(true) }
                onReturnToTop()
            } : nil,
            backReturnsToHero: featuredHero != nil,
            stagesRowViews: featuredHero != nil && !voiceOver,
            allowsIdlePreparation: isFrontmost && scenePhase == .active
        )
        .ignoresSafeArea(.container, edges: .trailing)
        .environment(\.plozzRowTitleTightening, FocusHeroLayout.rowTitleTightening)
        .environment(\.plozzCardCaptionIsShowcase, true)
    }
}

private struct FocusHeroMetadataPrefetch: View {
    let rows: [FocusHeroRow]
    let model: FocusHeroModel
    let metadata: FocusHeroMetadata
    let enrich: FocusHeroMetadata.Enrich
    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV

    var body: some View {
        let neighbors = FocusHeroRow.metadataNeighbors(
            in: rows, active: model.subjectIndex(in: rows), subject: model.subject?.item
        )
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: neighbors.map(FocusHeroMetadata.Key.init), priority: .utility) {
                if legacyTV {
                    do { try await model.motion.navigationActivity.waitUntilSettled() }
                    catch is CancellationError { return }
                    catch { assertionFailure("Unexpected metadata scheduling error: \(error)"); return }
                }
                await metadata.prefetch([neighbors], using: enrich)
            }
    }
}

private struct FocusHeroArtworkPrefetch: View {
    let rows: [FocusHeroRow]
    let model: FocusHeroModel
    let metadata: FocusHeroMetadata
    let isFrontmost: Bool
    @Environment(\.plozzArtworkPolicy) private var policy
    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV
    @State private var window = ArtworkPrefetchWindow.homeTitles()

    var body: some View {
        let requests = requests
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: requests.map(\.id)) {
                if legacyTV, !requests.isEmpty {
                    do { try await model.motion.navigationActivity.waitUntilSettled() }
                    catch is CancellationError { return }
                    catch { assertionFailure("Unexpected artwork scheduling error: \(error)"); return }
                }
                window.update(requests)
            }
            .onDisappear { window.cancelAll() }
    }

    private var requests: [ArtworkPrefetchWindow.Request] {
        guard isFrontmost, !rows.isEmpty else { return [] }
        let rowIndex = model.subjectIndex(in: rows)
        let row = rows[rowIndex]
        let subjectID = model.subject?.item?.stablePresentationID
        let index = row.items.firstIndex { $0.stablePresentationID == subjectID } ?? 0
        var targets = [index, index + 1, index - 1, index + 2, index - 2].filter {
            row.items.indices.contains($0)
        }.map {
            (row.items[$0], row)
        }
        for adjacent in [rowIndex + 1, rowIndex - 1] where rows.indices.contains(adjacent) {
            if let item = rows[adjacent].leadItem { targets.append((item, rows[adjacent])) }
        }
        return targets.map { item, row in
            let logoItem = metadata.item(for: item)
            let references = HomeHeroArtwork.backdropReferences(
                for: item, avoiding: row.shownArtwork(for: item), policy: policy
            )
            let identity = [
                item.stablePresentationID, policy.forPlacement(.logo).identity,
                MetadataQuery(item).cacheKey(for: .hero),
                MetadataQuery(logoItem).cacheKey(for: .logo),
                references.map(\.privacySafeIdentity).joined(separator: "\n"),
                logoItem.artworkReferences(for: .logo).map(\.privacySafeIdentity).joined(separator: "\n"),
            ].joined(separator: "|")
            return .init(id: identity) {
                await HomeHeroArtwork.prepare(item: item, logoItem: logoItem, references: references, policy: policy)
            }
        }
    }
}

/// The room a title's details take: the logo box, one metadata line and a
/// three-line description, or a one-line description and the ratings row. Drawn
/// hidden, it fixes where the details block, and so the logo, sits above the
/// pinned row.
private struct FocusHeroDetailsFootprint: View {
    let logoHeight: CGFloat
    let textScale: CGFloat
    let metadataScale: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Color.clear
                .frame(height: logoHeight)
                .padding(.bottom, 6)
            Text(verbatim: " ").font(.system(size: PlozzTypography.heroMetadata.scaled(by: metadataScale).pointSize, weight: .medium))
            Text(verbatim: " \n \n ")
                .font(.system(size: PlozzTypography.heroDescription.scaled(by: textScale).pointSize))
                .lineSpacing(PlozzTypography.heroDescription.scaled(by: textScale).lineSpacing)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: FocusHeroLayout.columnWidth, alignment: .leading)
    }
}

/// The hero's details for each title, filled in the way the classic hero fills
/// its slides. Row records are sparse and differ by row, so without this one title
/// shows genres and a rating and the next shows neither.
@MainActor @Observable
final class FocusHeroMetadata {
    typealias Enrich = @Sendable ([MediaItem]) async -> [MediaItem]

    struct Key: Hashable {
        let presentationID: String
        let accountID: String?
        let itemID: String

        init(_ item: MediaItem) {
            presentationID = item.stablePresentationID
            accountID = item.sourceAccountID
            itemID = item.id
        }
    }

    @Observable final class Entry {
        var item: MediaItem?
    }

    @ObservationIgnored private var details: [Key: Entry] = [:]
    @ObservationIgnored private var pending: [Key: Task<Void, Never>] = [:]

    private func entry(for key: Key) -> Entry {
        if let entry = details[key] { return entry }
        let entry = Entry()
        details[key] = entry
        return entry
    }

    /// Enrichment supplies presentation fields, never cached watch state or routing.
    func item(for current: MediaItem) -> MediaItem {
        guard let full = entry(for: Key(current)).item else { return current }
        var item = current
        if let synopsis = full.seriesSynopsis, synopsis.matches(current) {
            item.seriesSynopsis = synopsis
        }
        if item.genres.isEmpty { item.genres = full.genres }
        if item.officialRating?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            item.officialRating = full.officialRating
        }
        if item.kind != .episode,
           item.overview?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            item.overview = full.overview
        }
        if item.kind != .episode, item.taglines.isEmpty { item.taglines = full.taglines }
        item.mergeHydratedRatings(from: full)
        if item.familyGuidance == nil { item.familyGuidance = full.familyGuidance }
        if item.logoURL == nil { item.logoURL = full.logoURL }
        if item.heroBackdropURL == nil { item.heroBackdropURL = full.heroBackdropURL }
        if item.backdropURL == nil { item.backdropURL = full.backdropURL }
        if item.fallbackArtworkURL == nil { item.fallbackArtworkURL = full.fallbackArtworkURL }
        if item.artworkSelections.isEmpty { item.artworkSelections = full.artworkSelections }
        if item.kind == full.kind {
            if item.productionYear == nil { item.productionYear = full.productionYear }
            if item.releaseDate == nil { item.releaseDate = full.releaseDate }
            if item.runtime == nil { item.runtime = full.runtime }
        }
        return item
    }

    func hasDetails(for item: MediaItem) -> Bool {
        entry(for: Key(item)).item != nil
    }

    /// One small batch at a time bounds provider fan-out and main-actor publication.
    func prefetch(_ rows: [[MediaItem]], using enrich: @escaping Enrich) async {
        for items in rows {
            for start in stride(from: 0, to: items.count, by: 4) {
                guard !Task.isCancelled else { return }
                var seen = Set<Key>()
                let batch = items[start..<min(start + 4, items.count)].filter {
                    let key = Key($0)
                    return entry(for: key).item == nil && pending[key] == nil && seen.insert(key).inserted
                }
                guard !batch.isEmpty else { continue }
                await store(batch, using: enrich)
            }
        }
    }

    private func store(_ batch: [MediaItem], using enrich: @escaping Enrich) async {
        let keys = batch.map(Key.init)
        let task = Task {
            defer { for key in keys { pending[key] = nil } }
            guard !Task.isCancelled else { return }
            let enriched = await HeroMetadataEnricher.withShowcasePresentations(batch) {
                await enrich(batch)
            }
            guard !Task.isCancelled else { return }
            guard enriched.count == batch.count else {
                PlozzLog.app.error("Showcase metadata returned an incomplete batch; allowing retry")
                return
            }
            for (key, full) in zip(keys, enriched) { entry(for: key).item = full }
        }
        for key in keys { pending[key] = task }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Loads the focused title's details straight away, ahead of the rest of its
    /// row. A load cut short is tried again next time.
    func load(_ item: MediaItem, using enrich: @escaping Enrich) async {
        let key = Key(item)
        // A neighbor can become focused just as its speculative task is
        // cancelled. Join completed work, but never leave that title blank.
        while !Task.isCancelled, let task = pending[key] { await task.value }
        guard !Task.isCancelled, entry(for: key).item == nil else { return }
        await store([item], using: enrich)
    }
}

// MARK: - Rows

/// Stable row owners outlive the native viewport's in-flight presentation.
/// A lazy stack would recycle for the logical destination before the slide arrives.
private struct FocusHeroRowStack<RowContent: View>: View {
    let rows: [FocusHeroRow]
    let viewportWidth: CGFloat
    let model: FocusHeroModel
    let rowContent: (FocusHeroRow, FocusHeroRowReporter) -> RowContent
    var onBackToTop: (() -> Void)?
    var backReturnsToHero = false
    var stagesRowViews = false
    var allowsIdlePreparation = false
    @Namespace private var focusScope
    @State private var hasEnteredContent = false
    @State private var featuredEntry = FeaturedRowEntryGate()
    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV
    @Environment(\.resetFocus) private var resetFocus

    var body: some View {
        // From the featured hero, Down targets a usable shelf, not an earlier
        // loading slot. A rows-only Home still reserves its first loading target.
        let reservedEntry: Int? = if backReturnsToHero {
            rows.firstIndex(where: \.hasUsableContent)
        } else if let first = rows.first, first.isPlaceholder || !first.itemIDs.isEmpty || !first.liveChannels.isEmpty {
            0
        } else {
            nil
        }
        let entryIndex = reservedEntry ?? 0
        // The featured gate releases all native targets on entry. Don't also
        // send a replacement root view to every shelf during the first Down.
        let awaitsFirstEntry = reservedEntry != nil && (stagesRowViews || (!hasEnteredContent && model.activeRowID == nil))
        let stages = stagesRowViews && rows.count > FocusHeroRow.initialShelfCount
        // A mounted shelf stays attached. Revisiting it must not invalidate the
        // stack and refit all the other hosting controllers.
        let nearby = stages && model.preparedShelves.isEmpty
            ? FocusHeroRow.nearbyShelves(in: rows, active: 0) : model.preparedShelves
        let idleRows = stages && allowsIdlePreparation && model.hasFocusedUsableContent
            ? FocusHeroRow.idleShelfIDs(in: rows, nearby: nearby) : []
        // An unattached UIHostingController still builds and measures its entire
        // row. On older TVs omit only the tail beyond the prepared destinations;
        // every intervening loading slot keeps its real height.
        let lastPrepared = stages && legacyTV ? rows.lastIndex { nearby.contains($0.id) } : nil
        let shelfCount = stages && legacyTV
            ? max(FocusHeroRow.initialShelfCount, (lastPrepared ?? 0) + 1) : rows.count
        VStack(alignment: .leading, spacing: FocusHeroLayout.rowSpacing) {
            ForEach(Array(rows.prefix(shelfCount).enumerated()), id: \.element.id) { index, row in
                let shelf = FocusHeroShelf(
                    row: row, isFirst: index == 0, viewportWidth: viewportWidth, model: model, rowContent: rowContent,
                    hasEnteredContent: $hasEnteredContent,
                    mount: !stages || index < FocusHeroRow.initialShelfCount
                        || nearby.contains(row.id),
                    stagesPosterPrefetch: stages, entryGate: stagesRowViews ? featuredEntry : nil,
                    waitsForEntry: awaitsFirstEntry && index != entryIndex
                )
                Group {
                    if let input = row.homeInput {
                        HomeShelf(input: input, shelf: shelf).equatable()
                    } else {
                        shelf
                    }
                }
                    .navigationEntryFocus(index == entryIndex ? (row.isPlaceholder ? .pending : .content) : nil)
                    .disabled(!stagesRowViews && awaitsFirstEntry && index != entryIndex)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        model.record(height: height, for: row.id)
                    }
                    .prefersDefaultFocus(index == entryIndex, in: focusScope)
            }
        }
        .focusScope(focusScope)
        .task(id: idleRows) {
            guard let id = idleRows.first else { return }
            // Only speculative attachment waits. Native navigation prepares its
            // neighbors immediately, even while the user holds a direction.
            repeat {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            } while legacyTV && !model.motion.navigationActivity.isIdle(for: HomeNavigationActivity.settleInterval)
            guard !Task.isCancelled else { return }
            model.prepareIdleShelf(id)
        }
        // The native scroll-to-top cannot override Showcase's owned offset.
        // Once at the top, leave Back to the native sidebar.
        .onExitCommand(perform: onBackToTop != nil && (backReturnsToHero || model.activeIndex(in: rows) > 0)
            ? returnToTop : nil)
    }

    private struct HomeShelf: View, Equatable {
        let input: HomeView.ShowcaseShelfInput
        let shelf: FocusHeroShelf<RowContent>

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            let a = lhs.shelf, b = rhs.shelf
            return a.model === b.model && a.isFirst == b.isFirst && a.mount == b.mount && a.viewportWidth == b.viewportWidth
                && a.stagesPosterPrefetch == b.stagesPosterPrefetch && a.entryGate === b.entryGate
                && a.waitsForEntry == b.waitsForEntry && lhs.input == rhs.input
        }

        var body: some View { shelf }
    }

    private func returnToTop() {
        model.returnToTop(in: rows)
        onBackToTop?()
        if !backReturnsToHero { resetFocus(in: focusScope) }
    }
}

/// Keep the content builder and its native host outside the stack's changing
/// focus and preparation state. Only the affected shelf receives new inputs.
private struct FocusHeroShelf<RowContent: View>: View {
    let row: FocusHeroRow
    let isFirst: Bool
    let viewportWidth: CGFloat
    let model: FocusHeroModel
    let rowContent: (FocusHeroRow, FocusHeroRowReporter) -> RowContent
    @Binding var hasEnteredContent: Bool
    let mount: Bool
    let stagesPosterPrefetch: Bool
    let entryGate: FeaturedRowEntryGate?
    let waitsForEntry: Bool
    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV
    @Environment(\.plozzPinnedSidebarActive) private var pinnedSidebarActive
    @Environment(\.plozzNavigationContentInset) private var navigationInset
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var posterFocus = ShowcasePosterFocus()

    var body: some View {
        let reporter = reporter(for: row)
        let width = viewportWidth - (pinnedSidebarActive ? navigationInset : 0)
        let content = rowContent(row, reporter)
            .environment(\.plozzShimmerEnabled, !row.isPlaceholder || loadingIsVisible)
            .environment(\.mediaRowSizingViewportWidth, width > 0 ? width : nil)
            .environment(\.showcasePosterFocus, legacyTV && !voiceOver ? posterFocus : nil)
            .environment(\.plozzRowTitleOffset, { model.headingOffset(for: row.id) })
            .padding(.bottom, -FocusHeroLayout.rowBottomTightening)
        FocusHeroMotionSurface(
            content: content.fixedSize(horizontal: false, vertical: true)
                .frame(width: viewportWidth, alignment: .leading)
                .safeAreaPadding(.leading, FocusHeroLayout.maskHorizontalOverhang),
            motion: model.motion, kind: .row(row.id),
            mount: mount, stagesPosterPrefetch: stagesPosterPrefetch,
            entryGate: entryGate, waitsForEntry: waitsForEntry,
            onVerticalEntry: legacyTV && !voiceOver ? reporter.entered : nil
        )
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, -FocusHeroLayout.maskHorizontalOverhang)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private var loadingIsVisible: Bool {
        guard let rows = model.motion.position?.rows, let index = rows.firstIndex(where: { $0.id == row.id }) else {
            return true
        }
        let active = model.activeIndex(in: rows)
        return index == active || index == active + 1
    }

    private func reporter(for row: FocusHeroRow) -> FocusHeroRowReporter {
        let model = model
        let legacyTV = legacyTV
        var rows: [FocusHeroRow] { model.motion.position?.rows ?? [row] }
        func enter() {
            if entryGate == nil && !hasEnteredContent { hasEnteredContent = true }
            model.activate(row, in: rows, legacyTV: legacyTV)
        }
        return FocusHeroRowReporter(
            entered: enter,
            // On older TVs let the native row spring commit without also
            // rebuilding the hero. The same settled callback covers both axes.
            cardFocused: { item in
                let changedRow = !legacyTV && model.resolvedActiveRowID(in: rows) != row.id
                enter()
                model.cardFocused(item, in: row.id)
                if changedRow { model.show(.item(item), in: row, withRow: true) }
            },
            focusedItem: { item in model.showSettledItem(item, in: row.id) },
            focusedLibrary: { library in
                enter()
                model.show(.library(library), in: row, waitForFocus: legacyTV)
            },
            focusedLiveChannel: { channel in
                let changedRow = model.resolvedActiveRowID(in: rows) != row.id
                enter()
                model.show(.liveChannel(channel), in: row, withRow: changedRow, waitForFocus: legacyTV)
            }
        )
    }
}

struct FocusHeroScrollingRows<RowContent: View>: View {
    let rows: [FocusHeroRow]
    let model: FocusHeroModel
    let rowContent: (FocusHeroRow, FocusHeroRowReporter) -> RowContent
    var topInset: CGFloat = 0
    var onReturnToTop: () -> Void = {}
    var onBackToTop: (() -> Void)?
    var backReturnsToHero = false
    var stagesRowViews = false
    var allowsIdlePreparation = false

    var body: some View {
        // Fit every shelf before its first native measurement. The mask overhang
        // is drawing space, not part of the horizontal scroll viewport.
        GeometryReader { geometry in
            FocusHeroMotionSurface(
                content: scroll(width: geometry.size.width)
                    .safeAreaPadding(.leading, FocusHeroLayout.maskHorizontalOverhang),
                motion: model.motion, kind: .mask
            )
            .padding(.leading, -FocusHeroLayout.maskHorizontalOverhang)
            .accessibilityElement(children: .contain)
        }
    }

    private func scroll(width: CGFloat) -> some View {
        ScrollView(.vertical) {
            FocusHeroRowStack(
                rows: rows, viewportWidth: width, model: model, rowContent: rowContent,
                onBackToTop: onBackToTop, backReturnsToHero: backReturnsToHero,
                stagesRowViews: stagesRowViews, allowsIdlePreparation: allowsIdlePreparation
            )
            .frame(width: width, alignment: .leading)
            .modifier(FocusHeroScrollGeometry(rows: rows, model: model, topInset: topInset, onReturnToTop: onReturnToTop))
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .accessibilityIdentifier("showcase-rows")
        .accessibilityLabel(rows.allSatisfy(\.isPlaceholder) ? Text("Loading") : Text(verbatim: ""))
    }
}

// Measure inside the mask host. A new shelf height changes the scroll stops,
// not the host's root view or the presentation environment of every shelf.
private struct FocusHeroScrollGeometry: ViewModifier {
    let rows: [FocusHeroRow]
    let model: FocusHeroModel
    let topInset: CGFloat
    let onReturnToTop: () -> Void

    func body(content: Content) -> some View {
        let bottom = FocusHeroLayout.rowsBottom(rowSpacing: FocusHeroLayout.rowSpacing)
        content
            .padding(.top, bottom - model.scrollOrigin(in: rows) + topInset)
            .padding(.bottom, FocusHeroLayout.screenHeight - bottom)
            .background(FocusHeroNativeScrollPosition(
                model: model, rows: rows, heightStops: model.heightStops(in: rows),
                contentOrigin: topInset, onReturnToTop: {
                    model.returnToTop(in: rows)
                    onReturnToTop()
                }
            ))
    }
}

struct FocusHeroHeightStop: Equatable {
    let offset: CGFloat
    let height: CGFloat

    static func tuckOffsets(rowIDs: [String], stops: [Self], active: Int) -> [String: CGFloat] {
        guard stops.indices.contains(active) else { return [:] }
        let activeTop = stops[active].offset - stops[active].height
        var offsets: [String: CGFloat] = [:]
        for (id, stop) in zip(rowIDs, stops) {
            let distance = activeTop - (stop.offset - stop.height)
            offsets[id] = -FocusHeroLayout.rowTuck * min(1, max(0, distance / FocusHeroLayout.rowTuckRamp))
        }
        return offsets
    }

    static func height(at offset: CGFloat, in stops: [Self]) -> CGFloat? {
        guard let first = stops.first, let last = stops.last else { return nil }
        if offset <= first.offset { return first.height }
        for index in 1..<stops.count where offset <= stops[index].offset {
            let lower = stops[index - 1]
            let upper = stops[index]
            let progress = (offset - lower.offset) / (upper.offset - lower.offset)
            let eased = progress * progress * (3 - 2 * progress)
            return lower.height + (upper.height - lower.height) * eased
        }
        return last.height
    }
}

struct FocusHeroColumnFit: Equatable {
    let minimumTop: CGFloat
    let leading: CGFloat
    let rowHeight: CGFloat
    var visibleTop: CGFloat? = nil
}

@MainActor
private protocol FocusHeroShelfOwner: AnyObject {
    var shelfID: String? { get }
    var shelfMotion: FocusHeroRowMotion { get }
    var entrySourceRowIDs: Set<String> { get set }
    func updateEntry(from rowID: String?, vertical: Bool)
}

/// Compositor targets and stable native owners; no per-frame SwiftUI publication.
@MainActor
final class FocusHeroRowMotion {
    let navigationActivity: HomeNavigationActivity

    init(navigationActivity: HomeNavigationActivity = HomeNavigationActivity()) {
        self.navigationActivity = navigationActivity
    }

    weak var position: FocusHeroNativeScrollPosition.PositionView?
    var height: CGFloat?
    var heightStops: [FocusHeroHeightStop] = []
    weak var column: UIView?
    weak var columnContent: UIView?
    weak var mask: UIView?
    var rowOffsets: [String: CGFloat] = [:]
    private var rowSurfaces: [String: RowSurface] = [:]
    private var entrySources: [String: Set<String>] = [:]
    private static let heightAnimationKey = "plozz.home.viewport-height"
    private var columnFit: FocusHeroColumnFit?
    private var columnContentHeight: CGFloat = 0
    private struct ViewportPath {
        let stops: [FocusHeroHeightStop]
        let column: [CGFloat]
        let mask: [CGFloat]
        let duration: TimeInterval
    }
    private var viewportPath: ViewportPath?

    func configureColumnFit(_ fit: FocusHeroColumnFit?) {
        guard columnFit != fit else { return }
        columnFit = fit
        applyColumnFit()
        refitViewport()
    }

    func recordColumnContentHeight(_ height: CGFloat) {
        guard abs(height - columnContentHeight) > FocusHeroLayout.measurementTolerance else { return }
        columnContentHeight = height
        applyColumnFit()
        refitViewport()
    }

    private var columnScale: CGFloat {
        guard let fit = columnFit, columnContentHeight > 0 else { return 1 }
        let offset = FocusHeroLayout.columnOffset(rowHeight: fit.rowHeight)
        return min(1, FocusHeroLayout.availableDetailsHeight(
            columnOffset: offset, minimumTop: fit.minimumTop
        ) / columnContentHeight)
    }

    private var minimumColumnOffset: CGFloat {
        guard let fit = columnFit else { return -.infinity }
        return (fit.visibleTop ?? fit.minimumTop) + columnContentHeight * columnScale
            - (FocusHeroLayout.lowestSlotTop - FocusHeroLayout.columnGap)
    }

    func applyColumnFit() {
        guard let view = columnContent else { return }
        let scale = columnScale
        let anchor = CGPoint(x: columnFit?.leading ?? 0, y: FocusHeroLayout.lowestSlotTop - FocusHeroLayout.columnGap)
        let target = CGAffineTransform(
            a: scale, b: 0, c: 0, d: scale,
            tx: (anchor.x - view.bounds.midX) * (1 - scale),
            ty: (anchor.y - view.bounds.midY) * (1 - scale)
        )
        guard view.transform != target else { return }
        UIView.performWithoutAnimation { view.transform = target }
    }

    private func fittedMaskOffset(_ offset: CGFloat, columnOffset: CGFloat) -> CGFloat {
        guard columnFit != nil else { return offset }
        return max(offset, FocusHeroLayout.lowestSlotTop + columnOffset
                   - FocusHeroLayout.activeTitleLift - 6 - FocusHeroLayout.fadeBand)
    }

    private func refitViewport() {
        guard let viewportPath, let column,
              let clock = (column.layer.animation(forKey: Self.heightAnimationKey)
                           ?? mask?.layer.animation(forKey: Self.heightAnimationKey)) as? CAKeyframeAnimation else {
            applyStationaryColumn()
            return
        }
        // Reuse the committed viewport clock when artwork or header clearance
        // resolves mid-scroll. Only placement changes; the incoming size is final.
        let elapsed = clock.beginTime == 0 ? 0
            : max(0, column.layer.convertTime(CACurrentMediaTime(), from: nil) - clock.beginTime)
        guard elapsed < viewportPath.duration else {
            self.viewportPath = nil
            column.layer.removeAnimation(forKey: Self.heightAnimationKey)
            mask?.layer.removeAnimation(forKey: Self.heightAnimationKey)
            applyStationaryColumn()
            return
        }
        let index = min(viewportPath.column.count - 1,
                        Int(elapsed / viewportPath.duration * Double(viewportPath.column.count - 1)))
        let current = column.layer.presentation()?.affineTransform().ty ?? column.transform.ty
        let correction = current - max(viewportPath.column[index], minimumColumnOffset)
        let correctionDuration = min(FocusHeroLayout.foregroundTransitionDuration, viewportPath.duration - elapsed)
        let offsets = viewportPath.column.enumerated().map { index, offset in
            let time = viewportPath.duration * Double(index) / Double(viewportPath.column.count - 1)
            let remaining = max(0, 1 - max(0, time - elapsed) / correctionDuration)
            return max(minimumColumnOffset, offset + correction * CGFloat(remaining))
        }
        installViewportPath(viewportPath, columnOffsets: offsets, clock: clock)
    }

    private func applyStationaryColumn() {
        guard let rowHeight = columnFit?.rowHeight ?? height else { return }
        let offset = max(FocusHeroLayout.columnOffset(rowHeight: rowHeight), minimumColumnOffset)
        UIView.performWithoutAnimation {
            column?.transform = CGAffineTransform(translationX: 0, y: offset)
            let maskOffset = max(0, FocusHeroLayout.rowsBottom(rowSpacing: FocusHeroLayout.rowSpacing)
                                 - rowHeight - FocusHeroLayout.activeTitleLift - 6 - FocusHeroLayout.fadeBand)
            mask?.transform = CGAffineTransform(translationX: 0, y: fittedMaskOffset(maskOffset, columnOffset: offset))
        }
    }

    private func installViewportPath(_ path: ViewportPath, columnOffsets: [CGFloat], clock: CAKeyframeAnimation? = nil) {
        func animate(_ view: UIView?, values: [CGFloat]) {
            guard let view, let last = values.last else { return }
            let current = view.layer.presentation()?.affineTransform().ty ?? view.transform.ty
            view.layer.removeAnimation(forKey: Self.heightAnimationKey)
            UIView.performWithoutAnimation { view.transform = CGAffineTransform(translationX: 0, y: last) }
            guard values.contains(where: { abs($0 - current) > 0.01 }) else { return }
            let animation = CAKeyframeAnimation(keyPath: "transform.translation.y")
            animation.values = values
            animation.duration = path.duration
            animation.beginTime = clock?.beginTime ?? 0
            animation.calculationMode = .linear
            view.layer.add(animation, forKey: Self.heightAnimationKey)
        }
        animate(column, values: columnOffsets)
        animate(mask, values: zip(path.mask, columnOffsets).map { fittedMaskOffset($0.0, columnOffset: $0.1) })
    }

    @MainActor private struct RowSurface {
        weak var view: UIView?
        weak var owner: (any FocusHeroShelfOwner)?
        let motion = FocusHeroTransformMotion()
    }

    fileprivate func bindRow(_ id: String, view: UIView, owner: any FocusHeroShelfOwner) {
        rowSurfaces[id]?.motion.stop()
        let surface = RowSurface(view: view, owner: owner)
        rowSurfaces[id] = surface
        owner.entrySourceRowIDs = entrySources[id] ?? []
        surface.motion.move(view, to: rowOffsets[id] ?? 0, animated: false)
    }

    // The viewport owns adjacency. Changing which shelf is ready should update
    // native guides without replacing the hosting trees of unrelated rows.
    fileprivate func updateEntrySources(in rows: [FocusHeroRow]) {
        var sources: [String: Set<String>] = [:]
        var previous: String?
        for (index, row) in rows.enumerated() where row.acceptsEntry(at: index) {
            if let previous {
                sources[row.id, default: []].insert(previous)
                sources[previous, default: []].insert(row.id)
            }
            previous = row.id
        }
        guard entrySources != sources else { return }
        entrySources = sources
        for (id, surface) in rowSurfaces {
            surface.owner?.entrySourceRowIDs = sources[id] ?? []
        }
    }

    fileprivate func sourceRow(of item: (any UIFocusItem)?) -> String? {
        guard let item else { return nil }
        var owner = NativeFocusRegion.owningController(of: item)
        while let current = owner {
            if let shelf = current as? any FocusHeroShelfOwner, let id = shelf.shelfID {
                return shelf.shelfMotion === self ? id : nil
            }
            owner = current.parent
        }
        return nil
    }

    fileprivate func updateEntries(from item: (any UIFocusItem)?, previous: (any UIFocusItem)?, vertical: Bool) {
        let source = sourceRow(of: item)
        if source != nil, position?.pacesRowMotion == true { navigationActivity.recordInteraction() }
        // Guides cover the neighbors' empty gutters, not the focused column.
        // Moving within one rail doesn't change either neighbor's geometry.
        if let source, !vertical, sourceRow(of: previous) == source {
            position?.paceHorizontalFocus()
            return
        }
        for row in rowSurfaces.values where row.view?.window != nil {
            row.owner?.updateEntry(from: source, vertical: vertical)
        }
    }

    func isRowAttached(_ id: String) -> Bool { rowSurfaces[id]?.view?.superview != nil }

    func entryView(for id: String) -> UIView? { rowSurfaces[id]?.view }

    func unbindRow(_ id: String, view: UIView) {
        guard rowSurfaces[id]?.view === view else { return }
        rowSurfaces.removeValue(forKey: id)?.motion.stop()
    }

    func applyTargets(animated: Bool = false) {
        for (id, surface) in rowSurfaces {
            if let view = surface.view, let offset = rowOffsets[id] {
                surface.motion.move(view, to: offset, animated: animated)
            }
        }
        guard !animated else { return }
        viewportPath = nil
        column?.layer.removeAnimation(forKey: Self.heightAnimationKey)
        mask?.layer.removeAnimation(forKey: Self.heightAnimationKey)
        applyColumnFit()
        applyStationaryColumn()
    }

    func followViewport(from departure: CGFloat, to target: CGFloat, velocity: CGFloat) {
        guard !heightStops.isEmpty else { return }
        let timing = FocusHeroLayout.rowSpring
        let duration = timing.settlingDuration
        // Sample once per retarget; Core Animation plays the trajectory without
        // publishing per-frame scroll geometry back through SwiftUI.
        let count = max(1, Int(ceil(duration * 120)))
        let bottom = FocusHeroLayout.rowsBottom(rowSpacing: FocusHeroLayout.rowSpacing)
        let heights = (0...count).map { index in
            let offset = index == count ? target : departure + timing.value(
                target: target - departure, initialVelocity: velocity,
                time: duration * Double(index) / Double(count)
            )
            return FocusHeroHeightStop.height(at: offset, in: heightStops)!
        }
        // Only a change of geometry needs a correction. During a reversal the
        // presentation layer can still describe the previous display frame.
        let stopsChanged = viewportPath?.stops != heightStops
        func trajectory(_ view: UIView?, values: [CGFloat]) -> [CGFloat] {
            guard stopsChanged, let view, let first = values.first, let last = values.last else { return values }
            let current = view.layer.presentation()?.affineTransform().ty ?? view.transform.ty
            let correction = current - first
            guard correction != 0 else { return values }
            return values.enumerated().map { index, value in
                let elapsed = duration * Double(index) / Double(count)
                return index == count ? last : value + correction
                    - timing.value(target: correction, initialVelocity: 0, time: elapsed)
            }
        }
        let columnOffsets = trajectory(column, values: heights.map {
            FocusHeroLayout.columnOffset(rowHeight: $0)
        })
        let maskOffsets = trajectory(mask, values: heights.map {
            max(0, bottom - $0 - FocusHeroLayout.activeTitleLift - 6 - FocusHeroLayout.fadeBand)
        })
        let path = ViewportPath(stops: heightStops, column: columnOffsets, mask: maskOffsets, duration: duration)
        viewportPath = path
        applyColumnFit()
        installViewportPath(path, columnOffsets: columnOffsets.map { max($0, minimumColumnOffset) })
    }

    func stop() {
        viewportPath = nil
        column?.layer.removeAnimation(forKey: Self.heightAnimationKey)
        mask?.layer.removeAnimation(forKey: Self.heightAnimationKey)
        for surface in rowSurfaces.values { surface.motion.stop() }
    }
}

/// Add only the new distance on a reversal, retaining the clock and velocity
/// of earlier steps just like the viewport.
@MainActor
private final class FocusHeroTransformMotion {
    private weak var view: UIView?
    private var steps: [String] = []
    private var sequence = 0

    func move(_ view: UIView, to target: CGFloat, animated: Bool) {
        if self.view !== view || !animated { stop() }
        self.view = view
        let distance = target - view.transform.ty
        guard distance != 0 else { return }
        UIView.performWithoutAnimation { view.transform = CGAffineTransform(translationX: 0, y: target) }
        guard animated && !UIAccessibility.isReduceMotionEnabled else { return }
        steps.removeAll { view.layer.animation(forKey: $0) == nil }
        sequence += 1
        let key = "plozz.home.tuck.\(sequence)"
        view.layer.add(FocusHeroLayout.step("transform.translation.y", distance: distance), forKey: key)
        steps.append(key)
    }

    func stop() {
        for key in steps { view?.layer.removeAnimation(forKey: key) }
        steps.removeAll()
    }
}

private extension FocusHeroLayout {
    static func step(_ keyPath: String, distance: CGFloat) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = rowSpring.mass
        animation.stiffness = rowSpring.stiffness
        animation.damping = rowSpring.damping
        animation.fromValue = -distance
        animation.toValue = 0
        animation.isAdditive = true
        animation.duration = rowSpring.settlingDuration
        return animation
    }
}

struct FocusHeroNativeScrollPosition: UIViewRepresentable {
    let model: FocusHeroModel
    let rows: [FocusHeroRow]
    let heightStops: [FocusHeroHeightStop]
    let contentOrigin: CGFloat
    var onReturnToTop: (() -> Void)?

    func makeUIView(context: Context) -> PositionView {
        let view = PositionView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: PositionView, context: Context) {
        if view.rowMotion !== model.motion {
            if view.rowMotion?.position === view { view.rowMotion?.position = nil }
            view.rowMotion = model.motion
            model.motion.position = view
            view.pinnedID = model.activeRowID
        }
        view.navigation = context.environment.plozzTopNavigationScroll
        view.tracksNavigationFrames = context.environment.plozzNavigationStyle == .tabBar
        view.pacesRowMotion = context.environment.plozzPrefersFlatCompositing
        view.onReturnToTop = onReturnToTop
        let rowIDs = rows.map(\.id)
        let changed = view.rowIDs != rowIDs || model.motion.heightStops != heightStops
        view.rows = rows
        view.rowIDs = rowIDs
        model.motion.updateEntrySources(in: rows)
        model.motion.heightStops = heightStops
        view.pin(view.pinnedID, geometryChanged: changed, origin: contentOrigin)
        view.bindShowcaseMotion(context.environment.heroShowcaseMotion)
    }

    static func dismantleUIView(_ view: PositionView, coordinator: ()) {
        if view.rowMotion?.position === view { view.rowMotion?.position = nil }
        view.stop()
    }

    final class PositionView: UIView {
        weak var rowMotion: FocusHeroRowMotion?
        var rows: [FocusHeroRow] = []
        var rowIDs: [String] = []
        var pinnedID: String?
        weak var navigation: TopNavigationScroll?
        var tracksNavigationFrames = true
        var pacesRowMotion = false
        var onReturnToTop: (() -> Void)?
        private weak var registeredNavigation: TopNavigationScroll?
        private let navigationScrollID = UUID()
        private var navigationFrames: CADisplayLink?
        private var navigationDeadline: CFTimeInterval = 0
        private var preparation: UIUpdateLink?

        // The adjacent rail is already live. Fit the one beyond it after the
        // current move commits, not while UIKit is trying to display that move.
        func prepareAfterCommit(_ prepare: @escaping @MainActor () -> Void) {
            guard let scene = window?.windowScene else { return }
            preparation?.isEnabled = false
            let link = UIUpdateLink(windowScene: scene)
            link.addAction(to: .afterCATransactionCommit) { [weak self] link, _ in
                link.isEnabled = false
                guard let self, preparation === link else { return }
                preparation = nil
                if window != nil { prepare() }
            }
            preparation = link
            link.requiresContinuousUpdates = true
            link.isEnabled = true
        }

        private struct ScrollStep {
            let key: String
            let distance: CGFloat

            func elapsed(in layer: CALayer, at now: CFTimeInterval) -> CFTimeInterval? {
                guard let animation = layer.animation(forKey: key) else { return nil }
                // An uncommitted step has no clock yet. After settling, UIKit
                // can still expose the key until the next transaction.
                guard animation.beginTime != 0 else { return 0 }
                let elapsed = max(0, now - animation.beginTime)
                return elapsed < animation.duration ? elapsed : nil
            }
        }
        private var scrollSteps: [ScrollStep] = []
        private var scrollSequence = 0
        private var compositorTarget: CGFloat = 0
        private var pendingViewportPath = false
        private weak var scroller: UIScrollView?
        var viewport: UIScrollView? { scroller }
        private var wasScrollEnabled = true
        private var rowID: String?
        private var y: CGFloat = 0
        private var contentOrigin: CGFloat = 0
        private var navigationOffset: CGFloat = 0
        private var navigationProgress: CGFloat?
        fileprivate private(set) weak var showcaseMotion: HeroShowcaseScrollMotion?
        private var offsetObservation: NSKeyValueObservation?
        private var isStepping = false

        private var isMoving: Bool {
            guard let layer = scroller?.layer, let latest = scrollSteps.last else { return false }
            return latest.elapsed(in: layer, at: layer.convertTime(CACurrentMediaTime(), from: nil)) != nil
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            bindScrollView()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            bindScrollView()
            if pendingViewportPath, let scroller { updateViewportPath(in: scroller) }
        }

        // SwiftUI supplies the measured stops. A new native focus destination
        // needs only a retarget, not another fitting pass over the stack.
        func pin(_ id: String?, geometryChanged: Bool = false, origin: CGFloat? = nil) {
            pinnedID = id
            guard let motion = rowMotion else { return }
            let index = id.flatMap { rowIDs.firstIndex(of: $0) } ?? 0
            let stop = motion.heightStops.indices.contains(index) ? motion.heightStops[index] : nil
            let height = stop?.height ?? 0
            let changed = geometryChanged || motion.height != height
            motion.height = height
            motion.rowOffsets = FocusHeroHeightStop.tuckOffsets(
                rowIDs: rowIDs, stops: motion.heightStops, active: index
            )
            move(to: stop?.offset ?? 0, rowID: stop == nil ? nil : rowIDs[index],
                 heightChanged: changed, contentOrigin: origin ?? contentOrigin)
        }

        func move(to y: CGFloat, rowID: String?, heightChanged: Bool = false, contentOrigin: CGFloat = 0) {
            let contentChanged = self.y - self.contentOrigin != y || self.rowID != rowID
            let originDelta = contentOrigin - self.contentOrigin
            let changed = contentChanged || originDelta != 0
            let animated = self.rowID != nil && self.rowID != rowID
            self.rowID = rowID
            self.y = y + contentOrigin
            self.contentOrigin = contentOrigin
            // Padding and bounds move together; existing additive springs keep
            // their distance, clock and velocity in row-local coordinates.
            compositorTarget += originDelta
            bindScrollView()
            guard let scroller else { return }
            if changed || (heightChanged && isMoving) {
                moveWithCompositor(in: scroller, animated: animated, updateViewport: contentChanged || heightChanged)
            } else {
                rowMotion?.applyTargets(animated: isMoving)
            }
        }

        private func updateViewportPath(in scroller: UIScrollView) {
            pendingViewportPath = false
            let now = scroller.layer.convertTime(CACurrentMediaTime(), from: nil)
            let timing = FocusHeroLayout.rowSpring
            var departure = compositorTarget - contentOrigin
            var velocity: CGFloat = 0
            for step in scrollSteps {
                guard let elapsed = step.elapsed(in: scroller.layer, at: now) else { continue }
                departure += timing.value(target: step.distance, initialVelocity: 0, time: elapsed) - step.distance
                velocity += timing.velocity(target: step.distance, initialVelocity: 0, time: elapsed)
            }
            rowMotion?.followViewport(from: departure, to: y - contentOrigin, velocity: velocity)
        }

        private func moveWithCompositor(in scroller: UIScrollView, animated: Bool, updateViewport: Bool) {
            let beganAt = CACurrentMediaTime()
            let timing = FocusHeroLayout.rowSpring
            let now = scroller.layer.convertTime(beganAt, from: nil)
            scrollSteps.removeAll { $0.elapsed(in: scroller.layer, at: now) == nil }
            let retargeting = !scrollSteps.isEmpty
            let shouldAnimate = (animated || retargeting) && !UIAccessibility.isReduceMotionEnabled
            isStepping = true
            if shouldAnimate {
                let distance = y - compositorTarget
                compositorTarget = y
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                scroller.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                if distance != 0 {
                    // The new target and its inverse additive offset cancel at
                    // t=0. Existing springs keep their position, clock and velocity.
                    scrollSequence += 1
                    let key = "plozz.home.scroll.\(scrollSequence)"
                    scroller.layer.add(FocusHeroLayout.step("bounds.origin.y", distance: distance), forKey: key)
                    scrollSteps.append(ScrollStep(key: key, distance: distance))
                }
                CATransaction.commit()
                if updateViewport {
                    rowMotion?.applyTargets(animated: true)
                    if retargeting {
                        // The old springs keep moving during focus/layout work.
                        // Sample them at commit layout, not at the key press.
                        pendingViewportPath = true
                        setNeedsLayout()
                    } else {
                        updateViewportPath(in: scroller)
                    }
                }
            } else {
                pendingViewportPath = false
                for step in scrollSteps { scroller.layer.removeAnimation(forKey: step.key) }
                scrollSteps.removeAll()
                compositorTarget = y
                scroller.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                rowMotion?.applyTargets()
            }
            isStepping = false
            // Sidebars need the destination for Back, not a stream of offsets.
            if !tracksNavigationFrames { reportNavigation(offset: y) }
            if shouldAnimate, pacesRowMotion || (tracksNavigationFrames && navigation != nil) {
                startNavigationFrames(until: beganAt + timing.settlingDuration)
            } else {
                stopNavigationFrames()
                if tracksNavigationFrames { reportNavigation(offset: y) }
            }
        }

        func paceHorizontalFocus() {
            guard pacesRowMotion, !tracksNavigationFrames, !UIAccessibility.isReduceMotionEnabled else { return }
            startNavigationFrames(until: CACurrentMediaTime() + 0.4)
        }

        private func startNavigationFrames(until deadline: CFTimeInterval) {
            navigationDeadline = max(deadline, navigationDeadline)
            guard navigationFrames == nil else { return }
            let frames = CADisplayLink(target: self, selector: #selector(reportNavigationFrame))
            navigationFrames = frames
            frames.add(to: .main, forMode: .common)
        }

        @objc private func reportNavigationFrame() {
            guard window != nil, let scroller else {
                stopNavigationFrames()
                return
            }
            let finished = CACurrentMediaTime() >= navigationDeadline || (tracksNavigationFrames && !isMoving)
            if tracksNavigationFrames {
                reportNavigation(offset: finished ? y : scroller.layer.presentation()?.bounds.origin.y ?? y)
            }
            if finished {
                // A busy launch can take most of the idle grace just to submit
                // the first frame. Count the end of real travel, not just input.
                if pacesRowMotion { rowMotion?.navigationActivity.recordInteraction() }
                stopNavigationFrames()
            }
        }

        private func stopNavigationFrames() {
            navigationFrames?.invalidate()
            navigationFrames = nil
            navigationDeadline = 0
        }

        func bindShowcaseMotion(_ motion: HeroShowcaseScrollMotion?) {
            if showcaseMotion !== motion {
                showcaseMotion?.unbindNavigation(self)
                showcaseMotion = motion
            }
            if navigation != nil, scroller != nil, window != nil {
                motion?.bindNavigation(self)
            } else {
                motion?.unbindNavigation(self)
            }
        }

        func updateNavigationOffset(_ offset: CGFloat, progress: CGFloat? = nil) {
            guard navigationOffset != offset || navigationProgress != progress else { return }
            navigationOffset = offset
            navigationProgress = progress
            reportNavigation(offset: tracksNavigationFrames && isMoving ? scroller?.layer.presentation()?.bounds.origin.y ?? y : y)
        }

        func animateNavigation(from progress: CGFloat, spring: Spring, key: String) {
            navigation?.animateStage(
                from: progress, spring: spring, key: key, source: navigationScrollID
            )
        }

        func stopNavigationAnimation() {
            navigation?.stopStageAnimations(source: navigationScrollID)
        }

        private func reportNavigation(offset: CGFloat) {
            navigation?.update(
                offset: offset + navigationOffset, source: navigationScrollID,
                stageTransition: navigationProgress.map {
                    TopNavigationScroll.StageTransition(offset: navigationOffset, progress: $0)
                }
            )
        }

        private func returnToTop() {
            stopNavigationFrames()
            for step in scrollSteps { scroller?.layer.removeAnimation(forKey: step.key) }
            scrollSteps.removeAll()
            rowID = nil
            y = 0
            compositorTarget = 0
            isStepping = true
            scroller?.setContentOffset(.zero, animated: false)
            isStepping = false
            onReturnToTop?()
            // Back admits navigation immediately, rather than waiting for the hero.
            showcaseMotion?.finishNavigation()
        }

        private func bindNavigation() {
            guard registeredNavigation !== navigation else { return }
            registeredNavigation?.unregister(source: navigationScrollID)
            registeredNavigation = navigation
            navigation?.register(source: navigationScrollID, offset: y + navigationOffset) { [weak self] in
                self?.returnToTop()
            }
            reportNavigation(offset: y)
        }

        func stop(preservingMotion: Bool = false) {
            preparation?.isEnabled = false
            preparation = nil
            showcaseMotion?.unbindNavigation(self)
            if !preservingMotion { showcaseMotion = nil }
            stopNavigationFrames()
            registeredNavigation?.unregister(source: navigationScrollID)
            registeredNavigation = nil
            pendingViewportPath = false
            for step in scrollSteps { scroller?.layer.removeAnimation(forKey: step.key) }
            scrollSteps.removeAll()
            rowMotion?.stop()
            offsetObservation = nil
            scroller?.isScrollEnabled = wasScrollEnabled
            scroller = nil
        }

        /// The focus engine scrolls a focused card into view even with scrolling
        /// disabled. Entering the pinned row from the sidebar leaves the pinned
        /// row unchanged, so nothing else would put the rows back.
        private func holdOffset() {
            guard !isStepping, let scroller else { return }
            let target = CGPoint(x: 0, y: y)
            guard abs(scroller.contentOffset.y - target.y) > 0.5 || scroller.contentOffset.x != 0 else { return }
            isStepping = true
            scroller.setContentOffset(target, animated: false)
            isStepping = false
        }

        private func bindScrollView() {
            guard window != nil else {
                stop(preservingMotion: true)
                return
            }
            var ancestor = superview
            while let view = ancestor {
                if let scrollView = view as? UIScrollView {
                    if scroller !== scrollView {
                        stop(preservingMotion: true)
                        scroller = scrollView
                        wasScrollEnabled = scrollView.isScrollEnabled
                        // The row owns its exact resting destination, while UIKit
                        // owns scrolling. Do not disable the nested horizontal rails.
                        scrollView.isScrollEnabled = false
                        scrollView.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                        compositorTarget = y
                        offsetObservation = scrollView.observe(\.contentOffset) { [weak self] _, _ in
                            MainActor.assumeIsolated { self?.holdOffset() }
                        }
                        rowMotion?.applyTargets()
                    } else if scrollView.isScrollEnabled {
                        scrollView.isScrollEnabled = false
                    }
                    bindNavigation()
                    bindShowcaseMotion(showcaseMotion)
                    return
                }
                ancestor = view.superview
            }
        }
    }
}

// MARK: - Backdrop

private struct FocusHeroBackdropLayer: View {
    let model: FocusHeroModel
    let navigationStyle: NavigationStyle
    let isFrontmost: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.heroShowcaseMotion) private var showcaseMotion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Two thirds of the screen, top right, at a backdrop's own shape: the
        // whole picture shows, uncropped, and melts into the page on the left
        // (under the title) and behind the rows at the bottom.
        let width = FocusHeroLayout.screenWidth * FocusHeroLayout.artWidthFraction
        let height = width / FocusHeroLayout.artAspectRatio
        let topOverscan = reduceMotion ? 0
            : (showcaseMotion?.distance ?? 0) * HeroShowcaseScrollMotion.backdropTravelFraction
        if let subject = model.subject {
            HomeHeroBackdrop(
                references: references(for: subject),
                asyncFallbackURL: subject.item.flatMap { HomeHeroArtwork.backdropFallback(for: $0, language: artworkPolicy.artworkLanguage) },
                slideID: subject.id,
                forward: true, // Crossfades have no direction.
                width: width,
                height: height,
                topOverscan: topOverscan,
                scrimTone: colorScheme == .dark ? .black : .white,
                scrimOpacity: isFrontmost ? 1 : 0,
                transition: .crossfade,
                scrimStyle: .browse
            )
            .allowsHitTesting(false)
            .heroArtworkSource(
                id: subject.id,
                isActive: isFrontmost
            )
        }
    }

    private func references(for subject: FocusHeroSubject) -> [ArtworkReference] {
        switch subject {
        case .item(let item):
            HomeHeroArtwork.backdropReferences(
                for: item, avoiding: model.shownArtwork, policy: artworkPolicy
            )
        case .library(let library):
            [library.library.imageURL].compactMap { $0 }.map(ArtworkReference.remote)
        case .liveChannel:
            []
        }
    }
}

// MARK: - Hero column

struct FocusHeroColumn: View {
    let model: FocusHeroModel
    let metadata: FocusHeroMetadata
    let enrich: FocusHeroMetadata.Enrich?
    let settings: HeroSettings
    let spoilerSettings: SpoilerSettings
    let navigationStyle: NavigationStyle
    let rows: [FocusHeroRow]
    let minimumDetailsTop: CGFloat?
    @State var schedules = HeroScheduleLines()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.plozzNavigationContentInset) private var navigationContentInset
    @Environment(\.plozzHeroBaseTextScale) private var appTextScale
    @Environment(\.focusHeroMinimumDetailsTop) private var navigationMinimumTop
    @Environment(\.focusHeroVisibleDetailsTop) private var navigationVisibleTop
    private var textScale: CGFloat { PlozzTypography.scale(local: settings.showcaseTextSize.scale, app: appTextScale) }
    private var metadataScale: CGFloat { PlozzTypography.heroMetadataScale(local: settings.showcaseTextSize.scale, app: appTextScale) }
    private var hasCustomSizing: Bool {
        settings.showcaseLogoSize != .default || settings.showcaseTextSize != .default || appTextScale != 1
    }

    private var focusedRelease: UpcomingRelease? {
        guard let id = model.details?.item?.stablePresentationID,
              let rowID = model.subjectRowID else { return nil }
        return rows.first { $0.id == rowID }?.releases.first { $0.item.stablePresentationID == id }
    }

    private func reservesBadge(for item: MediaItem) -> Bool {
        focusedRelease != nil || HeroScheduleLines.canShowLine(for: item)
    }

    var body: some View {
        FocusHeroColumnMotion(
            content: column.environment(\.metadataTextScale, metadataScale), model: model,
            fit: hasCustomSizing ? FocusHeroColumnFit(
                minimumTop: max(FocusHeroLayout.columnTop,
                                navigationMinimumTop ?? minimumDetailsTop ?? FocusHeroLayout.columnTop(for: navigationStyle)),
                leading: PlozzTheme.Metrics.heroLeadingPadding + navigationContentInset,
                rowHeight: model.activeHeight(in: rows),
                visibleTop: navigationVisibleTop
            ) : nil
        )
            .task(id: model.subject?.item.map(FocusHeroMetadata.Key.init)) {
                guard let enrich, let item = model.subject?.item else { return }
                await metadata.load(item, using: enrich)
            }
            .task(id: focusedRelease == nil ? schedules.fetchKey(for: model.subject?.item) : nil) {
                guard focusedRelease == nil, let item = model.subject?.item else { return }
                await schedules.loadCached([item])
                // Fetch only the title the viewer settles on.
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await schedules.refreshFronted(item)
            }
    }

    @ViewBuilder private var column: some View {
        let navigationTop = hasCustomSizing ? navigationMinimumTop : navigationVisibleTop ?? navigationMinimumTop
        if appTextScale > 1, model.details?.item != nil {
            constrainedColumn(minimumTop: navigationVisibleTop ?? navigationTop ?? minimumDetailsTop
                              ?? FocusHeroLayout.columnTop(for: navigationStyle))
        } else if let minimumDetailsTop = navigationTop ?? minimumDetailsTop {
            constrainedColumn(minimumTop: minimumDetailsTop)
        } else {
            standardColumn
        }
    }

    private var standardColumn: some View {
        let top = FocusHeroLayout.columnTop(for: navigationStyle)
        let reference = FocusHeroLayout.lowestSlotTop
        let badgeHeadroom: CGFloat = model.details?.item.map(reservesBadge(for:)) == true
            ? 36 * metadataScale + 16 : 0
        // A block of fixed height just above the pinned row, its content pinned
        // to the block's top: the logo holds one place from title to title, and a
        // longer description only reaches further down.
        // The footprint alone sets the block's size; the details are laid over
        // it, so no title can move where the logo sits.
        return FocusHeroDetailsFootprint(
            logoHeight: HeroLogoSizing.box(for: .showcase, size: settings.showcaseLogoSize).height,
            textScale: textScale, metadataScale: metadataScale
        )
            .hidden()
            .overlay(alignment: .topLeading) {
                if let subject = model.details {
                    content(for: subject)
                        .id(subject.id)
                        .transition(.opacity)
                }
            }
            .transaction(value: model.details?.id) { transaction in
                if model.detailsSwapWithRow { transaction.animation = nil }
            }
        .frame(width: FocusHeroLayout.columnWidth, alignment: .topLeading)
        .padding(.top, badgeHeadroom)
        .modifier(FocusHeroContentFit(motion: model.motion))
        .padding(.top, -badgeHeadroom)
        // Keep Home's proposal around the complete block; framing the footprint
        // before its overlay would move the details into its unused space.
        .frame(height: FocusHeroLayout.detailsFootprintHeight, alignment: .bottomLeading)
        .frame(height: max(0, reference - FocusHeroLayout.columnGap - top), alignment: .bottomLeading)
        .padding(.top, top)
        // The TV's safe area and the rail's inset, exactly as the classic hero.
        .padding(.leading, PlozzTheme.Metrics.heroLeadingPadding + navigationContentInset)
        .allowsHitTesting(false)
    }

    private func constrainedColumn(minimumTop: CGFloat) -> some View {
        let minimumTop = max(FocusHeroLayout.columnTop, minimumTop)
        let motionOffset = FocusHeroLayout.columnOffset(rowHeight: model.activeHeight(in: rows))
        let top = hasCustomSizing ? minimumTop - motionOffset : max(0, minimumTop - motionOffset)
        let bottom = FocusHeroLayout.lowestSlotTop - FocusHeroLayout.columnGap
        return Group {
            if let item = model.details?.item {
                let item = metadata.item(for: item)
                let box = HeroLogoSizing.box(for: .showcase, size: settings.showcaseLogoSize)
                Group {
                    if appTextScale > 1 {
                        defaultConstrainedColumn(item: item, box: box)
                            .modifier(FocusHeroContentFit(motion: model.motion))
                    } else if hasCustomSizing {
                        VStack(alignment: .leading, spacing: 0) {
                            if reservesBadge(for: item) {
                                HeroScheduleBadge(text: "Upcoming")
                                    .lineLimit(1)
                                    .hidden()
                                    .accessibilityHidden(true)
                                    .padding(.bottom, 16)
                            }
                            itemColumn(item, reservesLogoHeight: false)
                        }
                        .frame(width: FocusHeroLayout.columnWidth, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .modifier(FocusHeroContentFit(motion: model.motion))
                        .frame(height: max(0, bottom - top), alignment: .bottomLeading)
                    } else {
                        defaultConstrainedColumn(item: item, box: box)
                    }
                }
                .frame(width: FocusHeroLayout.columnWidth, height: max(0, bottom - top))
                .id(model.details?.id)
                .transition(.opacity)
            }
        }
        .transaction(value: model.details?.id) { transaction in
            if model.detailsSwapWithRow { transaction.animation = nil }
        }
        .padding(.top, top)
        .padding(.leading, PlozzTheme.Metrics.heroLeadingPadding + navigationContentInset)
        .allowsHitTesting(false)
    }

    private func defaultConstrainedColumn(item: MediaItem, box: CGSize) -> some View {
        FocusHeroConstrainedDetailsLayout(logoHeight: box.height) {
            if reservesBadge(for: item) {
                // Reserve the native badge height before its data arrives.
                HeroScheduleBadge(text: "Upcoming")
                    .lineLimit(1)
                    .hidden()
                    .accessibilityHidden(true)
            } else {
                Color.clear.frame(height: 0)
            }
            GeometryReader { geometry in
                let scale = min(1, geometry.size.height / box.height)
                itemLogo(item, box: CGSize(width: box.width * scale, height: box.height * scale))
            }
            ViewThatFits(in: .vertical) {
                itemDetails(item, descriptionLines: 3)
                    .fixedSize(horizontal: false, vertical: true)
                itemDetails(item, descriptionLines: 1)
                    .fixedSize(horizontal: false, vertical: true)
                itemDetails(item, descriptionLines: 0)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func content(for subject: FocusHeroSubject) -> some View {
        switch subject {
        case .item(let item):
            itemColumn(metadata.item(for: item))
        case .liveChannel(let channel):
            VStack(alignment: .leading, spacing: 12) {
                Label("Live TV", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.system(size: PlozzTypography.heroMetadata.scaled(by: metadataScale).pointSize, weight: .semibold))
                Text(verbatim: channel.name)
                    .font(.system(size: PlozzTypography.heroFallbackTitle.scaled(by: textScale).pointSize, weight: .bold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
                Text(verbatim: channel.sourceName)
                    .font(.system(size: PlozzTypography.heroMetadata.scaled(by: metadataScale).pointSize, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .modifier(HeroTextLegibilityShadow(colorScheme: colorScheme))
        case .library(let library):
            VStack(alignment: .leading, spacing: 12) {
                library.library.displayName
                    .font(.system(size: PlozzTypography.heroFallbackTitle.scaled(by: textScale).pointSize, weight: .bold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
                if !library.serverName.isEmpty {
                    Text(verbatim: library.serverName)
                        .font(.system(size: PlozzTypography.heroMetadata.scaled(by: metadataScale).pointSize, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .modifier(HeroTextLegibilityShadow(colorScheme: colorScheme))
        }
    }

    private func itemColumn(_ item: MediaItem, reservesLogoHeight: Bool = true) -> some View {
        let logoBox = HeroLogoSizing.box(for: .showcase, size: settings.showcaseLogoSize)
        return VStack(alignment: .leading, spacing: 12) {
            itemLogo(item, box: logoBox, reservesHeight: reservesLogoHeight)
                .padding(.bottom, 6)
            itemDetails(item)
        }
    }

    private func itemLogo(_ item: MediaItem, box: CGSize, reservesHeight: Bool = true) -> some View {
        HeroLogoArtwork(
            references: item.artworkReferences(for: .logo),
            asyncFallbackURL: HomeHeroArtwork.logoFallback(for: item),
            displayedArtworkID: model.details?.id,
            maxWidth: box.width,
            maxHeight: box.height,
            constrainsToBounds: true,
            presentationPolicy: FocusHeroLayout.logoPresentationPolicy,
            haloStyle: .showcase
        ) {
            title(for: item, hideText: spoilerSettings.shouldHideText(for: item))
                .font(.system(size: PlozzTypography.heroFallbackTitle.scaled(by: textScale).pointSize, weight: .bold))
                .lineLimit(2)
                .minimumScaleFactor(0.5)
                .multilineTextAlignment(.leading)
        }
        .accessibilityIdentifier("showcase-title-logo")
        .overlay(alignment: .topLeading) {
            if let line = focusedRelease.map({ SeriesUpcoming.releaseLine(for: $0) }) ?? schedules.line(for: item) {
                HeroScheduleBadge(text: line)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier("showcase-schedule")
                    .frame(width: FocusHeroLayout.columnWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 16)
                    .frame(height: 0, alignment: .bottomLeading)
            }
        }
        // Home keeps a stable logo baseline. Custom Recommended fits the
        // actual artwork height instead of charging for empty box space.
        .frame(height: reservesHeight ? box.height : nil, alignment: .bottomLeading)
    }

    @ViewBuilder private func itemDetails(_ item: MediaItem, descriptionLines: Int = 3) -> some View {
        let presentation = HeroPresentation(item: item, artworkStyle: .landscape, surface: .home)
        let detailed = enrich == nil || metadata.hasDetails(for: item)
        VStack(alignment: .leading, spacing: 12) {
            if detailed {
                HeroMetadataLine(item: item)
                    .modifier(HeroTextLegibilityShadow(colorScheme: colorScheme))

                let ratings = ratingsRow(for: item)
                let showsRatings = ratings.map { !$0.ratings.isEmpty || $0.age != nil } ?? false
                if descriptionLines > 0, let description = HeroContentPolicy.homeDescription(for: presentation) {
                    // The ratings row takes the room of two description lines.
                    Text(description.overviewWithoutLinks)
                        .accessibilityIdentifier("showcase-description")
                        .font(.system(size: PlozzTypography.heroDescription.scaled(by: textScale).pointSize))
                        .foregroundStyle(.primary)
                        .lineSpacing(PlozzTypography.heroDescription.scaled(by: textScale).lineSpacing)
                        .lineLimit(showsRatings ? 1 : descriptionLines)
                        .frame(maxWidth: 820, alignment: .topLeading)
                        .modifier(HeroTextLegibilityShadow(colorScheme: colorScheme))
                }

                if showsRatings, let ratings {
                    RatingsBadgeRow(ratings: ratings.ratings, familyGuidanceAge: ratings.age)
                }
            }
        }
    }

    /// The ratings the header shows for a title, or `nil` when ratings are off.
    private func ratingsRow(for item: MediaItem) -> (ratings: [ExternalRating], age: Double?)? {
        guard settings.shouldShowRatings(for: item, spoilerSettings: spoilerSettings) else { return nil }
        let presentation = HeroPresentation(item: item, artworkStyle: .landscape, surface: .home)
        return (
            settings.ratingPreferences.headerRatings(
                from: item.ratings, kind: presentation.kind, isAnime: presentation.isAnime, hidesRatings: false
            ),
            settings.ratingPreferences.headerFamilyGuidanceAge(
                from: presentation.familyGuidanceAge, hidesRatings: false
            )
        )
    }

    /// An episode leads with its show, as the carousel does.
    private func title(for item: MediaItem, hideText: Bool) -> Text {
        if item.kind == .episode,
           let parentTitle = item.parentTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !parentTitle.isEmpty {
            return Text(verbatim: parentTitle)
        }
        if hideText {
            return Text(spoilerSettings.maskedTitle(for: item))
        }
        return Text(verbatim: item.title)
    }
}

struct FocusHeroContentFit: ViewModifier {
    let motion: FocusHeroRowMotion

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.height
        } action: { height in
            motion.recordColumnContentHeight(height)
        }
    }
}

/// Reserve badge headroom independently of loading, trim description lines first,
/// then constrain the logo before it can overlap library navigation.
private struct FocusHeroConstrainedDetailsLayout: Layout {
    let logoHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? FocusHeroLayout.columnWidth, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let badge = subviews[0].sizeThatFits(.init(width: bounds.width, height: nil))
        let badgeGap: CGFloat = badge.height > 0 ? 16 : 0
        let detailsGap: CGFloat = 18
        let details = subviews[2].sizeThatFits(.init(
            width: bounds.width,
            height: max(0, bounds.height - badge.height - badgeGap - logoHeight - detailsGap)
        ))
        let height = min(logoHeight, max(0, bounds.height - badge.height - badgeGap - details.height - detailsGap))
        var y = bounds.maxY - badge.height - badgeGap - height - detailsGap - details.height
        subviews[0].place(at: CGPoint(x: bounds.minX, y: y), proposal: .init(badge))
        y += badge.height + badgeGap
        subviews[1].place(at: CGPoint(x: bounds.minX, y: y), proposal: .init(width: bounds.width, height: height))
        y += height + detailsGap
        subviews[2].place(at: CGPoint(x: bounds.minX, y: y), proposal: .init(width: bounds.width, height: details.height))
    }
}

struct FocusHeroColumnMotion<Content: View>: View {
    let content: Content
    let model: FocusHeroModel
    var fit: FocusHeroColumnFit? = nil

    var body: some View {
        FocusHeroMotionSurface(content: content, motion: model.motion, kind: .column, columnFit: fit)
            .accessibilityElement(children: .contain)
    }
}

#if DEBUG
/// Hosted tests opt in per view tree; shipping builds have no recorder or clock reads.
@MainActor
final class FocusHeroLayoutMeasurement {
    enum Surface: Equatable { case column, mask, row }

    struct Sample {
        let surface: Surface
        let proposedSize: CGSize
        let fittedSize: CGSize
        let fittingNanoseconds: UInt64
        let nestingDepth: Int
    }

    var onMeasure: ((Sample) -> Void)?
    var onFocusScan: ((String, Int) -> Void)?
    var onShelfUpdate: ((String) -> Void)?
    private var nestingDepth = 0

    func measure(surface: Surface, proposal: CGSize, operation: () -> CGSize) -> CGSize {
        guard let onMeasure else { return operation() }
        let depth = nestingDepth
        nestingDepth += 1
        defer { nestingDepth -= 1 }
        let start = DispatchTime.now().uptimeNanoseconds
        let result = operation()
        let elapsed = DispatchTime.now().uptimeNanoseconds &- start
        onMeasure(Sample(
            surface: surface, proposedSize: proposal, fittedSize: result,
            fittingNanoseconds: surface == .mask ? 0 : elapsed, nestingDepth: depth
        ))
        return result
    }
}

private struct FocusHeroLayoutMeasurementKey: EnvironmentKey {
    static let defaultValue: FocusHeroLayoutMeasurement? = nil
}

extension EnvironmentValues {
    var focusHeroLayoutMeasurement: FocusHeroLayoutMeasurement? {
        get { self[FocusHeroLayoutMeasurementKey.self] }
        set { self[FocusHeroLayoutMeasurementKey.self] = newValue }
    }
}
#endif

/// Reserve first entry on the real row hosts. Once UIKit commits row focus,
/// the next directional press must not wait for SwiftUI to re-enable every card.
@MainActor
final class FeaturedRowEntryGate {
    private let waiting = NSHashTable<UIView>.weakObjects()
    private var entered = false

    func update(_ host: UIView, waitsForEntry: Bool) {
        if waitsForEntry && !entered {
            guard host.isUserInteractionEnabled else { return }
            host.isUserInteractionEnabled = false
            waiting.add(host)
        } else if waiting.contains(host) {
            host.isUserInteractionEnabled = true
            waiting.remove(host)
        }
    }

    func didEnter() {
        guard !entered else { return }
        entered = true
        for host in waiting.allObjects { host.isUserInteractionEnabled = true }
        waiting.removeAllObjects()
    }
}

private extension EnvironmentValues {
    var combinesShowcaseFades: Bool {
        plozzPinnedSidebarActive && layoutDirection == .leftToRight
    }
}

/// Scroll callers expand the leading viewport and reserve matching safe area.
/// SwiftUI otherwise hides native cards in the visible overscan gutter even
/// with clipping disabled; expanding only the child hosting view is insufficient.
private struct FocusHeroMotionSurface<Content: View>: UIViewControllerRepresentable {
    enum Kind: Equatable { case column, mask, row(String) }
    let content: Content
    let motion: FocusHeroRowMotion
    let kind: Kind
    var columnFit: FocusHeroColumnFit? = nil
    var mount = true
    var stagesPosterPrefetch = false
    var entryGate: FeaturedRowEntryGate?
    var waitsForEntry = false
    var onVerticalEntry: (() -> Void)?
    @Environment(\.isEnabled) private var isEnabled

    func makeUIViewController(context: Context) -> Controller {
        let shelf = stagesPosterPrefetch ? makeShelf(in: context.environment) : nil
        let controller = Controller(content: hostedContent(environment: context.environment, shelf: shelf), motion: motion,
                   kind: kind, columnFit: columnFit,
                   prefersFlatCompositing: context.environment.plozzPrefersFlatCompositing)
        controller.posterShelf = shelf
        controller.onVerticalEntry = onVerticalEntry
        controller.configureEntry(entryGate, waiting: waitsForEntry)
        controller.mount = mount
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        if kind == .mask {
            let environment = context.environment
            controller.sidebarInset = environment.combinesShowcaseFades ? environment.plozzNavigationContentInset : 0
        }
        if kind == .column {
            motion.configureColumnFit(columnFit)
            // The column's text, shadows and logo move as one until focus
            // settles. Cache only that plane, never the full-screen artwork.
            let layer = controller.host.view.layer
            let cache = context.environment.plozzPrefersFlatCompositing
            let scale = context.environment.displayScale
            if cache && layer.rasterizationScale != scale { layer.rasterizationScale = scale }
            if layer.shouldRasterize != cache { layer.shouldRasterize = cache }
        }
        controller.onVerticalEntry = onVerticalEntry
        controller.configureEntry(entryGate, waiting: waitsForEntry)
        if mount { controller.mount = true }
        #if DEBUG
        controller.measurement = context.environment.focusHeroLayoutMeasurement
        if case .row(let id) = kind { controller.measurement?.onShelfUpdate?(id) }
        #endif
        if stagesPosterPrefetch != (controller.posterShelf != nil) {
            controller.posterShelf = stagesPosterPrefetch ? makeShelf(in: context.environment) : nil
        }
        controller.host.rootView = hostedContent(environment: context.environment, shelf: controller.posterShelf)
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.unbind()
    }

    private func makeShelf(in environment: EnvironmentValues) -> StagedPosterShelf {
        guard environment.plozzPrefersFlatCompositing, case let .row(id) = kind else { return StagedPosterShelf() }
        return StagedPosterShelf(isDistant: { [weak motion] in
            guard let motion, let position = motion.position,
                  let index = position.rowIDs.firstIndex(of: id) else { return false }
            let current = position.pinnedID.flatMap { position.rowIDs.firstIndex(of: $0) } ?? 0
            return (index < current || index > current + 1)
                && !motion.navigationActivity.isIdle(for: HomeNavigationActivity.settleInterval)
        }, waitForUpgrade: { [weak motion] in
            try await motion?.navigationActivity.waitUntilSettled(includeInitialDelay: false)
        })
    }

    private func hostedContent(environment source: EnvironmentValues, shelf: StagedPosterShelf?) -> AnyView {
        // Preserve public presentation/actions, not another hosting tree's
        // internal accessibility environment, which hides this tree's children.
        AnyView(content.transformEnvironment(\.self) { [isEnabled, kind] target in
            target.copyHostedPresentation(from: source, isEnabled: isEnabled)
            if case .row = kind { target.plozzViewportFadesSidebar = source.combinesShowcaseFades }
            target.plozzStagedPosterShelf = shelf
            #if DEBUG
            target.focusHeroLayoutMeasurement = source.focusHeroLayoutMeasurement
            #endif
        })
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: Controller, context: Context) -> CGSize? {
        let size = CGSize(width: proposal.width ?? FocusHeroLayout.screenWidth,
                          height: proposal.height ?? FocusHeroLayout.screenHeight)
        #if DEBUG
        if let measurement = context.environment.focusHeroLayoutMeasurement {
            let surface: FocusHeroLayoutMeasurement.Surface
            switch kind {
            case .column: surface = .column
            case .mask: surface = .mask
            case .row: surface = .row
            }
            return measurement.measure(surface: surface, proposal: size) {
                kind == .mask ? size : uiViewController.host.sizeThatFits(in: size)
            }
        }
        #endif
        return kind == .mask ? size : uiViewController.host.sizeThatFits(in: size)
    }

    final class Controller: UIViewController, FocusHeroShelfOwner {
        let host: UIHostingController<AnyView>
        private var hostedView: UIView { host.view }
        private let motion: FocusHeroRowMotion
        private let kind: Kind
        var shelfMotion: FocusHeroRowMotion { motion }
        var shelfID: String? {
            if case .row(let id) = kind { return id }
            return nil
        }
        private let maskView = FocusHeroRowMask()
        var sidebarInset: CGFloat = 0 {
            didSet { if oldValue != sidebarInset { viewIfLoaded?.setNeedsLayout() } }
        }
        private let columnContainer = UIView()
        private var rowEntryGuides: [RowEntryGuide] = []
        var entrySourceRowIDs: Set<String> = [] {
            didSet {
                if oldValue != entrySourceRowIDs { viewIfLoaded?.setNeedsLayout() }
            }
        }
        private weak var entryGate: FeaturedRowEntryGate?
        private var waitsForEntry = false
        var onVerticalEntry: (() -> Void)?

        override var parentFocusEnvironment: (any UIFocusEnvironment)? {
            if onVerticalEntry != nil, let viewport = motion.position?.viewport { return viewport }
            if usesLegacyViewportFocus, let stage = parent?.parent as? HeroShowcaseStage.Controller { return stage }
            return super.parentFocusEnvironment
        }

        private let usesLegacyViewportFocus: Bool

        func configureEntry(_ gate: FeaturedRowEntryGate?, waiting: Bool) {
            if entryGate !== gate, isViewLoaded {
                entryGate?.update(hostedView, waitsForEntry: false)
            }
            // The initial scan can run while this shelf is disabled. Revisit
            // its edges when it becomes eligible, even if its size is unchanged.
            if waitsForEntry != waiting { viewIfLoaded?.setNeedsLayout() }
            entryGate = gate
            waitsForEntry = waiting
            if isViewLoaded { gate?.update(hostedView, waitsForEntry: waiting) }
        }

        override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in: context, with: coordinator)
            posterShelf?.record(context.focusHeading, from: context.previouslyFocusedItem,
                               to: context.nextFocusedItem, in: view)
            guard case .row = kind, let target = context.nextFocusedItem else { return }
            if let button = target as? UIView {
                guard button.isDescendant(of: view) else { return }
            } else if !view.contains(target) { return }
            entryGate?.didEnter()
            if context.focusHeading == .up || context.focusHeading == .down || context.focusHeading.isEmpty {
                onVerticalEntry?()
            }
        }

        var posterShelf: StagedPosterShelf?
        var mount = true {
            didSet {
                guard mount, !oldValue, isViewLoaded else { return }
                view.addSubview(hostedView)
                view.setNeedsLayout()
            }
        }
        #if DEBUG
        weak var measurement: FocusHeroLayoutMeasurement?
        #endif

        init(content: AnyView, motion: FocusHeroRowMotion, kind: Kind, columnFit: FocusHeroColumnFit?,
             prefersFlatCompositing: Bool = false) {
            host = UIHostingController(rootView: content)
            host.safeAreaRegions = []
            self.motion = motion
            self.kind = kind
            usesLegacyViewportFocus = kind == .mask && prefersFlatCompositing
            super.init(nibName: nil, bundle: nil)
            if kind == .column { motion.configureColumnFit(columnFit) }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func loadView() {
            view = UIView()
            view.backgroundColor = .clear
            hostedView.backgroundColor = .clear
            addChild(host)
            if kind == .column {
                view.addSubview(columnContainer)
                columnContainer.addSubview(hostedView)
            } else if mount {
                view.addSubview(hostedView)
            }
            host.didMove(toParent: self)
            switch kind {
            case .column:
                motion.column = columnContainer
                motion.columnContent = hostedView
            case .row(let id):
                entryGate?.update(hostedView, waitsForEntry: waitsForEntry)
                motion.bindRow(id, view: hostedView, owner: self)
                // Attach to UIKit's row container; the SwiftUI host can omit its own guides from focus search.
                rowEntryGuides = [RowEntryGuide(in: view), RowEntryGuide(in: view)]
                return
            case .mask:
                hostedView.layer.mask = maskView.layer
                motion.mask = maskView
            }
            UIView.performWithoutAnimation { motion.applyTargets() }
        }

        func unbind() {
            NotificationCenter.default.removeObserver(self)
            rowEntryGuides.forEach { $0.update(target: nil, frame: .zero) }
            if case .row(let id) = kind {
                motion.unbindRow(id, view: hostedView)
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if case .row = kind { updateRowEntryGuides() }
            guard kind == .mask else { return }
            NotificationCenter.default.removeObserver(self)
            NotificationCenter.default.addObserver(
                self, selector: #selector(focusDidChange),
                name: UIFocusSystem.didUpdateNotification, object: nil
            )
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            NotificationCenter.default.removeObserver(self)
            rowEntryGuides.forEach { $0.update(target: nil, frame: .zero) }
        }

        @objc private func focusDidChange(_ notification: Notification) {
            let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
            let heading = context?.focusHeading
            motion.updateEntries(
                from: context?.nextFocusedItem ?? UIFocusSystem.focusSystem(for: view)?.focusedItem,
                previous: context?.previouslyFocusedItem,
                vertical: heading == .up || heading == .down
            )
        }

        func updateEntry(from rowID: String?, vertical: Bool) {
            guard let rowID, entrySourceRowIDs.contains(rowID) else {
                rowEntryGuides.forEach { $0.update(target: nil, frame: .zero) }
                return
            }
            if vertical {
                view.setNeedsLayout()
            } else {
                scanGutters()
            }
        }

        private func updateRowEntryGuides() {
            let item = UIFocusSystem.focusSystem(for: view)?.focusedItem
            updateEntry(from: motion.sourceRow(of: item), vertical: false)
        }

        // Extend only the empty gutters to their edge cards. A row-wide section
        // can choose its first/remembered card instead of the nearest one.
        private func scanGutters() {
            let content = hostedView
            guard rowEntryGuides.count == 2, let window = content.window else {
                rowEntryGuides.forEach { $0.update(target: nil, frame: .zero) }
                return
            }
            let screen = content.convert(window.bounds, from: window)
            let query = CGRect(
                x: max(content.bounds.minX, screen.minX), y: content.bounds.minY,
                width: max(0, min(content.bounds.maxX, screen.maxX) - max(content.bounds.minX, screen.minX)),
                height: content.bounds.height
            )
            var containers: [any UIFocusItemContainer] = [content]
            var seen = Set<ObjectIdentifier>()
            var first: (item: any UIFocusItem, frame: CGRect)?
            var last: (item: any UIFocusItem, frame: CGRect)?
            #if DEBUG
            defer {
                if case .row(let id) = kind { measurement?.onFocusScan?(id, seen.count) }
            }
            #endif
            while let container = containers.popLast() {
                guard seen.insert(ObjectIdentifier(container)).inserted else { continue }
                let area = container.coordinateSpace.convert(query, from: content)
                for item in container.focusItems(in: area) {
                    // The poster button is the focus destination, not the
                    // image, badge and overlay hierarchy UIKit lifts inside it.
                    let frame: CGRect
                    if let button = item as? UIButton, button.canBecomeFocused,
                       button.window === window, button.isDescendant(of: content) {
                        frame = button.convert(button.bounds, to: content)
                    } else {
                        if let children = item.focusItemContainer { containers.append(children) }
                        if let child = item as? UIView { containers.append(child) }
                        guard !(item is UIScrollView),
                              let region = NativeFocusRegion.frame(of: item, in: content) else { continue }
                        frame = region
                    }
                    guard !frame.isEmpty, frame.intersects(query) else { continue }
                    if frame.minX < (first?.frame.minX ?? .infinity) { first = (item, frame) }
                    if frame.maxX > (last?.frame.maxX ?? -.infinity) { last = (item, frame) }
                }
            }
            rowEntryGuides[0].update(target: first?.item, frame: first.map {
                content.convert(CGRect(x: query.minX, y: $0.frame.minY,
                       width: max(0, $0.frame.minX - query.minX), height: $0.frame.height), to: view)
            } ?? .zero)
            rowEntryGuides[1].update(target: last?.item, frame: last.map {
                content.convert(CGRect(x: $0.frame.maxX, y: $0.frame.minY,
                       width: max(0, query.maxX - $0.frame.maxX), height: $0.frame.height), to: view)
            } ?? .zero)
        }

        private final class RowEntryGuide {
            private let guide = UIFocusGuide()
            private let x: NSLayoutConstraint
            private let y: NSLayoutConstraint
            private let width: NSLayoutConstraint
            private let height: NSLayoutConstraint

            init(in view: UIView) {
                view.addLayoutGuide(guide)
                x = guide.leftAnchor.constraint(equalTo: view.leftAnchor)
                y = guide.topAnchor.constraint(equalTo: view.topAnchor)
                width = guide.widthAnchor.constraint(equalToConstant: 0)
                height = guide.heightAnchor.constraint(equalToConstant: 0)
                NSLayoutConstraint.activate([x, y, width, height])
                guide.isEnabled = false
            }

            func update(target: (any UIFocusItem)?, frame: CGRect) {
                guard let target, frame.width > 1, frame.height > 1 else {
                    if guide.isEnabled {
                        guide.isEnabled = false
                        guide.preferredFocusEnvironments = []
                    }
                    return
                }
                if guide.preferredFocusEnvironments.first !== target {
                    guide.preferredFocusEnvironments = [target]
                }
                if !guide.isEnabled { guide.isEnabled = true }
                if x.constant != frame.minX { x.constant = frame.minX }
                if y.constant != frame.minY { y.constant = frame.minY }
                if width.constant != frame.width { width.constant = frame.width }
                if height.constant != frame.height { height.constant = frame.height }
            }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            if kind == .column {
                if columnContainer.bounds.size != view.bounds.size { columnContainer.bounds.size = view.bounds.size }
                let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
                if columnContainer.center != center { columnContainer.center = center }
            }
            if hostedView.bounds.size != view.bounds.size { hostedView.bounds.size = view.bounds.size }
            let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            if hostedView.center != center { hostedView.center = center }
            if kind == .column { motion.applyColumnFit() }
            if kind == .mask { maskView.fit(to: view.bounds, sidebarInset: sidebarInset) }
            if case .row = kind { updateRowEntryGuides() }
        }
    }
}

/// A single alpha ramp reveals the actual backdrop, not a page-colored overlay.
private final class FocusHeroRowMask: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    private var sidebarInset: CGFloat = 0

    func fit(to viewport: CGRect, sidebarInset: CGFloat) {
        let size = CGSize(width: viewport.width + FocusHeroLayout.maskHorizontalOverhang * 2,
                          height: FocusHeroLayout.screenHeight + FocusHeroLayout.fadeBand)
        guard bounds.size != size || self.sidebarInset != sidebarInset else { return }
        self.sidebarInset = sidebarInset
        UIView.performWithoutAnimation {
            isOpaque = false
            bounds.size = size
            center = CGPoint(x: viewport.midX, y: size.height / 2)
            let gradient = layer as! CAGradientLayer
            if sidebarInset > 0 {
                let image = combinedMask(inset: sidebarInset)
                gradient.colors = nil
                gradient.contentsScale = 1
                gradient.contents = image.cgImage
                gradient.contentsCenter = CGRect(x: 1 - 1 / image.size.width, y: 1 - 1 / image.size.height,
                                                 width: 1 / image.size.width, height: 1 / image.size.height)
                return
            }
            gradient.contents = nil
            gradient.colors = [UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor]
            gradient.locations = [0, NSNumber(value: Double(FocusHeroLayout.fadeBand / size.height)), 1]
        }
    }

    // Bake both stationary edge ramps once, stretching only the solid last
    // pixel. The viewport and mask each overhang the leading safe area.
    private func combinedMask(inset: CGFloat) -> UIImage {
        let origin = FocusHeroLayout.maskHorizontalOverhang * 2
        let ramp = PinnedSidebarFeather.ramp(start: inset)
        let size = CGSize(width: ceil(origin + ramp.upperBound) + 1, height: FocusHeroLayout.fadeBand + 1)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            for x in 0..<Int(size.width) {
                let t = (CGFloat(x) + 0.5 - origin - ramp.lowerBound) / (ramp.upperBound - ramp.lowerBound)
                context.setFillColor(gray: 0, alpha: 0.1 + 0.9 * PinnedSidebarFeather.opacity(at: min(1, max(0, t))))
                context.fill(CGRect(x: CGFloat(x), y: 0, width: 1, height: size.height))
            }
            context.setBlendMode(.destinationIn)
            for y in 0..<Int(FocusHeroLayout.fadeBand) {
                context.setFillColor(gray: 0, alpha: (CGFloat(y) + 0.5) / FocusHeroLayout.fadeBand)
                context.fill(CGRect(x: 0, y: CGFloat(y), width: size.width, height: 1))
            }
        }
    }
}

#endif
