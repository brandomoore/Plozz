#if os(macOS)
import CoreModels
import DiscoveryBrowseKit
import MetadataKit
import SeerService
import SharedRendering
import SwiftUI

extension MediaItem {
    var macDiscoveryStatus: LocalizedStringResource? {
        if !TitleClassifier.isNotOwnedForBadge(self) { return availability == .partiallyAvailable ? "More seasons available" : nil }
        switch availability {
        case .available: return "Available on Server"
        case .partiallyAvailable: return "Partially Available on Server"
        case .pending, .processing:
            if let downloadProgress { return "Downloading · \(downloadProgress, format: .percent.precision(.fractionLength(0)))" }
            return heroCTA(seerConnected: true).requestStatusTitle
        case .unknown, .deleted, nil: return "Not in Your Library"
        }
    }
}

struct MacDiscoverRoute: Hashable {
    enum Content: Hashable {
        case title(MediaItem)
        case person(MediaPerson, Int?, [MediaItem])
        case requests
    }
    let scope: MacDiscovery.Audience
    let content: Content
}

extension MacLibrary {
    func openSearchItem(_ item: MediaItem, path: Binding<NavigationPath>) {
        if item.sourceAccountID != nil, !visibleSearchItems([item]).isEmpty {
            path.wrappedValue.append(MacTitleRoute(item: item))
        } else if item.sourceAccountID == nil, !item.locallyValidatedPlayableSource, let scope = searchDiscovery?.audience {
            path.wrappedValue.append(MacDiscoverRoute(scope: scope, content: .title(item)))
        }
    }
}

struct MacDiscoverBrowse: View {
    let discovery: MacDiscovery
    let scope: MacDiscovery.Audience
    @Environment(\.macBrowserPath) private var path
    @Environment(\.locale) private var locale
    @State private var model: DiscoverBrowseModel?
    @State private var loadedLanguage: String?
    @State private var indexUpdate: UUID?
    @State private var loading: Task<Void, Never>?

    var body: some View {
        if discovery.permits(scope), let library = discovery.root {
            VStack(alignment: .leading, spacing: 18) {
                if let model {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(model.visibleRows) { row in
                            MacDiscoverRail(library: library, scope: scope, model: model, row: row)
                        }
                    }
                    .task(id: model.filters.availableNow) {
                        // Let cancelled pages release their loading flags before resuming the same model.
                        let previous = loading
                        let task = Task {
                            await previous?.value
                            guard !Task.isCancelled else { return }
                            let loaded = model.rows.contains { !$0.items.isEmpty }
                            await model.load()
                            if loaded { await model.refreshLibrarySources() }
                        }
                        loading = task
                        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
                    }
                    .task(id: indexUpdate) {
                        if indexUpdate != nil { await model.refreshLibrarySources(.indexUpdate) }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .identityIndexDidUpdate)) { _ in
                        indexUpdate = UUID()
                    }
                    .id(ObjectIdentifier(model))
                } else {
                    MacPosterGridLoading(captionView: .search)
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if let model { MacDiscoverFilters(model: model) }
                    Menu("More actions", systemImage: "ellipsis") {
                        if discovery.seer.isConfigured, let path {
                            Button("My Requests") {
                                guard discovery.permits(scope), discovery.seer.isConfigured else { return }
                                path.wrappedValue.append(MacDiscoverRoute(scope: scope, content: .requests))
                            }
                        }
                        Button("Refresh", systemImage: "arrow.clockwise", action: reload)
                    }
                    .menuIndicator(.hidden).labelStyle(.iconOnly)
                }
            }
            .onAppear {
                if model == nil || loadedLanguage != locale.identifier { reload() }
            }
            .onChange(of: locale.identifier) { reload() }
            .onChange(of: library.revision) { reload() }
            .onChange(of: discovery.seer.personalRequestsRevision) { reload() }
            .accessibilityIdentifier("discover-page")
        }
    }

    private func reload() {
        model?.invalidate()
        indexUpdate = nil
        loadedLanguage = locale.identifier
        model = discovery.browse(scope, language: locale.identifier)
    }
}

private struct MacDiscoverFilters: View {
    @Bindable var model: DiscoverBrowseModel

    var body: some View {
        Menu {
            Toggle("Available now", isOn: $model.filters.availableNow)
            Toggle("Not in Your Library", isOn: $model.filters.notInLibrary)
            Toggle("Hide watched", isOn: $model.filters.hideWatched)
            if model.filters.activeCount > 0 {
                Button("Clear Filters") { model.filters = .init() }
            }
        } label: {
            Label("Filter", systemImage: "line.3.horizontal.decrease")
        }.menuIndicator(.hidden).labelStyle(.iconOnly).fixedSize()
        .accessibilityIdentifier("discover-filter")
    }
}

private extension DiscoverRow {
    var awaitingFirstPage: Bool { displayedItems.isEmpty && error == nil && nextPage == 1 }
    var canContinue: Bool { error == nil && nextPage != nil && nextPage != 1 }
}

struct MacDiscoverRail: View {
    let library: MacLibrary
    let scope: MacDiscovery.Audience
    let model: DiscoverBrowseModel
    let row: DiscoverRow
    @Environment(\.macBrowserPath) private var path
    @Environment(\.locale) private var locale

    private var loadMore: (@MainActor () async -> Void)? {
        guard row.canContinue else { return nil }
        return { await model.loadMoreVisibleItems(row.feed) }
    }

    var body: some View {
        let items = row.displayedItems.filter(model.filters.includes)
        if !items.isEmpty || (row.error == nil && row.nextPage != nil) {
            let catalog = library.searchDiscovery?.seer
            MacCardRail(title: Text(row.feed.title), customTitle: nil,
                        browse: items.isEmpty ? nil : .page(.discovery(scope, model, row.feed)),
                        loadingCard: row.isLoading || items.isEmpty ? .init(captionView: .search, showsSubtitle: true) : nil,
                        loadMore: loadMore) { width in
                ForEach(items, id: \.stablePresentationID) { item in
                    MacPoster(item: item, source: (item.macDiscoveryStatus ?? "In Library").macString(locale: locale),
                              captionView: .search, catalog: catalog) { selected in
                        guard let path, library.searchDiscovery?.permits(scope) == true else { return }
                        library.openSearchItem(selected, path: path)
                    }.frame(width: width)
                }
            }
            .id(model.filters)
            MacDiscoverFooter(model: model, row: row, empty: items.isEmpty)
        } else {
            VStack(alignment: .leading, spacing: DesktopMediaRailLayout.headingSpacing) {
                Text(row.feed.title).macRailHeading().padding(.horizontal, MacRailLayout.inset)
                MacDiscoverFooter(model: model, row: row, empty: true)
            }
        }
    }
}

struct MacDiscoverGrid: View {
    let library: MacLibrary
    let scope: MacDiscovery.Audience
    let model: DiscoverBrowseModel
    let feed: DiscoverFeed
    @Environment(\.macBrowserPath) private var path

    var body: some View {
        if library.searchDiscovery?.permits(scope) == true, let row = model.visibleRows.first(where: { $0.feed == feed }) {
            let items = row.displayedItems.filter(model.filters.includes)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: MacPageLayout.spacing) {
                    MacPageHeader(Text(feed.title), count: items.count)
                    if row.awaitingFirstPage { MacPosterGridLoading(captionView: .search) }
                    MacGrid(items: items, library: library, captionView: .search) { item in
                        guard let path, library.searchDiscovery?.permits(scope) == true else { return }
                        library.openSearchItem(item, path: path)
                    }
                    if row.canContinue {
                        MacDiscoverGridEdge(model: model, feed: feed)
                            .id(items.last?.stablePresentationID)
                        if row.isLoading { MacPosterGridLoading(captionView: .search) }
                    }
                    MacDiscoverFooter(model: model, row: row, empty: items.isEmpty)
                }.padding(.vertical, MacPageLayout.verticalInset)
            }
        } else { ContentUnavailableView("Discover unavailable", systemImage: "film") }
    }
}

private struct MacDiscoverGridEdge: View {
    let model: DiscoverBrowseModel
    let feed: DiscoverFeed
    @State private var visible = false

    var body: some View {
        Color.clear.frame(height: 1)
            .onScrollVisibilityChange { visible = $0 }
            .task(id: visible) {
                if visible { await model.loadMoreVisibleItems(feed) }
            }
    }
}

private struct MacDiscoverFooter: View {
    let model: DiscoverBrowseModel
    let row: DiscoverRow
    let empty: Bool
    @State private var attempt: UUID?

    var body: some View {
        HStack {
            if let error = row.error {
                Text(error.userMessage)
                Button("Try again") { attempt = UUID() }
            } else if empty, row.nextPage == nil, !row.isLoading {
                Text("No matching titles")
                if model.filters.activeCount > 0 { Button("Clear Filters") { model.filters = .init() } }
            }
        }
        .padding(.horizontal, MacPageLayout.inset)
        .task(id: attempt) {
            guard let attempt else { return }
            let end = row.items.last(where: model.filters.includes)?.stablePresentationID
            await model.loadMore(row.feed)
            // A successful retry can still leave the same filtered edge on screen.
            if let updated = model.visibleRows.first(where: { $0.feed == row.feed }), updated.canContinue,
               updated.nextPage != row.nextPage,
               updated.items.last(where: model.filters.includes)?.stablePresentationID == end {
                await model.loadMoreVisibleItems(row.feed)
            }
            if self.attempt == attempt { self.attempt = nil }
        }
    }
}

struct MacDiscoverDestination: View {
    let library: MacLibrary
    let route: MacDiscoverRoute
    @Environment(\.macBrowserPath) private var path
    @Environment(\.locale) private var locale
    @State private var resolved: [MediaItem]?
    @State private var failure: LocalizedStringResource?
    @State private var retry = UUID()

    var body: some View {
        if let discovery = library.searchDiscovery, discovery.permits(route.scope) {
            Group {
                switch route.content {
                case .title(let item):
                    if let match = resolved?.first, let id = match.sourceAccountID,
                       let owner = library.source(id), !library.visibleSearchItems([match]).isEmpty {
                        MacSourceDetail(root: library, owner: owner, item: match)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                HStack(alignment: .top, spacing: 24) {
                                    MacCardFace(item: item, style: .poster, titleLogo: .off,
                                                seerConnected: discovery.seer.showsRequestMark(for: item))
                                        .frame(width: 200)
                                    VStack(alignment: .leading, spacing: 12) {
                                        MacPageHeading(title: Text(verbatim: item.title))
                                        Text(verbatim: item.metadataComponents(maxGenres: 3).joined(separator: " · "))
                                            .foregroundStyle(.secondary)
                                        if resolved != nil {
                                            if discovery.seer.isConfigured, discovery.seer.hasRequestIdentity(for: item) {
                                                MacRequestAction(discovery: discovery, item: item, children: nil)
                                                    .id(SeasonRequestState.itemKey(for: item))
                                            } else {
                                                Text("No matching title in your libraries.")
                                                SettingsLink { Text("Open Settings") }
                                            }
                                        }
                                        MacDetailInformation(item: item, version: nil, spoilers: library.viewer.spoilers.settings,
                                                             horizontalInset: 0)
                                    }
                                }
                                footer
                            }.frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, MacPageLayout.inset)
                                .padding(.vertical, MacPageLayout.verticalInset)
                        }
                    }
                case .person, .requests:
                    ScrollView {
                        let person: MediaPerson? = if case let .person(value, _, _) = route.content { value } else { nil }
                        LazyVStack(alignment: .leading, spacing: person == nil ? MacPageLayout.spacing : MacPageLayout.sectionSpacing) {
                            if let person {
                                MacPersonHeader(person: person)
                            } else {
                                MacPageHeader(Text("My Requests"), count: resolved?.count)
                            }
                            if let resolved {
                                if resolved.isEmpty {
                                    Text("No titles to show").padding(.horizontal, MacPageLayout.inset)
                                } else {
                                    MacGrid(items: resolved, library: library, captionView: .search,
                                            railTitle: person == nil ? nil : Text("Known for")) { item in
                                        guard let path, discovery.permits(route.scope) else { return }
                                        library.openSearchItem(item, path: path)
                                    }
                                }
                            }
                            footer
                        }.padding(.vertical, MacPageLayout.verticalInset)
                    }
                }
            }
            .task(id: retry) { await load(discovery) }
            .onChange(of: discovery.seer.personalRequestsRevision) {
                if case .requests = route.content { retry = UUID() }
            }
        } else {
            ContentUnavailableView("Discover unavailable", systemImage: "film")
        }
    }

    @ViewBuilder private var footer: some View {
        if let failure { MacBrowseFailure(message: failure) { retry = UUID() } }
        else if resolved == nil {
            switch route.content {
            case .title: ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            case .person:
                MacCardRail(title: Text("Known for"), customTitle: nil,
                            loadingCard: .init(captionView: .search, showsSubtitle: true)) { _ in EmptyView() }
            case .requests: MacPosterGridLoading(captionView: .search)
            }
        }
    }

    private func load(_ discovery: MacDiscovery) async {
        failure = nil
        do {
            let items: [MediaItem]
            switch route.content {
            case .title(let item): items = [item]
            case .person(_, let id, let known):
                var credits = known
                if let id, id > 0 {
                    let provider = TMDbPersonCreditsProvider(access: MetadataProviderConfig.resolved().tmdb)
                    let more = await provider.localizedCredits(tmdbPersonID: id, limit: 60, language: locale.identifier)
                    credits += more.map(\.item)
                }
                var identities = Set<String>()
                items = credits.filter {
                    let keys = MediaItemIdentity.overlapKeys(for: $0)
                    guard identities.isDisjoint(with: keys) else { return false }
                    identities.formUnion(keys)
                    return true
                }
            case .requests:
                items = try await discovery.seer.personallyRequestedTitles(identity: discovery.seer.requestIdentity,
                                                                            language: locale.identifier)
            }
            guard discovery.permits(route.scope) else { return }
            let matches = await discovery.match(items, scope: route.scope)
            guard discovery.permits(route.scope) else { return }
            guard matches.count == items.count else { throw AppError.invalidResponse }
            var seen = Set<String>()
            resolved = matches.filter { seen.insert($0.stablePresentationID).inserted }
        } catch {
            guard discovery.permits(route.scope) else { return }
            failure = (error as? AppError)?.userMessage ?? "Couldn’t load titles."
        }
    }
}
#endif
