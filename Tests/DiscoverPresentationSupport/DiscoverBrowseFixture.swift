import CoreModels
import CoreUI
import FeatureHomeCore
import MetadataKit
import SwiftUI
#if os(iOS)
import FeatureAuth
@testable import AppShelliOS
#endif

struct DiscoverBrowseFixture: View {
    @State private var model: DiscoverBrowseModel
    @State private var selection: MediaItem?
    @State private var finishFirstPage: AsyncStream<Void>.Continuation?
    private let sparse: Bool
    #if os(iOS)
    private let appModel: PlozziOSAppModel
    private let embeddedInSearch = true
    #else
    private let embeddedInSearch = ProcessInfo.processInfo.arguments.contains("--embedded-discover")
    #endif

    init() {
        let defaults = UserDefaults(suiteName: "DiscoverBrowseFixture.\(UUID().uuidString)")!
        let empty = ProcessInfo.processInfo.arguments.contains("--empty-discover")
        let failure = ProcessInfo.processInfo.arguments.contains("--failed-discover")
        let failedPage = ProcessInfo.processInfo.arguments.contains("--failed-page-discover")
        let shortPage = ProcessInfo.processInfo.arguments.contains("--short-discover")
        let slowPage = ProcessInfo.processInfo.arguments.contains("--slow-page-discover")
        let sparse = ProcessInfo.processInfo.arguments.contains("--sparse-owned-discover")
        let partial = ProcessInfo.processInfo.arguments.contains("--partial-owned-discover")
        let tail = partial ? AsyncStream<Void>.makeStream() : nil
        _finishFirstPage = State(initialValue: tail?.continuation)
        let emptyTrending = ProcessInfo.processInfo.arguments.contains("--exhausted-trending")
        let liveApp = ProcessInfo.processInfo.environment["PLOZZ_LIVE_DISCOVER_APP"]
        self.sparse = sparse || partial
        if sparse || partial { DiscoverFiltersStore(defaults: defaults).save(.init(availableNow: true)) }
        _model = State(initialValue: DiscoverBrowseModel(
            store: .init(defaults: defaults), isCurrent: { true }, prioritizesOpeningCards: partial,
            resolveLibrarySources: { items, _ in
                if let tail, items.first?.id == "trending-1-4" {
                    for await _ in tail.stream {}
                }
                return items
            }
        ) { feed, page in
            if let liveApp {
                guard let bundle = Bundle(path: liveApp) else { throw DiscoverFeedError.metadataUnavailable }
                return try await TMDbDiscoveryProvider(access: MetadataProviderConfig.resolved(bundle: bundle).tmdb)
                    .browse(feed, page: page, language: "en-US")
            }
            if slowPage && page > 1 { try await Task.sleep(for: .seconds(3)) }
            if failure || (failedPage && page == 2) { throw AppError.serverUnreachable }
            if empty || (emptyTrending && feed == .trending) { return DiscoverPage(items: [], nextPage: nil) }
            let count = shortPage ? 3 : 20
            return DiscoverPage(items: (0..<count).map { index in
                MediaItem(
                    id: "\(feed.rawValue)-\(page)-\(index)",
                    title: "\(emptyTrending || partial ? feed.rawValue : "Title") \((page - 1) * count + index + 1)",
                    kind: feed.kind ?? .movie,
                    isPlayed: index % 3 == 2,
                    availability: index % 3 == 1 ? .unknown : nil,
                    locallyValidatedPlayableSource: partial ? index == 0 : (sparse ? page == 4 : index % 3 != 1)
                )
            }, nextPage: page < (sparse ? 4 : 3) ? page + 1 : nil)
        })
        #if os(iOS)
        SyncSetupFeatureFlag().isEnabled = false
        appModel = PlozziOSAppModel(
            accountStore: AccountStore(secureStore: InMemorySecureStore()),
            profileStore: ProfileStore(defaults: defaults)
        )
        #endif
    }

    var body: some View {
        NavigationStack {
            DiscoverBrowseView(model: model, embeddedInSearch: embeddedInSearch) { feed, items, loading, loadMore in
                #if os(iOS)
                PlozziOSHomeMediaRail(
                    title: Text(feed.title), items: items, style: .poster, appModel: appModel,
                    loadingPlaceholderCount: loading ? 6 : 0,
                    onLoadMore: loadMore
                )
                #else
                MediaRowView(
                    title: Text(feed.title), items: items,
                    loadingPlaceholderCount: loading ? 6 : 0,
                    onSelect: { selection = $0 }
                )
                .loadingMore(loadMore)
                #endif
            }
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            // Leave part of the first rail visible, but not its footer.
            .frame(height: sparse ? 240 : nil)
            #endif
            .background { AppBackground(palette: .dark) }
            .navigationDestination(item: $selection) { item in
                Text(verbatim: item.title)
            }
        }
        .environment(\.themePalette, .dark)
        .overlay(alignment: .bottomTrailing) {
            if let finishFirstPage {
                Button("Finish page") { finishFirstPage.finish() }
                    .accessibilityIdentifier("finish-first-page")
            }
        }
        #if os(iOS)
        .environment(appModel)
        .environment(\.plozzMetrics, .touch(density: .standard))
        #endif
        .preferredColorScheme(.dark)
        #if os(tvOS)
        .task {
            guard ProcessInfo.processInfo.environment["PLOZZ_LIVE_DISCOVER_APP"] != nil else { return }
            await measureLiveRows()
        }
        #endif
    }

    #if os(tvOS)
    @MainActor
    private func measureLiveRows() async {
        let start = ProcessInfo.processInfo.systemUptime
        var firstMS: Int?
        while !Task.isCancelled, ProcessInfo.processInfo.systemUptime - start < 25 {
            if let row = model.rows.first(where: { $0.error != nil }) {
                print("DiscoverError \(row.feed.rawValue)")
                return
            }
            let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1_000)
            if firstMS == nil, let title = model.rows.first?.displayedItems.first?.title,
               let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first,
               hasVisibleCard(title, in: window, window: window) {
                firstMS = elapsed
            }
            if let firstMS, model.rows.allSatisfy({ !$0.isLoading && !$0.items.isEmpty }) {
                for row in model.rows {
                    print("DiscoverSample \(row.feed.rawValue): \(row.items.prefix(10).map(\.title).joined(separator: " | "))")
                }
                print("DiscoverTiming region=\(Locale.current.region?.identifier ?? "-") firstCardMS=\(firstMS) fiveRowsMS=\(elapsed)")
                return
            }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
        }
        print("DiscoverIncomplete firstCardMS=\(String(describing: firstMS)) rowCounts=\(model.rows.map { $0.items.count })")
    }

    private func hasVisibleCard(_ title: String, in view: UIView, window: UIWindow) -> Bool {
        guard !view.isHidden, view.alpha > 0 else { return false }
        if view is UIButton, view.accessibilityLabel == title,
           window.bounds.intersects(view.convert(view.bounds, to: window)) { return true }
        return view.subviews.contains { hasVisibleCard(title, in: $0, window: window) }
    }
    #endif
}
