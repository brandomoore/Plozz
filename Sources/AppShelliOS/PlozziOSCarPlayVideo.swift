#if os(iOS)
import AppRuntime
import CarPlay
import CoreMedia
import CoreModels
import FeatureHomeCore
import FeatureSearchCore

enum VideoDestination { case home, library, liveTV, search }

extension PlozziOSCarPlaySceneDelegate {
    func videoRoot(_ destination: VideoDestination) -> CPTemplate {
        guard canBrowseVideo, let authorization, let model else {
            return CPListTemplate(title: nil, sections: [])
        }
        let browser = PlozziOSCarPlayVideoBrowser(scene: self, authorization: authorization, app: model)
        switch destination {
        case .home: return browser.home()
        case .library: return browser.libraries()
        case .liveTV: return browser.liveTV()
        case .search: return browser.search()
        }
    }
}

@MainActor
final class PlozziOSCarPlayVideoBrowser: NSObject, CPSearchTemplateDelegate {
    weak var scene: PlozziOSCarPlaySceneDelegate?
    let authorization: String
    let app: PlozziOSAppModel
    let historyRevision: UInt64
    private var searchTask: Task<Void, Never>?
    private var searchRevision = UUID()

    init(scene: PlozziOSCarPlaySceneDelegate, authorization: String, app: PlozziOSAppModel) {
        self.scene = scene
        self.authorization = authorization
        self.app = app
        historyRevision = app.accountsProviders.trackerWatchHistory.revision
    }

    var current: Bool {
        scene?.canBrowseVideo == true && scene?.isCurrent(authorization) == true && app.allowsHomeContentAccess
            && app.accountsProviders.trackerWatchHistory.revision == historyRevision
    }

    var libraryScope: LibraryMatchScope {
        .init(accountIDs: Set(app.accountsProviders.homeAccounts.map(\.account.id)),
              disabledKeys: app.settings.homeVisibility.visibility.disabledKeys)
    }

    func check() throws {
        guard current, !Task.isCancelled else { throw CancellationError() }
    }

    static func refresh(_ list: CPListTemplate) {
        guard let page = list.userInfo as? VideoListPage else { return }
        list.updateSections([])
        page.previous = []
        page.show(0)
    }

    private func allowed(_ item: MediaItem) -> Bool {
        current && item.locallyValidatedPlayableSource && item.scheduledAirDate == nil
            && [.movie, .series, .season, .episode, .video].contains(item.kind)
            && !item.opensExternalSource && !item.isYouTubeTrailer
            && libraryScope.allows(accountID: item.sourceAccountID, libraryID: item.libraryID)
    }

    // Two rows are reserved for paging even on units with a small item allowance.
    var pageSize: Int { max(1, min(80, CPListTemplate.maximumItemCount - 2)) }

    func pagedList(
        _ title: String, // l10n:content - resolved CarPlay text or provider media title.
        empty: String,
        sections: @escaping ([CPListItem]) -> [CPListSection] = { [CPListSection(items: $0)] },
        afterDisplay: (@MainActor (Int) async throws -> Void)? = nil,
        load: @escaping @MainActor (Int) async throws -> (rows: [CPListItem], next: Int?)
    ) -> CPListTemplate {
        let list = CPListTemplate(title: title, sections: [])
        list.emptyViewTitleVariants = [LocalizedStringResource("Loading…").carPlayText(in: self.app)]
        let page = VideoListPage(list: list, browser: self, empty: empty, sections: sections, afterDisplay: afterDisplay, load: load)
        list.userInfo = page
        page.show(0)
        return list
    }

    func localPage<T>(_ values: [T], start: Int, row: (T) -> CPListItem?) -> ([CPListItem], Int?) {
        guard start < values.count else { return ([], nil) }
        let end = min(start + pageSize, values.count)
        return (values[start..<end].compactMap(row), end < values.count ? end : nil)
    }

    func action(_ title: String, detail: String? = nil, disclosure: Bool = false, // l10n:content - resolved CarPlay text or provider media title.
                perform: @escaping @MainActor () -> Void) -> CPListItem {
        selectionRow(title, detail: detail, disclosure: disclosure) { done in perform(); done() }
    }

    func selectionRow(_ title: String, detail: String?, disclosure: Bool = false, // l10n:content - resolved CarPlay text or provider media title.
                      select: @escaping @MainActor (@escaping () -> Void) -> Void) -> CPListItem {
        let row = CPListItem(text: title, detailText: detail)
        if disclosure { row.accessoryType = .disclosureIndicator }
        row.handler = { [weak self] _, done in
            guard self?.current == true else { done(); return }
            select(done)
        }
        return row
    }

    func configurePlayback(_ row: CPListItem, elapsed: Double = 0, duration: Double = 0, showsPlayIcon: Bool = true) {
        guard #available(iOS 26.4, *) else { return }
        func time(_ seconds: Double) -> CMTime {
            seconds.isFinite && seconds > 0 ? CMTime(seconds: seconds, preferredTimescale: 600) : .zero
        }
        let presentation: CPPlaybackConfiguration.Presentation = scene?.supportsVideoPlayback == true ? .video : .audio
        let action: CPPlaybackConfiguration.Action = showsPlayIcon ? .play : .none
        row.playbackConfiguration = .init(preferredPresentation: presentation, playbackAction: action,
                                          elapsedTime: time(elapsed), duration: time(duration))
    }

    private func mediaRow(_ item: MediaItem, downloadID: String? = nil) -> CPListItem? {
        guard allowed(item) else { return nil }
        let container = item.kind == .series || item.kind == .season
        let subtitle = item.kind == .episode ? [item.parentTitle, item.seasonEpisodeLabel].compactMap { $0 }.joined(separator: " · ")
            : item.productionYear.map(String.init)
        let row = selectionRow(item.title, detail: subtitle, disclosure: container) { [weak self] done in
            guard let self, self.allowed(item), let scene = self.scene else { done(); return }
            if container {
                scene.push(self.children(of: item))
                done()
            } else {
                scene.videoPlayback.play(item, app: self.app, downloadOnly: downloadID != nil, processed: done, isCurrent: { [weak scene, app = self.app,
                    authorization = self.authorization] in
                    guard scene?.canBrowseVideo == true, scene?.isCurrent(authorization) == true else { return false }
                    guard let downloadID else { return true }
                    return app.downloads.profileID == app.profiles.activeProfileID
                        && app.downloads.isPlayableRecord(downloadID)
                }, failure: { [weak scene] in scene?.showFailure() })
            }
        }
        if !container { configurePlayback(row, elapsed: item.resumePosition ?? 0, duration: item.runtime ?? 0) }
        return row
    }

    func home() -> CPListTemplate {
        var cached: [MediaItem]?
        weak var recent: CPListItem?
        return pagedList(LocalizedStringResource("Home").carPlayText(in: self.app), empty: LocalizedStringResource("Nothing to continue watching.").carPlayText(in: self.app), sections: { rows in
            let hasMusic = recent != nil && rows.first === recent
            guard !hasMusic || CPListTemplate.maximumSectionCount > 1 else { return [CPListSection(items: rows)] }
            let videos = hasMusic ? Array(rows.dropFirst()) : rows
            return (hasMusic ? [CPListSection(items: [rows[0]])] : []) + (videos.isEmpty ? [] : [
                CPListSection(items: videos, header: LocalizedStringResource("Continue Watching").carPlayText(in: self.app), sectionIndexTitle: nil)
            ])
        }) { [self] start in
            if cached == nil {
                let visibility = app.settings.homeVisibility.visibility
                guard visibility.isGlobalRowEnabled(.continueWatching) else {
                    let music = scene?.recentMusicHomeRow()
                    recent = music
                    return (music.map { [$0] } ?? [], nil)
                }
                let accounts = app.accountsProviders.homeAccounts
                var hits: [MediaItem] = []
                var failure: Error?
                var anySucceeded = false
                for account in accounts {
                    try check()
                    do {
                        let items = try await account.provider.viewerContinueWatching(
                            accountID: account.account.id, limit: pageSize, inLibraries: nil,
                            separateNextUp: !visibility.mergesNextUpRows && (visibility.separatesNextUp || account.provider.kind == .mediaShare),
                            excluding: visibility.excludedLibraryIDs(for: account.account.id)
                        )
                        try check()
                        anySucceeded = true
                        hits += items.compactMap { item in
                            guard item.sourceAccountID.map({ $0 == account.account.id }) != false else { return nil }
                            let owned = item.taggingSource(account.account.id)
                            return allowed(owned) ? owned : nil
                        }
                    } catch { failure = error }
                }
                try check()
                if !anySucceeded, let failure, scene?.recentMusicHomeRow() == nil { throw failure }
                let servers = accounts.sourceServerInfo()
                let scope = libraryScope
                let sources = app.identityIndex.identitySourcesProvider
                let merged = HomeAggregator.sortedByRecency(HomeAggregator.mergedHistory(
                    hits, origin: app.accountsProviders.trackerWatchHistory.enabled ? ContinueWatchingOrigin()
                        : ContinueWatchingOrigin(namespace: app.profiles.activeNamespace, accounts: accounts),
                    serverInfo: { servers[$0] }, identitySources: { item in
                        sources(item).filter { scope.allows(accountID: $0.accountID, libraryID: $0.libraryID) }
                    }))
                if app.accountsProviders.trackerWatchHistory.enabled {
                    cached = merged
                } else {
                    let pending = await app.pendingWatchMutations()
                    try check()
                    let recency = await app.appliedWatchRecency()
                    try check()
                    cached = HomeViewModel.reconcileContinueWatching(merged, pending: pending, appliedRecency: recency)
                }
            }
            let music = start == 0 ? scene?.recentMusicHomeRow() : nil
            recent = music
            let items = cached ?? []
            let end = min(start + max(1, pageSize - (music == nil ? 0 : 1)), items.count)
            let rows = start < end ? items[start..<end].compactMap { mediaRow($0) } : []
            return ((music.map { [$0] } ?? []) + rows, end < items.count ? end : nil)
        }
    }

    func libraries() -> CPListTemplate {
        pagedList(LocalizedStringResource("Library").carPlayText(in: self.app), empty: LocalizedStringResource("No video libraries available.").carPlayText(in: self.app)) { [self] start in
            if start == 0 { _ = await app.refreshNavigationLibraries() }
            try check()
            let libraries = app.visibleNavigationLibraries.filter {
                !$0.library.isMusic && [.movie, .series, .mixedLibrary, .video, .folder, .unknown].contains($0.library.kind)
            }
            var result: [CPListItem] = []
            if start == 0, app.downloads.profileID == app.profiles.activeProfileID, !app.downloads.playableRecords.isEmpty {
                result.append(action(LocalizedStringResource("Downloads").carPlayText(in: self.app), disclosure: true) { [weak self] in
                    guard let self else { return }
                    self.scene?.push(self.downloads())
                })
            }
            let count = max(1, pageSize - result.count)
            let end = min(start + count, libraries.count)
            if start < end {
                for library in libraries[start..<end] {
                    let name = libraryName(library)
                    result.append(action(name, detail: library.serverName, disclosure: true) { [weak self] in
                        guard let self else { return }
                        self.scene?.push(self.titles(in: library, name: name))
                    })
                }
            }
            return (result, end < libraries.count ? end : nil)
        }
    }

    private func libraryName(_ entry: AggregatedLibrary) -> String {
        app.settings.navigation.libraryLayout.customNames[entry.key] ?? entry.library.localizedTitle.map { $0.carPlayText(in: self.app) }
            ?? entry.library.title
    }

    private func titles(in library: AggregatedLibrary, name: String) -> CPListTemplate {
        var path = [(id: library.library.id, name: name)]
        weak var list: CPListTemplate?
        let template = pagedList(name, empty: LocalizedStringResource("No titles available.").carPlayText(in: self.app)) { [self] start in
            guard app.visibleNavigationLibraries.contains(where: { $0.key == library.key }),
                  let parent = path.last,
                  let provider = app.accountsProviders.provider(forAccountID: library.accountID) else { throw AppError.accessRestricted }
            let mixed = [.unknown, .folder, .mixedLibrary].contains(library.library.kind)
            let kind: MediaItemKind = mixed && provider.kind != .mediaShare ? (app.isOfflineMode ? .unknown : .mixedLibrary) : library.library.kind
            let limit = max(1, pageSize - (path.count > 1 ? 1 : 0))
            let page = try await provider.items(in: parent.id, kind: kind, page: PageRequest(startIndex: start, limit: limit))
            try check()
            var rows = page.items.prefix(limit).compactMap { item -> CPListItem? in
                guard item.sourceAccountID.map({ $0 == library.accountID }) != false,
                      item.libraryID.map({ $0 == library.library.id }) != false else { return nil }
                if item.kind == .folder, provider.kind == .mediaShare, library.library.kind == .folder,
                   !path.contains(where: { $0.id == item.id }) {
                    return action(item.title, disclosure: true) {
                        path.append((id: item.id, name: item.title))
                        if let list { Self.refresh(list) }
                    }
                }
                var item = item.taggingSource(library.accountID)
                item.libraryID = library.library.id
                return mediaRow(item)
            }
            if path.count > 1 {
                rows.insert(action(LocalizedStringResource("Back").carPlayText(in: self.app), detail: path[path.count - 2].name) {
                    guard path.count > 1 else { return }
                    path.removeLast()
                    if let list { Self.refresh(list) }
                }, at: 0)
            }
            let next = start + min(page.items.count, limit)
            return (rows, next < page.totalCount && next > start ? next : nil)
        }
        list = template
        return template
    }

    private func children(of parent: MediaItem) -> CPListTemplate {
        var cached: [MediaItem]?
        return pagedList(parent.title, empty: LocalizedStringResource("No episodes available.").carPlayText(in: self.app)) { [self] start in
            guard allowed(parent), let provider = app.provider(for: parent) else { throw AppError.accessRestricted }
            if cached == nil {
                let children: [MediaItem]
                if parent.kind == .season, let series = parent.seriesID {
                    children = try await provider.episodes(inSeason: parent.id, ofSeries: series)
                } else {
                    children = try await provider.children(of: parent.id)
                }
                try check()
                cached = children.compactMap { libraryScope.linkedChild($0, of: parent) }
            }
            return localPage(cached ?? [], start: start) { mediaRow($0) }
        }
    }

    private func downloads() -> CPListTemplate {
        pagedList(LocalizedStringResource("Downloads").carPlayText(in: self.app), empty: LocalizedStringResource("No downloaded videos.").carPlayText(in: self.app)) { [self] start in
            guard app.downloads.profileID == app.profiles.activeProfileID else { throw AppError.accessRestricted }
            return localPage(app.downloads.playableRecords, start: start) { record in
                app.downloads.playbackItem(for: record).flatMap { mediaRow($0, downloadID: record.identityKey) }
            }
        }
    }

    func search() -> CPSearchTemplate {
        let template = CPSearchTemplate()
        template.userInfo = self
        template.delegate = self
        return template
    }

    func searchTemplate(_ searchTemplate: CPSearchTemplate, updatedSearchText searchText: String,
                        completionHandler: @escaping ([CPListItem]) -> Void) {
        searchTask?.cancel()
        let revision = UUID()
        searchRevision = revision
        guard current, SearchPolicy.shouldSearch(SearchPolicy.normalized(searchText)) else { completionHandler([]); return }
        let query = SearchViewModel(accounts: app.accountsProviders.homeAccounts, limit: pageSize,
                                    identitySources: app.identityIndex.identitySourcesProvider,
                                    titleIndex: app.identityIndex.identitySnapshotStore,
                                    disabledLibraryKeys: { [weak app] in app?.settings.homeVisibility.visibility.disabledKeys ?? [] },
                                    libraryIsCurrent: { [weak self] in self?.current == true }, searchesStudioCredits: false)
        query.query = searchText
        searchTask = Task { [weak self] in
            await query.search()
            guard let self, self.current, !Task.isCancelled, self.searchRevision == revision else { completionHandler([]); return }
            if case .failed = query.state { self.scene?.showFailure() }
            completionHandler(SearchSection.results(in: query.state.value ?? [], scope: .topResults)
                .prefix(self.pageSize).compactMap { self.mediaRow($0) })
        }
    }

    func searchTemplate(_ searchTemplate: CPSearchTemplate, selectedResult item: CPListItem,
                        completionHandler: @escaping () -> Void) {
        guard current, let handler = item.handler else { completionHandler(); return }
        handler(item, completionHandler)
    }
}

/// Paging changes the current template instead of consuming another level of CarPlay's five-template stack.
@MainActor
private final class VideoListPage {
    weak var list: CPListTemplate?
    let browser: PlozziOSCarPlayVideoBrowser
    let empty: String
    let sections: ([CPListItem]) -> [CPListSection]
    let afterDisplay: (@MainActor (Int) async throws -> Void)?
    let load: @MainActor (Int) async throws -> ([CPListItem], Int?)
    var task: Task<Void, Never>?
    var previous: [Int] = []

    init(list: CPListTemplate, browser: PlozziOSCarPlayVideoBrowser, empty: String, sections: @escaping ([CPListItem]) -> [CPListSection],
         afterDisplay: (@MainActor (Int) async throws -> Void)?,
         load: @escaping @MainActor (Int) async throws -> ([CPListItem], Int?)) {
        self.list = list
        self.browser = browser
        self.empty = empty
        self.sections = sections
        self.afterDisplay = afterDisplay
        self.load = load
    }

    deinit { task?.cancel() }

    func show(_ start: Int) {
        task?.cancel()
        task = Task { [weak self, weak list, load, afterDisplay, browser] in
            do {
                try browser.check()
                let (items, next) = try await load(start)
                try browser.check()
                guard let self, let list else { return }
                var rows = items
                if let last = previous.last {
                    rows.insert(browser.action(LocalizedStringResource("Previous").carPlayText(in: browser.app)) { [weak self] in
                        _ = self?.previous.popLast()
                        self?.show(last)
                    }, at: 0)
                }
                if let next {
                    rows.append(browser.action(LocalizedStringResource("Next").carPlayText(in: browser.app)) { [weak self] in
                        self?.previous.append(start)
                        self?.show(next)
                    })
                }
                list.emptyViewTitleVariants = [self.empty]
                list.updateSections(rows.isEmpty ? [] : self.sections(Array(rows.prefix(CPListTemplate.maximumItemCount))))
                if !items.isEmpty { try await afterDisplay?(start) }
            } catch {
                guard !Task.isCancelled, browser.current, let list else { return }
                list.updateSections([CPListSection(items: [browser.action(LocalizedStringResource("Try again").carPlayText(in: browser.app)) { [weak self] in
                    self?.show(start)
                }])])
            }
        }
    }
}
#endif
