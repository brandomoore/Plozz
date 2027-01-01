#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import Observation
import SwiftUI
import UIKit

@MainActor
final class LiveTVGuideScrollController {
    fileprivate weak var collection: UICollectionView?
    fileprivate var indices: [LiveTVGuideRowID: Int] = [:]
    fileprivate var jump: ((CGFloat, Bool) -> Void)?
    var firstVisibleRow: (() -> LiveTVGuideRowID?)?
    fileprivate var focusRequest: ((LiveTVGuideFocusTarget) -> Void)?

    func focus(_ target: LiveTVGuideFocusTarget) { focusRequest?(target) }
    private(set) var scrollCommandCount = 0
    private(set) static var totalScrollCommandCount = 0

    func jump(toTimelineOffset offset: CGFloat, animated: Bool = false) { jump?(offset, animated) }

    func isVisible(_ row: LiveTVGuideRowID) -> Bool {
        guard let collection, let index = indices[row],
              let frame = collection.collectionViewLayout.layoutAttributesForItem(
                at: IndexPath(item: index, section: 0))?.frame else { return false }
        return frame.intersects(collection.bounds)
    }

    func hasVisibleCell(_ row: LiveTVGuideRowID, layingOut: Bool = false) -> Bool {
        guard let collection, let index = indices[row], let window = collection.window else { return false }
        if layingOut { collection.layoutIfNeeded() }
        let path = IndexPath(item: index, section: 0)
        guard let cell = collection.cellForItem(at: path) else { return false }
        return cell.window === window && cell.frame.intersects(collection.bounds)
    }

    func scrollTo(_ row: LiveTVGuideRowID, anchor: UnitPoint) {
        guard let collection, let index = indices[row] else { return }
        scrollCommandCount += 1
        Self.totalScrollCommandCount += 1
        collection.layoutIfNeeded()
        guard let frame = collection.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return }
        let proposed = anchor == .top ? frame.minY : frame.midY - collection.bounds.height / 2
        let maxY = max(0, collection.contentSize.height - collection.bounds.height)
        let y = min(maxY, max(0, proposed))
        if abs(y - collection.contentOffset.y) > collection.bounds.height, collection.isPrefetchingEnabled {
            collection.isPrefetchingEnabled = false
            collection.isPrefetchingEnabled = true
        }
        collection.setContentOffset(CGPoint(x: collection.contentOffset.x, y: y), animated: false)
    }
}

struct PrototypeGuideListViewport: Equatable {
    let row: LiveTVGuideRowID
    let relativeOffset: CGFloat
}

struct PrototypeGuideHorizontalGeometry: Equatable {
    let width: CGFloat
    let pinnedWidth: CGFloat
    let timelineWidth: CGFloat
    let isRTL: Bool

    var viewport: CGFloat { max(0, width - pinnedWidth) }
    var contentWidth: CGFloat { pinnedWidth + max(viewport, timelineWidth) }
    var maximumOffset: CGFloat { max(0, contentWidth - width) }

    func clamped(_ offset: CGFloat) -> CGFloat {
        min(maximumOffset, max(0, offset.isFinite ? offset : 0))
    }

    func physical(_ logical: CGFloat) -> CGFloat { isRTL ? maximumOffset - clamped(logical) : clamped(logical) }
    func logical(_ physical: CGFloat) -> CGFloat { clamped(isRTL ? maximumOffset - physical : physical) }

    func timelineRange(of frame: CGRect) -> ClosedRange<CGFloat> {
        if isRTL {
            return (contentWidth - pinnedWidth - frame.maxX)...(contentWidth - pinnedWidth - frame.minX)
        }
        return (frame.minX - pinnedWidth)...(frame.maxX - pinnedWidth)
    }

    func scrollingClip(at x: CGFloat) -> CGRect {
        let origin = isRTL ? 0 : x + pinnedWidth
        let end = isRTL ? x + width - pinnedWidth : contentWidth
        return CGRect(x: origin, y: 0, width: max(0, end - origin), height: 0)
    }

    func oversizedStep(for range: ClosedRange<CGFloat>, at offset: CGFloat, forward: Bool) -> CGFloat? {
        guard viewport > 0, range.upperBound - range.lowerBound > viewport else { return nil }
        let edge = forward ? range.upperBound - viewport : range.lowerBound
        let target = clamped(forward ? min(offset + viewport, edge) : max(offset - viewport, edge))
        return (forward ? target - offset : offset - target) > 1 ? target : nil
    }

    func reveal(_ range: ClosedRange<CGFloat>, at offset: CGFloat, forward: Bool,
                leavingViewportSizedItem: Bool = false) -> CGFloat {
        let leading = range.lowerBound
        let trailing = range.upperBound - viewport
        let near = forward ? leading : trailing
        let far = forward ? trailing : leading
        if trailing > leading {
            let nearIsVisible = forward ? leading >= offset && leading <= offset + viewport
                                        : range.upperBound >= offset && range.upperBound <= offset + viewport
            let farIsReachable = abs(far - offset) <= viewport
            return boundedStep(from: offset, toward: nearIsVisible && farIsReachable ? far : near, forward: forward)
        }
        let intersectsViewport = leading < offset + viewport && range.upperBound > offset
        return boundedStep(from: offset, toward: leavingViewportSizedItem && !intersectsViewport ? near : far,
                           forward: forward)
    }

    func boundedStep(from offset: CGFloat, toward target: CGFloat, forward: Bool) -> CGFloat {
        clamped(forward ? min(offset + viewport, max(offset, target)) : max(offset - viewport, min(offset, target)))
    }
}

@MainActor
final class LiveTVGuideCollectionLayout: UICollectionViewLayout {
    private var rowCount = 0
    private var rowHeight: CGFloat = LiveTVLayout.rowHeight + LiveTVLayout.rowGap
    private var sectionHeight: CGFloat = 0
    private var trailingGap: CGFloat = LiveTVLayout.rowGap
    private(set) var lead: CGFloat = LiveTVLayout.guideLead
    private var sectionStarts: [Int] = []
    private(set) var timelineWidth: CGFloat = 0
    private(set) var pinnedWidth: CGFloat = 0
    private(set) var isRTL = false

    var pinnedPressIndex: Int? {
        didSet {
            if oldValue != pinnedPressIndex { invalidateLayout() }
        }
    }

    var pinnedFocusIndex: Int? {
        didSet {
            if oldValue != pinnedFocusIndex { invalidateLayout() }
        }
    }

    var horizontal: PrototypeGuideHorizontalGeometry {
        let width = collectionView?.bounds.width ?? 0
        return PrototypeGuideHorizontalGeometry(
            width: width, pinnedWidth: min(width, pinnedWidth), timelineWidth: timelineWidth, isRTL: isRTL)
    }

    final class RowAttributes: UICollectionViewLayoutAttributes {
        nonisolated(unsafe) var physicalOffset: CGFloat = 0
        nonisolated(unsafe) var horizontal = PrototypeGuideHorizontalGeometry(width: 0, pinnedWidth: 0, timelineWidth: 0, isRTL: false)

        override func copy(with zone: NSZone? = nil) -> Any {
            let copied = super.copy(with: zone)
            if let copy = copied as? RowAttributes {
                copy.physicalOffset = physicalOffset
                copy.horizontal = horizontal
            }
            return copied
        }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? RowAttributes else { return false }
            return physicalOffset == other.physicalOffset && horizontal == other.horizontal && super.isEqual(other)
        }
    }

    override class var layoutAttributesClass: AnyClass { RowAttributes.self }
    override var flipsHorizontallyInOppositeLayoutDirection: Bool { false }

    func update(rowCount: Int, rowHeight: CGFloat, sectionHeight: CGFloat, sectionStarts: [Int],
                timelineWidth: CGFloat = 0, pinnedWidth: CGFloat = 0, isRTL: Bool = false,
                trailingGap: CGFloat = LiveTVLayout.rowGap) {
        guard self.rowCount != rowCount || self.rowHeight != rowHeight || self.trailingGap != trailingGap
                || self.sectionHeight != sectionHeight || self.sectionStarts != sectionStarts
                || self.timelineWidth != timelineWidth || self.pinnedWidth != pinnedWidth || self.isRTL != isRTL else { return }
        self.rowCount = rowCount
        self.rowHeight = rowHeight
        self.trailingGap = trailingGap
        lead = min(LiveTVLayout.smallGap, trailingGap)
        self.sectionHeight = sectionHeight
        self.sectionStarts = sectionStarts
        self.timelineWidth = timelineWidth
        self.pinnedWidth = pinnedWidth
        self.isRTL = isRTL
        invalidateLayout()
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: horizontal.contentWidth, height: lead + CGFloat(rowCount) * rowHeight
                + CGFloat(sectionStarts.count) * sectionHeight - (rowCount > 0 ? min(trailingGap, rowHeight) : 0))
    }

    func verticalStop(for y: CGFloat, height: CGFloat, keeping focus: CGRect) -> CGFloat? {
        let lead = self.lead
        let maxY = max(0, collectionViewContentSize.height - height)
        guard rowCount > 0, height > 0, y.isFinite else { return nil }
        guard let index = rowIndex(atY: min(max(0, y), maxY) + lead) else { return nil }
        let lower = min(maxY, max(0, frame(at: index).minY - lead))
        let upper = index + 1 < rowCount ? min(maxY, frame(at: index + 1).minY - lead) : maxY
        return [lower, upper].sorted { abs($0 - y) < abs($1 - y) }
            .first { focus.minY >= $0 - 0.5 && focus.maxY <= $0 + height + 0.5 }
    }

    func verticalStop(for y: CGFloat, height: CGFloat, movingDown: Bool) -> CGFloat? {
        let lead = self.lead
        let maxY = max(0, collectionViewContentSize.height - height)
        guard rowCount > 0, height > 0, y.isFinite else { return nil }
        let clamped = min(max(0, y), maxY)
        guard let index = rowIndex(atY: clamped + lead) else { return nil }
        let lower = min(maxY, max(0, frame(at: index).minY - lead))
        let upper = index + 1 < rowCount ? min(maxY, frame(at: index + 1).minY - lead) : maxY
        if abs(lower - clamped) <= 0.5 { return lower }
        return movingDown ? upper : lower
    }

    var pitch: CGFloat { rowHeight }

    func nearestRowEdge(to y: CGFloat, height: CGFloat) -> CGFloat? {
        let maxY = max(0, collectionViewContentSize.height - height)
        guard rowCount > 0, height > 0, y.isFinite else { return nil }
        let clamped = min(max(0, y), maxY)
        guard let index = rowIndex(atY: clamped + lead) else { return nil }
        let lower = min(maxY, max(0, frame(at: index).minY - lead))
        let upper = index + 1 < rowCount ? min(maxY, frame(at: index + 1).minY - lead) : maxY
        return abs(lower - clamped) <= abs(upper - clamped) ? lower : upper
    }

    static func wholeRowsHeight(available: CGFloat, pitch: CGFloat, gap: CGFloat, maxRows: Int? = nil) -> CGFloat {
        let lead = min(LiveTVLayout.smallGap, gap)
        guard pitch > 0, available.isFinite, available >= lead + pitch - gap else { return available }
        var rows = ((available - lead + gap) / pitch).rounded(.down)
        if let maxRows, maxRows > 0 { rows = min(rows, CGFloat(maxRows)) }
        return lead + rows * pitch - gap
    }

    func rowIndex(atY y: CGFloat) -> Int? {
        guard rowCount > 0, y.isFinite else { return nil }
        var lower = 0
        var upper = rowCount
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if frame(at: middle).maxY <= y { lower = middle + 1 } else { upper = middle }
        }
        guard lower < rowCount, frame(at: lower).minY < y + 1 else { return nil }
        return lower
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.section == 0, (0..<rowCount).contains(indexPath.item) else { return nil }
        return attributes(at: indexPath, frame: frame(at: indexPath.item))
    }

    static let bufferRows: CGFloat = 1

    var answersOnlyViewport = false
    var cutQuery = false

    override func layoutAttributesForElements(in requested: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard rowCount > 0, !requested.isEmpty else { return [] }
        var rect = requested.insetBy(dx: 0, dy: -rowHeight * Self.bufferRows)
        if answersOnlyViewport, let bounds = collectionView?.bounds, !bounds.isEmpty {
            let built = bounds.insetBy(dx: 0, dy: -rowHeight * Self.bufferRows)
            let minY = max(rect.minY, built.minY), maxY = min(rect.maxY, built.maxY)
            if minY > rect.minY || maxY < rect.maxY { cutQuery = true }
            rect = CGRect(x: rect.minX, y: minY, width: rect.width, height: max(0, maxY - minY))
        }
        var lower = 0
        var upper = rowCount
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if frame(at: middle).maxY <= rect.minY { lower = middle + 1 }
            else { upper = middle }
        }
        var result: [UICollectionViewLayoutAttributes] = []
        var index = lower
        while index < rowCount {
            let frame = frame(at: index)
            guard frame.minY < rect.maxY else { break }
            if frame.intersects(rect) {
                result.append(attributes(at: IndexPath(item: index, section: 0), frame: frame))
            }
            index += 1
        }
        for pinned in [pinnedPressIndex, pinnedFocusIndex].compactMap({ $0 })
        where (0..<rowCount).contains(pinned) && !result.contains(where: { $0.indexPath.item == pinned }) {
            result.append(attributes(at: IndexPath(item: pinned, section: 0), frame: frame(at: pinned)))
        }
        return result
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.width != collectionView?.bounds.width || newBounds.minX != collectionView?.bounds.minX
    }

    private func attributes(at indexPath: IndexPath, frame: CGRect) -> RowAttributes {
        let attributes = RowAttributes(forCellWith: indexPath)
        attributes.frame = frame
        attributes.horizontal = horizontal
        attributes.physicalOffset = horizontal.physical(horizontal.logical(collectionView?.bounds.minX ?? 0))
        return attributes
    }

    private func frame(at index: Int) -> CGRect {
        var lower = 0
        var upper = sectionStarts.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if sectionStarts[middle] < index { lower = middle + 1 }
            else { upper = middle }
        }
        let isSectionStart = lower < sectionStarts.count && sectionStarts[lower] == index
        return CGRect(
            x: 0, y: lead + CGFloat(index) * rowHeight + CGFloat(lower) * sectionHeight,
            width: horizontal.contentWidth, height: rowHeight + (isSectionStart ? sectionHeight : 0)
        )
    }
}

struct PrototypeGuideTimelineJump: Equatable {
    let offset: CGFloat
    let sequence: Int
}

enum PrototypeGuideFocusRetry {
    static let limit = 60
    static func allows(attempt: Int) -> Bool { attempt <= limit }
}

enum PrototypeGuideCellWarmup {
    static let slice: CFTimeInterval = 0.003
    static func cellCount(busiestRow: Int) -> Int { min(32, max(16, busiestRow + 4)) }
}

struct LiveTVNativeGuideList<Revision: Equatable, Stationary: View, Scrolling: View>: UIViewControllerRepresentable {
    let rows: [LiveTVGuideRowID]
    var rowHeight: CGFloat = LiveTVLayout.rowHeight + LiveTVLayout.rowGap
    var sectionHeight: CGFloat = LiveTVLayout.guideSectionLabelHeight(fontSize: LiveTVLayout.sectionFontSize)
        + LiveTVLayout.smallGap + LiveTVLayout.sectionLabelGap
    let scrollController: LiveTVGuideScrollController
    let scrolled: (LiveTVGuideRowID?, CGFloat) -> Void
    var viewportChanged: ((LiveTVGuideRowID, CGFloat) -> Void)?
    var initialViewport: PrototypeGuideListViewport?
    let revision: (LiveTVGuideRowID) -> Revision
    var leadingExit: (() -> Void)?
    var topExit: (() -> Void)?
    var focusNow: ((LiveTVGuideRowID) -> Void)?
    var nowTimelineX: (() -> CGFloat?)?
    var isAtNowBoundary: ((LiveTVGuideRowID, CGFloat, LiveTVGuideFocusTarget?) -> Bool)?
    var focusChannel: ((LiveTVGuideRowID) -> Void)?
    var focusEarlierSlot: ((LiveTVGuideRowID, CGFloat, CGFloat, LiveTVGuideFocusTarget?) -> Bool)?
    var didBrowseHorizontally: () -> Void = {}
    var focusAdjacentCurrent: ((LiveTVGuideRowID) -> Void)?
    var focusAcceleratedRow: ((LiveTVGuideRowID) -> Void)?
    var hasProgrammePlane: (LiveTVGuideRowID) -> Bool = { _ in true }
    var timelineWidth: CGFloat = 0
    var pinnedWidth: CGFloat = 0
    var initialTimelineOffset: CGFloat = 0
    var timelineJump: PrototypeGuideTimelineJump?
    var timelineDidScroll: (CGFloat, Bool) -> Void = { _, _ in }
    var glassRow: ((LiveTVGuideRowID) -> PrototypeGuideGlassRowInput?)?
    var glassInputs: AnyHashable?
    var glassFocusChanged: (LiveTVGuideFocusTarget, Bool) -> Void = { _, _ in }
    var requestListFocus: () -> Void = {}
    var motionChanged: (Bool) -> Void = { _ in }
    @ViewBuilder let stationaryContent: (LiveTVGuideRowID) -> Stationary
    @ViewBuilder let scrollingContent: (LiveTVGuideRowID) -> Scrolling

    struct RowEnvironment: Equatable {
        let palette: ThemePalette
        let reduceTransparency: Bool
        let cardFocusStyle: CardFocusStyle
        let colorScheme: ColorScheme
        let contrast: ColorSchemeContrast
        let direction: LayoutDirection
        let dynamicType: DynamicTypeSize
        let locale: Locale
        let calendar: Calendar
        let timeZone: TimeZone
        let isEnabled: Bool
        let focusGate: PrototypeGuideFocusGate?

        init(_ environment: EnvironmentValues, focusGate: PrototypeGuideFocusGate? = nil) {
            self.focusGate = focusGate
            palette = environment.themePalette
            reduceTransparency = environment.plozzReduceTransparency
            cardFocusStyle = environment.plozzCardFocusStyle
            colorScheme = environment.colorScheme
            contrast = environment.colorSchemeContrast
            direction = environment.layoutDirection
            dynamicType = environment.dynamicTypeSize
            locale = environment.locale
            calendar = environment.calendar
            timeZone = environment.timeZone
            isEnabled = environment.isEnabled
        }
    }

    @MainActor
    @Observable
    final class RowState<Content: View> {
        let id: LiveTVGuideRowID
        var content: Content
        var environment: RowEnvironment
        var isLive = true

        init(id: LiveTVGuideRowID, content: Content, environment: RowEnvironment) {
            self.id = id
            self.content = content
            self.environment = environment
        }
    }

    struct HostedRow<Content: View>: View {
        let state: RowState<Content>

        @ViewBuilder var body: some View {
            if state.isLive { hosted }
        }

        private var hosted: some View {
            state.content.id(state.id)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .environment(\.themePalette, state.environment.palette)
                .environment(\.plozzReduceTransparency, state.environment.reduceTransparency)
                .environment(\.plozzCardFocusStyle, state.environment.cardFocusStyle)
                .environment(\.colorScheme, state.environment.colorScheme)
                .environment(\.layoutDirection, state.environment.direction)
                .environment(\.dynamicTypeSize, state.environment.dynamicType)
                .environment(\.locale, state.environment.locale)
                .environment(\.calendar, state.environment.calendar)
                .environment(\.timeZone, state.environment.timeZone)
                .environment(\.isEnabled, state.environment.isEnabled)
                .environment(\.prototypeGuideFocusGate, state.environment.focusGate)
        }
    }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.parentView = self
        controller.swiftUIEnvironment = context.environment
        controller.loadViewIfNeeded()
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(self, environment: context.environment)
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.stopVerticalMotion()
        controller.endMotionReport()
        controller.collectionView.delegate = nil
        controller.collectionView.dataSource = nil
        if let scroll = controller.parentView?.scrollController, scroll.collection === controller.collectionView {
            scroll.collection = nil
            scroll.jump = nil
            scroll.firstVisibleRow = nil
            scroll.focusRequest = nil
        }
        controller.parentView = nil
        controller.swiftUIEnvironment = nil
        for child in controller.children {
            child.willMove(toParent: nil)
            child.removeFromParent()
        }
    }

    final class Controller: UICollectionViewController, HorizontalNavigationInputOwning, PrototypeGuideGlassRowDelegate {
        var parentView: LiveTVNativeGuideList?
        var swiftUIEnvironment: EnvironmentValues?
        var ownsHorizontalNavigationInput: Bool { parentView?.leadingExit != nil }
        private var hasPendingTopExit = false
        private var rowIDs: [LiveTVGuideRowID] = []
        private var sectionStarts: [Int] = []
        private var indices: [LiveTVGuideRowID: Int] = [:]
        private var scrollReportScheduled = false
        private var rowEdgeSettle: LiveTVScheduledWork?
        private var settledY: CGFloat = .nan
        private var hasPlacedInitialViewport = false
        private var holdsAnchorOnReplacement = false
        private let guideLayout: LiveTVGuideCollectionLayout
        private var pendingJump: CGFloat?
        private var appliedJump: PrototypeGuideTimelineJump?
        private var lastGeometry: PrototypeGuideHorizontalGeometry?
        private var lastOffset: CGFloat?
        private var horizontalReportScheduled = false
        private var ignoreHorizontalReports = false
        private var lastVerticalReport: (LiveTVGuideRowID?, CGFloat)?
        private var rowHosts: [LiveTVGuideRowID: RowHost] = [:]
        private struct RowHost { weak var cell: Cell? }
        private var verticalHoldRecognizer: GuideVerticalHoldRecognizer?
        private var acceleratedHoldIndex: Int?
        private var acceleratedHoldInLeadingColumn = false
        private var acceleratedHoldMovingDown = true
        private var acceleratedHoldStartedAt: TimeInterval = 0
        private var acceleratedHoldTimer: Timer?

        let focusGate = PrototypeGuideFocusGate()
        private let scroller = PrototypeGuideVerticalScroller()
        private let focusCard = PrototypeGuideFocusCard()
        private var cardLink: CADisplayLink?
        private var cardRect: CGRect?
        private var cardVelocity: (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        private var cardTime: CFTimeInterval = 0
        private weak var cardTarget: AnyObject?
        private var cardIsHeld = false
        private var cardLitAt: CFTimeInterval?
        private var lastVerticalPress: CFTimeInterval = 0
        private var tapsAreQuick = false
        private var pendingHeldRow: Int?
        #if DEBUG
        private let pacingProbe = GuideFramePacingProbe()
        #endif

        init() {
            let layout = LiveTVGuideCollectionLayout()
            guideLayout = layout
            super.init(collectionViewLayout: layout)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        private lazy var positionedCollection = GuideCollectionView(frame: .zero, collectionViewLayout: guideLayout)
        private lazy var edgeFadeContainer = GuideEdgeFadeContainer(content: positionedCollection)

        override func loadView() {
            collectionView = positionedCollection
            view = edgeFadeContainer
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            collectionView.dataSource = self
            collectionView.delegate = self
            positionedCollection.attached = { [weak self] in self?.attachScrollController() }
            positionedCollection.detached = { [weak self] in self?.stopVerticalMotion() }
            positionedCollection.placed = { [weak self] in self?.reportScroll() }
            positionedCollection.failedFocusMove = { [weak self] context in
                guard let self, !holdOwnsVerticalFocus(context) else { return }
                if !redirectVerticalFocus(in: context) { _ = redirectHorizontalFocus(in: context) }
            }
            #if DEBUG
            positionedCollection.didLayout = { [weak self] in self?.observeViewport() }
            #endif
            view.backgroundColor = .clear
            collectionView.backgroundColor = .clear
            collectionView.showsVerticalScrollIndicator = false
            collectionView.showsHorizontalScrollIndicator = false
            collectionView.bounces = false
            collectionView.semanticContentAttribute = .forceLeftToRight
            collectionView.allowsSelection = false
            collectionView.remembersLastFocusedIndexPath = false
            collectionView.contentInsetAdjustmentBehavior = .never
            collectionView.register(Cell.self, forCellWithReuseIdentifier: "guide-row")
            scroller.scrollView = collectionView
            focusCard.isHidden = true
            collectionView.addSubview(focusCard)
            collectionView.addGestureRecognizer(GuideHorizontalPressRecognizer(
                actionForPress: { [weak self] type in
                    guard let self else { return nil }
                    let forward = type == (guideLayout.isRTL ? .leftArrow : .rightArrow)
                    if let target = oversizedStep(forward: forward), let item = focusedItem {
                        return .onPress { [weak self, weak item] in
                            guard let self, let item, focusedItem === item else { return }
                            let geometry = guideLayout.horizontal
                            let offset = geometry.logical(collectionView.contentOffset.x)
                            let step = geometry.boundedStep(from: offset, toward: target, forward: forward)
                            if abs(step - offset) > 1 { moveTimeline(to: step, animated: true) }
                        }
                    }
                    guard let item = focusedItem, let index = rowIndex(of: item) else { return nil }
                    let row = rowIDs[index]
                    if isLeadingColumnFocused {
                        if forward, parentView?.focusNow != nil {
                            if visibleNowX != nil { return nil }
                            return .onPress { [weak self, weak item] in
                                guard let self, let item, focusedItem === item else { return }
                                parentView?.focusNow?(row)
                            }
                        }
                        if !forward, parentView?.leadingExit != nil {
                            return .onRelease { [weak self, weak item] in
                                guard let self, let item, focusedItem === item else { return }
                                requestLeadingExit()
                            }
                        }
                    }
                    return nil
                }
            ))
            let verticalHold = GuideVerticalHoldRecognizer(
                shouldBeginTracking: { [weak self] movingDown in
                    self?.prepareVerticalHold(movingDown: movingDown) ?? false
                },
                takesPresses: { [weak self] in self?.takesVerticalPresses ?? false },
                takePress: { [weak self] movingDown in self?.moveVertically(down: movingDown) ?? false },
                onHoldActivated: { [weak self] movingDown in
                    self?.activateVerticalHold(movingDown: movingDown)
                },
                onHoldEnded: { [weak self] in
                    self?.endVerticalHold()
                }
            )
            collectionView.addGestureRecognizer(verticalHold)
            verticalHoldRecognizer = verticalHold
            if let parentView, let swiftUIEnvironment { update(parentView, environment: swiftUIEnvironment) }
        }

        override func scrollViewWillEndDragging(
            _ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>
        ) {
            guard !scrollView.isTracking, positionedCollection.pendingPlacement == nil else { return }
            if ownsVerticalMotion {
                targetContentOffset.pointee = scrollView.contentOffset
                if acceleratedHoldIndex == nil, pendingHeldRow == nil, let index = rowIndex(of: focusedItem) {
                    glideToReveal(row: index)
                }
                return
            }
            let target = targetContentOffset.pointee.y
            guard abs(target - scrollView.contentOffset.y) > 0.5 else { return }
            let stop = NativeFocusRegion.frame(of: focusedItem, in: scrollView).flatMap {
                guideLayout.verticalStop(for: target, height: scrollView.bounds.height, keeping: $0)
            } ?? target
            targetContentOffset.pointee = scrollView.contentOffset
            rowEdgeSettle?.cancel()
            settledY = stop
            let reduceMotion = swiftUIEnvironment?.accessibilityReduceMotion == true || UIAccessibility.isReduceMotionEnabled
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: stop), animated: !reduceMotion)
        }

        private var focusedItem: (any UIFocusItem)? { UIFocusSystem.focusSystem(for: collectionView)?.focusedItem }

        private func oversizedStep(forward: Bool) -> CGFloat? {
            guard let range = timelineRange(of: focusedItem) else { return nil }
            let horizontal = guideLayout.horizontal
            return horizontal.oversizedStep(for: range, at: horizontal.logical(collectionView.contentOffset.x), forward: forward)
        }

        private func timelineRange(of item: (any UIFocusItem)?) -> ClosedRange<CGFloat>? {
            guard let frame = NativeFocusRegion.frame(of: item, in: collectionView) else { return nil }
            var parent: (any UIFocusEnvironment)? = item
            while let current = parent {
                if let view = current as? UIView {
                    var ancestor: UIView? = view
                    while let currentView = ancestor, currentView !== collectionView {
                        if currentView is GuideTimelineClipView { return guideLayout.horizontal.timelineRange(of: frame) }
                        ancestor = currentView.superview
                    }
                    return nil
                }
                parent = current.parentFocusEnvironment
            }
            return nil
        }

        private var isLeadingColumnFocused: Bool { isInLeadingColumn(focusedItem) }

        private func isInLeadingColumn(_ item: (any UIFocusItem)?) -> Bool {
            guard let frame = NativeFocusRegion.frame(of: item, in: collectionView) else { return false }
            let distance = guideLayout.isRTL
                ? collectionView.bounds.maxX - frame.midX : frame.midX - collectionView.bounds.minX
            return distance >= 0 && distance < LiveTVLayout.stationWidth(for: collectionView.bounds.width)
                && timelineRange(of: item) == nil
        }

        private var visibleNowX: CGFloat? {
            guard parentView?.focusNow != nil, let now = parentView?.nowTimelineX?() else { return nil }
            let geometry = guideLayout.horizontal
            let offset = geometry.logical(collectionView.contentOffset.x)
            return now >= offset && now < offset + geometry.viewport ? now : nil
        }

        private func landsOnNow(_ item: (any UIFocusItem)?, row index: Int) -> Bool {
            guard let now = visibleNowX, let item, rowIndex(of: item) == index else { return false }
            guard let range = timelineRange(of: item) else {
                return parentView?.hasProgrammePlane(rowIDs[index]) == false && !isInLeadingColumn(item)
            }
            return range.lowerBound <= now + 0.5 && now < range.upperBound + LiveTVLayout.cellGap
        }

        private weak var nativeNowEntry: AnyObject?

        func update(_ parent: LiveTVNativeGuideList, environment: EnvironmentValues) {
            #if DEBUG
            let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("list.update", frameSpanStart) }
            #endif
            parentView = parent
            swiftUIEnvironment = environment
            let rowsChanged = guideOpenTraced("list.rowsCompare") {
                let sameBuffer = rowIDs.withUnsafeBufferPointer { lhs in
                    parent.rows.withUnsafeBufferPointer { rhs in
                        lhs.count == rhs.count && lhs.baseAddress == rhs.baseAddress
                    }
                }
                return sameBuffer ? false : rowIDs != parent.rows
            }
            let heldFocus = rowsChanged ? glassFocused.flatMap { target in
                focusedItem.flatMap { rowIndex(of: $0) }.flatMap { rowIDs.indices.contains($0) && rowIDs[$0] == target.rowID ? target : nil }
            } : nil
            let focusAnchor = heldFocus.flatMap { viewport(of: $0.rowID) }
            let heldAnchor = rowsChanged ? (holdsAnchorOnReplacement ? currentViewport() : focusAnchor) : nil
            if rowsChanged {
                stopVerticalMotion()
                rowIDs = parent.rows
                sectionStarts = guideOpenTraced("list.sectionStarts") {
                    rowIDs.indices.filter { $0 > 0 && rowIDs[$0].section != rowIDs[$0 - 1].section }
                }
                indices = guideOpenTraced("list.indices") {
                    Dictionary(uniqueKeysWithValues: rowIDs.enumerated().map { ($0.element, $0.offset) })
                }
            }
            attachScrollController()
            focusCard.layer.zPosition = usesGlassRows ? -1 : 1_000
            guideLayout.update(
                rowCount: rowIDs.count, rowHeight: parent.rowHeight,
                sectionHeight: parent.sectionHeight, sectionStarts: sectionStarts,
                timelineWidth: parent.timelineWidth, pinnedWidth: parent.pinnedWidth,
                isRTL: environment.layoutDirection == .rightToLeft
            )
            if rowsChanged {
                placeViewport(initial: parent.initialViewport, held: heldAnchor)
                if let heldFocus, indices[heldFocus.rowID] != nil {
                    redirectTarget = heldFocus
                    pendingFocus = heldFocus
                    pendingRetries = 0
                    schedulePendingFocusRetry()
                }
                guideOpenTraced("list.reloadData") { collectionView.reloadData() }
            } else if usesGlassRows, parent.glassInputs != nil, parent.glassInputs == glassCacheKey {
            } else if !environment.prototypeGuideAnimationsPaused || usesGlassRows {
                for case let cell as Cell in collectionView.visibleCells {
                    guard let path = collectionView.indexPath(for: cell), rowIDs.indices.contains(path.item) else { continue }
                    configure(cell, row: rowIDs[path.item])
                }
            }
            holdsAnchorOnReplacement = parent.initialViewport != nil
            if let request = parent.timelineJump, request != appliedJump {
                appliedJump = request
                pendingJump = request.offset
            }
            reconcileHorizontalGeometry()
            updateEdgeFade()
            reportScroll()
        }

        #if DEBUG
        var liveHostCounts: (stationary: [LiveTVGuideRowID: Int], scrolling: [LiveTVGuideRowID: Int]) {
            var stationary: [LiveTVGuideRowID: Int] = [:], scrolling: [LiveTVGuideRowID: Int] = [:]
            for case let cell as Cell in collectionView.subviews {
                if let state = cell.stationaryState, state.isLive { stationary[state.id, default: 0] += 1 }
                if let state = cell.scrollingState, state.isLive, !cell.scrollingClip.isHidden { scrolling[state.id, default: 0] += 1 }
            }
            return (stationary, scrolling)
        }

        var hostedRows: [(cell: ObjectIdentifier, row: LiveTVGuideRowID, isLive: Bool)] {
            collectionView.subviews.compactMap { view in
                guard let cell = view as? Cell, let state = cell.stationaryState else { return nil }
                return (ObjectIdentifier(cell), state.id, state.isLive)
            }
        }

        private(set) var releasedHostCount = 0
        #endif

        private func attachScrollController() {
            guard collectionView.window != nil, let scroll = parentView?.scrollController else { return }
            scroll.collection = collectionView
            scroll.indices = indices
            scroll.jump = { [weak self] offset, animated in self?.jump(to: offset, animated: animated) }
            scroll.firstVisibleRow = { [weak self] in self?.currentViewport()?.row }
            scroll.focusRequest = { [weak self] in self?.requestFocus($0) }
            reportScroll()
        }

        #if DEBUG
        private func observeViewport() {
            guard collectionView.window != nil, !collectionView.isHidden,
                  let observer = swiftUIEnvironment?.liveTVGuideViewportObserver else { return }
            let cells = collectionView.visibleCells.compactMap { cell -> LiveTVGuideViewportObserver.HostedCell? in
                guard let id = (cell as? Cell)?.hostedRowID else { return nil }
                return .init(channelID: id.channelID, cell: cell)
            }
            observer.didLayout(collectionView, rowIDs.count, cells)
        }
        #endif

        private func currentViewport() -> PrototypeGuideListViewport? {
            if let placement = positionedCollection.pendingPlacement, rowIDs.indices.contains(placement.index) {
                return .init(row: rowIDs[placement.index], relativeOffset: placement.relativeOffset)
            }
            return anchor(atOffset: collectionView.contentOffset.y)
        }

        private func viewport(of row: LiveTVGuideRowID) -> PrototypeGuideListViewport? {
            guard let index = indices[row],
                  let frame = guideLayout.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return nil }
            return .init(row: row, relativeOffset: collectionView.contentOffset.y - frame.minY)
        }

        private func anchor(atOffset offset: CGFloat) -> PrototypeGuideListViewport? {
            guard !rowIDs.isEmpty else { return nil }
            guard let index = guideLayout.rowIndex(atY: max(0, offset) + guideLayout.lead),
                  rowIDs.indices.contains(index),
                  let first = guideLayout.layoutAttributesForItem(at: IndexPath(item: index, section: 0)) else { return nil }
            return .init(row: rowIDs[index], relativeOffset: offset - first.frame.minY)
        }

        private func placeViewport(
            initial: PrototypeGuideListViewport?, held: PrototypeGuideListViewport?
        ) {
            let target: PrototypeGuideListViewport?
            if !hasPlacedInitialViewport, !rowIDs.isEmpty {
                hasPlacedInitialViewport = true
                target = initial
            } else {
                target = held
            }
            positionedCollection.pendingPlacement = target.flatMap { target in
                indices[target.row].map { ($0, target.relativeOffset) }
            }
        }

        override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { rowIDs.count }

        override func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
            #if DEBUG
            let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("list.cellForItem", frameSpanStart) }
            #endif
            guard let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "guide-row", for: indexPath) as? Cell else {
                preconditionFailure("Expected native guide row cell")
            }
            configure(cell, row: rowIDs[indexPath.item])
            return cell
        }

        override func collectionView(
            _ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath
        ) {
            guard let cell = cell as? Cell else { return }
            if let pending = pendingFocus, rowIDs.indices.contains(indexPath.item), rowIDs[indexPath.item] == pending.rowID {
                schedulePendingFocusRetry()
            }
            for host in cell.hosts where host.parent == nil {
                addChild(host)
                host.didMove(toParent: self)
            }
        }

        override func collectionView(
            _ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath
        ) {
            guard let cell = cell as? Cell else { return }
            for host in cell.hosts where host.parent === self {
                host.willMove(toParent: nil)
                host.removeFromParent()
            }
        }

        private var focusedContentFrame: CGRect?
        private var lastExemptCard: CGRect?

        private func refreshFocusedFrame() {
            focusedContentFrame = isLeadingColumnFocused ? nil : NativeFocusRegion.frame(of: focusedItem, in: collectionView)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            if pendingFocus != nil { schedulePendingFocusRetry() }
            reconcileHorizontalGeometry()
            refreshFocusedFrame()
            updateEdgeFade()
        }

        private func updateEdgeFade(animated: Bool = false) {
            let geometry = guideLayout.horizontal
            let offset = collectionView.contentOffset
            let card = cardRect.flatMap { focusCard.isHidden || focusCard.isPlate ? nil : $0 }
            let focused = card.map { card in lastExemptCard.map { $0.union(card) } ?? card }
                ?? focusedContentFrame?.offsetBy(dx: -offset.x, dy: -offset.y)
            lastExemptCard = card
            let fade = PrototypeGuideEdgeFade(
                logicalOffset: geometry.logical(collectionView.contentOffset.x), maximumOffset: geometry.maximumOffset)
            edgeFadeContainer.apply(fade, pinnedWidth: geometry.pinnedWidth,
                                    trailingInset: geometry.maximumOffset > 0 ? LiveTVLayout.cellGap : 0,
                                    isRTL: geometry.isRTL, focused: focused,
                                    animated: animated && !UIAccessibility.isReduceMotionEnabled
                                        && swiftUIEnvironment?.accessibilityReduceMotion != true)
        }

        private func reconcileHorizontalGeometry() {
            let geometry = guideLayout.horizontal
            guard let parentView, geometry.viewport > 0, geometry != lastGeometry || pendingJump != nil else { return }
            let logical = pendingJump ?? lastGeometry?.logical(collectionView.contentOffset.x) ?? parentView.initialTimelineOffset
            lastGeometry = geometry
            if pendingJump != nil || lastOffset == nil || abs(geometry.physical(logical) - collectionView.contentOffset.x) > 0.5 {
                jump(to: logical, mayLayout: false)
            }
        }

        private func jump(to offset: CGFloat, mayLayout: Bool = true, animated: Bool = false) {
            guard guideLayout.horizontal.viewport > 0 else { pendingJump = offset; return }
            if !animated, let moving = (collectionView as? GuideCollectionView)?.animatingTimelineX,
               abs(moving - guideLayout.horizontal.physical(offset)) < 0.5 {
                pendingJump = nil
                return
            }
            if collectionView.contentSize.width != guideLayout.horizontal.contentWidth {
                guard mayLayout else { pendingJump = offset; return }
                collectionView.layoutIfNeeded()
            }
            pendingJump = nil
            moveTimeline(to: offset, animated: animated, report: false)
        }

        private func moveTimeline(to offset: CGFloat, animated: Bool, report: Bool = true) {
            let horizontal = guideLayout.horizontal
            if !report { lastOffset = horizontal.clamped(offset) }
            ignoreHorizontalReports = !report
            defer { ignoreHorizontalReports = false }
            let moves = animated && swiftUIEnvironment?.accessibilityReduceMotion != true && !UIAccessibility.isReduceMotionEnabled
            let target = horizontal.physical(offset)
            if moves, report, abs(target - collectionView.contentOffset.x) > 1 {
                let destination = horizontal.clamped(offset)
                if destination != lastOffset {
                    lastOffset = destination
                    parentView?.timelineDidScroll(destination, true)
                }
            }
            (collectionView as? GuideCollectionView)?.moveTimeline(toX: target, animated: moves)
        }

        override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            let pan = scrollView.panGestureRecognizer.state
            if pan == .began || pan == .changed {
                scroller.stop()
                endFocusCard()
            }
        }


        override func scrollViewDidScroll(_ scrollView: UIScrollView) {
            #if DEBUG
            let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("list.didScroll", frameSpanStart) }
            #endif
            #if DEBUG
            pacingProbe.noteMotion()
            #endif
            placeFocusCard()
            updateEdgeFade(animated: true)
            reportScroll()
            if !scroller.isGliding, scrollView.contentOffset.y != settledY { scheduleRowEdgeSettle() }
            guard !ignoreHorizontalReports, pendingJump == nil, !horizontalReportScheduled,
                  guideLayout.horizontal.logical(scrollView.contentOffset.x) != lastOffset else { return }
            horizontalReportScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                horizontalReportScheduled = false
                let offset = guideLayout.horizontal.logical(collectionView.contentOffset.x)
                guard offset != lastOffset else { return }
                lastOffset = offset
                frameSpan("list.timelineReport") { self.parentView?.timelineDidScroll(offset, false) }
            }
        }

        private func rowIndex(of item: (any UIFocusItem)?) -> Int? {
            var environment: (any UIFocusEnvironment)? = item
            while let current = environment {
                if let view = current as? UIView {
                    var ancestor: UIView? = view
                    while let currentView = ancestor, currentView !== collectionView {
                        if let cell = currentView as? Cell { return collectionView.indexPath(for: cell)?.item }
                        ancestor = currentView.superview
                    }
                    return nil
                }
                environment = current.parentFocusEnvironment
            }
            return nil
        }

        private var hasPendingVerticalMove = false

        private func redirectVerticalFocus(in context: UIFocusUpdateContext) -> Bool {
            guard context.focusHeading == .down || context.focusHeading == .up else { return false }
            #if DEBUG
            GuideNavigationProfileHook.verticalRoute?("proposal heading=\(context.focusHeading.rawValue) handler=\(parentView?.focusAdjacentCurrent != nil) row=\(rowIndex(of: context.previouslyFocusedItem).map(String.init) ?? "nil")")
            #endif
            if context.focusHeading == .up, parentView?.topExit != nil,
               let epoch = DetailTransitionNavigation.navigationInputEpoch(in: collectionView),
               let previous = context.previouslyFocusedItem, previous === focusedItem,
               rowIndex(of: previous) == 0 {
                guard !hasPendingTopExit else { return true }
                hasPendingTopExit = true
                DispatchQueue.main.async { [weak self, weak previous] in
                    guard let self else { return }
                    hasPendingTopExit = false
                    guard let previous, focusedItem === previous, rowIndex(of: previous) == 0,
                          DetailTransitionNavigation.navigationInputEpoch(in: collectionView) == epoch else { return }
                    parentView?.topExit?()
                }
                return true
            }
            guard !isLeadingColumnFocused else { return false }
            guard parentView?.focusAdjacentCurrent != nil,
                  let epoch = DetailTransitionNavigation.navigationInputEpoch(in: collectionView),
                  let previous = context.previouslyFocusedItem, previous === focusedItem,
                  let index = rowIndex(of: previous) else { return false }
            let step = context.focusHeading == .down ? 1 : -1
            let adjacent = index + step
            guard rowIDs.indices.contains(adjacent) else { return false }
            if landsOnNow(context.nextFocusedItem, row: adjacent) { return false }
            guard !hasPendingVerticalMove else { return true }
            hasPendingVerticalMove = true
            let row = rowIDs[adjacent]
            DispatchQueue.main.async { [weak self, weak previous] in
                guard let self else { return }
                hasPendingVerticalMove = false
                guard let previous, focusedItem === previous,
                      DetailTransitionNavigation.navigationInputEpoch(in: collectionView) == epoch,
                      let index = rowIndex(of: previous), indices[row] == index + step else { return }
                #if DEBUG
                GuideNavigationProfileHook.verticalRoute?("dispatch row=\(row.channelID)")
                #endif
                parentView?.focusAdjacentCurrent?(row)
            }
            return true
        }

        private var hasPendingHorizontalMove = false

        private func redirectHorizontalFocus(in context: UIFocusUpdateContext) -> Bool {
            let leading: UIFocusHeading = guideLayout.isRTL ? .right : .left
            let trailing: UIFocusHeading = guideLayout.isRTL ? .left : .right
            guard context.focusHeading == leading || context.focusHeading == trailing,
                  let epoch = DetailTransitionNavigation.navigationInputEpoch(in: collectionView),
                  let previous = context.previouslyFocusedItem, previous === focusedItem,
                  let index = rowIndex(of: previous) else { return false }
            let forward = context.focusHeading == trailing
            let plate = isLeadingColumnFocused
            nativeNowEntry = nil
            if oversizedStep(forward: forward) != nil { return true }
            if plate, forward, landsOnNow(context.nextFocusedItem, row: index) {
                nativeNowEntry = context.nextFocusedItem
                return false
            }
            let geometry = guideLayout.horizontal
            let offset = geometry.logical(collectionView.contentOffset.x)
            let atNow = !plate && !forward && parentView?.isAtNowBoundary?(rowIDs[index], offset, glassFocused) == true
            if plate {
                guard forward ? parentView?.focusNow != nil : parentView?.leadingExit != nil else { return false }
            } else {
                guard !forward, parentView?.focusEarlierSlot != nil,
                      atNow || rowIndex(of: context.nextFocusedItem) != index || timelineRange(of: context.nextFocusedItem) == nil
                else { return false }
            }
            guard !hasPendingHorizontalMove else { return true }
            hasPendingHorizontalMove = true
            let row = rowIDs[index]
            DispatchQueue.main.async { [weak self, weak previous] in
                guard let self else { return }
                hasPendingHorizontalMove = false
                guard let previous, focusedItem === previous,
                      DetailTransitionNavigation.navigationInputEpoch(in: collectionView) == epoch,
                      let index = rowIndex(of: previous), rowIDs[index] == row else { return }
                if plate {
                    if forward { parentView?.focusNow?(row) }
                    else { requestLeadingExit() }
                } else {
                    guard parentView?.focusEarlierSlot != nil else { return }
                    let geometry = guideLayout.horizontal
                    let offset = geometry.logical(collectionView.contentOffset.x)
                    if parentView?.isAtNowBoundary?(row, offset, glassFocused) == true {
                        parentView?.focusChannel?(row)
                        return
                    }
                    if parentView?.focusEarlierSlot?(row, offset, geometry.viewport, glassFocused) == true { return }
                    if offset > 1 {
                        moveTimeline(to: max(0, offset - geometry.viewport), animated: true)
                    } else {
                        parentView?.focusNow?(row)
                    }
                }
            }
            return true
        }

        override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
            if holdOwnsVerticalFocus(context) { return false }
            if redirectVerticalFocus(in: context) || redirectHorizontalFocus(in: context) { return false }
            return super.shouldUpdateFocus(in: context)
        }

        private func holdOwnsVerticalFocus(_ context: UIFocusUpdateContext) -> Bool {
            (acceleratedHoldIndex != nil || pendingHeldRow != nil)
                && (context.focusHeading == .up || context.focusHeading == .down)
        }

        private func requestLeadingExit() {
            parentView?.leadingExit?()
        }

        override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in: context, with: coordinator)
            refreshFocusedFrame()
            updateEdgeFade()
            #if DEBUG
            pacingProbe.noteMotion()
            #endif
            if cardRect != nil {
                let horizontal = context.focusHeading == .left || context.focusHeading == .right
                if horizontal || NativeFocusRegion.frame(of: context.nextFocusedItem, in: collectionView) == nil {
                    endFocusCard()
                } else if let next = context.nextFocusedItem {
                    cardTarget = next
                    focusCard.style(isPlate: isInLeadingColumn(next))
                    if acceleratedHoldIndex == nil, pendingHeldRow == nil, let index = rowIndex(of: next) {
                        glideToReveal(row: index)
                    }
                }
            }
            let entersNow = nativeNowEntry != nil && nativeNowEntry === context.nextFocusedItem
            nativeNowEntry = nil
            guard !entersNow else { return }
            guard context.focusHeading == .left || context.focusHeading == .right,
                  NativeFocusRegion.frame(of: context.previouslyFocusedItem, in: collectionView) != nil else { return }
            guard let range = timelineRange(of: context.nextFocusedItem) else { return }
            let horizontal = guideLayout.horizontal
            let offset = horizontal.logical(collectionView.contentOffset.x)
            let forward = context.focusHeading == (horizontal.isRTL ? .left : .right)
            let previousWidth = timelineRange(of: context.previouslyFocusedItem).map { $0.upperBound - $0.lowerBound }
            let leavingViewportSizedItem = previousWidth.map {
                $0 <= horizontal.viewport && $0 + LiveTVLayout.cellGap >= horizontal.viewport
            } ?? false
            let target = horizontal.reveal(range, at: offset, forward: forward,
                                           leavingViewportSizedItem: leavingViewportSizedItem)
            if abs(target - offset) > 1 { moveTimeline(to: target, animated: true) }
            parentView?.didBrowseHorizontally()
            noteHorizontalMove()
        }

        private func configure(_ cell: Cell, row: LiveTVGuideRowID, prebuiltInput: PrototypeGuideGlassRowInput? = nil) {
            #if DEBUG
            let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("list.configure", frameSpanStart) }
            #endif
            guard let parentView, let swiftUIEnvironment else { return }
            if let make = parentView.glassRow {
                claim(row, for: cell)
                cell.owner = self
                let glass = cell.installGlass()
                glass.delegate = self
                glass.isLive = true
                cell.glassRowID = row
                guard let input = prebuiltInput ?? trackedGlassInput(row, make) else { return }
                #if DEBUG
                let appears = glass.model?.row != input.model.row
                let observer = swiftUIEnvironment.liveTVGuideOpenObserver
                glass.programmeAppeared = observer.map { observer in { observer.programmeAppeared($0) } }
                #endif
                var actions = input.actions
                if let details = swiftUIEnvironment.showGuideChannelDetails {
                    let channel = input.model.channel
                    actions.channelDetails = { details(channel) }
                }
                actions.addToMultiview = swiftUIEnvironment.addGuideChannelToMultiview
                frameSpan("row.apply") { glass.apply(input.model, actions: actions) }
                #if DEBUG
                if appears, let observer {
                    let channel = input.model.channel
                    observer.plateAppeared(channel, swiftUIEnvironment.liveTVGuideStationMarks.read(channel))
                }
                #endif
                cell.scrollingClip.isHidden = input.model.programs.isEmpty
                cell.setNeedsLayout()
                return
            }
            claim(row, for: cell)
            let revision = parentView.revision(row)
            let environment = RowEnvironment(swiftUIEnvironment, focusGate: focusGate)
            if cell.stationaryState?.id != row || cell.revision != revision {
                cell.revision = revision
                cell.stationaryHost = bind(cell.stationaryHost, to: &cell.stationaryState, in: cell.contentView,
                    row: row, content: parentView.stationaryContent(row), environment: environment)
                let hasProgrammePlane = parentView.hasProgrammePlane(row)
                if hasProgrammePlane {
                    cell.scrollingHost = bind(cell.scrollingHost, to: &cell.scrollingState, in: cell.scrollingClip,
                        row: row, content: parentView.scrollingContent(row), environment: environment)
                }
                cell.scrollingClip.isHidden = !hasProgrammePlane
                cell.contentView.bringSubviewToFront(cell.scrollingClip)
                cell.needsHostRender = true
                cell.setNeedsLayout()
            } else if cell.stationaryState?.environment != environment {
                cell.stationaryState?.environment = environment
                cell.scrollingState?.environment = environment
                cell.needsHostRender = true
                cell.setNeedsLayout()
            }
        }

        private func claim(_ row: LiveTVGuideRowID, for cell: Cell) {
            if let previous = cell.hostedRowID, previous != row, rowHosts[previous]?.cell === cell {
                rowHosts[previous] = nil
            }
            if let other = rowHosts[row]?.cell, other !== cell, other.hostedRowID == row {
                #if DEBUG
                releasedHostCount += 1
                #endif
                other.glass?.isLive = false
                other.glassRowID = nil
                other.stationaryState?.isLive = false
                other.scrollingState?.isLive = false
                other.revision = nil
                other.needsHostRender = true
                for host in other.hosts {
                    host.view.setNeedsLayout()
                    host.view.layoutIfNeeded()
                }
            }
            rowHosts[row] = RowHost(cell: cell)
            if rowHosts.count > 200 { rowHosts = rowHosts.filter { $0.value.cell != nil } }
        }

        private func bind<Content: View>(
            _ host: UIHostingController<HostedRow<Content>>?, to state: inout RowState<Content>?,
            in container: UIView, row: LiveTVGuideRowID, content: Content, environment: RowEnvironment
        ) -> UIHostingController<HostedRow<Content>> {
            if let host, let state, state.id == row {
                state.content = content
                state.environment = environment
                state.isLive = true
                return host
            }
            let next = RowState(id: row, content: content, environment: environment)
            state = next
            let root = HostedRow(state: next)
            if let host {
                host.rootView = root
                return host
            }
            let host = UIHostingController(rootView: root)
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            host.view.isOpaque = false
            container.addSubview(host.view)
            return host
        }

        private func scheduleRowEdgeSettle() {
            rowEdgeSettle?.cancel()
            rowEdgeSettle = LiveTVTimer.afterMain(seconds: 0.3) { [weak self] in self?.settleOnRowEdge() }
        }

        private func settleOnRowEdge() {
            let y = collectionView.contentOffset.y
            settledY = y
            guard collectionView.window != nil, positionedCollection.pendingPlacement == nil,
                  !collectionView.isTracking, !collectionView.isDecelerating, !scroller.isGliding,
                  let focus = NativeFocusRegion.frame(of: focusedItem, in: collectionView),
                  let stop = guideLayout.verticalStop(for: y, height: collectionView.bounds.height, keeping: focus),
                  abs(stop - y) > 0.5 else { return }
            settledY = stop
            let reduceMotion = swiftUIEnvironment?.accessibilityReduceMotion == true || UIAccessibility.isReduceMotionEnabled
            collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: stop), animated: !reduceMotion)
        }

        private var usesGlassRows: Bool { parentView?.glassRow != nil }
        private var scrollReportDeferred = false
        private var settledWork: LiveTVScheduledWork?
        private var reportsMotion = false

        func endMotionReport() {
            cancelSettled()
            guard reportsMotion else { return }
            reportsMotion = false
            parentView?.motionChanged(false)
        }

        private func noteHorizontalMove() {
            guard !reportsMotion else { return }
            parentView?.motionChanged(true)
            parentView?.motionChanged(false)
        }

        private func cancelSettled() {
            settledWork?.cancel()
            settledWork = nil
        }

        private func scheduleSettled() {
            cancelSettled()
            settledWork = LiveTVTimer.afterMain(seconds: PrototypeGuideMotion.settleDelay) { [weak self] in
                guard let self else { return }
                settledWork = nil
                guard cardRect == nil else { return }
                guard !scroller.isGliding, verticalHoldRecognizer?.isTrackingPress != true else {
                    scheduleSettled()
                    return
                }
                if usesGlassRows {
                    deliverGlassFocus()
                    flushStaleGlassRows()
                }
                if scrollReportDeferred { reportScroll() }
                if reportsMotion {
                    reportsMotion = false
                    parentView?.motionChanged(false)
                }
                if usesGlassRows { schedulePoolWarmup() }
            }
        }
        private var glassCache: [LiveTVGuideRowID: PrototypeGuideGlassRowInput] = [:]

        private var poolWarmupScheduled = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if usesGlassRows { schedulePoolWarmup() }
        }

        private func schedulePoolWarmup() {
            guard !poolWarmupScheduled else { return }
            poolWarmupScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                poolWarmupScheduled = false
                warmRowPools()
            }
        }

        private func warmRowPools() {
            #if DEBUG
            let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("list.warmPools", frameSpanStart) }
            #endif
            guard collectionView.window != nil, !scroller.isGliding, !reportsMotion, cardRect == nil,
                  verticalHoldRecognizer?.isTrackingPress != true else { return }
            let rows = collectionView.visibleCells.compactMap { ($0 as? Cell)?.glass }
            let target = PrototypeGuideCellWarmup.cellCount(busiestRow: rows.map(\.shownCellCount).max() ?? 0)
            let deadline = CACurrentMediaTime() + PrototypeGuideCellWarmup.slice
            for row in rows where !row.prewarm(to: target, until: deadline) {
                schedulePoolWarmup()
                return
            }
        }
        private var glassCacheKey: AnyHashable?
        private var glassFocused: LiveTVGuideFocusTarget?
        private var glassDelivered: LiveTVGuideFocusTarget?
        private var glassLossScheduled = false
        private var pendingFocus: LiveTVGuideFocusTarget?
        private var pendingRetryScheduled = false
        private var pendingRetries = 0
        private var redirectTarget: LiveTVGuideFocusTarget?
        private weak var redirectView: UIView?
        private var staleGlassRows: Set<LiveTVGuideRowID> = []
        private let dirtyGlassRowBuffer = LiveTVDirtyGlassRowBuffer()

        var glassRowDefersFocusLook: Bool { focusGate.isDeferred }

        func glassRow(_ row: PrototypeGuideGlassRow, focusChanged target: LiveTVGuideFocusTarget, isFocused: Bool) {
            var requested = false
            if isFocused {
                glassFocused = target
                requested = pendingFocus == target
                if let redirect = redirectTarget, redirect != target, pendingFocus == redirect {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, pendingFocus == redirect else { return }
                        requestFocus(redirect)
                    }
                } else if redirectTarget == nil, pendingFocus != nil, !requested {
                    pendingFocus = nil
                }
                redirectTarget = nil
                if requested { pendingFocus = nil }
            } else if glassFocused == target {
                glassFocused = nil
            }
            guard cardRect == nil || requested else { return }
            if requested, cardRect != nil || scroller.isGliding {
                scheduleSettled()
                return
            }
            if !requested, isFocused, glassDelivered != nil {
                scheduleSettled()
                return
            }
            if requested { cancelSettled() }
            else if settledWork != nil { return }
            if glassFocused != nil {
                deliverGlassFocus()
            } else if !glassLossScheduled {
                glassLossScheduled = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    glassLossScheduled = false
                    if cardRect == nil { deliverGlassFocus() }
                }
            }
        }


        private func deliverGlassFocus() {
            #if DEBUG
            let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("list.deliverFocus", frameSpanStart) }
            #endif
            guard let parentView, glassFocused != glassDelivered else { return }
            if cardRect != nil || scroller.isGliding {
                scheduleSettled()
                return
            }
            let previous = glassDelivered
            glassDelivered = glassFocused
            if let glassFocused {
                parentView.glassFocusChanged(glassFocused, true)
            } else if let previous {
                parentView.glassFocusChanged(previous, false)
            }
        }

        private func setFocusDeferred(_ deferred: Bool) {
            guard focusGate.isDeferred != deferred else { return }
            focusGate.isDeferred = deferred
            switch focusedItem {
            case let cell as PrototypeGuideGlassCell: cell.refreshFocusLook()
            case let plate as PrototypeGuideGlassPlate: plate.refreshFocusLook()
            default: break
            }
        }

        private func trackedGlassInput(
            _ row: LiveTVGuideRowID, _ make: (LiveTVGuideRowID) -> PrototypeGuideGlassRowInput?
        ) -> PrototypeGuideGlassRowInput? {
            let key = parentView?.glassInputs
            if key == nil || key != glassCacheKey {
                glassCache.removeAll(keepingCapacity: true)
                glassCacheKey = key
            }
            if key != nil, let cached = glassCache[row] { return cached }
            let buffer = dirtyGlassRowBuffer
            let input = withObservationTracking { frameSpan("list.rowInput") { make(row) } } onChange: { [weak self] in
                guard buffer.insert(row) else { return }
                DispatchQueue.main.async { self?.drainDirtyGlassRows() }
            }
            if key != nil, let input {
                if glassCache.count >= 256 {
                    let visible = Set(collectionView.visibleCells.compactMap { ($0 as? Cell)?.glassRowID })
                    glassCache = glassCache.filter { visible.contains($0.key) }
                }
                glassCache[row] = input
            }
            return input
        }

        private var defersGlassRowRefresh: Bool {
            cardRect != nil || scroller.isGliding || verticalHoldRecognizer?.isTrackingPress == true
        }

        private func drainDirtyGlassRows() {
            let rows = dirtyGlassRowBuffer.drain()
            guard !rows.isEmpty else { return }
            for row in rows {
                glassCache[row] = nil
                staleGlassRows.insert(row)
            }
            guard !defersGlassRowRefresh else {
                if settledWork == nil { scheduleSettled() }
                return
            }
            flushStaleGlassRows()
        }

        private func flushStaleGlassRows() {
            guard !staleGlassRows.isEmpty, !defersGlassRowRefresh,
                  let parentView, let make = parentView.glassRow else { return }
            #if DEBUG
            let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("list.rowsChanged", frameSpanStart) }
            #endif
            let rows = staleGlassRows
            staleGlassRows.removeAll(keepingCapacity: true)
            for case let cell as Cell in collectionView.visibleCells {
                guard let id = cell.glassRowID, rows.contains(id) else { continue }
                let previous = cell.glass?.model
                guard let input = trackedGlassInput(id, make), previous != input.model else { continue }
                configure(cell, row: id, prebuiltInput: input)
            }
        }

        private func inkGlassRows() {
            guard usesGlassRows else { return }
            let offset = collectionView.contentOffset
            let rect = cardRect.flatMap { focusCard.isHidden || focusCard.isPlate ? nil : $0.offsetBy(dx: offset.x, dy: offset.y) }
            let alpha = focusCard.alpha
            for case let cell as Cell in collectionView.visibleCells {
                guard let glass = cell.glass else { continue }
                let covered = rect.map { cell.frame.intersects($0) } ?? false
                if covered || glass.hasInk { glass.applyInk(card: covered ? rect : nil, in: collectionView, alpha: alpha) }
            }
        }

        func requestFocus(_ target: LiveTVGuideFocusTarget) {
            pendingRetries = 0
            requestFocus(target, scrolls: true)
        }

        private func requestFocus(_ target: LiveTVGuideFocusTarget, scrolls: Bool) {
            guard usesGlassRows, let index = indices[target.rowID] else { return }
            pendingFocus = target
            let path = IndexPath(item: index, section: 0)
            if scrolls, collectionView.cellForItem(at: path) == nil {
                collectionView.layoutIfNeeded()
                if collectionView.cellForItem(at: path) == nil {
                    parentView?.scrollController.scrollTo(target.rowID, anchor: .center)
                    collectionView.layoutIfNeeded()
                }
            }
            guard let cell = collectionView.cellForItem(at: path) as? Cell, cell.glassRowID == target.rowID,
                  let view = cell.glass?.focusView(for: target) else { return }
            view.superview?.layoutIfNeeded()
            moveFocus(to: view, target: target)
            if glassFocused != target, UIFocusSystem.focusSystem(for: collectionView)?.focusedItem === view {
                glassFocused = target
            }
            if glassFocused == target {
                pendingFocus = nil
                redirectTarget = nil
                deliverGlassFocus()
            }
        }

        private func schedulePendingFocusRetry() {
            guard !pendingRetryScheduled else { return }
            pendingRetryScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                pendingRetryScheduled = false
                guard let pendingFocus else { return }
                pendingRetries += 1
                guard PrototypeGuideFocusRetry.allows(attempt: pendingRetries) else {
                    self.pendingFocus = nil
                    pendingRetries = 0
                    return
                }
                requestFocus(pendingFocus, scrolls: false)
            }
        }

        private func moveFocus(to view: UIView, target: LiveTVGuideFocusTarget) {
            guard let system = UIFocusSystem.focusSystem(for: collectionView) else { return }
            redirectTarget = target
            redirectView = view
            defer { redirectView = nil }
            if (system.focusedItem as? UIView)?.isDescendant(of: collectionView) == true {
                system.requestFocusUpdate(to: self)
                system.updateFocusIfNeeded()
            } else {
                parentView?.requestListFocus()
            }
            if system.focusedItem === view { redirectTarget = nil }
        }

        fileprivate func preferredView(in cell: Cell? = nil) -> UIView? {
            let view = redirectView ?? redirectTarget.flatMap { target in
                indices[target.rowID].flatMap { index in
                    (collectionView.cellForItem(at: IndexPath(item: index, section: 0)) as? Cell)?.glass?.focusView(for: target)
                }
            }
            guard let view else { return nil }
            if let cell, !view.isDescendant(of: cell) { return nil }
            return view
        }

        override var preferredFocusEnvironments: [any UIFocusEnvironment] {
            if let view = preferredView() { return [view] }
            return super.preferredFocusEnvironments
        }

        override func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
            guard let row = redirectTarget?.rowID, let index = indices[row] else { return nil }
            return IndexPath(item: index, section: 0)
        }

        private var glides: Bool {
            swiftUIEnvironment?.accessibilityReduceMotion != true && !UIAccessibility.isReduceMotionEnabled
                && !UIAccessibility.isVoiceOverRunning
        }

        private var ownsVerticalMotion: Bool { cardRect != nil }

        private func revealOffset(row index: Int) -> CGFloat? {
            let height = collectionView.bounds.height
            guard rowIDs.indices.contains(index), height > 0 else { return nil }
            let margin = PrototypeGuideMotion.edgeRows
            let last = rowIDs.count - 1
            let path = { (item: Int) in IndexPath(item: min(last, max(0, item)), section: 0) }
            guard let above = guideLayout.layoutAttributesForItem(at: path(index - margin))?.frame,
                  let below = guideLayout.layoutAttributesForItem(at: path(index + margin))?.frame else { return nil }
            var y = scroller.isGliding ? scroller.destination : collectionView.contentOffset.y
            let bottom = below.maxY - LiveTVLayout.rowGap - height
            if y < bottom - 0.5 { y = guideLayout.verticalStop(for: bottom, height: height, movingDown: true) ?? bottom }
            let top = above.minY - guideLayout.lead
            if y > top + 0.5 { y = guideLayout.verticalStop(for: top, height: height, movingDown: false) ?? top }
            let maxY = max(0, guideLayout.collectionViewContentSize.height - height)
            return min(maxY, max(0, y))
        }

        private func glideToReveal(row index: Int) {
            guard let y = revealOffset(row: index) else { return }
            guard scroller.isGliding || abs(collectionView.contentOffset.y - y) >= 0.5 else { return }
            rowEdgeSettle?.cancel()
            settledY = y
            scroller.glide(to: y)
        }

        private func cardFrame(for item: (any UIFocusItem)?) -> CGRect? {
            guard let frame = NativeFocusRegion.frame(of: item, in: collectionView) else { return nil }
            guard timelineRange(of: item) != nil else { return frame }
            let geometry = guideLayout.horizontal
            let bounds = collectionView.bounds
            let lower = geometry.isRTL ? bounds.minX : bounds.minX + geometry.pinnedWidth
            let upper = geometry.isRTL ? bounds.maxX - geometry.pinnedWidth : bounds.maxX
            let minX = max(frame.minX, lower), maxX = min(frame.maxX, upper)
            return maxX > minX ? CGRect(x: minX, y: frame.minY, width: maxX - minX, height: frame.height) : frame
        }

        private func beginFocusCard(from item: any UIFocusItem) {
            cancelSettled()
            if !reportsMotion {
                reportsMotion = true
                parentView?.motionChanged(true)
            }
            cardLitAt = nil
            if cardRect == nil {
                guard let frame = cardFrame(for: item) else { return }
                let offset = collectionView.contentOffset
                cardRect = frame.offsetBy(dx: -offset.x, dy: -offset.y)
                cardVelocity = (0, 0, 0, 0)
                cardTime = CACurrentMediaTime()
                cardTarget = item
                cardIsHeld = false
                focusCard.style(isPlate: isInLeadingColumn(item))
                focusCard.alpha = 1
                focusCard.isHidden = false
                placeFocusCard()
                positionedCollection.locksVerticalOffset = true
            }
            setFocusDeferred(true)
            if cardLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(focusCardStep(_:)))
                link.add(to: .main, forMode: .common)
                cardLink = link
            }
        }

        @objc private func focusCardStep(_ link: CADisplayLink) {
            guard let shown = cardRect else { return endFocusCard() }
            #if DEBUG
            pacingProbe.noteMotion()
            #endif
            let now = CACurrentMediaTime()
            if let row = pendingHeldRow, !scroller.isGliding {
                pendingHeldRow = nil
                lastVerticalPress = now
                if rowIDs.indices.contains(row) { focusHeldRow(rowIDs[row]) }
                guideLayout.pinnedFocusIndex = nil
            }
            let offset = collectionView.contentOffset
            let destination = scroller.isGliding ? scroller.destination : offset.y
            let target = cardTarget as? any UIFocusItem
            let resting = cardFrame(for: target)?.offsetBy(dx: -offset.x, dy: -destination) ?? shown
            let time = link.targetTimestamp
            let dt = CGFloat(min(max(0, time - cardTime), 0.05))
            cardTime = time
            var v = cardVelocity
            let x = PrototypeGuideMotion.springStep(shown.minX, resting.minX, &v.0, dt)
            let y = PrototypeGuideMotion.springStep(shown.minY, resting.minY, &v.1, dt)
            let w = PrototypeGuideMotion.springStep(shown.width, resting.width, &v.2, dt)
            let h = PrototypeGuideMotion.springStep(shown.height, resting.height, &v.3, dt)
            let arrived = abs(x - resting.minX) < 0.5 && abs(y - resting.minY) < 0.5
                && abs(w - resting.width) < 0.5 && abs(h - resting.height) < 0.5
                && max(abs(v.0), abs(v.1), abs(v.2), abs(v.3)) < 20
            cardVelocity = arrived ? (0, 0, 0, 0) : v
            cardRect = arrived ? resting : CGRect(x: x, y: y, width: w, height: h)
            let alpha: CGFloat = cardIsHeld ? 0 : 1
            if focusCard.alpha != alpha {
                let next = focusCard.alpha + (alpha - focusCard.alpha) * (1 - exp(-45 * dt))
                focusCard.alpha = abs(next - alpha) < 0.02 ? alpha : next
            }
            placeFocusCard()
            if let lit = cardLitAt {
                if now - lit >= PrototypeGuideMotion.cardHandoff { endFocusCard() }
                return
            }
            let pause = cardIsHeld ? PrototypeGuideMotion.heldLightUpPause
                : tapsAreQuick ? PrototypeGuideMotion.quickTapLightUpPause : PrototypeGuideMotion.lightUpPause
            if arrived, !scroller.isGliding, pendingHeldRow == nil, acceleratedHoldIndex == nil,
               verticalHoldRecognizer?.isTrackingPress != true, target != nil, focusedItem === target,
               now - lastVerticalPress >= pause {
                setFocusDeferred(false)
                cardLitAt = now
            }
        }

        private func focusHeldRow(_ row: LiveTVGuideRowID) {
            if acceleratedHoldInLeadingColumn {
                parentView?.focusChannel?(row)
            } else if let focusRow = parentView?.focusAdjacentCurrent ?? parentView?.focusAcceleratedRow {
                focusRow(row)
            } else {
                parentView?.focusChannel?(row)
            }
        }

        private func placeFocusCard() {
            guard let rect = cardRect else { return }
            let offset = collectionView.contentOffset
            focusCard.place(rect.offsetBy(dx: offset.x, dy: offset.y))
            inkGlassRows()
            updateEdgeFade()
        }

        private func endFocusCard() {
            cardLink?.invalidate()
            cardLink = nil
            pendingHeldRow = nil
            cardLitAt = nil
            cardIsHeld = false
            cardTarget = nil
            if guideLayout.pinnedFocusIndex != nil { guideLayout.pinnedFocusIndex = nil }
            positionedCollection.locksVerticalOffset = false
            if cardRect != nil {
                cardRect = nil
                focusCard.isHidden = true
                focusCard.alpha = 1
            }
            setFocusDeferred(false)
            inkGlassRows()
            refreshFocusedFrame()
            updateEdgeFade()
            if usesGlassRows, !staleGlassRows.isEmpty, !defersGlassRowRefresh {
                flushStaleGlassRows()
            }
            if usesGlassRows || scrollReportDeferred || reportsMotion || !staleGlassRows.isEmpty { scheduleSettled() }
        }

        func stopVerticalMotion() {
            cancelVerticalHold()
            scroller.stop()
            if cardLink != nil || cardRect != nil || pendingHeldRow != nil { endFocusCard() }
        }

        func cancelVerticalHold() {
            acceleratedHoldTimer?.invalidate()
            acceleratedHoldTimer = nil
            acceleratedHoldIndex = nil
            verticalHoldRecognizer?.cancelActiveHold()
            if guideLayout.pinnedPressIndex != nil {
                guideLayout.pinnedPressIndex = nil
            }
        }

        var takesVerticalPresses: Bool {
            guard usesGlassRows, glides, let item = focusedItem, rowIndex(of: item) != nil else { return false }
            return isInLeadingColumn(item) || parentView?.focusAdjacentCurrent != nil
        }

        func moveVertically(down: Bool) -> Bool {
            guard takesVerticalPresses, let item = focusedItem, let index = rowIndex(of: item) else { return false }
            if pendingHeldRow != nil { return true }
            let next = index + (down ? 1 : -1)
            guard rowIDs.indices.contains(next) else { return false }
            if collectionView.cellForItem(at: IndexPath(item: next, section: 0)) == nil, cardRect != nil {
                pendingHeldRow = next
                glideToReveal(row: next)
                return true
            }
            guard let cell = collectionView.cellForItem(at: IndexPath(item: next, section: 0)) as? Cell,
                  cell.glassRowID == rowIDs[next], let glass = cell.glass,
                  let target = isInLeadingColumn(item) ? glass.plateTarget : glass.entryTarget,
                  let view = glass.focusView(for: target), view.canBecomeFocused else { return false }
            moveFocus(to: view, target: target)
            return UIFocusSystem.focusSystem(for: collectionView)?.focusedItem === view
        }

        private func prepareVerticalHold(movingDown: Bool) -> Bool {
            guard !rowIDs.isEmpty, let item = focusedItem, let index = rowIndex(of: item) else { return false }
            if let pending = pendingHeldRow,
               let next = PrototypeGuideVerticalScrollAccelerator.pendingLanding(
                   pending, rowCount: rowIDs.count, movingDown: movingDown
               ) {
                pendingHeldRow = next
                guideLayout.pinnedPressIndex = index
                acceleratedHoldMovingDown = movingDown
                acceleratedHoldInLeadingColumn = isLeadingColumnFocused
                tapsAreQuick = true
                lastVerticalPress = CACurrentMediaTime()
                glideToReveal(row: next)
                return true
            }
            if !movingDown, index == 0 { return false }
            if movingDown, index >= rowIDs.count - 1 { return false }
            guideLayout.pinnedPressIndex = index
            acceleratedHoldMovingDown = movingDown
            acceleratedHoldInLeadingColumn = isLeadingColumnFocused
            let now = CACurrentMediaTime()
            tapsAreQuick = cardRect != nil && now - lastVerticalPress < PrototypeGuideMotion.quickTapGap
            lastVerticalPress = now
            pendingHeldRow = nil
            if glides { beginFocusCard(from: item) }
            return true
        }

        private func activateVerticalHold(movingDown: Bool) {
            guard !rowIDs.isEmpty else { cancelVerticalHold(); return }
            let current = pendingHeldRow ?? rowIndex(of: focusedItem) ?? guideLayout.pinnedPressIndex ?? 0
            pendingHeldRow = nil
            if !movingDown, current == 0 { cancelVerticalHold(); return }
            if movingDown, current >= rowIDs.count - 1 { cancelVerticalHold(); return }
            acceleratedHoldMovingDown = movingDown
            acceleratedHoldInLeadingColumn = isLeadingColumnFocused
            acceleratedHoldIndex = current
            acceleratedHoldStartedAt = ProcessInfo.processInfo.systemUptime - PrototypeGuideVerticalScrollAccelerator.holdDelay
            if cardRect != nil {
                cardIsHeld = true
                guideLayout.pinnedFocusIndex = current
            }
            stepVerticalHold()
        }

        private func stepVerticalHold() {
            acceleratedHoldTimer?.invalidate()
            acceleratedHoldTimer = nil
            guard let current = acceleratedHoldIndex, !rowIDs.isEmpty else {
                endVerticalHold()
                return
            }
            let held = max(0, ProcessInfo.processInfo.systemUptime - acceleratedHoldStartedAt)
            let step = PrototypeGuideVerticalScrollAccelerator.step(heldDuration: held, rowCount: rowIDs.count)
            guard let targetIndex = PrototypeGuideVerticalScrollAccelerator.nextIndex(
                from: current, rowCount: rowIDs.count, step: step.rows, movingDown: acceleratedHoldMovingDown
            ) else {
                endVerticalHold()
                return
            }
            acceleratedHoldIndex = targetIndex
            lastVerticalPress = CACurrentMediaTime()
            if cardRect != nil {
                glideToReveal(row: targetIndex)
            } else {
                scrollAndFocusAcceleratedRow(at: targetIndex, movingDown: acceleratedHoldMovingDown)
            }
            let timer = Timer(timeInterval: step.interval, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.stepVerticalHold() }
            }
            RunLoop.main.add(timer, forMode: .common)
            acceleratedHoldTimer = timer
        }

        private func scrollAndFocusAcceleratedRow(at index: Int, movingDown: Bool) {
            guard rowIDs.indices.contains(index),
                  let rowFrame = guideLayout.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return }
            let height = collectionView.bounds.height
            let currentY = collectionView.contentOffset.y
            let maxY = max(0, collectionView.contentSize.height - height)
            var targetY = currentY
            if movingDown, rowFrame.maxY > currentY + height {
                let desired = min(maxY, max(0, rowFrame.maxY - height))
                targetY = guideLayout.verticalStop(for: desired, height: height, keeping: rowFrame) ?? desired
            } else if !movingDown, rowFrame.minY < currentY {
                let desired = min(maxY, max(0, rowFrame.minY - guideLayout.lead))
                targetY = guideLayout.verticalStop(for: desired, height: height, keeping: rowFrame) ?? desired
            }
            if abs(targetY - currentY) > 0.5 {
                rowEdgeSettle?.cancel()
                settledY = targetY
                collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: targetY), animated: false)
                collectionView.layoutIfNeeded()
            }
            let row = rowIDs[index]
            if acceleratedHoldInLeadingColumn {
                parentView?.focusChannel?(row)
            } else if let focusRow = parentView?.focusAdjacentCurrent ?? parentView?.focusAcceleratedRow {
                focusRow(row)
            } else {
                parentView?.focusChannel?(row)
            }
        }

        private func endVerticalHold() {
            acceleratedHoldTimer?.invalidate()
            acceleratedHoldTimer = nil
            let finalIndex = acceleratedHoldIndex
            acceleratedHoldIndex = nil
            if guideLayout.pinnedPressIndex != nil {
                guideLayout.pinnedPressIndex = nil
            }
            if let finalIndex, rowIDs.indices.contains(finalIndex), cardRect != nil {
                lastVerticalPress = CACurrentMediaTime()
                pendingHeldRow = finalIndex
            } else if let finalIndex, rowIDs.indices.contains(finalIndex) {
                let row = rowIDs[finalIndex]
                if acceleratedHoldInLeadingColumn {
                    parentView?.focusChannel?(row)
                } else if let focusRow = parentView?.focusAdjacentCurrent ?? parentView?.focusAcceleratedRow {
                    focusRow(row)
                }
            }
            scheduleRowEdgeSettle()
        }

        private var defersScrollReport: Bool {
            false
        }

        private func reportScroll() {
            guard !scrollReportScheduled else { return }
            scrollReportScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scrollReportScheduled = false
                if self.cardRect != nil || self.scroller.isGliding || self.defersScrollReport {
                    self.scrollReportDeferred = true
                    return
                }
                self.scrollReportDeferred = false
                guard let parentView = self.parentView,
                      parentView.scrollController.collection === self.collectionView, self.collectionView.window != nil,
                      self.positionedCollection.pendingPlacement == nil else { return }
                let row = self.anchor(atOffset: self.collectionView.contentOffset.y)?.row
                let y = self.collectionView.contentOffset.y + self.collectionView.adjustedContentInset.top
                if self.lastVerticalReport?.0 != row || self.lastVerticalReport?.1 != y {
                    self.lastVerticalReport = (row, y)
                    parentView.scrolled(row, y)
                }
                if let anchor = self.anchor(atOffset: self.collectionView.contentOffset.y) {
                    parentView.viewportChanged?(anchor.row, anchor.relativeOffset)
                }
            }
        }
    }

    final class Cell: UICollectionViewCell {
        private(set) var glass: PrototypeGuideGlassRow?
        var glassRowID: LiveTVGuideRowID?
        weak var owner: Controller?
        var hostedRowID: LiveTVGuideRowID? { glassRowID ?? stationaryState?.id }

        func installGlass() -> PrototypeGuideGlassRow {
            if let glass { return glass }
            let row = PrototypeGuideGlassRow()
            contentView.insertSubview(row.stationary, belowSubview: scrollingClip)
            scrollingClip.addSubview(row.programmes)
            glass = row
            return row
        }

        override var preferredFocusEnvironments: [any UIFocusEnvironment] {
            if let view = owner?.preferredView(in: self) { return [view] }
            return super.preferredFocusEnvironments
        }

        var stationaryHost: UIHostingController<HostedRow<Stationary>>?
        var scrollingHost: UIHostingController<HostedRow<Scrolling>>?
        var stationaryState: RowState<Stationary>?
        var scrollingState: RowState<Scrolling>?
        var revision: Revision?
        var hosts: [UIViewController] { [stationaryHost as UIViewController?, scrollingHost as UIViewController?].compactMap { $0 } }
        let scrollingClip: UIView = GuideTimelineClipView()
        private var attributes: LiveTVGuideCollectionLayout.RowAttributes?
        var needsHostRender = true
        #if DEBUG
        private(set) var hostRenderCount = 0
        #endif
        private var hostedSizes: [CGSize] = []

        override var canBecomeFocused: Bool { false }

        override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
            super.apply(layoutAttributes)
            attributes = layoutAttributes as? LiveTVGuideCollectionLayout.RowAttributes
            setNeedsLayout()
        }

        override func layoutSubviews() {
            #if DEBUG
            let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("cell.layout", frameSpanStart) }
            #endif
            super.layoutSubviews()
            guard let attributes else { return }
            let geometry = attributes.horizontal
            let x = attributes.physicalOffset
            let height = bounds.height
            stationaryHost?.view.frame = CGRect(x: x, y: 0, width: geometry.width, height: height)
            let clip = geometry.scrollingClip(at: x)
            scrollingClip.frame = CGRect(x: clip.minX, y: 0, width: clip.width, height: height)
            scrollingClip.bounds.origin.x = clip.minX
            if let glass {
                let stationary = CGRect(x: x, y: 0, width: geometry.width, height: height)
                let programmes = CGRect(x: geometry.isRTL ? 0 : geometry.pinnedWidth, y: 0,
                                        width: geometry.contentWidth - geometry.pinnedWidth, height: height)
                let resized = glass.stationary.bounds.size != stationary.size || glass.programmes.bounds.size != programmes.size
                glass.stationary.frame = stationary
                glass.programmes.frame = programmes
                if resized { glass.layoutPlanes() }
                glass.setOffset(geometry.logical(x))
                return
            }
            scrollingHost?.view.frame = CGRect(x: geometry.isRTL ? 0 : geometry.pinnedWidth, y: 0,
                width: geometry.contentWidth - geometry.pinnedWidth, height: height)
            let sizes = [stationaryHost?.view.bounds.size ?? .zero, scrollingHost?.view.bounds.size ?? .zero]
            guard needsHostRender || sizes != hostedSizes else { return }
            needsHostRender = false
            hostedSizes = sizes
            #if DEBUG
            hostRenderCount += 1
            #endif
            stationaryHost?.view.layoutIfNeeded()
            scrollingHost?.view.layoutIfNeeded()
        }

        override func preferredLayoutAttributesFitting(_ layoutAttributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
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
            scrollingClip.clipsToBounds = true
            contentView.addSubview(scrollingClip)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }
}

private final class GuideCollectionView: UICollectionView {
    override func focusItems(in rect: CGRect) -> [any UIFocusItem] {
        guard let layout = collectionViewLayout as? LiveTVGuideCollectionLayout else { return super.focusItems(in: rect) }
        layout.answersOnlyViewport = true
        layout.cutQuery = false
        let items = super.focusItems(in: rect)
        layout.answersOnlyViewport = false
        if layout.cutQuery { layout.invalidateLayout() }
        return items
    }

    var locksVerticalOffset = false
    private var ownedVerticalWrites = 0

    func owningVerticalOffset(_ body: () -> Void) {
        ownedVerticalWrites += 1
        defer { ownedVerticalWrites -= 1 }
        body()
    }

    private func admitted(_ offset: CGPoint) -> CGPoint {
        guard locksVerticalOffset, ownedVerticalWrites == 0, !isTracking else { return offset }
        let current = super.contentOffset.y
        let maximum = max(0, contentSize.height - bounds.height)
        guard current >= 0, current <= maximum else { return offset }
        return CGPoint(x: offset.x, y: current)
    }

    static let timelineDuration: TimeInterval = 0.1
    private var timelineAnimator: UIViewPropertyAnimator?
    private var timelineTarget: CGFloat?
    var animatingTimelineX: CGFloat? { timelineAnimator == nil ? nil : timelineTarget }
    var pendingPlacement: (index: Int, relativeOffset: CGFloat)?
    var attached: (() -> Void)?
    var detached: (() -> Void)?
    var placed: (() -> Void)?
    var failedFocusMove: ((UIFocusUpdateContext) -> Void)?
    #if DEBUG
    var didLayout: (() -> Void)?
    #endif

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let center = NotificationCenter.default
        let notification = UIFocusSystem.movementDidFailNotification
        center.removeObserver(self, name: notification, object: nil)
        guard window != nil else { stopTimelineMove(at: .end); detached?(); return }
        center.addObserver(self, selector: #selector(focusMovementFailed(_:)), name: notification, object: nil)
        attached?()
    }

    @objc private func focusMovementFailed(_ notification: Notification) {
        guard let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey]
                as? UIFocusUpdateContext else { return }
        failedFocusMove?(context)
    }

    override func layoutSubviews() {
        #if DEBUG
        let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("collection.layout", frameSpanStart) }
        #endif
        let placing = pendingPlacement != nil && !bounds.isEmpty
        defer { if placing { placed?() } }
        if let placement = pendingPlacement, !bounds.isEmpty {
            pendingPlacement = nil
            let layout = collectionViewLayout
            if let frame = layout.layoutAttributesForItem(at: IndexPath(item: placement.index, section: 0))?.frame {
                let size = layout.collectionViewContentSize
                contentSize = size
                var top = min(max(0, frame.minY + placement.relativeOffset), max(0, size.height - bounds.height))
                if contentOffset.y != top { contentOffset.y = top }
            }
        }
        super.layoutSubviews()
        #if DEBUG
        didLayout?()
        #endif
    }

    override var frame: CGRect {
        get { super.frame }
        set {
            let offset = super.contentOffset.y
            let resized = !bounds.isEmpty && newValue.size != super.frame.size
            super.frame = newValue
            guard resized else { return }
            let restored = min(offset, max(0, contentSize.height - bounds.height))
            if super.contentOffset.y != restored { contentOffset.y = restored }
        }
    }

    private var isMovingTimeline = false

    private var admitsHorizontal: Bool {
        isMovingTimeline
    }

    override var contentOffset: CGPoint {
        get { super.contentOffset }
        set {
            let current = super.contentOffset
            let proposed = admitted(CGPoint(x: admitsHorizontal ? newValue.x : current.x, y: newValue.y))
            if proposed != current { super.contentOffset = proposed }
        }
    }

    override func setContentOffset(_ contentOffset: CGPoint, animated: Bool) {
        let proposed = admitted(CGPoint(x: admitsHorizontal ? contentOffset.x : super.contentOffset.x, y: contentOffset.y))
        if proposed != super.contentOffset { super.setContentOffset(proposed, animated: animated) }
    }

    func moveTimeline(toX x: CGFloat, animated: Bool) {
        let current = super.contentOffset.x
        guard animated, window != nil, abs(x - current) > 1 else {
            stopTimelineMove(at: .end)
            setTimelineX(x)
            return
        }
        stopTimelineMove(at: .current)
        let animator = UIViewPropertyAnimator(duration: Self.timelineDuration, curve: .easeOut) { [self] in
            setTimelineX(x)
            layoutIfNeeded()
        }
        animator.isInterruptible = true
        animator.addCompletion { [weak self, weak animator] _ in
            if self?.timelineAnimator === animator { self?.timelineAnimator = nil }
        }
        timelineAnimator = animator
        timelineTarget = x
        animator.startAnimation()
    }


    private func setTimelineX(_ x: CGFloat) {
        guard super.contentOffset.x != x else { return }
        isMovingTimeline = true
        defer { isMovingTimeline = false }
        super.setContentOffset(CGPoint(x: x, y: super.contentOffset.y), animated: false)
    }

    private func stopTimelineMove(at position: UIViewAnimatingPosition = .end) {
        guard let animator = timelineAnimator else { return }
        timelineAnimator = nil
        animator.stopAnimation(false)
        animator.finishAnimation(at: position)
    }
}


private final class GuideTimelineClipView: UIView {}

private final class LiveTVDirtyGlassRowBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var rows: Set<LiveTVGuideRowID> = []
    private var scheduled = false

    func insert(_ row: LiveTVGuideRowID) -> Bool {
        lock.withLock {
            rows.insert(row)
            guard !scheduled else { return false }
            scheduled = true
            return true
        }
    }

    func drain() -> Set<LiveTVGuideRowID> {
        lock.withLock {
            scheduled = false
            let drained = rows
            rows.removeAll(keepingCapacity: true)
            return drained
        }
    }
}

private final class GuideHorizontalPressRecognizer: UIGestureRecognizer {
    enum Action {
        case onPress(() -> Void)
        case onRelease(() -> Void)
    }

    private let actionForPress: (UIPress.PressType) -> Action?
    private var consumedPress: UIPress?
    private var releaseAction: (() -> Void)?

    init(actionForPress: @escaping (UIPress.PressType) -> Action?) {
        self.actionForPress = actionForPress
        super.init(target: nil, action: nil)
        allowedPressTypes = [NSNumber(value: UIPress.PressType.leftArrow.rawValue), NSNumber(value: UIPress.PressType.rightArrow.rawValue)]
        allowedTouchTypes = []
        cancelsTouchesInView = true
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { consumedPress != nil }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func shouldBeRequiredToFail(by otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let view, let ancestor = otherGestureRecognizer.view,
              view !== ancestor, view.isDescendant(of: ancestor) else { return false }
        return otherGestureRecognizer.allowedPressTypes.contains {
            $0.intValue == UIPress.PressType.leftArrow.rawValue || $0.intValue == UIPress.PressType.rightArrow.rawValue
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard let press = presses.first(where: { $0.type == .leftArrow || $0.type == .rightArrow }),
              DetailTransitionNavigation.navigationInputEpoch(in: view) != nil else {
            state = .failed
            return
        }
        guard let action = actionForPress(press.type) else { state = .failed; return }
        consumedPress = press
        switch action {
        case .onPress(let page):
            state = .began
            page()
        case .onRelease(let release):
            releaseAction = release
            state = .began
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard let consumedPress, presses.contains(where: { $0 === consumedPress }) else { return }
        let action = releaseAction
        state = .ended
        action?()
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) { state = .cancelled }

    override func reset() {
        consumedPress = nil
        releaseAction = nil
        super.reset()
    }
}

struct PrototypeGuideVerticalScrollAccelerator {
    struct Step: Equatable {
        let rows: Int
        let interval: TimeInterval
    }

    static let holdDelay: TimeInterval = 0.35

    static func step(heldDuration: TimeInterval, rowCount: Int) -> Step {
        if heldDuration >= 4.0, rowCount > 1_500 {
            return Step(rows: 40, interval: 0.050)
        }
        if heldDuration >= 2.8, rowCount > 400 {
            return Step(rows: 15, interval: 0.050)
        }
        if heldDuration >= 1.8, rowCount > 120 {
            return Step(rows: 5, interval: 0.055)
        }
        if heldDuration >= 1.0, rowCount > 40 {
            return Step(rows: 2, interval: 0.065)
        }
        return Step(rows: 1, interval: 0.085)
    }

    static func nextIndex(from current: Int, rowCount: Int, step: Int, movingDown: Bool) -> Int? {
        guard rowCount > 0, step > 0 else { return nil }
        let clampedCurrent = min(rowCount - 1, max(0, current))
        let target = movingDown
            ? min(rowCount - 1, clampedCurrent + step)
            : max(0, clampedCurrent - step)
        return target == clampedCurrent ? nil : target
    }

    static func pendingLanding(_ pending: Int, rowCount: Int, movingDown: Bool) -> Int? {
        guard (0..<rowCount).contains(pending) else { return nil }
        return min(rowCount - 1, max(0, pending + (movingDown ? 1 : -1)))
    }
}

private final class GuideVerticalHoldRecognizer: UIGestureRecognizer {
    private let shouldBeginTracking: (Bool) -> Bool
    private let takesPresses: () -> Bool
    private let takePress: (Bool) -> Bool
    private var tookPress = false
    private let onHoldActivated: (Bool) -> Void
    private let onHoldEnded: () -> Void
    private var trackedPress: UIPress?
    private var movingDown = true
    private var armTimer: Timer?
    private var isHoldActive = false

    init(
        shouldBeginTracking: @escaping (Bool) -> Bool,
        takesPresses: @escaping () -> Bool,
        takePress: @escaping (Bool) -> Bool,
        onHoldActivated: @escaping (Bool) -> Void,
        onHoldEnded: @escaping () -> Void
    ) {
        self.shouldBeginTracking = shouldBeginTracking
        self.takesPresses = takesPresses
        self.takePress = takePress
        self.onHoldActivated = onHoldActivated
        self.onHoldEnded = onHoldEnded
        super.init(target: nil, action: nil)
        allowedPressTypes = [
            NSNumber(value: UIPress.PressType.upArrow.rawValue),
            NSNumber(value: UIPress.PressType.downArrow.rawValue)
        ]
        allowedTouchTypes = []
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    var isTrackingPress: Bool { trackedPress != nil }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { isHoldActive || tookPress }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func shouldBeRequiredToFail(by otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard takesPresses(), let view, let ancestor = otherGestureRecognizer.view,
              view !== ancestor, view.isDescendant(of: ancestor) else { return false }
        return otherGestureRecognizer.allowedPressTypes.contains {
            $0.intValue == UIPress.PressType.upArrow.rawValue || $0.intValue == UIPress.PressType.downArrow.rawValue
        }
    }

    func cancelActiveHold() {
        armTimer?.invalidate()
        armTimer = nil
        trackedPress = nil
        let wasActive = isHoldActive || tookPress
        isHoldActive = false
        tookPress = false
        if wasActive, state == .began || state == .changed {
            state = .cancelled
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard trackedPress == nil,
              let press = presses.first(where: { $0.type == .upArrow || $0.type == .downArrow }) else {
            return
        }
        let down = press.type == .downArrow
        let mayTake = takesPresses()
        guard shouldBeginTracking(down) else {
            state = .failed
            return
        }
        if takePress(down) {
            tookPress = true
            state = .began
        } else if mayTake {
            state = .failed
            onHoldEnded()
            return
        }
        trackedPress = press
        movingDown = down
        armTimer?.invalidate()
        let timer = Timer(timeInterval: PrototypeGuideVerticalScrollAccelerator.holdDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.armTimerFired() }
        }
        RunLoop.main.add(timer, forMode: .common)
        armTimer = timer
    }

    private func armTimerFired() {
        armTimer = nil
        guard trackedPress != nil, !isHoldActive else { return }
        isHoldActive = true
        state = tookPress ? .changed : .began
        onHoldActivated(movingDown)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard let trackedPress, presses.contains(where: { $0 === trackedPress }) else { return }
        finishHold(cancelled: false)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard let trackedPress, presses.contains(where: { $0 === trackedPress }) else { return }
        finishHold(cancelled: true)
    }

    private func finishHold(cancelled: Bool) {
        armTimer?.invalidate()
        armTimer = nil
        trackedPress = nil
        let wasActive = isHoldActive || tookPress
        isHoldActive = false
        tookPress = false
        onHoldEnded()
        if wasActive {
            state = cancelled ? .cancelled : .ended
        } else {
            state = .failed
        }
    }

    override func reset() {
        armTimer?.invalidate()
        armTimer = nil
        trackedPress = nil
        isHoldActive = false
        tookPress = false
        super.reset()
    }
}
enum PrototypeGuideMotion {
    static let edgeRows = 1
    static let settleDelay: CFTimeInterval = 0.2
    static let lightUpPause: CFTimeInterval = 0.25
    static let quickTapLightUpPause: CFTimeInterval = 0.5
    static let quickTapGap: CFTimeInterval = 0.7
    static let heldLightUpPause: CFTimeInterval = 0.15
    static let cardHandoff: CFTimeInterval = 0.05
    static let cardFrequency: CGFloat = 2 * .pi / 0.16

    static func springStep(_ position: CGFloat, _ target: CGFloat, _ velocity: inout CGFloat, _ dt: CGFloat) -> CGFloat {
        let omega = cardFrequency
        let offset = position - target
        let decay = exp(-omega * dt)
        let slope = velocity + omega * offset
        velocity = (velocity - omega * slope * dt) * decay
        return target + (offset + slope * dt) * decay
    }
}

@MainActor
final class PrototypeGuideVerticalScroller: NSObject {
    weak var scrollView: UIScrollView?
    private var link: CADisplayLink?
    private(set) var destination: CGFloat = 0
    private var goal: CGFloat = 0
    private var goalSpeed: CGFloat = 0
    private var lastGlide: CFTimeInterval = 0
    private var position: CGFloat = 0
    private var velocity: CGFloat = 0
    private var time: CFTimeInterval = 0
    private let stiffness: CGFloat = 2 * .pi / 0.18

    var isGliding: Bool { link != nil }

    static func goalDuration(sincePreviousMove interval: TimeInterval?) -> TimeInterval {
        guard let interval, interval < 0.3 else { return 0.12 }
        return min(max(interval, 0.05), 0.2)
    }

    func glide(to y: CGFloat, now: CFTimeInterval = CACurrentMediaTime()) {
        if link != nil, y == destination { return }
        let duration = Self.goalDuration(sincePreviousMove: link == nil ? nil : now - lastGlide)
        lastGlide = now
        if link == nil {
            velocity = 0
            position = scrollView?.contentOffset.y ?? y
            goal = position
            time = now
            let link = CADisplayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        destination = y
        goalSpeed = abs(destination - goal) / CGFloat(duration)
    }

    func stop() {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        velocity = 0
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let scrollView else { return stop() }
        let now = link.targetTimestamp
        let dt = CGFloat(min(max(0, now - time), 1.0 / 20))
        time = now
        let remaining = destination - goal
        let walk = goalSpeed * dt
        goal = abs(remaining) <= walk ? destination : goal + (remaining < 0 ? -walk : walk)
        let omega = stiffness
        if abs(scrollView.contentOffset.y - position) > 1 { position = scrollView.contentOffset.y }
        let delta = position - goal
        let decay = exp(-omega * dt)
        let nextDelta = (delta + (velocity + omega * delta) * dt) * decay
        velocity = (velocity - omega * (velocity + omega * delta) * dt) * decay
        let done = goal == destination && abs(nextDelta) < 0.25 && abs(velocity) < 10
        position = done ? goal : goal + nextDelta
        let offset = CGPoint(x: scrollView.contentOffset.x, y: position)
        if let guide = scrollView as? GuideCollectionView {
            guide.owningVerticalOffset { guide.contentOffset = offset }
        } else {
            scrollView.contentOffset = offset
        }
        if done { stop() }
    }
}

final class PrototypeGuideFocusCard: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        layer.zPosition = 1_000
        layer.cornerCurve = .continuous
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private(set) var isPlate = false

    func style(isPlate: Bool) {
        self.isPlate = isPlate
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundColor = isPlate ? UIColor.white.withAlphaComponent(PrototypePlayingGlass.focusedPlateFillOpacity) : .white
        layer.cornerRadius = isPlate ? LiveTVLayout.rowRadius : LiveTVLayout.programRadius
        CATransaction.commit()
    }

    func place(_ rect: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = rect
        CATransaction.commit()
    }
}
#endif
