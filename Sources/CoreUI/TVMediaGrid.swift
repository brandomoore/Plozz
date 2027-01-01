#if os(tvOS)
import CoreModels
import SwiftUI
import UIKit

package final class TVMediaGridView: UICollectionView, UICollectionViewDataSource, UICollectionViewDelegate {
    private let flow = UICollectionViewFlowLayout()
    private let header = UIHostingController(rootView: AnyView(EmptyView()))
    private let footer = UIHostingController(rootView: AnyView(EmptyView()))
    private let navigationID = UUID()
    private let presses = PosterGridPresses()
    private weak var navigation: TopNavigationScroll?
    private var headerHeight: CGFloat = 0
    private var footerHeight: CGFloat = 0
    private var hasFooter = false
    private var needsFooterMeasurement = false
    private var measuredWidth: CGFloat = 0
    private var lastFocusedIndex: IndexPath?
    private let mediaMenu = TVMediaMenu()
    private var environment = EnvironmentValues()
    private var total = 0
    package var requestedFocusIndex: IndexPath?
    package var configure: ((NativeTVLibraryCell, Int) -> Void)?
    package var willDisplay: ((NativeTVLibraryCell, IndexPath) -> Void)?
    package var didEndDisplaying: ((NativeTVLibraryCell, IndexPath) -> Void)?
    package var onScroll: ((CGFloat) -> Void)?
    package var onFocus: ((UICollectionViewFocusUpdateContext) -> Void)?
    package var onSelect: ((MediaItem, Int) -> Void)?

    package init() {
        super.init(frame: .zero, collectionViewLayout: flow)
        backgroundColor = .clear
        clipsToBounds = false
        contentInsetAdjustmentBehavior = .never
        dataSource = self
        delegate = self
        register(NativeTVLibraryCell.self, forCellWithReuseIdentifier: "poster")
        for kind in [UICollectionView.elementKindSectionHeader, UICollectionView.elementKindSectionFooter] {
            register(UICollectionReusableView.self, forSupplementaryViewOfKind: kind, withReuseIdentifier: kind)
        }
    }

    package required init?(coder: NSCoder) { nil }

    package func install(in owner: UIViewController) {
        owner.view.backgroundColor = .clear
        owner.view.addSubview(self)
        for host in [header, footer] {
            owner.addChild(host)
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            host.didMove(toParent: owner)
        }
    }

    package func updateChrome(header: AnyView, footer: AnyView? = nil, environment: EnvironmentValues) {
        self.environment = environment
        semanticContentAttribute = environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
        self.header.rootView = measured(header, isHeader: true)
        hasFooter = footer != nil
        needsFooterMeasurement = hasFooter
        if let footer { self.footer.rootView = measured(footer, isHeader: false) }
        if window != nil { bindNavigation(environment.plozzTopNavigationScroll) }
    }

    private func measured(_ content: AnyView, isHeader: Bool) -> AnyView {
        AnyView(content.fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] height in
                guard let self, height.isFinite, height >= 0,
                      abs((isHeader ? self.headerHeight : self.footerHeight) - height) > 0.5 else { return }
                if isHeader { self.headerHeight = height } else { self.footerHeight = height }
                self.superview?.setNeedsLayout()
            })
    }

    package func collectionView(
        _ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath
    ) -> UICollectionReusableView {
        let container = dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: kind, for: indexPath)
        let host = kind == UICollectionView.elementKindSectionHeader ? header : footer
        if host.view.superview !== container {
            let content = host.view!
            content.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                content.topAnchor.constraint(equalTo: container.topAnchor),
                content.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }
        return container
    }

    package func layoutGrid(
        columns: Int, style: PosterCardView.Style, leading: CGFloat, trailing: CGFloat,
        environment: EnvironmentValues
    ) {
        guard bounds.width > 0 else { return }
        let metrics = environment.plozzMetrics
        let count = max(1, columns)
        let usable = bounds.width - leading - trailing - CGFloat(count - 1) * metrics.gridSpacing
        let width = max(1, floor(usable / CGFloat(count)))
        let size = CGSize(width: width, height: NativeTVLibraryCell.height(for: width, environment: environment, style: style))
        let proposal = CGSize(width: bounds.width, height: .greatestFiniteMagnitude)
        if measuredWidth != bounds.width || headerHeight <= 0 {
            headerHeight = header.sizeThatFits(in: proposal).height
        }
        if hasFooter, needsFooterMeasurement || measuredWidth != bounds.width {
            footerHeight = footer.sizeThatFits(in: proposal).height
            needsFooterMeasurement = false
        }
        measuredWidth = bounds.width
        let headerSize = CGSize(width: bounds.width, height: ceil(headerHeight))
        let footerSize = hasFooter ? CGSize(width: bounds.width, height: ceil(footerHeight)) : .zero
        let insets = UIEdgeInsets(
            top: metrics.sectionTitleSpacing, left: leading,
            bottom: PlozzTheme.Metrics.screenVerticalPadding, right: trailing)
        if flow.itemSize != size || flow.headerReferenceSize != headerSize || flow.footerReferenceSize != footerSize
            || flow.sectionInset != insets || flow.minimumLineSpacing != metrics.gridSpacing {
            flow.itemSize = size
            flow.minimumInteritemSpacing = metrics.gridSpacing
            flow.minimumLineSpacing = metrics.gridSpacing
            flow.sectionInset = insets
            flow.headerReferenceSize = headerSize
            flow.footerReferenceSize = footerSize
            flow.invalidateLayout()
        }
        if window != nil { bindNavigation(environment.plozzTopNavigationScroll) }
    }

    package func updateCount(to total: Int, reset: Bool) {
        let previous = self.total
        if reset || (previous == 0 && total > 0) {
            self.total = total
            requestedFocusIndex = nil
            lastFocusedIndex = nil
            mediaMenu.cancel()
            reloadData()
            setContentOffset(CGPoint(x: 0, y: -contentInset.top), animated: false)
        } else if previous != total {
            if let lastFocusedIndex, lastFocusedIndex.item >= total {
                self.lastFocusedIndex = total > 0 ? IndexPath(item: total - 1, section: 0) : nil
            }
            UIView.performWithoutAnimation {
                performBatchUpdates {
                    self.total = total
                    if total > previous {
                        self.insertItems(at: (previous..<total).map { IndexPath(item: $0, section: 0) })
                    } else {
                        self.deleteItems(at: (total..<previous).map { IndexPath(item: $0, section: 0) })
                    }
                }
            }
        }
    }

    fileprivate func updateShelf(from previous: [MediaItem], to items: [MediaItem], placeholders: Int) {
        let count = items.count + placeholders
        guard total > 0, !items.isEmpty else {
            updateCount(to: count, reset: true)
            return
        }
        let oldPath = lastFocusedIndex
        let hadFocus = oldPath.flatMap { cellForItem(at: $0) }?.isFocused == true
        var destination = oldPath
        if let oldPath, previous.indices.contains(oldPath.item) {
            let id = previous[oldPath.item].stablePresentationID
            if !items.indices.contains(oldPath.item) || items[oldPath.item].stablePresentationID != id {
                let index = items.firstIndex { $0.stablePresentationID == id } ?? min(oldPath.item, items.count - 1)
                destination = IndexPath(item: index, section: 0)
            }
        }
        let reload = count != total && !zip(previous, items).allSatisfy {
            $0.stablePresentationID == $1.stablePresentationID
        }
        if reload {
            total = count
            reloadData()
        } else {
            updateCount(to: count, reset: false)
        }
        lastFocusedIndex = destination
        guard hadFocus, let destination, reload || destination != oldPath else { return }
        requestedFocusIndex = destination
        defer { requestedFocusIndex = nil }
        scrollToItem(at: destination, at: [], animated: false)
        layoutIfNeeded()
        let system = UIFocusSystem.focusSystem(for: self)
        system?.requestFocusUpdate(to: self)
        system?.updateFocusIfNeeded()
    }

    package func stop() {
        presses.left()
        bindNavigation(nil)
    }

    package func bindNavigation(_ target: TopNavigationScroll?) {
        guard navigation !== target else { return }
        navigation?.unregister(source: navigationID)
        navigation = target
        target?.register(source: navigationID, offset: contentOffset.y + adjustedContentInset.top) { [weak self] in
            guard let self else { return }
            self.requestedFocusIndex = nil
            self.lastFocusedIndex = nil
            self.setContentOffset(CGPoint(x: 0, y: -self.adjustedContentInset.top), animated: false)
        }
    }

    package func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let offset = contentOffset.y + adjustedContentInset.top
        navigation?.update(offset: offset, source: navigationID)
        onScroll?(offset)
    }

    // UIKit can retain a focused cell outside the viewport, so cell presence alone doesn't
    // establish visibility.
    package var visibleRange: ClosedRange<Int>? {
        Self.visibleRange(of: total, in: flow, showing: bounds)
    }

    static func visibleRange(
        of total: Int, in layout: UICollectionViewFlowLayout, showing bounds: CGRect
    ) -> ClosedRange<Int>? {
        guard total > 0, let first = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.frame,
              first.width > 0, first.height > 0, first.minY < bounds.maxY else { return nil }
        let across = layout.collectionViewContentSize.width - layout.sectionInset.left - layout.sectionInset.right
        let columns = max(1, Int((across + layout.minimumInteritemSpacing) / (first.width + layout.minimumInteritemSpacing)))
        let pitch = first.height + layout.minimumLineSpacing
        let top = bounds.minY < first.maxY ? 0 : Int((bounds.minY - first.maxY) / pitch) + 1
        let bottom = Int(((bounds.maxY - first.minY) / pitch).rounded(.up)) - 1
        guard top <= bottom, top * columns < total else { return nil }
        return top * columns...min(total, (bottom + 1) * columns) - 1
    }

    package func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        total
    }

    package func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        guard let cell = dequeueReusableCell(withReuseIdentifier: "poster", for: indexPath) as? NativeTVLibraryCell else {
            preconditionFailure("Expected a registered native poster cell")
        }
        configure?(cell, indexPath.item)
        return cell
    }

    package func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt path: IndexPath) {
        guard let cell = cell as? NativeTVLibraryCell else { return }
        willDisplay?(cell, path)
    }

    package func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt path: IndexPath) {
        guard let cell = cell as? NativeTVLibraryCell else { return }
        didEndDisplaying?(cell, path)
        cell.cancelArtwork()
    }

    package func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
        if let requestedFocusIndex { return requestedFocusIndex }
        let visible = indexPathsForVisibleItems.filter {
            cellForItem(at: $0)?.canBecomeFocused == true
                && layoutAttributesForItem(at: $0)?.frame.intersects(bounds) == true
        }
        if let lastFocusedIndex, visible.contains(lastFocusedIndex) { return lastFocusedIndex }
        return visible.min() ?? lastFocusedIndex
    }

    package func collectionView(
        _ collectionView: UICollectionView, didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
        with coordinator: UIFocusAnimationCoordinator
    ) {
        if let path = context.nextFocusedIndexPath {
            lastFocusedIndex = path
            presses.moved(in: self)
        } else {
            presses.left()
        }
        onFocus?(context)
    }

    package func collectionView(_ collectionView: UICollectionView, canFocusItemAt indexPath: IndexPath) -> Bool {
        environment.isEnabled && (cellForItem(at: indexPath)?.canBecomeFocused ?? true)
    }

    private func selectableCell(at path: IndexPath) -> NativeTVLibraryCell? {
        guard environment.isEnabled, let cell = cellForItem(at: path) as? NativeTVLibraryCell,
              cell.canBecomeFocused, cell.item != nil else { return nil }
        return cell
    }

    package func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        selectableCell(at: indexPath) != nil
    }

    package func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let cell = selectableCell(at: indexPath), let item = cell.item else { return }
        cell.prepareForSelection()
        onSelect?(item, indexPath.item)
    }

    package func collectionView(
        _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let path = indexPaths.first, let item = selectableCell(at: path)?.item else { return nil }
        return mediaMenu.configuration(for: item, environment: environment) { [weak self] in self?.environment }
    }

    package func collectionView(
        _ collectionView: UICollectionView, willEndContextMenuInteraction configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        mediaMenu.finish(animator: animator)
    }
}

@MainActor
final class TVMediaMenu {
    private var pendingNavigation: (() -> Void)?

    func cancel() { pendingNavigation = nil }

    func configuration(
        for item: MediaItem, environment: EnvironmentValues, current: @escaping () -> EnvironmentValues?
    ) -> UIContextMenuConfiguration? {
        guard let handler = environment.mediaItemActionHandler else { return nil }
        let context = environment.mediaItemActionContext
        let navigator = environment.mediaItemNavigator
        let actions = handler.actions(for: item, context: context).filter { !$0.isNavigation || navigator != nil }
        guard !actions.isEmpty else { return nil }
        let locale = environment.locale
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let makeAction: (MediaItemAction) -> UIAction = { action in
                let menuAction = UIAction(
                    title: NativePosterText.localized(action.title).resolve(locale: locale),
                    image: UIImage(systemName: action.systemImage),
                    attributes: action.isDestructive ? .destructive : []
                ) { [weak self] _ in
                    guard let self, let live = current(), live.isEnabled, live.mediaItemActionHandler === handler,
                          live.mediaItemNavigator == navigator else { return }
                    if action.isNavigation {
                        guard let target = item.navigationTarget(for: action) else { return }
                        self.pendingNavigation = {
                            guard let live = current(), live.isEnabled, live.mediaItemActionHandler === handler,
                                  live.mediaItemNavigator == navigator else { return }
                            navigator?(target)
                        }
                    } else {
                        handler.perform(action, on: item, context: context)
                    }
                }
                if let value = action.accessibilityState {
                    menuAction.accessibilityValue = NativePosterText.localized(value).resolve(locale: locale)
                }
                return menuAction
            }
            let main = actions.filter { !$0.isSetApartInMenu }.map(makeAction)
            let separate = actions.filter(\.isSetApartInMenu).map(makeAction)
            return UIMenu(children: main + (separate.isEmpty ? [] : [UIMenu(options: .displayInline, children: separate)]))
        }
    }

    func finish(animator: (any UIContextMenuInteractionAnimating)?) {
        guard let navigate = pendingNavigation else { return }
        pendingNavigation = nil
        if let animator {
            animator.addCompletion(navigate)
        } else {
            navigate()
        }
    }
}

package struct TVMediaGrid: UIViewControllerRepresentable {
    let items: [MediaItem]
    let placeholders: Int
    let style: PosterCardView.Style
    let columns: Int
    let leading: CGFloat
    let trailing: CGFloat
    let header: AnyView
    let footer: AnyView?
    let spoilers: SpoilerSettings
    let firstItemOnly: Bool
    let onSelect: (MediaItem) -> Void
    let isPendingRemoval: (MediaItem) -> Bool
    let identifier: String?
    let loadMore: (() -> Void)?
    @Environment(\.isEnabled) private var isEnabled

    package init(
        items: [MediaItem], placeholders: Int = 0, style: PosterCardView.Style = .poster,
        columns: Int, leading: CGFloat, trailing: CGFloat,
        spoilers: SpoilerSettings, firstItemOnly: Bool,
        onSelect: @escaping (MediaItem) -> Void, isPendingRemoval: @escaping (MediaItem) -> Bool = { _ in false },
        identifier: String? = nil, loadMore: (() -> Void)? = nil,
        @ViewBuilder header: () -> some View, footer: AnyView? = nil
    ) {
        self.items = items
        self.placeholders = max(0, placeholders)
        self.style = style
        self.columns = max(1, columns)
        self.leading = leading
        self.trailing = trailing
        self.loadMore = loadMore
        self.header = AnyView(header())
        self.footer = footer
        self.spoilers = spoilers
        self.firstItemOnly = firstItemOnly
        self.onSelect = onSelect
        self.isPendingRemoval = isPendingRemoval
        self.identifier = identifier
    }

    package func makeUIViewController(context: Context) -> Controller {
        Controller(grid: self, environment: context.environment)
    }

    package func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(grid: self, environment: context.environment)
    }

    package static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.stop()
    }

    package final class Controller: UIViewController {
        private let collection = TVMediaGridView()
        private let artwork = ArtworkPrefetchWindow()
        private var grid: TVMediaGrid
        private var environment: EnvironmentValues
        private var pendingViewport: Task<Void, Never>?
        private var requestedCount: Int?
        private var lastRow: Int?
        private var count: Int { grid.items.count + grid.placeholders }

        init(grid: TVMediaGrid, environment: EnvironmentValues) {
            self.grid = grid
            self.environment = environment
            super.init(nibName: nil, bundle: nil)
        }

        package required init?(coder: NSCoder) { nil }

        package override func viewDidLoad() {
            super.viewDidLoad()
            collection.configure = { [weak self] cell, index in self?.configure(cell, at: index) }
            collection.willDisplay = { [weak self] cell, path in
                self?.configure(cell, at: path.item)
            }
            collection.onSelect = { [weak self] item, _ in self?.grid.onSelect(item) }
            collection.onScroll = { [weak self] _ in self?.scheduleViewport() }
            collection.install(in: self)
        }

        func update(grid: TVMediaGrid, environment: EnvironmentValues) {
            loadViewIfNeeded()
            let previous = self.grid.items
            if count != grid.items.count + grid.placeholders { collection.layoutIfNeeded() }
            self.grid = grid
            self.environment = environment
            collection.accessibilityIdentifier = grid.identifier
            if grid.loadMore == nil || previous.first?.stablePresentationID != grid.items.first?.stablePresentationID {
                requestedCount = nil
            }
            collection.updateChrome(
                header: hosted(grid.header), footer: grid.footer.map(hosted), environment: environment
            )
            collection.updateShelf(from: previous, to: grid.items, placeholders: grid.placeholders)
            refreshVisibleCells()
            view.setNeedsLayout()
            lastRow = nil
            scheduleViewport()
        }

        private func refreshVisibleCells() {
            for cell in collection.visibleCells {
                guard let cell = cell as? NativeTVLibraryCell,
                      let path = collection.indexPath(for: cell), path.item < count else { continue }
                configure(cell, at: path.item)
            }
        }

        private func hosted(_ content: AnyView) -> AnyView {
            let source = environment
            return AnyView(content.transformEnvironment(\.self) { [isEnabled = grid.isEnabled] target in
                target.copyHostedPresentation(from: source, isEnabled: isEnabled)
            })
        }

        package override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            collection.frame = view.bounds
            collection.layoutGrid(columns: grid.columns, style: grid.style, leading: grid.leading,
                                  trailing: grid.trailing, environment: environment)
            scheduleViewport()
        }

        package override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            collection.bindNavigation(environment.plozzTopNavigationScroll)
            refreshVisibleCells()
            scheduleViewport()
        }

        package override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            stop()
        }

        func stop() {
            collection.stop()
            pendingViewport?.cancel()
            pendingViewport = nil
            requestedCount = nil
            artwork.cancelAll()
            for cell in collection.visibleCells { (cell as? NativeTVLibraryCell)?.cancelArtwork() }
            lastRow = nil
        }

        private func configure(_ cell: NativeTVLibraryCell, at index: Int) {
            let item = grid.items.indices.contains(index) ? grid.items[index] : nil
            var presentation = environment
            presentation.isEnabled = environment.isEnabled && item != nil && (!grid.firstItemOnly || index == 0)
            cell.configure(
                item: item, spoilerSettings: grid.spoilers, environment: presentation, style: grid.style,
                isPendingRemoval: item.map(grid.isPendingRemoval) == true
            )
        }

        private func scheduleViewport() {
            guard pendingViewport == nil, collection.window != nil else { return }
            pendingViewport = Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, !Task.isCancelled else { return }
                self.pendingViewport = nil
                self.updateViewport()
            }
        }

        private func updateViewport() {
            guard collection.window != nil, collection.bounds.height > 0, environment.isEnabled else { return }
            guard let visible = collection.visibleRange else {
                artwork.cancelAll()
                lastRow = nil
                return
            }
            let first = visible.lowerBound
            let last = visible.upperBound
            let row = first / grid.columns
            let forward = row >= (lastRow ?? row)
            if row != lastRow {
                lastRow = row
                let start = forward ? last + 1 : max(0, first - 2 * grid.columns)
                let end = min(grid.items.count, forward ? start + 2 * grid.columns : first)
                let policy = environment.plozzArtworkPolicy
                artwork.update(start < end ? grid.items[start..<end].flatMap { item in
                    if item.kind == .episode && grid.spoilers.shouldHideThumbnail(for: item) {
                        return [ArtworkPrefetchWindow.Request]()
                    }
                    return item.artworkCandidates(for: grid.style, policy: policy).prefix(2).compactMap {
                        ArtworkImageCache.shared.prefetchRequest(
                            for: $0, variant: grid.style == .poster ? .posterCard : .landscapeCard
                        )
                    }
                } : [])
            }
            guard let loadMore = grid.loadMore, requestedCount != grid.items.count, !grid.items.isEmpty,
                  let tail = collection.layoutAttributesForItem(at: IndexPath(item: grid.items.count - 1, section: 0)),
                  tail.frame.maxY - collection.bounds.maxY <= collection.bounds.height * 1.5 else { return }
            requestedCount = grid.items.count
            loadMore()
        }
    }
}
#endif
