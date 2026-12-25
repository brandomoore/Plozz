import CoreModels
import CoreUI
import FeatureHome
import FeatureHomeCore
import Observation
import SwiftUI
import UIKit

struct LibraryHeldScrollFixture: View {
    @State private var model: LibraryBrowseViewModel?
    @State private var shelf: HomeRowBrowseModel?
    @State private var metrics = LibraryScrollMetrics()
    @State private var selection = ""
    @State private var path: [LibraryFixtureRoute] = []
    @State private var provider: LibraryHeldScrollProvider?
    private let actions = LibraryFixtureActions()
    private var exercisesNavigation: Bool {
        ProcessInfo.processInfo.arguments.contains("--library-interaction-fixture")
    }

    var body: some View {
        NavigationStack(path: $path) {
            if let shelf {
                let browser = HomeRowBrowseView(model: shelf, columns: PlozzMetrics.standard.posterColumns) { item in
                    PosterCardView(item: item) { select(item) }
                        .navigationEntryFocus(.content)
                }
                if ProcessInfo.processInfo.arguments.contains("--swiftui-grid") {
                    browser
                } else {
                    browser.tvListBrowsing(spoilers: .default, select: select)
                }
            } else if let model {
                LibraryBrowseView(
                    viewModel: model, title: Text("Library hold fixture"),
                    onSelect: select
                )
                .overlay(alignment: .bottomLeading) {
                    LibraryScrollStatus(model: model, metrics: metrics, selection: selection)
                }
                .background { LibraryScrollObserver(metrics: metrics) }
                .navigationDestination(for: LibraryFixtureRoute.self) { route in
                    switch route {
                    case let .collection(id, title):
                        if let provider {
                            LibraryBrowseView(
                                viewModel: LibraryBrowseViewModel(
                                    provider: provider, containerID: id, containerKind: .collection,
                                    sourceAccountID: "fixture", browseScope: .collectionMembers
                                ),
                                title: Text(title), onSelect: select
                            )
                        }
                    case let .detail(id, title, account):
                        VStack {
                            Text(title).accessibilityIdentifier("library-detail-title")
                            Text(verbatim: "\(id)|\(account)").accessibilityIdentifier("library-detail-identity")
                            Button("Back to library") { path.removeLast() }
                        }
                    }
                }
            } else {
                ProgressView("Preparing fixture")
            }
        }
        .environment(
            \.plozzCardFocusStyle,
            ProcessInfo.processInfo.arguments.contains("--library-mode-custom-focus-fixture") ? .highlight : .system
        )
        .environment(
            \.plozzCardStyle,
            ProcessInfo.processInfo.arguments.contains("--borderless") ? .borderless : .framed
        )
        .environment(\.plozzMetrics, .standard)
        .environment(\.plozzNavigationContentInset,
                     ProcessInfo.processInfo.arguments.contains("--library-alignment-pinned-sidebar") ? 64 : 0)
        .environment(\.plozzPinnedSidebarActive,
                     ProcessInfo.processInfo.arguments.contains("--library-alignment-pinned-sidebar"))
        .environment(\.themePalette, .dark)
        .environment(\.colorScheme, .dark)
        .mediaItemActionHandler(actions)
        .mediaItemNavigator(select)
        .task {
            guard model == nil, shelf == nil else { return }
            var settings = MetadataProviderSettingsStore().load()
            settings.preferOnlineArtwork = false
            MetadataProviderSettingsStore().save(settings)
            let artwork = URL(string: "https://library-held-fixture.example.test/poster.png")!
            let image = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 300)).image {
                UIColor.systemBlue.setFill()
                $0.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
            }
            guard let data = image.pngData(),
                  let cache = ArtworkSession.shared.configuration.urlCache else {
                preconditionFailure("Library fixture requires its isolated image cache")
            }
            for variant in [ArtworkImageVariant.posterCard, .posterPreview] {
                let url = variant.requestURL(for: artwork)
                let response = HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "image/png", "Cache-Control": "max-age=3600"]
                )!
                cache.storeCachedResponse(CachedURLResponse(response: response, data: data), for: URLRequest(url: url))
                guard await ArtworkImageCache.shared.image(for: artwork, variant: variant) != nil else {
                    preconditionFailure("Library fixture image failed to decode")
                }
            }
            let provider = LibraryHeldScrollProvider(
                artwork: artwork,
                delayed: ProcessInfo.processInfo.arguments.contains("--delayed-library-page"),
                collectionsEnabled: exercisesNavigation,
                titleCount: ProcessInfo.processInfo.arguments.contains("--large-library") ? 500_000 : 500
            )
            if ProcessInfo.processInfo.arguments.contains("--see-all-grid-fixture") {
                let items = (0..<(PlozzMetrics.standard.posterColumns.count * 24)).map {
                    MediaItem(id: "\($0)", title: String(format: "Library item %03d", $0),
                              kind: .movie, posterURL: artwork, allowsTitleBasedMetadataMatching: false)
                }
                shelf = HomeRowBrowseModel(title: "Movies", snapshot: items)
                return
            }
            self.provider = provider
            model = LibraryBrowseViewModel(
                provider: provider,
                containerID: "library", containerKind: .movie,
                pageSize: ProcessInfo.processInfo.arguments.contains("--all-library-items")
                    ? 500 : PageRequest.defaultLimit,
                defaults: UserDefaults(suiteName: UUID().uuidString)!,
                sourceAccountID: "fixture",
                initialContentMode: exercisesNavigation ? nil : .titles
            )
        }
        .task {
            guard ProcessInfo.processInfo.arguments.contains("--grid-hitch-positive-control") else { return }
            for _ in 0..<160 {
                do { try await Task.sleep(for: .milliseconds(450)) }
                catch is CancellationError { return }
                catch { preconditionFailure("Grid calibration delay failed: \(error)") }
                Self.stallForCalibration()
            }
        }
    }

    @MainActor
    private static func stallForCalibration() { Thread.sleep(forTimeInterval: 0.12) }

    private func select(_ item: MediaItem) {
        selection = item.title
        guard exercisesNavigation else { return }
        if item.kind == .collection {
            path.append(.collection(id: item.id, title: item.title))
        } else {
            path.append(.detail(id: item.id, title: item.title, account: item.sourceAccountID ?? ""))
        }
    }
}

private enum LibraryFixtureRoute: Hashable {
    case collection(id: String, title: String)
    case detail(id: String, title: String, account: String)
}

@MainActor
private final class LibraryFixtureActions: MediaItemActionHandling {
    func actions(for item: MediaItem, context: MediaItemActionContext) -> [MediaItemAction] { [.goToMovie] }
    func perform(_ action: MediaItemAction, on item: MediaItem, context: MediaItemActionContext) {}
}

@MainActor
@Observable
private final class LibraryScrollMetrics {
    var offset: CGFloat = 0
    var viewport: CGFloat = 0
    var peakCells = 0
}

private struct LibraryScrollStatus: View {
    let model: LibraryBrowseViewModel
    let metrics: LibraryScrollMetrics
    let selection: String

    var body: some View {
        VStack {
            Text(verbatim: "loaded=\(model.loadedCount) total=\(model.totalCount)")
                .accessibilityIdentifier("library-hold-status")
            Text(verbatim: "\(Int(metrics.offset))|\(Int(metrics.viewport))")
                .accessibilityIdentifier("library-scroll-position")
            Text(selection).accessibilityIdentifier("library-hold-selection")
            Text(verbatim: "\(metrics.peakCells)").accessibilityIdentifier("library-peak-cells")
        }
        .font(.caption2)
        .allowsHitTesting(false)
    }
}

private struct LibraryScrollObserver: UIViewRepresentable {
    let metrics: LibraryScrollMetrics
    func makeUIView(context: Context) -> Observer { Observer(metrics: metrics) }
    func updateUIView(_ view: Observer, context: Context) {}

    final class Observer: UIView {
        let metrics: LibraryScrollMetrics
        private var displayLink: CADisplayLink?
        private weak var scroll: UIScrollView?

        init(metrics: LibraryScrollMetrics) {
            self.metrics = metrics
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            displayLink?.invalidate()
            displayLink = nil
            scroll = nil
            guard window != nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(sample))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 10, preferred: 10)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        @objc private func sample() {
            guard let window else { return }
            if scroll?.window !== window { scroll = findScroll(in: window) }
            guard let scroll else { return }
            if abs(metrics.offset - scroll.contentOffset.y) > 0.5 { metrics.offset = scroll.contentOffset.y }
            if metrics.viewport != scroll.bounds.height { metrics.viewport = scroll.bounds.height }
            if let collection = scroll as? UICollectionView {
                metrics.peakCells = max(metrics.peakCells, collection.subviews.filter { $0 is UICollectionViewCell }.count)
            }
        }

        private func findScroll(in view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView,
               scroll.bounds.width > 800,
               scroll.contentSize.height > scroll.bounds.height * 2 {
                return scroll
            }
            return view.subviews.lazy.compactMap { self.findScroll(in: $0) }.first
        }
    }
}

private struct LibraryHeldScrollProvider: MediaProvider, CapabilityReporting {
    let artwork: URL
    let delayed: Bool
    let collectionsEnabled: Bool
    let titleCount: Int
    var capabilities: ProviderCapability {
        collectionsEnabled ? [.video, .libraryCollections, .videoPlaylists] : [.video]
    }
    let kind: ProviderKind = .plex
    let session = UserSession(
        server: MediaServer(id: "fixture", name: "Fixture", baseURL: URL(string: "https://fixture.test")!, provider: .plex),
        userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "fixture"
    )

    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        try await prepareModePage()
        if delayed && page.startIndex > 0 {
            try await Task.sleep(for: .seconds(20))
        }
        let total = modeTotalCount(titleCount)
        let end = min(total, page.startIndex + page.limit)
        let digits = String(titleCount - 1).count
        let items = (min(page.startIndex, end)..<end).map { index in
            MediaItem(
                id: "held-\(index)", title: String(format: "%@: Library item %0*d", index < titleCount / 2 ? "A" : "M", digits, index),
                kind: .movie, posterURL: artwork, sourceAccountID: "fixture"
            )
        }
        return MediaPage(items: items, startIndex: page.startIndex, totalCount: total)
    }

    func letterIndex(in containerID: String, kind: MediaItemKind, sort: CoreModels.SortDescriptor) async throws -> [LibraryLetterIndexEntry] {
        [LibraryLetterIndexEntry(letter: "A", startIndex: 0), LibraryLetterIndexEntry(letter: "M", startIndex: titleCount / 2)]
    }

    func collections(in libraryID: String, page: PageRequest) async throws -> MediaPage {
        try await prepareModePage()
        let total = modeTotalCount(12)
        let end = min(total, page.startIndex + page.limit)
        let items = (min(page.startIndex, end)..<end).map {
            MediaItem(id: "collection-\($0)", title: "Collection item \($0)", kind: .collection, posterURL: artwork)
        }
        return MediaPage(items: items, startIndex: page.startIndex, totalCount: total)
    }

    func videoPlaylists(in libraryID: String, page: PageRequest) async throws -> MediaPage {
        try await prepareModePage()
        let total = modeTotalCount(12)
        let end = min(total, page.startIndex + page.limit)
        let items = (min(page.startIndex, end)..<end).map {
            MediaItem(id: "playlist-\($0)", title: "Playlist item \($0)", kind: .playlist, posterURL: artwork)
        }
        return MediaPage(items: items, startIndex: page.startIndex, totalCount: total)
    }

    private func prepareModePage() async throws {
        if ProcessInfo.processInfo.arguments.contains("--library-mode-loading-fixture") {
            try await Task.sleep(for: .milliseconds(400))
        }
        if ProcessInfo.processInfo.arguments.contains("--library-mode-failed-fixture") {
            throw AppError.invalidResponse
        }
    }

    private func modeTotalCount(_ count: Int) -> Int {
        ProcessInfo.processInfo.arguments.contains("--library-mode-empty-fixture") ? 0 : count
    }

    func collectionMembers(of collectionID: String, page: PageRequest) async throws -> MediaPage {
        let items = (page.startIndex..<min(600, page.startIndex + page.limit)).map {
            MediaItem(id: "member-\($0)", title: "Member item \($0)", kind: .movie, posterURL: artwork)
        }
        return MediaPage(items: items, startIndex: page.startIndex, totalCount: 600)
    }

    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}
