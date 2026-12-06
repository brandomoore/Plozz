#if canImport(UIKit)
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit

@MainActor
protocol UIKitGuideRowCellDelegate: AnyObject {
    func rowCellDidScrollTimeline(_ cell: UIKitGuideRowCell, to offset: CGFloat, isUserDragging: Bool)
}

/// Pure UIKit EPG row cell shared across tvOS and iOS.
/// Recycles its station button, timeline scroll view, and pooled programme tiles in place —
/// zero `UIHostingController` creation, zero SwiftUI AttributeGraph teardown on scroll.
@MainActor
final class UIKitGuideRowCell: UICollectionViewCell, UIScrollViewDelegate {
    static let reuseIdentifier = "uikit-guide-row"

    weak var delegate: UIKitGuideRowCellDelegate?

    private(set) var rowID: LiveTVGuideRowID?
    private var snapshot: UIKitGuideRowSnapshot?
    private var metrics: UIKitGuideMetrics?
    private var environment: UIKitGuideEnvironment?
    private var actions: UIKitGuideActions?

    private let sectionLabel = UILabel()
    private let stationButton = UIKitGuideStationButton(type: .custom)
    private let fullRowGapButton = UIKitGuideTileButton(type: .custom)
    private let timelineMaskContainer = UIView()
    private let timelineScrollView = UIScrollView()
    private let horizontalFade = UIKitEdgeFadeMask()

    private var tilesBySlotID: [String: UIKitGuideTileButton] = [:]
    private var slotByID: [String: LiveTVGuideSlot] = [:]
    private var orderedSlots: [LiveTVGuideSlot] = []
    private weak var leadingContinuation: UIKitGuideTileButton?
    private var unusedTilePool: [UIKitGuideTileButton] = []
    private var builtTimelinePage = Int.min
    private var builtAtLeadingEdge = true
    private var builtUsesNativeNavigation = false
    private var currentTimelineOffset: CGFloat = 0
    private var isSyncingTimeline = false
    private var isUserDraggingTimeline = false

    override var canBecomeFocused: Bool { false }

    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        layoutAttributes
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        preservesSuperviewLayoutMargins = false
        insetsLayoutMarginsFromSafeArea = false
        layoutMargins = .zero
        contentView.preservesSuperviewLayoutMargins = false
        contentView.layoutMargins = .zero

        sectionLabel.numberOfLines = 1
        sectionLabel.adjustsFontSizeToFitWidth = true
        sectionLabel.minimumScaleFactor = 0.8
        sectionLabel.accessibilityTraits = .header
        sectionLabel.isHidden = true
        contentView.addSubview(sectionLabel)

        contentView.addSubview(stationButton)

        fullRowGapButton.isHidden = true
        contentView.addSubview(fullRowGapButton)

        timelineMaskContainer.backgroundColor = .clear
        timelineMaskContainer.clipsToBounds = true
        timelineMaskContainer.layer.mask = horizontalFade.layer
        contentView.addSubview(timelineMaskContainer)

        timelineScrollView.backgroundColor = .clear
        timelineScrollView.showsHorizontalScrollIndicator = false
        timelineScrollView.showsVerticalScrollIndicator = false
        timelineScrollView.contentInsetAdjustmentBehavior = .never
        timelineScrollView.delegate = self
        #if os(tvOS)
        timelineScrollView.bounces = false
        timelineScrollView.clipsToBounds = true
        #else
        timelineScrollView.scrollsToTop = false
        timelineScrollView.bounces = true
        timelineScrollView.alwaysBounceHorizontal = false
        timelineScrollView.isDirectionalLockEnabled = true
        #endif
        timelineMaskContainer.addSubview(timelineScrollView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        rowID = nil
        snapshot = nil
        stationButton.prepareForReuse()
        builtTimelinePage = Int.min
        for tile in tilesBySlotID.values {
            tile.isHidden = true
            unusedTilePool.append(tile)
        }
        tilesBySlotID.removeAll(keepingCapacity: true)
        slotByID.removeAll(keepingCapacity: true)
        orderedSlots.removeAll(keepingCapacity: true)
        leadingContinuation = nil
        isUserDraggingTimeline = false
    }

    func configure(
        snapshot: UIKitGuideRowSnapshot,
        metrics: UIKitGuideMetrics,
        environment: UIKitGuideEnvironment,
        actions: UIKitGuideActions,
        timelineOffset: CGFloat,
        timelinePage: Int,
        atLeadingEdge: Bool
    ) {
        let sameRow = self.rowID == snapshot.rowID
        let previousSnapshot = self.snapshot
        let previousMetrics = self.metrics
        let previousEnvironment = self.environment

        self.rowID = snapshot.rowID
        self.snapshot = snapshot
        self.metrics = metrics
        self.environment = environment
        self.actions = actions
        self.currentTimelineOffset = timelineOffset

        // Fast path: only focus policy or touch selection changed on an already-configured row
        if sameRow,
           let previousSnapshot,
           previousMetrics == metrics,
           previousEnvironment == environment,
           builtTimelinePage == timelinePage,
           builtAtLeadingEdge == atLeadingEdge,
           builtUsesNativeNavigation == snapshot.focusPolicy.usesNativeNavigation,
           previousSnapshot.channel == snapshot.channel,
           previousSnapshot.showsSectionHeader == snapshot.showsSectionHeader,
           previousSnapshot.programs == snapshot.programs,
           previousSnapshot.favorite == snapshot.favorite,
           previousSnapshot.playing == snapshot.playing,
           previousSnapshot.gapState == snapshot.gapState,
           previousSnapshot.selectionAction == snapshot.selectionAction,
           previousSnapshot.selectionMarked == snapshot.selectionMarked,
           previousSnapshot.canHide == snapshot.canHide,
           previousSnapshot.canOfferReplay == snapshot.canOfferReplay,
           previousSnapshot.start == snapshot.start,
           previousSnapshot.span == snapshot.span,
           previousSnapshot.now == snapshot.now {
            if previousSnapshot.gatesFocus != snapshot.gatesFocus
                || previousSnapshot.returnTarget != snapshot.returnTarget
                || previousSnapshot.focusPolicy != snapshot.focusPolicy {
                stationButton.updateFocusGate(snapshot: snapshot, environment: environment)
                fullRowGapButton.updateFocusGate(snapshot: snapshot, environment: environment)
                for tile in tilesBySlotID.values {
                    tile.updateFocusGate(snapshot: snapshot, environment: environment)
                }
            }
            #if os(iOS)
            if previousSnapshot.selectedTarget != snapshot.selectedTarget {
                fullRowGapButton.updateTouchSelection(snapshot.selectedTarget == fullRowGapButton.target)
                for tile in tilesBySlotID.values {
                    tile.updateTouchSelection(snapshot.selectedTarget == tile.target)
                }
            }
            #endif
            return
        }

        // Section header
        if snapshot.showsSectionHeader {
            sectionLabel.isHidden = false
            sectionLabel.text = UIKitGuideLocalization.resolve(snapshot.section.title, locale: environment.locale)
            sectionLabel.font = .systemFont(ofSize: environment.scaledSectionFontSize, weight: .medium)
            sectionLabel.textColor = UIColor(environment.palette.secondaryText)
            sectionLabel.textAlignment = environment.isRTL ? .right : .left
        } else {
            sectionLabel.isHidden = true
        }

        // Station button
        stationButton.setBlockedByFutureScroll(!atLeadingEdge)
        stationButton.configure(
            snapshot: snapshot,
            metrics: metrics,
            environment: environment,
            actions: actions
        )

        // Timeline vs full-row gap
        if snapshot.programs.isEmpty {
            timelineMaskContainer.isHidden = true
            fullRowGapButton.isHidden = false
            let elapsedWidth = metrics.timelineWidth * snapshot.now.timeIntervalSince(snapshot.start) / metrics.viewportSeconds
            fullRowGapButton.configure(
                kind: .gap(slotID: nil, followsTimeline: true),
                target: .channelContent(snapshot.channel.id, slotID: nil, section: snapshot.section),
                elapsedWidth: elapsedWidth,
                timelineOffset: timelineOffset,
                snapshot: snapshot,
                metrics: metrics,
                environment: environment,
                actions: actions
            )
            for tile in tilesBySlotID.values {
                tile.isHidden = true
                unusedTilePool.append(tile)
            }
            tilesBySlotID.removeAll(keepingCapacity: true)
            slotByID.removeAll(keepingCapacity: true)
            orderedSlots.removeAll(keepingCapacity: true)
        } else {
            fullRowGapButton.isHidden = true
            timelineMaskContainer.isHidden = false
            if !sameRow {
                for tile in tilesBySlotID.values {
                    tile.isHidden = true
                    unusedTilePool.append(tile)
                }
                tilesBySlotID.removeAll(keepingCapacity: true)
                slotByID.removeAll(keepingCapacity: true)
            }
            rebuildVisibleSlots(
                snapshot: snapshot,
                metrics: metrics,
                environment: environment,
                actions: actions,
                timelineOffset: timelineOffset,
                timelinePage: timelinePage,
                atLeadingEdge: atLeadingEdge
            )
        }

        setNeedsLayout()
        layoutIfNeeded()
        let geometryChanged = previousMetrics != metrics || previousSnapshot?.span != snapshot.span
            || previousEnvironment?.isRTL != environment.isRTL
        // Preserve focus-driven scrolling unless its coordinate system changed.
        if !sameRow || geometryChanged || !containsFocusedTimelineTile {
            syncTimelineOffset(timelineOffset, timelinePage: timelinePage, atLeadingEdge: atLeadingEdge)
        }
    }

    var containsFocusedTimelineTile: Bool {
        #if os(tvOS)
        tilesBySlotID.values.contains { $0.isFocused }
        #else
        false
        #endif
    }

    func updateFocusPolicyInPlace(_ policy: LiveTVGuideRowFocusPolicy, gatesFocus: Bool, returnTarget: LiveTVGuideFocusTarget?) {
        guard let snapshot, let environment else { return }
        let updated = UIKitGuideRowSnapshot(
            rowID: snapshot.rowID,
            channel: snapshot.channel,
            section: snapshot.section,
            showsSectionHeader: snapshot.showsSectionHeader,
            programs: snapshot.programs,
            favorite: snapshot.favorite,
            playing: snapshot.playing,
            gapState: snapshot.gapState,
            selectionAction: snapshot.selectionAction,
            selectionMarked: snapshot.selectionMarked,
            canHide: snapshot.canHide,
            canOfferReplay: snapshot.canOfferReplay,
            gatesFocus: gatesFocus,
            returnTarget: returnTarget,
            focusPolicy: policy,
            selectedTarget: snapshot.selectedTarget,
            start: snapshot.start,
            span: snapshot.span,
            now: snapshot.now
        )
        self.snapshot = updated
        stationButton.updateFocusGate(snapshot: updated, environment: environment)
        fullRowGapButton.updateFocusGate(snapshot: updated, environment: environment)
        for tile in tilesBySlotID.values {
            tile.updateFocusGate(snapshot: updated, environment: environment)
        }
    }

    func updateTouchSelectionInPlace(_ selectedTarget: LiveTVGuideFocusTarget?) {
        #if os(iOS)
        fullRowGapButton.updateTouchSelection(selectedTarget == fullRowGapButton.target)
        for tile in tilesBySlotID.values {
            tile.updateTouchSelection(selectedTarget == tile.target)
        }
        #endif
    }

    /// Expands/updates the mounted slot window on the actively scrolling row without
    /// modifying `timelineScrollView.contentOffset` (preserving in-flight focus/momentum scroll).
    func updateTimelineWindow(timelinePage: Int, atLeadingEdge: Bool) {
        guard let snapshot, !snapshot.programs.isEmpty, let metrics, let environment, let actions else { return }
        stationButton.setBlockedByFutureScroll(!atLeadingEdge)
        guard builtTimelinePage != timelinePage || builtAtLeadingEdge != atLeadingEdge else { return }
        rebuildVisibleSlots(
            snapshot: snapshot,
            metrics: metrics,
            environment: environment,
            actions: actions,
            timelineOffset: currentTimelineOffset,
            timelinePage: timelinePage,
            atLeadingEdge: atLeadingEdge
        )
        layoutTimelineTiles()
    }

    /// Synchronizes horizontal offset directly in UIKit when another row or the controller scrolls.
    func syncTimelineOffset(_ offset: CGFloat, timelinePage: Int, atLeadingEdge: Bool) {
        currentTimelineOffset = offset
        guard let snapshot, let metrics, let environment else { return }

        if snapshot.programs.isEmpty {
            stationButton.setBlockedByFutureScroll(!atLeadingEdge)
            fullRowGapButton.updateTimelineOffset(offset)
            return
        }
        stationButton.setBlockedByFutureScroll(!atLeadingEdge)

        if builtTimelinePage != timelinePage || builtAtLeadingEdge != atLeadingEdge,
           let actions {
            rebuildVisibleSlots(
                snapshot: snapshot,
                metrics: metrics,
                environment: environment,
                actions: actions,
                timelineOffset: offset,
                timelinePage: timelinePage,
                atLeadingEdge: atLeadingEdge
            )
            layoutTimelineTiles()
        }

        let targetX = scrollOffsetX(for: offset, metrics: metrics, span: snapshot.span, isRTL: environment.isRTL)
        if abs(timelineScrollView.contentOffset.x - targetX) >= 0.5 {
            isSyncingTimeline = true
            timelineScrollView.setContentOffset(CGPoint(x: targetX, y: 0), animated: false)
            isSyncingTimeline = false
        }
        updateHorizontalFade(offset: offset, metrics: metrics, span: snapshot.span, isRTL: environment.isRTL)
    }

    /// Resolves the UIKit control matching a requested focus target on tvOS.
    func focusView(for target: LiveTVGuideFocusTarget) -> UIView? {
        if stationButton.target == target {
            return stationButton
        }
        if !fullRowGapButton.isHidden, fullRowGapButton.target == target {
            return fullRowGapButton
        }
        for tile in tilesBySlotID.values {
            if !tile.isHidden, tile.target == target {
                return tile
            }
        }
        return nil
    }

    #if os(tvOS)
    /// True when `tile` represents a programme/slot strictly after the current-time slot.
    func isFutureTile(_ tile: UIKitGuideTileButton) -> Bool {
        guard tile !== fullRowGapButton, let snapshot else { return false }
        guard let slotID = tilesBySlotID.first(where: { $0.value === tile })?.key,
              let slot = slotByID[slotID] else { return false }
        if slot.start > snapshot.now { return true }
        if let currentIndex = orderedSlots.firstIndex(where: { $0.start <= snapshot.now && snapshot.now < $0.end }),
           let tileIndex = orderedSlots.firstIndex(where: { $0.id == slotID }) {
            return tileIndex > currentIndex
        }
        return false
    }

    func slotID(for tile: UIKitGuideTileButton) -> String? {
        tilesBySlotID.first(where: { $0.value === tile })?.key
    }

    func adjacentSlot(from currentTile: UIKitGuideTileButton, delta: Int) -> LiveTVGuideSlot? {
        guard currentTile !== fullRowGapButton,
              let currentSlotID = slotID(for: currentTile),
              let currentIndex = orderedSlots.firstIndex(where: { $0.id == currentSlotID }) else { return nil }
        let nextIndex = currentIndex + delta
        guard orderedSlots.indices.contains(nextIndex) else { return nil }
        return orderedSlots[nextIndex]
    }

    func scrollTimelineToLeadingEdge() {
        guard let snapshot, let metrics, let environment else { return }
        let targetX = scrollOffsetX(for: 0, metrics: metrics, span: snapshot.span, isRTL: environment.isRTL)
        if environment.reduceMotion {
            currentTimelineOffset = 0
            isSyncingTimeline = true
            timelineScrollView.setContentOffset(CGPoint(x: targetX, y: 0), animated: false)
            isSyncingTimeline = false
            updateHorizontalFade(offset: 0, metrics: metrics, span: snapshot.span, isRTL: environment.isRTL)
            delegate?.rowCellDidScrollTimeline(self, to: 0, isUserDragging: false)
        } else {
            timelineScrollView.setContentOffset(CGPoint(x: targetX, y: 0), animated: true)
        }
    }

    /// True when `tile` itself is strictly wider than `timelineScrollView`'s viewport
    /// so its adjacent slot in `delta` direction can lie beyond tvOS's focus search reach.
    func isAdjacentSlotBeyondViewport(from tile: UIKitGuideTileButton, delta: Int) -> Bool {
        guard let metrics, tile !== fullRowGapButton else { return false }
        guard adjacentSlot(from: tile, delta: delta) != nil else { return false }
        return tile.bounds.width > metrics.timelineWidth
    }

    /// Fallback: steps one slot earlier (`delta == -1`) or later (`delta == +1`) from `currentTile`,
    /// mounting and revealing the target tile if UIKit's geometric search would otherwise
    /// skip slots or escape to the station column / sidebar.
    func stepTimelineTile(from currentTile: UIKitGuideTileButton, delta: Int) -> UIKitGuideTileButton? {
        guard let nextSlot = adjacentSlot(from: currentTile, delta: delta),
              let snapshot, let metrics, let environment, let actions else { return nil }

        let nextTile = mountTile(
            for: nextSlot,
            snapshot: snapshot,
            metrics: metrics,
            environment: environment,
            actions: actions,
            timelineOffset: currentTimelineOffset
        )
        layoutTile(nextTile, slot: nextSlot, snapshot: snapshot, metrics: metrics, isRTL: environment.isRTL)

        // Ensure the newly stepped tile (and its next neighbor) are comfortably inside the viewport.
        let startSeconds = nextSlot.start.timeIntervalSince(snapshot.start)
        let slotLeading = metrics.timelineX(for: startSeconds)
        let slotWidth = metrics.cellWidth(nextSlot)
        let slotTrailing = slotLeading + slotWidth
        let viewportW = metrics.timelineWidth
        let maxOffset = metrics.maximumTimelineOffset(span: snapshot.span)
        let margin = min(PrototypeLayout.horizontalFade * 2, viewportW * 0.15)

        var desiredOffset = currentTimelineOffset
        if delta < 0 {
            if slotLeading < currentTimelineOffset + margin {
                let centered = slotLeading + slotWidth * 0.5 - viewportW * 0.5
                desiredOffset = max(0, min(maxOffset, min(centered, slotLeading - margin)))
            }
        } else if delta > 0 {
            if slotTrailing > currentTimelineOffset + viewportW - margin {
                let centered = slotLeading + slotWidth * 0.5 - viewportW * 0.5
                desiredOffset = max(0, min(maxOffset, max(centered, slotTrailing - viewportW + margin)))
            }
        }
        if abs(desiredOffset - currentTimelineOffset) >= 0.5 {
            let targetX = scrollOffsetX(for: desiredOffset, metrics: metrics, span: snapshot.span, isRTL: environment.isRTL)
            if environment.reduceMotion {
                currentTimelineOffset = desiredOffset
                isSyncingTimeline = true
                timelineScrollView.setContentOffset(CGPoint(x: targetX, y: 0), animated: false)
                isSyncingTimeline = false
                updateHorizontalFade(offset: desiredOffset, metrics: metrics, span: snapshot.span, isRTL: environment.isRTL)
                delegate?.rowCellDidScrollTimeline(self, to: desiredOffset, isUserDragging: false)
            } else {
                timelineScrollView.setContentOffset(CGPoint(x: targetX, y: 0), animated: true)
            }
        }
        return nextTile
    }
    #endif

    private func mountTile(
        for slot: LiveTVGuideSlot,
        snapshot: UIKitGuideRowSnapshot,
        metrics: UIKitGuideMetrics,
        environment: UIKitGuideEnvironment,
        actions: UIKitGuideActions,
        timelineOffset: CGFloat
    ) -> UIKitGuideTileButton {
        let tile: UIKitGuideTileButton
        if let existing = tilesBySlotID[slot.id] {
            tile = existing
        } else if let reused = unusedTilePool.popLast() {
            tile = reused
            tilesBySlotID[slot.id] = tile
        } else {
            let created = UIKitGuideTileButton(type: .custom)
            timelineScrollView.addSubview(created)
            tile = created
            tilesBySlotID[slot.id] = tile
        }
        slotByID[slot.id] = slot
        tile.isHidden = false
        let elapsedWidth = metrics.timelineWidth * snapshot.now.timeIntervalSince(slot.start) / metrics.viewportSeconds
        if let program = slot.program {
            tile.configure(
                kind: .program(program),
                target: .program(channelID: snapshot.channel.id, programID: program.id, section: snapshot.section),
                continuesBeforeStart: slot.start == snapshot.start && program.start < slot.start,
                elapsedWidth: elapsedWidth,
                timelineOffset: timelineOffset,
                snapshot: snapshot,
                metrics: metrics,
                environment: environment,
                actions: actions
            )
        } else {
            tile.configure(
                kind: .gap(slotID: slot.id, followsTimeline: false),
                target: .channelContent(snapshot.channel.id, slotID: slot.id, section: snapshot.section),
                elapsedWidth: elapsedWidth,
                timelineOffset: timelineOffset,
                snapshot: snapshot,
                metrics: metrics,
                environment: environment,
                actions: actions
            )
        }
        return tile
    }

    private func rebuildVisibleSlots(
        snapshot: UIKitGuideRowSnapshot,
        metrics: UIKitGuideMetrics,
        environment: UIKitGuideEnvironment,
        actions: UIKitGuideActions,
        timelineOffset: CGFloat,
        timelinePage: Int,
        atLeadingEdge: Bool
    ) {
        let allSlots = LiveTVGuideTimeline.slots(
            programs: snapshot.programs,
            from: snapshot.start,
            to: snapshot.start.addingTimeInterval(snapshot.span)
        )
        orderedSlots = allSlots
        let windowStart = snapshot.start.addingTimeInterval(Double(timelinePage - 1) * metrics.viewportSeconds)
        var windowEnd = snapshot.start.addingTimeInterval(Double(timelinePage + 4) * metrics.viewportSeconds)
        #if os(tvOS)
        if atLeadingEdge, !snapshot.gatesFocus, !snapshot.focusPolicy.usesNativeNavigation {
            // Vertical browsing stays at Now: keep visible slots + one offscreen candidate for the first Right move.
            let visibleEnd = snapshot.start.addingTimeInterval(metrics.viewportSeconds)
            windowEnd = allSlots.first(where: { $0.start >= visibleEnd })?.end ?? visibleEnd
        }
        #endif

        var neededSlots: [LiveTVGuideSlot] = []
        var neededIDs = Set<String>()
        for slot in allSlots {
            let nearby = slot.end > windowStart && slot.start < windowEnd
            // Only force-mount the current-time slot when browsing near page 0; mounting a
            // distant slot[0] while scrolled deep into the future creates a focusable island
            // across unmounted slots.
            let current = timelinePage == 0 && slot.start <= snapshot.now && snapshot.now < slot.end
            if nearby || current {
                neededSlots.append(slot)
                neededIDs.insert(slot.id)
            }
        }

        builtTimelinePage = timelinePage
        builtAtLeadingEdge = atLeadingEdge
        builtUsesNativeNavigation = snapshot.focusPolicy.usesNativeNavigation

        // Preserve identity for overlapping slots and never recycle a currently focused tile.
        var removedIDs: [String] = []
        for (slotID, tile) in tilesBySlotID where !neededIDs.contains(slotID) {
            #if os(tvOS)
            if tile.isFocused, allSlots.contains(where: { $0.id == slotID }) { continue }
            #endif
            tile.isHidden = true
            unusedTilePool.append(tile)
            removedIDs.append(slotID)
        }
        for slotID in removedIDs {
            tilesBySlotID.removeValue(forKey: slotID)
            slotByID.removeValue(forKey: slotID)
        }

        leadingContinuation = nil
        for slot in neededSlots {
            let tile = mountTile(
                for: slot,
                snapshot: snapshot,
                metrics: metrics,
                environment: environment,
                actions: actions,
                timelineOffset: timelineOffset
            )
            if slot.start == snapshot.start, let program = slot.program, program.start < slot.start {
                leadingContinuation = tile
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let snapshot, let metrics, let environment, contentView.bounds.width > 0 else { return }
        let b = contentView.bounds
        let isRTL = environment.isRTL

        var rowTop: CGFloat = 0
        if snapshot.showsSectionHeader {
            sectionLabel.frame = CGRect(
                x: PrototypeLayout.rowInset,
                y: metrics.sectionHeaderTopPadding,
                width: max(0, b.width - PrototypeLayout.rowInset * 2),
                height: metrics.sectionHeaderHeight
            )
            rowTop = metrics.totalSectionHeight
        }

        let rowH = metrics.rowContentHeight
        let stationW = metrics.stationWidth
        let gap = PrototypeLayout.columnGap
        let timelineW = max(1, b.width - stationW - gap)

        let stationX = isRTL ? b.width - stationW : 0
        let timelineX = isRTL ? 0 : stationW + gap

        stationButton.frame = CGRect(x: stationX, y: rowTop, width: stationW, height: rowH)

        if snapshot.programs.isEmpty {
            fullRowGapButton.frame = CGRect(x: timelineX, y: rowTop, width: timelineW, height: rowH)
        } else {
            timelineMaskContainer.frame = CGRect(x: timelineX, y: rowTop, width: timelineW, height: rowH)
            let contentW = max(timelineW, metrics.timelineContentWidth(span: snapshot.span))
            let contentSize = CGSize(width: contentW, height: rowH)
            if timelineScrollView.frame != timelineMaskContainer.bounds || timelineScrollView.contentSize != contentSize {
                // RTL measures Now from the far end. Resizing either dimension changes
                // its physical offset even when the logical programme time is unchanged.
                isSyncingTimeline = true
                timelineScrollView.frame = timelineMaskContainer.bounds
                timelineScrollView.contentSize = contentSize
                let limit = contentW - timelineW
                let logical = min(max(0, currentTimelineOffset), limit)
                timelineScrollView.contentOffset = CGPoint(x: isRTL ? limit - logical : logical, y: 0)
                isSyncingTimeline = false
            }
            layoutTimelineTiles()
            updateHorizontalFade(offset: currentTimelineOffset, metrics: metrics, span: snapshot.span, isRTL: isRTL)
        }
    }

    private func layoutTile(
        _ tile: UIKitGuideTileButton,
        slot: LiveTVGuideSlot,
        snapshot: UIKitGuideRowSnapshot,
        metrics: UIKitGuideMetrics,
        isRTL: Bool
    ) {
        let rowH = metrics.rowContentHeight
        let programH = metrics.programHeight
        let programY = PrototypeLayout.programInset
        let contentW = max(metrics.timelineWidth, metrics.timelineContentWidth(span: snapshot.span))
        let startSeconds = slot.start.timeIntervalSince(snapshot.start)
        let rawX = metrics.timelineX(for: startSeconds)
        let cellW = metrics.cellWidth(slot)
        let x = isRTL ? contentW - rawX - cellW : rawX
        let y = slot.program != nil ? programY : 0
        let h = slot.program != nil ? programH : rowH
        let targetFrame = CGRect(x: x, y: y, width: cellW, height: h)
        if tile.frame != targetFrame {
            tile.frame = targetFrame
        }
        tile.updateTitleViewport(timelineScrollView.bounds)
    }

    private func layoutTimelineTiles() {
        guard let snapshot, let metrics, let environment else { return }
        let isRTL = environment.isRTL
        for (slotID, tile) in tilesBySlotID {
            guard let slot = slotByID[slotID] else { continue }
            layoutTile(tile, slot: slot, snapshot: snapshot, metrics: metrics, isRTL: isRTL)
        }
    }

    private func scrollOffsetX(
        for logicalOffset: CGFloat, metrics: UIKitGuideMetrics, span: TimeInterval, isRTL: Bool
    ) -> CGFloat {
        let maxOffset = metrics.maximumTimelineOffset(span: span)
        let clamped = min(max(0, logicalOffset), maxOffset)
        return isRTL ? max(0, maxOffset - clamped) : clamped
    }

    private func logicalOffset(
        for scrollX: CGFloat, metrics: UIKitGuideMetrics, span: TimeInterval, isRTL: Bool
    ) -> CGFloat {
        let maxOffset = metrics.maximumTimelineOffset(span: span)
        let clampedX = min(max(0, scrollX), maxOffset)
        return isRTL ? max(0, maxOffset - clampedX) : clampedX
    }

    private func updateHorizontalFade(
        offset: CGFloat, metrics: UIKitGuideMetrics, span: TimeInterval, isRTL: Bool
    ) {
        let viewport = timelineScrollView.bounds
        for tile in tilesBySlotID.values {
            tile.updateTitleViewport(viewport)
        }
        let maxOffset = metrics.maximumTimelineOffset(span: span)
        let fade = PrototypeScrollFade(
            before: offset,
            after: maxOffset - offset,
            distance: PrototypeLayout.horizontalFade
        )
        horizontalFade.update(
            bounds: timelineMaskContainer.bounds,
            fadeSize: PrototypeLayout.horizontalFade,
            leadingStrength: leadingContinuation != nil && leadingContinuation?.isFocused != true
                && environment?.contrast != .increased && environment?.reduceTransparency == false
                ? max(0.82, fade.leading) : fade.leading,
            trailingStrength: fade.trailing,
            horizontal: true,
            isRTL: isRTL
        )
    }

    // MARK: - UIScrollViewDelegate (horizontal timeline scrolling)

    #if os(tvOS)
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        guard let leadingContinuation, let metrics, let snapshot, let environment,
              context.nextFocusedView === leadingContinuation || context.previouslyFocusedView === leadingContinuation else { return }
        updateHorizontalFade(offset: currentTimelineOffset, metrics: metrics, span: snapshot.span, isRTL: environment.isRTL)
    }
    #endif

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isUserDraggingTimeline = true
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { isUserDraggingTimeline = false }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        isUserDraggingTimeline = false
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isSyncingTimeline, let snapshot, let metrics, let environment else { return }
        let logical = logicalOffset(
            for: scrollView.contentOffset.x,
            metrics: metrics,
            span: snapshot.span,
            isRTL: environment.isRTL
        )
        guard abs(logical - currentTimelineOffset) >= 0.5 else { return }
        currentTimelineOffset = logical
        updateHorizontalFade(offset: logical, metrics: metrics, span: snapshot.span, isRTL: environment.isRTL)
        delegate?.rowCellDidScrollTimeline(self, to: logical, isUserDragging: isUserDraggingTimeline)
    }
}
#endif
