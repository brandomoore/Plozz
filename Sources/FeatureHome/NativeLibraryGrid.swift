#if os(tvOS)
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import Observation
import SwiftUI
import UIKit

@MainActor
final class NativeLibraryScrollTarget {
    weak var controller: NativeLibraryGridController?
    weak var focusOwner: NativeLibraryFocusHostController?
    weak var header: NativeLibraryHeaderController?
    private(set) var headerOffset: CGFloat = 0

    func scroll(to index: Int, focusesItem: Bool = false) {
        controller?.scroll(to: index, focusesItem: focusesItem)
    }

    func moveHeader(with offset: CGFloat) {
        headerOffset = max(0, offset)
        header?.scrollOffset = headerOffset
    }
}

struct NativeLibraryScrollingHeader<Content: View>: UIViewControllerRepresentable {
    let scrollTarget: NativeLibraryScrollTarget
    let content: Content
    @Environment(\.isEnabled) private var isEnabled

    func makeUIViewController(context: Context) -> NativeLibraryHeaderController {
        let controller = NativeLibraryHeaderController()
        scrollTarget.header = controller
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: NativeLibraryHeaderController, context: Context) {
        let source = context.environment
        controller.host.rootView = AnyView(content.transformEnvironment(\.self) { [isEnabled] target in
            target.colorScheme = source.colorScheme
            target.locale = source.locale
            target.layoutDirection = source.layoutDirection
            target.dynamicTypeSize = source.dynamicTypeSize
            target.displayScale = source.displayScale
            target.isEnabled = isEnabled
            target.redactionReasons = source.redactionReasons
            target.themePalette = source.themePalette
            target.plozzMetrics = source.plozzMetrics
            target.plozzReduceTransparency = source.plozzReduceTransparency
        })
        controller.scrollOffset = scrollTarget.headerOffset
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize, uiViewController: NativeLibraryHeaderController, context: Context
    ) -> CGSize? {
        uiViewController.host.sizeThatFits(in: CGSize(
            width: proposal.width ?? HomeHeroLayout.screenWidth,
            height: proposal.height ?? .greatestFiniteMagnitude
        ))
    }
}

final class NativeLibraryHeaderController: UIViewController {
    let host = UIHostingController(rootView: AnyView(EmptyView()))
    var scrollOffset: CGFloat = 0 {
        didSet { if isViewLoaded { positionHeader() } }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        host.view.bounds = view.bounds
        positionHeader()
    }

    private func positionHeader() {
        let offset = min(scrollOffset, HomeHeroLayout.screenHeight)
        let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY - offset)
        if host.view.center != center { host.view.center = center }
    }
}

struct NativeLibraryFocusHost<Content: View>: UIViewControllerRepresentable {
    let scrollTarget: NativeLibraryScrollTarget
    let content: Content
    @Environment(\.isEnabled) private var isEnabled

    func makeUIViewController(context: Context) -> NativeLibraryFocusHostController {
        let controller = NativeLibraryFocusHostController()
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: NativeLibraryFocusHostController, context: Context) {
        scrollTarget.focusOwner = controller
        let source = context.environment
        controller.host.rootView = AnyView(content.transformEnvironment(\.self) { target in
            target.copyHostedPresentation(from: source, isEnabled: isEnabled)
            target.themeMusicController = source.themeMusicController
            target.themeMusicSettings = source.themeMusicSettings
            target.themeMusicAuthenticatedHTTPResolver = source.themeMusicAuthenticatedHTTPResolver
            target.seasonRequestContextID = source.seasonRequestContextID
            target[ShareScanStatusModel.self] = source[ShareScanStatusModel.self]
            target[HeroTrailerController.self] = source[HeroTrailerController.self]
            target[HeroBackgroundSettingsModel.self] = source[HeroBackgroundSettingsModel.self]
            target[HeroSettingsModel.self] = source[HeroSettingsModel.self]
        })
    }

    static func dismantleUIViewController(_ controller: NativeLibraryFocusHostController, coordinator: ()) {
        controller.host.rootView = AnyView(EmptyView())
    }
}

final class NativeLibraryFocusHostController: UIViewController {
    let host = UIHostingController(rootView: AnyView(EmptyView()))
    private weak var requestedFocusEnvironment: (any UIFocusEnvironment)?

    override var preferredFocusEnvironments: [any UIFocusEnvironment] {
        requestedFocusEnvironment.map { [$0] } ?? super.preferredFocusEnvironments
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        host.view.backgroundColor = .clear
        addChild(host)
        view.addSubview(host.view)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.didMove(toParent: self)
    }

    func requestFocus(to environment: any UIFocusEnvironment, using system: UIFocusSystem) {
        requestedFocusEnvironment = environment
        defer { requestedFocusEnvironment = nil }
        system.requestFocusUpdate(to: self)
        system.updateFocusIfNeeded()
    }
}

struct NativeLibraryGrid<Header: View>: UIViewControllerRepresentable {
    let viewModel: LibraryBrowseViewModel
    let total: Int
    let generation: Int
    let spoilerSettings: SpoilerSettings
    let leadingInset: CGFloat
    let trailingInset: CGFloat
    let scrollTarget: NativeLibraryScrollTarget
    let hidesScrollIndicator: Bool
    let header: Header
    let onSelect: (MediaItem, Int) -> Void
    let onLoaded: (Int) -> Void
    let onScroll: (CGFloat) -> Void

    func makeUIViewController(context: Context) -> NativeLibraryGridController {
        let controller = NativeLibraryGridController()
        scrollTarget.controller = controller
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: NativeLibraryGridController, context: Context) {
        controller.focusOwner = scrollTarget.focusOwner
        controller.scrollTarget = scrollTarget
        controller.update(
            model: viewModel, total: total, generation: generation, spoilerSettings: spoilerSettings,
            environment: context.environment, leadingInset: leadingInset, trailingInset: trailingInset,
            header: AnyView(header.environment(\.self, context.environment)),
            hidesScrollIndicator: hidesScrollIndicator,
            onSelect: onSelect, onLoaded: onLoaded, onScroll: onScroll
        )
    }

    static func dismantleUIViewController(_ controller: NativeLibraryGridController, coordinator: ()) {
        controller.stopObserving()
    }
}

final class NativeLibraryGridController: UIViewController {
    weak var focusOwner: NativeLibraryFocusHostController?
    weak var scrollTarget: NativeLibraryScrollTarget?
    private let collection = TVMediaGridView()
    private var model: LibraryBrowseViewModel?
    private var generation = -1
    private var total = 0
    private var environment = EnvironmentValues()
    private var spoilerSettings = SpoilerSettings.default
    private var leadingInset: CGFloat = 0
    private var trailingInset: CGFloat = 0
    private var onLoaded: ((Int) -> Void)?
    private var onScroll: ((CGFloat) -> Void)?
    private var bindings: [ObjectIdentifier: CellBinding] = [:]
    private var hidesScrollIndicator = false
    private var viewportReport: Task<Void, Never>?
    private var traversalRecorder: LibraryTraversalRecorder? =
        ProcessInfo.processInfo.environment["PLOZZ_LIBRARY_TRAVERSAL_RECORDING"] == "1" ? .init() : nil

    override var preferredFocusEnvironments: [any UIFocusEnvironment] {
        collection.requestedFocusIndex == nil ? super.preferredFocusEnvironments : [collection]
    }

    private struct CellBinding {
        let index: Int
        let generation: Int
        let token: UUID
        var load: Task<Void, Never>?
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        collection.configure = { [weak self] cell, index in
            guard let self else { return }
            cell.configure(
                item: self.model?.item(at: index), spoilerSettings: self.spoilerSettings, environment: self.environment,
                style: self.model?.gridStyle == .landscape ? .landscape : .poster
            )
        }
        collection.willDisplay = { [weak self] cell, path in self?.bind(cell, at: path) }
        collection.didEndDisplaying = { [weak self] cell, path in self?.unbind(cell, at: path) }
        collection.onScroll = { [weak self] offset in
            self?.scrollTarget?.moveHeader(with: offset)
            self?.onScroll?(offset)
            self?.scheduleViewportReport()
        }
        collection.onFocus = { [weak self] context in self?.recordFocus(context) }
        collection.install(in: self)
        if traversalRecorder != nil { enableTraversalRecording() }
    }

    func update(
        model: LibraryBrowseViewModel, total: Int, generation: Int, spoilerSettings: SpoilerSettings,
        environment: EnvironmentValues, leadingInset: CGFloat, trailingInset: CGFloat,
        header: AnyView, hidesScrollIndicator: Bool,
        onSelect: @escaping (MediaItem, Int) -> Void, onLoaded: @escaping (Int) -> Void,
        onScroll: @escaping (CGFloat) -> Void = { _ in }
    ) {
        let reset = self.model !== model || self.generation != generation
        let previousCount = self.total
        let previousColumns = self.environment.plozzMetrics.libraryPosterColumns.count
        if traversalRecorder != nil,
           reset || previousCount != total || previousColumns != environment.plozzMetrics.libraryPosterColumns.count {
            traversalRecorder = LibraryTraversalRecorder()
        }
        if !reset, previousCount != total {
            collection.layoutIfNeeded()
        }
        if reset { stopObserving() }
        self.model = model
        self.total = total
        self.generation = generation
        self.environment = environment
        self.spoilerSettings = spoilerSettings
        self.leadingInset = leadingInset
        self.trailingInset = trailingInset
        collection.onSelect = onSelect
        self.onLoaded = onLoaded
        self.onScroll = onScroll
        self.hidesScrollIndicator = hidesScrollIndicator
        loadViewIfNeeded()
        updateScrollIndicators()
        collection.updateChrome(header: header, environment: environment)
        collection.updateCount(to: total, reset: reset)
        if !reset {
            for cell in collection.visibleCells {
                guard let cell = cell as? NativeTVLibraryCell else { continue }
                cell.configure(
                    item: cell.item, spoilerSettings: spoilerSettings, environment: environment,
                    style: model.gridStyle == .landscape ? .landscape : .poster
                )
            }
        }
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutViewport()
        scrollTarget?.moveHeader(with: collection.contentOffset.y + collection.adjustedContentInset.top)
        let landscape = model?.gridStyle == .landscape
        collection.layoutGrid(
            columns: environment.plozzMetrics.libraryPosterColumns.count / (landscape ? 2 : 1),
            style: landscape ? .landscape : .poster, leading: leadingInset, trailing: trailingInset,
            environment: environment
        )
        scheduleViewportReport()
    }

    private func layoutViewport() {
        var frame = view.bounds
        if let focusOwner, view.window != nil, focusOwner.view.window === view.window {
            let visible = view.convert(focusOwner.view.bounds, from: focusOwner.view)
            let top = min(frame.minY, visible.minY)
            let bottom = max(frame.maxY, visible.maxY)
            frame = CGRect(x: frame.minX, y: top, width: frame.width, height: bottom - top)
        }
        let insets = UIEdgeInsets(
            top: view.bounds.minY - frame.minY, left: 0,
            bottom: frame.maxY - view.bounds.maxY, right: 0)
        guard collection.frame != frame || collection.contentInset != insets else { return }
        let offset = collection.contentOffset.y + collection.contentInset.top
        // UIKit culls cells at the viewport edge even when clipping is disabled, so reserve
        // header space with insets rather than shrinking the collection view.
        collection.frame = frame
        collection.contentInset = insets
        collection.contentOffset = CGPoint(x: collection.contentOffset.x, y: offset - insets.top)
    }

    private func updateScrollIndicators() {
        collection.showsVerticalScrollIndicator = !hidesScrollIndicator
        collection.indexDisplayMode = hidesScrollIndicator ? .alwaysHidden : .automatic
    }

    private func scheduleViewportReport() {
        guard viewportReport == nil, viewIfLoaded?.window != nil else { return }
        let generation = generation
        viewportReport = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            self.viewportReport = nil
            guard self.generation == generation, self.viewIfLoaded?.window != nil,
                  let first = self.collection.visibleRange?.lowerBound else { return }
            self.model?.reportViewport(firstIndex: first, generation: generation)
        }
    }

    static func jumpStart(from offset: CGFloat, screen: CGFloat, to end: CGFloat?) -> CGFloat? {
        guard let end, screen > 0, abs(end - offset) > screen * 1.5 else { return nil }
        return end > offset ? end - screen : end + screen
    }

    func scroll(to index: Int, focusesItem: Bool = false) {
        guard index >= 0, index < total else { return }
        let path = IndexPath(item: index, section: 0)
        if !focusesItem, let start = Self.jumpStart(
            from: collection.contentOffset.y, screen: collection.bounds.height,
            to: (collection.layoutAttributesForItem(at: path)?.frame.minY).map { $0 - collection.adjustedContentInset.top }
        ) {
            collection.contentOffset.y = start
        }
        collection.scrollToItem(at: path, at: .top, animated: !focusesItem)
        guard focusesItem else { return }
        collection.layoutIfNeeded()
        guard let cell = collection.cellForItem(at: path) as? NativeTVLibraryCell,
              cell.onRequestFocus?() == true else {
            PlozzLog.app.error("Library alphabet destination did not accept focus at index \(index)")
            return
        }
    }

    private func bind(_ cell: NativeTVLibraryCell, at indexPath: IndexPath) {
        guard let model else { return }
        let id = ObjectIdentifier(cell)
        if bindings[id]?.index == indexPath.item, bindings[id]?.generation == generation { return }
        cell.onRequestFocus = { [weak self, weak cell] in
            guard let self, let cell, cell.canBecomeFocused, cell.window != nil,
                let path = self.collection.indexPath(for: cell),
                let system = UIFocusSystem.focusSystem(for: self.collection)
            else { return false }
            self.collection.requestedFocusIndex = path
            if let owner = self.focusOwner {
                owner.requestFocus(to: self.collection, using: system)
            } else {
                system.requestFocusUpdate(to: self)
                system.updateFocusIfNeeded()
            }
            self.collection.requestedFocusIndex = nil
            return cell.isFocused
        }
        let token = UUID()
        let generation = generation
        bindings[id] = CellBinding(index: indexPath.item, generation: generation, token: token)
        observe(cell, index: indexPath.item, token: token)
        bindings[id]?.load = Task { [weak self, weak cell] in
            guard let self, let cell, self.bindings[id]?.token == token else { return }
            await model.itemAppeared(at: indexPath.item, generation: generation)
            guard !Task.isCancelled, self.bindings[id]?.token == token, cell.window != nil else { return }
            self.onLoaded?(indexPath.item)
        }
    }

    private func observe(_ cell: NativeTVLibraryCell, index: Int, token: UUID) {
        guard let slot = model?.slot(at: index), bindings[ObjectIdentifier(cell)]?.token == token else { return }
        withObservationTracking {
            cell.configure(
                item: slot.item, spoilerSettings: spoilerSettings, environment: environment,
                style: model?.gridStyle == .landscape ? .landscape : .poster
            )
        } onChange: { [weak self, weak cell] in
            Task { @MainActor in
                guard let self, let cell else { return }
                self.observe(cell, index: index, token: token)
            }
        }
    }

    private func unbind(_ cell: NativeTVLibraryCell, at indexPath: IndexPath) {
        let id = ObjectIdentifier(cell)
        guard let binding = bindings[id], binding.index == indexPath.item else { return }
        bindings.removeValue(forKey: id)
        binding.load?.cancel()
        model?.itemDisappeared(at: binding.index, generation: binding.generation)
    }

    func stopObserving() {
        collection.stop()
        viewportReport?.cancel()
        viewportReport = nil
        for binding in bindings.values {
            binding.load?.cancel()
            model?.itemDisappeared(at: binding.index, generation: binding.generation)
        }

        bindings.removeAll()
        model?.clearReportedViewport()
        if isViewLoaded {
            for cell in collection.visibleCells { (cell as? NativeTVLibraryCell)?.cancelArtwork() }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stopObserving()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        collection.bindNavigation(environment.plozzTopNavigationScroll)
        updateScrollIndicators()
        for cell in collection.visibleCells {
            guard let cell = cell as? NativeTVLibraryCell, let indexPath = collection.indexPath(for: cell) else { continue }
            bind(cell, at: indexPath)
        }
    }

    private func recordFocus(_ context: UICollectionViewFocusUpdateContext) {
        let next = context.nextFocusedIndexPath?.item
        traversalRecorder?.record(
            from: context.previouslyFocusedIndexPath?.item, to: next,
            loaded: next.flatMap { model?.item(at: $0) } != nil,
            uptime: ProcessInfo.processInfo.systemUptime
        )
    }

    var traversalSnapshot: LibraryTraversalSnapshot? {
        traversalRecorder?.snapshot(
            generation: generation, columns: max(1, environment.plozzMetrics.libraryPosterColumns.count),
            total: total
        )
    }

    func enableTraversalRecording() {
        if traversalRecorder == nil { traversalRecorder = LibraryTraversalRecorder() }
        loadViewIfNeeded()
        guard !view.subviews.contains(where: { $0 is NativeLibraryTraversalProbe }) else { return }
        let probe = NativeLibraryTraversalProbe()
        probe.frame = CGRect(x: 1, y: 1, width: 1, height: 1)
        probe.snapshot = { [weak self] in self?.traversalSnapshot }
        view.addSubview(probe)
    }

}
#endif
