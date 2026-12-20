#if os(macOS)
import CoreModels
import HomeBrowseKit
import SharedRendering
import SwiftUI

extension MacLibrary {
    func canBrowseTags(for subject: MediaItem, seed: MediaItem?) -> Bool {
        guard let id = subject.sourceAccountID, let owner = source(id), owner.authorized,
              subject.locallyValidatedPlayableSource, !subject.opensExternalSource,
              !subject.isPersonalVideo, owner.provider is any MediaTagProviding else { return false }
        let sameCopy = seed?.id == subject.id && seed?.sourceAccountID == id && seed?.kind == subject.kind
        if let libraryID = subject.libraryID ?? (sameCopy ? seed?.libraryID : nil) {
            return discoveryScope.allows(accountID: id, libraryID: libraryID)
        }
        return true
    }

    func tagBrowser(_ tag: String, excluding subject: MediaItem, seed: MediaItem?, session: MacSession) -> HomeRowBrowseModel? {
        guard session.library === self, session.unlockRequest == nil, profileID == session.profileID,
              !session.spoilers.shouldHideText(for: subject), canBrowseTags(for: subject, seed: seed),
              let id = subject.sourceAccountID else { return nil }
        let accounts = customRowAccounts.filter { $0.provider is any MediaTagProviding }
        let ids = Set(accounts.map(\.account.id))
        guard ids.contains(id) else { return nil }
        let disabled = home.visibility.disabledKeys
        var origin = subject
        if let seed, seed.id == subject.id, seed.sourceAccountID == id, seed.kind == subject.kind {
            origin.sources += seed.sources
        }
        let model = HomeRowBrowseModel.tagged(tag, excluding: origin, accounts: accounts, disabledKeys: disabled,
                                               discover: { await Self.tagLibraries($0) }) { [weak self, weak session] in
            guard let self, let session, session.library === self, session.profileID == self.profileID,
                  session.unlockRequest == nil, self.home.visibility.disabledKeys == disabled else { return false }
            return ids.allSatisfy { self.source($0)?.authorized == true }
        }
        // The grid's view task is suspended behind Details. Its route still
        // owns the model, so keep a weak subscription on each contributing owner.
        for id in ids { source(id)?.rowBrowsers.add(model) }
        return model
    }

    private nonisolated static func tagLibraries(_ accounts: [ResolvedAccount]) async -> FanoutResult<[AggregatedLibrary]> {
        let owners = Dictionary(uniqueKeysWithValues: accounts.map { ($0.account.id, $0) })
        return await Fanout.run(sources: accounts.map(\.account.id), publication: .completeOnly, fetch: { id in
            guard let owner = owners[id] else { return Result<[AggregatedLibrary], AppError>.failure(.accessRestricted) }
            do {
                let libraries = try await LibraryInventoryStore.shared.refresh(for: owner) {
                    try await owner.provider.libraries()
                }
                return .success(libraries.map {
                    AggregatedLibrary(accountID: id, accountName: owner.account.userName, serverName: owner.account.server.name,
                                      providerKind: owner.provider.kind, library: $0.taggingSource(id))
                })
            } catch {
                return .failure(error is CancellationError ? .cancelled : (error as? AppError) ?? .invalidResponse)
            }
        }, merge: { $0.flatMap { $0 } }, onProgress: { _ in })
    }
}

struct MacDetailTags: View {
    let library: MacLibrary
    let subject: MediaItem
    let seed: MediaItem?
    let tags: [String]
    @Environment(MacSession.self) private var session

    var body: some View {
        MacBrowseLinks(key: \HomeRowBrowseModel.title) { focus, open in
            WrappingHStackLayout(spacing: 8, lineSpacing: 8) {
                ForEach(tags, id: \.self) { tag in
                    let select = {
                        if let model = library.tagBrowser(tag, excluding: subject, seed: seed, session: session) {
                            open(model)
                        }
                    }
                    Button(action: select) {
                        Text(verbatim: tag).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading).padding(.horizontal, 4).padding(.vertical, 2)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .focusable(true, interactions: .edit)
                    .focused(focus, equals: tag)
                    .onKeyPress(keys: [.return, .space], phases: .down) { _ in select(); return .handled }
                    .accessibilityLabel(Text(verbatim: tag))
                }
            }
        }
    }
}

typealias MacTagGrid = MacRowGrid

struct MacRowGrid: View {
    let library: MacLibrary
    @Bindable var model: HomeRowBrowseModel
    var home: MacHomeBrowseRoute?
    @State private var request = 0
    @State private var loaded: Load?
    @Environment(\.locale) private var locale

    private func visible(_ items: [MediaItem]) -> [MediaItem] {
        home?.visibleItems(items, in: library) ?? library.visibleSearchItems(items)
    }

    var body: some View {
        if model.scopeIsCurrent {
            let watchlist = home?.rowID == .global(.watchlist)
            let matches = model.query == model.appliedQuery ? visible(model.items) : []
            let load = Load(query: model.query, request: request, snapshot: model.liveSnapshot)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        (home?.title ?? Text(verbatim: model.title)).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                            .fixedSize(horizontal: false, vertical: true)
                        if !model.isLoading && !model.hasMore && model.error == nil && !matches.isEmpty {
                            Text(matches.count, format: .number).font(.title3.weight(.medium)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        controls
                    }
                    .padding(.horizontal, 28)
                    if !matches.isEmpty {
                        MacBrowseLinks(key: \MacTitleRoute.item.stablePresentationID,
                                       itemIDs: matches.map(\.stablePresentationID)) { focus, open in
                            MacGrid(items: matches, library: library, landscape: model.style == .landscape, focus: focus) { item in
                                guard model.scopeIsCurrent, !visible([item]).isEmpty else { return }
                                open(MacTitleRoute(item: item, opensSeries: home?.rowID == .global(.continueWatching)))
                            }
                        }
                    }
                    if watchlist && library.feeds.watchlistFailed {
                        MacBrowseFailure(message: "Some Watchlists couldn’t load.") { library.revision = UUID() }
                    } else if let error = model.error {
                        MacBrowseFailure(message: error.userMessage) { request += 1 }
                    } else if model.isLoading || loaded != load {
                        if matches.isEmpty { MacPosterGridLoading(landscape: model.style == .landscape) }
                        else { ProgressView().frame(maxWidth: .infinity) }
                    } else if model.hasMore {
                        Button("Load more") { request += 1 }
                            .frame(maxWidth: .infinity)
                            .onAppear { request += 1 }
                    } else if matches.isEmpty {
                        ContentUnavailableView("No titles to show", systemImage: home == nil ? "tag" : "rectangle.stack")
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 18)
            }
            .id(model.query)
            .task(id: watchlist ? library.revision : nil) {
                if watchlist && model.scopeIsCurrent { await library.feeds.loadWatchlist(in: library) }
            }
            .task(id: load) {
                guard loaded != load else { return }
                await model.load()
                if !Task.isCancelled { loaded = load }
            }
        } else {
            ContentUnavailableView("Row unavailable", systemImage: home == nil ? "tag" : "rectangle.stack")
                .onAppear { model.invalidate() }
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Menu {
                HomeContentSortOptions(query: $model.query)
            } label: {
                Label { Text(model.query.sortTitle) } icon: { Image(systemName: "arrow.up.arrow.down") }
            }
            .accessibilityLabel(Text("Sort: \(model.query.sortTitle)"))
            .accessibilityIdentifier("home-row-sort-menu")
            Menu("Filter", systemImage: model.query.activeFilterCount > 0
                 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") {
                HomeContentFilterOptions(query: $model.query)
            }
            .accessibilityValue(Text(verbatim: model.query.filterSummary(in: locale)))
            .accessibilityIdentifier("home-row-filter-menu")
        }
        .buttonBorderShape(.capsule)
        .fixedSize()
    }

    private struct Load: Equatable {
        let query: HomeContentQuery
        let request: Int
        let snapshot: [MediaItem]?
    }
}
#endif
