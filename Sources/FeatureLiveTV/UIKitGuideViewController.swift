#if canImport(UIKit)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit

/// Unified pure-UIKit EPG controller shared across tvOS and iOS.
/// Owns the pinned time ruler, fixed-height virtualized `UICollectionView`, vertical & horizontal
/// edge fades, and synchronized horizontal timeline scrolling without hosting SwiftUI inside cells.
@MainActor
final class UIKitGuideViewController: UIViewController,
    UICollectionViewDataSource,
    UICollectionViewDelegate,
    UIKitGuideRowCellDelegate
{
    private let timeRulerView = UIKitGuideTimeRulerView()
    private let collectionContainer = UIView()
    private let verticalFade = UIKitEdgeFadeMask()
    private let guideLayout = PrototypeGuideCollectionLayout()
    private(set) lazy var collectionView: UICollectionView = {
        let view = UICollectionView(frame: .zero, collectionViewLayout: guideLayout)
        view.backgroundColor = .clear
        view.showsVerticalScrollIndicator = false
        view.showsHorizontalScrollIndicator = false
        view.allowsSelection = false
        view.contentInsetAdjustmentBehavior = .never
        #if os(tvOS)
        view.remembersLastFocusedIndexPath = false
        #else
        view.scrollsToTop = true
        view.alwaysBounceVertical = true
        #endif
        view.dataSource = self
        view.delegate = self
        view.register(UIKitGuideRowCell.self, forCellWithReuseIdentifier: UIKitGuideRowCell.reuseIdentifier)
        return view
    }()

    private var rowIDs: [LiveTVGuideRowID] = []
    private var indexByRowID: [LiveTVGuideRowID: Int] = [:]
    private var sectionStarts: [Int] = []
    private var mountedRowIDs = Set<LiveTVGuideRowID>()

    private var snapshotProvider: ((LiveTVGuideRowID) -> UIKitGuideRowSnapshot?)?
    private var environment: UIKitGuideEnvironment?
    private var actions: UIKitGuideActions?
    private var start = Date()
    private var now = Date()
    private var span: TimeInterval = PrototypeLayout.timelineSpanSeconds
    private var showsNowMarker = true
    private var isLoadingRuler = false
    private var lastReportedTopRow: LiveTVGuideRowID?
    private var lastReportedWidth: CGFloat = 0

    private(set) var timelineOffset: CGFloat = 0
    private var lastAppliedExternalTimelineOffset: CGFloat = 0
    private var timelinePage = 0
    private var timelineAtLeadingEdge = true
    private var timelineBlock = 0
    private var settleTask: Task<Void, Never>?
    private var scrollReportScheduled = false

    #if os(tvOS)
    private var requestedFocusTarget: LiveTVGuideFocusTarget?
    private var requestedDirectFocusView: UIView?
    private var returnTarget: LiveTVGuideFocusTarget?
    private var isRequestingLeadingExit = false
    private var leadingExitEnabled = false
    private var isOffsetFromNow = false
    private var currentActiveRowID: LiveTVGuideRowID?
    private var lastFocusChangeTimestamp: CFTimeInterval = 0
    private var pendingWideTileStep: (tile: UIKitGuideTileButton, cell: UIKitGuideRowCell, delta: Int)?
    var requestNativeFocus: (@MainActor (UIView) -> Bool)?
    #endif

    #if os(iOS)
    private var currentTouchSelectedTarget: LiveTVGuideFocusTarget?
    #endif

    private var metrics: UIKitGuideMetrics? {
        guard let environment else { return nil }
        let width = view.bounds.width > 0 ? view.bounds.width : lastReportedWidth
        guard width > 0 else { return nil }
        return UIKitGuideMetrics(width: width, environment: environment)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        view.addSubview(timeRulerView)

        collectionContainer.backgroundColor = .clear
        collectionContainer.clipsToBounds = true
        collectionContainer.layer.mask = verticalFade.layer
        view.addSubview(collectionContainer)

        collectionContainer.addSubview(collectionView)

        #if os(tvOS)
        collectionView.addGestureRecognizer(GuideHorizontalPressRecognizer(
            onHorizontal: { [weak self] in
                self?.actions?.horizontalNavigation()
            },
            leadingExit: { [weak self] type in
                guard let self, self.leadingExitEnabled, self.isLeadingColumnFocused, self.timelineAtLeadingEdge else {
                    return nil
                }
                let isRTL = self.environment?.isRTL ?? false
                let expected: UIPress.PressType = isRTL ? .rightArrow : .leftArrow
                guard type == expected else { return nil }
                return self.actions?.leadingExit
            }
        ))

        let menuPress = UITapGestureRecognizer(target: self, action: #selector(handleMenuPress))
        menuPress.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
        menuPress.delegate = self
        collectionView.addGestureRecognizer(menuPress)
        #endif
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = view.bounds
        guard b.width > 0, b.height > 0, let environment else { return }

        let widthChanged = abs(b.width - lastReportedWidth) >= 0.5
        let previousWidth = lastReportedWidth
        lastReportedWidth = b.width
        let currentMetrics = UIKitGuideMetrics(width: b.width, environment: environment)

        var rulerH = environment.scaledRulerHeight
        #if os(tvOS)
        if timeRulerView.showsGroupHeading { rulerH += currentMetrics.sectionHeaderHeight }
        #endif
        let rulerGap = PrototypeLayout.rulerGap
        timeRulerView.frame = CGRect(x: 0, y: 0, width: b.width, height: rulerH)
        let collectionY = rulerH + rulerGap
        collectionContainer.frame = CGRect(
            x: 0, y: collectionY, width: b.width, height: max(0, b.height - collectionY)
        )
        collectionView.frame = collectionContainer.bounds

        #if os(tvOS)
        let topInset = PrototypeLayout.smallGap
        #else
        let topInset = PrototypeLayout.sectionLabelGap
        #endif
        guideLayout.update(
            rowCount: rowIDs.count,
            rowHeight: currentMetrics.totalRowHeight,
            sectionHeight: currentMetrics.totalSectionHeight,
            sectionStarts: sectionStarts,
            topInset: topInset
        )

        if widthChanged {
            if previousWidth > 0 {
                let oldMetrics = UIKitGuideMetrics(width: previousWidth, environment: environment)
                let oldPxPerSec = oldMetrics.timelineX(for: 1)
                let seconds = oldPxPerSec > 0 ? timelineOffset / oldPxPerSec : 0
                let adjusted = min(
                    currentMetrics.maximumTimelineOffset(span: span),
                    max(0, currentMetrics.timelineX(for: seconds.isFinite ? seconds : 0))
                )
                timelineOffset = adjusted
                updateTimelineBuckets(metrics: currentMetrics)
            }
            timeRulerView.configure(
                start: start,
                now: now,
                span: span,
                section: currentTopSection,
                showsNowMarker: showsNowMarker && !isLoadingRuler,
                metrics: currentMetrics,
                environment: environment
            )
            timeRulerView.setTimelineOffset(timelineOffset)
            reconfigureVisibleCells(metrics: currentMetrics)
        }

        updateVerticalFade()
    }

    func update(
        rows: [LiveTVGuideRowID],
        start: Date,
        now: Date,
        span: TimeInterval,
        showsNowMarker: Bool,
        isLoadingRuler: Bool,
        isOffsetFromNow: Bool,
        returnTarget: LiveTVGuideFocusTarget?,
        externalTimelineOffset: CGFloat,
        environment: UIKitGuideEnvironment,
        actions: UIKitGuideActions,
        snapshotProvider: @escaping (LiveTVGuideRowID) -> UIKitGuideRowSnapshot?
    ) {
        let previousEnvironment = self.environment
        let previousStart = self.start
        let previousSpan = self.span

        self.environment = environment
        self.actions = actions
        self.snapshotProvider = snapshotProvider
        self.start = start
        self.now = now
        self.span = span
        self.showsNowMarker = showsNowMarker
        self.isLoadingRuler = isLoadingRuler

        #if os(tvOS)
        self.isOffsetFromNow = isOffsetFromNow
        self.returnTarget = returnTarget
        self.leadingExitEnabled = actions.leadingExit != nil
        timeRulerView.canRevealCategories = leadingExitEnabled && !isOffsetFromNow && timelineAtLeadingEdge
        if !leadingExitEnabled { isRequestingLeadingExit = false }
        #endif

        let semantic: UISemanticContentAttribute = environment.isRTL ? .forceRightToLeft : .forceLeftToRight
        if view.semanticContentAttribute != semantic {
            view.semanticContentAttribute = semantic
            collectionView.semanticContentAttribute = semantic
        }

        collectionView.isUserInteractionEnabled = environment.isEnabled

        let externalOffsetChanged = abs(externalTimelineOffset - lastAppliedExternalTimelineOffset) >= 1
        if externalOffsetChanged || previousStart != start {
            lastAppliedExternalTimelineOffset = externalTimelineOffset
            if abs(timelineOffset - externalTimelineOffset) >= 1, (previousStart != start || settleTask == nil) {
                timelineOffset = max(0, externalTimelineOffset)
            }
        }

        let rowsChanged = rowIDs != rows
        if rowsChanged {
            rowIDs = rows
            sectionStarts = rowIDs.indices.filter {
                $0 > 0 && rowIDs[$0].section != rowIDs[$0 - 1].section
            }
            #if os(tvOS)
            let grouped = !sectionStarts.isEmpty
            if timeRulerView.showsGroupHeading != grouped {
                timeRulerView.showsGroupHeading = grouped
                view.setNeedsLayout()
            }
            #endif
            indexByRowID = Dictionary(uniqueKeysWithValues: rowIDs.enumerated().map { ($0.element, $0.offset) })
        }

        let currentMetrics = metrics
        if let currentMetrics {
            #if os(tvOS)
            let topInset = PrototypeLayout.smallGap
            #else
            let topInset = PrototypeLayout.sectionLabelGap
            #endif
            guideLayout.update(
                rowCount: rowIDs.count,
                rowHeight: currentMetrics.totalRowHeight,
                sectionHeight: currentMetrics.totalSectionHeight,
                sectionStarts: sectionStarts,
                topInset: topInset
            )
            updateTimelineBuckets(metrics: currentMetrics)
            timeRulerView.configure(
                start: start,
                now: now,
                span: span,
                section: currentTopSection,
                showsNowMarker: showsNowMarker && !isLoadingRuler,
                metrics: currentMetrics,
                environment: environment
            )
            timeRulerView.setTimelineOffset(timelineOffset)
        }

        if rowsChanged {
            collectionView.reloadData()
        } else if let currentMetrics {
            let hardSync = previousStart != start || previousEnvironment?.direction != environment.direction
            reconfigureVisibleCells(metrics: currentMetrics)
            if hardSync {
                syncAllVisibleCellsTimeline(metrics: currentMetrics, skipFocusedRow: false)
            } else if previousSpan != span {
                syncAllVisibleCellsTimeline(metrics: currentMetrics, skipFocusedRow: true)
            }
        }

        if previousEnvironment?.scaledRulerHeight != environment.scaledRulerHeight
            || previousEnvironment?.scaledSectionFontSize != environment.scaledSectionFontSize {
            view.setNeedsLayout()
        }

        updateVerticalFade()
        scheduleTopRowReport()
    }

    func teardown() {
        settleTask?.cancel()
        settleTask = nil
        collectionView.delegate = nil
        collectionView.dataSource = nil
        snapshotProvider = nil
        actions = nil
    }

    // MARK: - Imperative Commands (from UIKitGuideControllerHandle)

    func scrollTo(_ row: LiveTVGuideRowID, anchor: UnitPoint) {
        guard let index = indexByRowID[row] else { return }
        collectionView.layoutIfNeeded()
        collectionView.scrollToItem(
            at: IndexPath(item: index, section: 0),
            at: anchor == .top ? .top : .centeredVertically,
            animated: false
        )
        collectionView.layoutIfNeeded()
        updateVerticalFade()
        scheduleTopRowReport()
    }

    func isRowMounted(_ row: LiveTVGuideRowID) -> Bool {
        mountedRowIDs.contains(row)
    }

    func applyExternalTimelineOffset(_ offset: CGFloat, animated: Bool) {
        guard let currentMetrics = metrics else {
            let clamped = max(0, offset)
            timelineOffset = clamped
            lastAppliedExternalTimelineOffset = clamped
            return
        }
        let clamped = min(max(0, offset), currentMetrics.maximumTimelineOffset(span: span))
        lastAppliedExternalTimelineOffset = clamped
        guard abs(timelineOffset - clamped) >= 0.5 else { return }
        settleTask?.cancel()
        settleTask = nil
        timelineOffset = clamped
        updateTimelineBuckets(metrics: currentMetrics)
        timeRulerView.setTimelineOffset(clamped)
        syncAllVisibleCellsTimeline(metrics: currentMetrics)
    }

    func requestFocus(_ target: LiveTVGuideFocusTarget) {
        #if os(tvOS)
        guard environment?.isEnabled == true else { return }
        requestedFocusTarget = target
        if let index = indexByRowID[target.rowID] {
            let path = IndexPath(item: index, section: 0)
            if collectionView.cellForItem(at: path) == nil {
                collectionView.layoutIfNeeded()
                collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
                collectionView.layoutIfNeeded()
            }
        }
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
        if let targetView = resolveFocusView(for: target) {
            if let requestNativeFocus, requestNativeFocus(targetView) {
                return
            }
            if let focusSystem = UIFocusSystem.focusSystem(for: view) {
                let root: any UIFocusEnvironment = view.window?.rootViewController ?? self
                focusSystem.requestFocusUpdate(to: root)
                focusSystem.updateFocusIfNeeded()
                if focusSystem.focusedItem !== targetView {
                    focusSystem.requestFocusUpdate(to: targetView)
                    focusSystem.updateFocusIfNeeded()
                }
            }
        }
        #else
        currentTouchSelectedTarget = target
        for case let cell as UIKitGuideRowCell in collectionView.visibleCells {
            cell.updateTouchSelectionInPlace(target)
        }
        #endif
    }

    // MARK: - tvOS Focus & Leading-Edge Exit

    #if os(tvOS)
    override var preferredFocusEnvironments: [any UIFocusEnvironment] {
        guard environment?.isEnabled == true else { return [] }
        if let direct = requestedDirectFocusView, direct.canBecomeFocused {
            return [direct]
        }
        if let requested = requestedFocusTarget, let view = resolveFocusView(for: requested), view.canBecomeFocused {
            return [view]
        }
        if let fallback = returnTarget, let view = resolveFocusView(for: fallback), view.canBecomeFocused {
            return [view]
        }
        return [collectionView]
    }

    private func resolveFocusView(for target: LiveTVGuideFocusTarget) -> UIView? {
        guard let index = indexByRowID[target.rowID],
              let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0)) as? UIKitGuideRowCell else {
            return nil
        }
        return cell.focusView(for: target)
    }

    private func focusSpecificView(_ targetView: UIView) {
        guard environment?.isEnabled == true, targetView.canBecomeFocused else { return }
        requestedDirectFocusView = targetView
        defer { requestedDirectFocusView = nil }
        if let focusSystem = UIFocusSystem.focusSystem(for: view) {
            focusSystem.requestFocusUpdate(to: self)
            focusSystem.updateFocusIfNeeded()
            if focusSystem.focusedItem === targetView { return }
        }
        _ = requestNativeFocus?(targetView)
    }

    private func enclosingRowCell(of view: UIView) -> UIKitGuideRowCell? {
        var current: UIView? = view
        while let node = current {
            if let cell = node as? UIKitGuideRowCell { return cell }
            current = node.superview
        }
        return nil
    }

    private func isItemInsideCollectionView(_ item: (any UIFocusItem)?) -> Bool {
        if let view = item as? UIView {
            return view.isDescendant(of: collectionView)
        }
        return NativeFocusRegion.contains(item, in: collectionView)
    }

    private var isLeadingColumnFocused: Bool {
        guard let focusedItem = UIFocusSystem.focusSystem(for: collectionView)?.focusedItem else { return false }
        return focusedItem is UIKitGuideStationButton
    }

    private var isFocusedOnFuture: Bool {
        if isOffsetFromNow || timelineOffset > 1 { return true }
        guard let tile = UIFocusSystem.focusSystem(for: collectionView)?.focusedItem as? UIKitGuideTileButton,
              let cell = enclosingRowCell(of: tile) else { return false }
        return cell.isFutureTile(tile)
    }

    @objc private func handleMenuPress() {
        if isFocusedOnFuture {
            actions?.goToNow()
        } else {
            actions?.onBackAtCurrentTime?()
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let isRTL = environment?.isRTL ?? false
        let horizontalDelta: Int? = presses.compactMap { press -> Int? in
            switch press.type {
            case .rightArrow: return isRTL ? -1 : +1
            case .leftArrow: return isRTL ? +1 : -1
            default: return nil
            }
        }.first
        if let delta = horizontalDelta,
           CACurrentMediaTime() - lastFocusChangeTimestamp >= 0.05,
           let tile = UIFocusSystem.focusSystem(for: collectionView)?.focusedItem as? UIKitGuideTileButton,
           let cell = enclosingRowCell(of: tile),
           cell.isAdjacentSlotBeyondViewport(from: tile, delta: delta) {
            pendingWideTileStep = (tile, cell, delta)
        } else {
            pendingWideTileStep = nil
        }

        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let pending = pendingWideTileStep
        pendingWideTileStep = nil
        super.pressesEnded(presses, with: event)

        guard let pending,
              UIFocusSystem.focusSystem(for: collectionView)?.focusedItem === pending.tile,
              let nextTile = pending.cell.stepTimelineTile(from: pending.tile, delta: pending.delta) else { return }
        focusSpecificView(nextTile)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        pendingWideTileStep = nil
        super.pressesCancelled(presses, with: event)
    }

    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        let isRTL = environment?.isRTL ?? false
        let leading: UIFocusHeading = isRTL ? .right : .left
        let trailing: UIFocusHeading = isRTL ? .left : .right

        if context.focusHeading == leading,
           let tile = context.previouslyFocusedItem as? UIKitGuideTileButton,
           let cell = enclosingRowCell(of: tile) {
            if let expectedSlot = cell.adjacentSlot(from: tile, delta: -1) {
                let nextIsExactNeighbor = (context.nextFocusedItem as? UIKitGuideTileButton)
                    .map { $0.isDescendant(of: cell) && cell.slotID(for: $0) == expectedSlot.id } ?? false
                if !nextIsExactNeighbor,
                   let earlierTile = cell.stepTimelineTile(from: tile, delta: -1) {
                    DispatchQueue.main.async { [weak self, weak earlierTile] in
                        guard let self, let earlierTile else { return }
                        self.focusSpecificView(earlierTile)
                    }
                    return false
                }
            } else if timelineOffset > 1 {
                cell.scrollTimelineToLeadingEdge()
                return false
            }
        } else if context.focusHeading == trailing,
                  let tile = context.previouslyFocusedItem as? UIKitGuideTileButton,
                  let cell = enclosingRowCell(of: tile) {
            if let expectedSlot = cell.adjacentSlot(from: tile, delta: +1) {
                let nextIsExactNeighbor = (context.nextFocusedItem as? UIKitGuideTileButton)
                    .map { $0.isDescendant(of: cell) && cell.slotID(for: $0) == expectedSlot.id } ?? false
                if !nextIsExactNeighbor,
                   let laterTile = cell.stepTimelineTile(from: tile, delta: +1) {
                    DispatchQueue.main.async { [weak self, weak laterTile] in
                        guard let self, let laterTile else { return }
                        self.focusSpecificView(laterTile)
                    }
                    return false
                }
            }
        }

        if context.focusHeading == leading,
           isItemInsideCollectionView(context.previouslyFocusedItem),
           !isItemInsideCollectionView(context.nextFocusedItem) {
            guard timelineAtLeadingEdge && !isOffsetFromNow else {
                // Never jump to the category menu (or back to Now) on Left while scrolled in the future.
                return false
            }
            if leadingExitEnabled {
                if !isRequestingLeadingExit {
                    isRequestingLeadingExit = true
                    DispatchQueue.main.async { [weak self] in
                        self?.actions?.leadingExit?()
                    }
                }
                return false
            }
        }
        return super.shouldUpdateFocus(in: context)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
        with coordinator: UIFocusAnimationCoordinator
    ) {
        lastFocusChangeTimestamp = CACurrentMediaTime()
        pendingWideTileStep = nil
        if let nextPath = context.nextFocusedIndexPath, rowIDs.indices.contains(nextPath.item) {
            let nextRow = rowIDs[nextPath.item]
            if requestedFocusTarget?.rowID == nextRow {
                requestedFocusTarget = nil
            }
            currentActiveRowID = nextRow
        }
        guard context.focusHeading == .left || context.focusHeading == .right,
              let previous = context.previouslyFocusedIndexPath,
              previous == context.nextFocusedIndexPath else { return }
        actions?.horizontalNavigation()
    }
    #endif

    // MARK: - UICollectionViewDataSource & Delegate

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        rowIDs.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: UIKitGuideRowCell.reuseIdentifier,
            for: indexPath
        ) as? UIKitGuideRowCell else {
            preconditionFailure("Expected UIKitGuideRowCell")
        }
        cell.delegate = self
        configure(cell, at: indexPath.item)
        return cell
    }

    func collectionView(
        _ collectionView: UICollectionView,
        willDisplay cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        guard rowIDs.indices.contains(indexPath.item) else { return }
        let id = rowIDs[indexPath.item]
        mountedRowIDs.insert(id)
        actions?.mountedRowsChanged(id, true)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        didEndDisplaying cell: UICollectionViewCell,
        forItemAt indexPath: IndexPath
    ) {
        guard let id = (cell as? UIKitGuideRowCell)?.rowID,
              !collectionView.visibleCells.contains(where: { $0 !== cell && ($0 as? UIKitGuideRowCell)?.rowID == id })
        else { return }
        mountedRowIDs.remove(id)
        actions?.mountedRowsChanged(id, false)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === collectionView else { return }
        updateVerticalFade()
        timeRulerView.updateSection(currentTopSection)
        scheduleTopRowReport()
    }

    // MARK: - UIKitGuideRowCellDelegate (Horizontal Sync)

    func rowCellDidScrollTimeline(_ cell: UIKitGuideRowCell, to offset: CGFloat, isUserDragging: Bool) {
        guard let currentMetrics = metrics else { return }
        let clamped = min(max(0, offset), currentMetrics.maximumTimelineOffset(span: span))
        guard abs(timelineOffset - clamped) >= 0.5 else { return }

        if isUserDragging {
            actions?.horizontalNavigation()
        }

        timelineOffset = clamped
        updateTimelineBuckets(metrics: currentMetrics)

        // Update the active row's mounted tile window without touching its contentOffset,
        // and sync the time ruler + all follower rows synchronously in UIKit at 60/120 fps.
        cell.updateTimelineWindow(timelinePage: timelinePage, atLeadingEdge: timelineAtLeadingEdge)
        timeRulerView.setTimelineOffset(clamped)
        for case let other as UIKitGuideRowCell in collectionView.visibleCells where other !== cell {
            other.syncTimelineOffset(clamped, timelinePage: timelinePage, atLeadingEdge: timelineAtLeadingEdge)
        }

        actions?.timelineMoved(clamped)
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            self.lastAppliedExternalTimelineOffset = self.timelineOffset
            self.settleTask = nil
            self.actions?.timelineSettled(self.timelineOffset)
        }
    }

    // MARK: - Helpers

    private func configure(_ cell: UIKitGuideRowCell, at index: Int) {
        guard rowIDs.indices.contains(index),
              let environment,
              let actions,
              let currentMetrics = metrics,
              let snapshot = snapshotProvider?(rowIDs[index]) else { return }
        cell.configure(
            snapshot: snapshot,
            metrics: currentMetrics,
            environment: environment,
            actions: actions,
            timelineOffset: timelineOffset,
            timelinePage: timelinePage,
            atLeadingEdge: timelineAtLeadingEdge
        )
    }

    private func reconfigureVisibleCells(metrics: UIKitGuideMetrics) {
        for case let cell as UIKitGuideRowCell in collectionView.visibleCells {
            guard let path = collectionView.indexPath(for: cell), rowIDs.indices.contains(path.item) else { continue }
            configure(cell, at: path.item)
        }
    }

    private func syncAllVisibleCellsTimeline(metrics: UIKitGuideMetrics, skipFocusedRow: Bool = false) {
        for case let cell as UIKitGuideRowCell in collectionView.visibleCells {
            if skipFocusedRow && cell.containsFocusedTimelineTile {
                cell.updateTimelineWindow(timelinePage: timelinePage, atLeadingEdge: timelineAtLeadingEdge)
                continue
            }
            cell.syncTimelineOffset(timelineOffset, timelinePage: timelinePage, atLeadingEdge: timelineAtLeadingEdge)
        }
    }

    private func updateTimelineBuckets(metrics: UIKitGuideMetrics) {
        timelineAtLeadingEdge = timelineOffset <= 0.5
        #if os(tvOS)
        timeRulerView.canRevealCategories = leadingExitEnabled && !isOffsetFromNow && timelineAtLeadingEdge
        #endif
        let pageW = metrics.timelineWidth
        timelinePage = pageW > 0 ? Int(max(0, timelineOffset) / pageW) : 0
        let seconds = pageW > 0 ? Double(max(0, timelineOffset) / pageW) * metrics.viewportSeconds : 0
        timelineBlock = Int(seconds / PrototypeLayout.timelineSpanSeconds)
    }

    private var currentTopSection: LiveTVGuideSection {
        let first = collectionView.indexPathsForVisibleItems.map(\.item).min()
        if let first, rowIDs.indices.contains(first) {
            return rowIDs[first].section
        }
        return rowIDs.first?.section ?? .channels
    }

    private func updateVerticalFade() {
        let bounds = collectionContainer.bounds
        guard bounds.height > 1 else { return }
        let before = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        let after = collectionView.contentSize.height
            - (collectionView.contentOffset.y + collectionView.bounds.height)
        let fade = PrototypeScrollFade(before: before, after: after, distance: PrototypeLayout.verticalFade)
        verticalFade.update(
            bounds: bounds,
            fadeSize: PrototypeLayout.verticalFade,
            leadingStrength: fade.leading,
            trailingStrength: fade.trailing,
            horizontal: false
        )
    }

    private func scheduleTopRowReport() {
        guard !scrollReportScheduled else { return }
        scrollReportScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scrollReportScheduled = false
            let first = self.collectionView.indexPathsForVisibleItems.map(\.item).min()
            let row = first.flatMap { self.rowIDs.indices.contains($0) ? self.rowIDs[$0] : nil }
            guard row != self.lastReportedTopRow else { return }
            self.lastReportedTopRow = row
            self.actions?.visibleTopRowChanged(row)
        }
    }
}

#if os(tvOS)
extension UIKitGuideViewController: HorizontalNavigationInputOwning, UIGestureRecognizerDelegate {
    var ownsHorizontalNavigationInput: Bool { leadingExitEnabled }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer.allowedPressTypes.contains(NSNumber(value: UIPress.PressType.menu.rawValue)) else {
            return true
        }
        guard let focused = UIFocusSystem.focusSystem(for: collectionView)?.focusedItem,
              isItemInsideCollectionView(focused) else {
            return false
        }
        return isFocusedOnFuture || actions?.onBackAtCurrentTime != nil
    }
}
#endif

/// SwiftUI bridge hosting the unified pure-UIKit EPG (`UIKitGuideViewController`) on both tvOS and iOS.
struct PrototypeUIKitGuide: UIViewControllerRepresentable {
    let rows: [LiveTVGuideRowID]
    let start: Date
    let now: Date
    let span: TimeInterval
    let showsNowMarker: Bool
    let isLoadingRuler: Bool
    let isOffsetFromNow: Bool
    let returnTarget: LiveTVGuideFocusTarget?
    let externalTimelineOffset: CGFloat
    let handle: UIKitGuideControllerHandle
    let actions: UIKitGuideActions
    let snapshot: (LiveTVGuideRowID) -> UIKitGuideRowSnapshot?

    @ScaledMetric(relativeTo: .subheadline) private var scaledRowHeight: CGFloat = PrototypeLayout.rowHeight
    @ScaledMetric(relativeTo: .subheadline) private var scaledGuideFontSize: CGFloat = PrototypeLayout.guideFontSize
    @ScaledMetric(relativeTo: .caption) private var scaledSectionFontSize: CGFloat = PrototypeLayout.sectionFontSize
    @ScaledMetric(relativeTo: .caption) private var scaledRulerHeight: CGFloat = PrototypeLayout.rulerHeight

    func makeUIViewController(context: Context) -> UIKitGuideViewController {
        let controller = UIKitGuideViewController()
        handle.controller = controller
        controller.loadViewIfNeeded()
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: UIKitGuideViewController, context: Context) {
        handle.controller = controller
        #if os(tvOS)
        controller.requestNativeFocus = context.environment.plozzNativeControlFocusRequest
        // A newly watched channel can insert a Recent section while the guide slides away.
        // Apply the newest rows when it returns, not underneath its dismissal animation.
        if context.environment.liveTVPreviewHandoff == .dismissingGuide { return }
        #endif
        let env = UIKitGuideEnvironment(
            context.environment,
            scaledRowHeight: scaledRowHeight,
            scaledGuideFontSize: scaledGuideFontSize,
            scaledSectionFontSize: scaledSectionFontSize,
            scaledRulerHeight: scaledRulerHeight
        )
        controller.update(
            rows: rows,
            start: start,
            now: now,
            span: span,
            showsNowMarker: showsNowMarker,
            isLoadingRuler: isLoadingRuler,
            isOffsetFromNow: isOffsetFromNow,
            returnTarget: returnTarget,
            externalTimelineOffset: externalTimelineOffset,
            environment: env,
            actions: actions,
            snapshotProvider: snapshot
        )
    }

    static func dismantleUIViewController(_ controller: UIKitGuideViewController, coordinator: ()) {
        controller.teardown()
    }
}
#endif
