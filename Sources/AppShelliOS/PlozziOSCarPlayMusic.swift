#if os(iOS)
import CarPlay
import CoreModels
import FeatureMusic
import Observation

extension PlozziOSCarPlaySceneDelegate {
    func recentMusicHomeRow() -> CPListItem? {
        CarPlayMusicBrowser(scene: self)?.recentRow(title: LocalizedStringResource("Recent Music").carPlayText(in: self.model))
    }

    func musicRoot() -> CPTemplate {
        guard let browser = CarPlayMusicBrowser(scene: self) else {
            let list = CPListTemplate(title: LocalizedStringResource("Music").carPlayText(in: self.model), sections: [])
            list.emptyViewTitleVariants = [LocalizedStringResource("No music available.").carPlayText(in: self.model)]
            return list
        }
        return browser.root()
    }
}

@MainActor
private final class CarPlayMusicBrowser {
    private weak var scene: PlozziOSCarPlaySceneDelegate?
    private weak var model: PlozziOSAppModel?
    private let context: MusicContext
    private let sceneAuthorization: String
    private let runtimeAuthorization: String
    private let profileGeneration: Int
    private weak var availability: MusicAvailabilityModel?

    init?(scene: PlozziOSCarPlaySceneDelegate) {
        guard let sceneAuthorization = scene.authorization, let model = scene.model,
              let music = model.music, let runtimeAuthorization = music.authorizationID,
              let context = Self.context(model, authorization: runtimeAuthorization) else { return nil }
        self.scene = scene
        self.model = model
        self.context = context
        self.sceneAuthorization = sceneAuthorization
        self.runtimeAuthorization = runtimeAuthorization
        profileGeneration = model.profiles.selectionGeneration
        availability = music.availability
    }

    private static func context(_ model: PlozziOSAppModel, authorization: String) -> MusicContext? {
        guard model.allowsHomeContentAccess, !model.isChangingOfflineMode,
              PlozziOSMusicRuntime.authorizationID(appModel: model) == authorization,
              let music = model.music, music.authorizationID == authorization else { return nil }
        let libraries = music.availability.visibleLibraryIDs
        let accounts = music.availability.currentDetectedAccounts(in: model.accountsProviders.homeAccounts)
            .filter { libraries[$0.account.id]?.isEmpty == false }
        guard !accounts.isEmpty else { return nil }
        return MusicContext(accounts: accounts, visibleLibraryIDs: libraries, profileID: model.profiles.activeProfileID)
    }

    private var playbackAuthorized: Bool {
        guard let model, model.profiles.selectionGeneration == profileGeneration,
              let availability, availability === model.music?.availability else { return false }
        return Self.context(model, authorization: runtimeAuthorization)?.landingCacheKey == context.landingCacheKey
    }

    private var isCurrent: Bool {
        !Task.isCancelled && scene?.isCurrent(sceneAuthorization) == true && playbackAuthorized
    }

    private var limit: Int { min(100, CPListTemplate.maximumItemCount) }

    private func sections(_ rows: [CPListItem]) -> [CPListSection] {
        guard !rows.isEmpty, limit > 0, CPListTemplate.maximumSectionCount > 0 else { return [] }
        return [CPListSection(items: Array(rows.prefix(limit)))]
    }

    func root() -> CPTemplate {
        var rows: [CPListItem] = []
        if let track = model?.music?.player.controller.currentTrack, source(track.sourceAccountID) != nil {
            rows.append(row(LocalizedStringResource("Now Playing").carPlayText(in: self.model), symbol: "waveform") { browser in
                guard let track = browser.model?.music?.player.controller.currentTrack,
                      browser.source(track.sourceAccountID) != nil else { return }
                browser.scene?.push(CPNowPlayingTemplate.shared)
            })
        }
        rows.append(recentRow(title: LocalizedStringResource("Recently Played").carPlayText(in: self.model)))
        rows.append(row(LocalizedStringResource("Artists").carPlayText(in: self.model), symbol: "music.mic") { $0.browse(.artist) })
        rows.append(row(LocalizedStringResource("Albums").carPlayText(in: self.model), symbol: "square.stack") { $0.browse(.album) })
        rows.append(row(LocalizedStringResource("Playlists").carPlayText(in: self.model), symbol: "music.note.list") { $0.browse(.playlist) })
        let list = CPListTemplate(title: LocalizedStringResource("Music").carPlayText(in: self.model), sections: sections(rows))
        watchScope(of: list)
        return list
    }

    func recentRow(title: String) -> CPListItem { // l10n:content - resolved CarPlay text or provider media title.
        row(title, symbol: "clock") { $0.recent() }
    }

    private func source(_ accountID: String?) -> ResolvedMusicAccount? {
        guard let accountID else { return nil }
        return context.musicAccounts.first { $0.accountID == accountID }
    }

    private func row(_ title: String, detail: String? = nil, symbol: String? = nil, disclosure: Bool = true, // l10n:content - resolved CarPlay text or provider media title.
                     action: @escaping @MainActor (CarPlayMusicBrowser) async throws -> Void) -> CPListItem {
        let item = CPListItem(text: title, detailText: detail, image: symbol.flatMap { UIImage(systemName: $0) })
        item.accessoryType = disclosure ? .disclosureIndicator : .none
        item.handler = { _, done in
            Task { @MainActor in
                defer { done() }
                guard self.isCurrent else { return }
                do { try await action(self) }
                catch { if self.isCurrent { self.scene?.showFailure() } }
            }
        }
        return item
    }

    private func page(_ title: String, load: @escaping @MainActor () async throws -> [CPListItem]) { // l10n:content - resolved CarPlay text or provider media title.
        let list = CPListTemplate(title: title, sections: [])
        list.emptyViewTitleVariants = [LocalizedStringResource("Loading").carPlayText(in: self.model)]
        if #available(iOS 18.4, *) { list.showsSpinnerWhileEmpty = true }
        scene?.push(list)
        // A popped page owns neither a new navigation request nor a lingering fetch.
        list.userInfo = CarPlayMusicLoad(Task { [weak list] in
            guard isCurrent else { return }
            do {
                let rows = try await load()
                guard isCurrent, let list else { return }
                if #available(iOS 18.4, *) { list.showsSpinnerWhileEmpty = false }
                list.emptyViewTitleVariants = [LocalizedStringResource("No music available.").carPlayText(in: self.model)]
                list.updateSections(sections(rows))
            } catch {
                guard isCurrent, let list else { return }
                if #available(iOS 18.4, *) { list.showsSpinnerWhileEmpty = false }
                list.emptyViewTitleVariants = [LocalizedStringResource("Couldn’t load this item.").carPlayText(in: self.model)]
            }
        })
        watchScope(of: list)
    }

    private func watchScope(of list: CPListTemplate) {
        // A probe can change the visible libraries while Music remains available.
        // Don't leave the old list visible just because the scene root hasn't changed.
        let valid = withObservationTracking {
            isCurrent
        } onChange: { [weak self, weak list] in
            Task { @MainActor in
                guard let self, let list else { return }
                self.watchScope(of: list)
            }
        }
        guard !valid else { return }
        list.userInfo = nil
        if #available(iOS 18.4, *) { list.showsSpinnerWhileEmpty = false }
        list.emptyViewTitleVariants = [LocalizedStringResource("Reopen Music to browse this library.").carPlayText(in: self.model)]
        list.updateSections([])
    }

    private func recent() {
        page(LocalizedStringResource("Recently Played").carPlayText(in: self.model)) {
            let landing = MusicLandingViewModel(context: self.context, sampleSize: min(30, self.limit))
            await landing.load()
            guard self.isCurrent else { throw CancellationError() }
            if case let .failed(error) = landing.state { throw error }
            return (landing.state.value?.recentlyPlayed ?? []).prefix(self.limit).map {
                switch $0 {
                case .album(let album): return self.albumRow(album)
                case .playlist(let playlist): return self.playlistRow(playlist)
                case .track(let track):
                    return self.row(track.title, detail: track.subtitle, symbol: "music.note",
                                    disclosure: false) {
                        $0.play([track], index: 0)
                    }
                }
            }
        }
    }

    private func browse(_ kind: MusicItemKind) {
        let title: String // l10n:content - resolved CarPlay text or provider media title.
        switch kind {
        case .artist: title = LocalizedStringResource("Artists").carPlayText(in: self.model)
        case .album: title = LocalizedStringResource("Albums").carPlayText(in: self.model)
        case .playlist: title = LocalizedStringResource("Playlists").carPlayText(in: self.model)
        default: return
        }
        page(title) {
            let grid = MusicGridViewModel(context: self.context, kind: kind, pageLimit: self.limit)
            await grid.loadFirstPageIfNeeded()
            guard self.isCurrent else { throw CancellationError() }
            switch kind {
            case .artist:
                return grid.artists.prefix(self.limit).map { artist in
                    self.row(artist.name) { $0.artist(artist) }
                }
            case .album: return grid.albums.prefix(self.limit).map { self.albumRow($0) }
            case .playlist: return grid.playlists.prefix(self.limit).map { self.playlistRow($0) }
            default: return []
            }
        }
    }

    private func artist(_ artist: MusicArtist) {
        guard let account = source(artist.sourceAccountID) else { return }
        page(artist.name) {
            let albums = try await account.provider.musicItems(
                in: artist.id, kind: .album, page: PageRequest(startIndex: 0, limit: self.limit),
                libraryIDs: account.libraryIDs
            )
            guard self.isCurrent else { throw CancellationError() }
            // Plozz → Music → Artists → artist leaves one template for Now Playing.
            return albums.albums.prefix(self.limit).map { album in
                self.row(album.title, symbol: "play.fill", disclosure: false) { browser in
                    let tracks = try await account.provider.tracks(in: album.id)
                    guard browser.isCurrent else { return }
                    guard !tracks.isEmpty else { browser.scene?.showFailure(); return }
                    browser.play(tracks.map { $0.taggingSource(account.accountID) }, index: 0)
                }
            }
        }
    }

    private func albumRow(_ album: MusicAlbum) -> CPListItem {
        row(album.title, detail: album.artistName, symbol: "opticaldisc") {
            $0.tracks(title: album.title, id: album.id, accountID: album.sourceAccountID, playlist: false)
        }
    }

    private func playlistRow(_ playlist: MusicPlaylist) -> CPListItem {
        row(playlist.title, symbol: "music.note.list") {
            $0.tracks(title: playlist.title, id: playlist.id, accountID: playlist.sourceAccountID, playlist: true)
        }
    }

    private func tracks(title: String, id: String, accountID: String?, playlist: Bool) { // l10n:content - resolved CarPlay text or provider media title.
        guard let account = source(accountID) else { return }
        page(title) {
            let tracks = try await account.provider.tracks(in: id)
            guard self.isCurrent else { throw CancellationError() }
            let queue = tracks.enumerated().map { index, track in
                var entry = track.taggingSource(account.accountID)
                if playlist { entry.playlistEntryID = "\(id):\(index)" }
                return entry
            }
            // CarPlay limits the displayed rows, not the playable queue.
            return queue.prefix(self.limit).enumerated().map { index, track in
                self.row(track.title, detail: track.artistName, disclosure: false) {
                    $0.play(queue, index: index)
                }
            }
        }
    }

    private func play(_ tracks: [CoreModels.MusicTrack], index: Int) {
        guard isCurrent, tracks.indices.contains(index), let model, let player = model.music?.player,
              let account = source(tracks[index].sourceAccountID),
              tracks.allSatisfy({ $0.sourceAccountID == account.accountID }) else { return }
        scene?.videoPlayback.stop()
        _ = HomeViewPlaybackHandoff.request()
        playMusicQueue(
            tracks, startingAt: index, from: account, using: player.controller,
            authenticatedHTTPResolver: model.authenticatedHTTPResolver,
            isAuthorized: { !Task.isCancelled && self.playbackAuthorized }
        )
        scene?.push(CPNowPlayingTemplate.shared)
    }
}

private final class CarPlayMusicLoad {
    let task: Task<Void, Never>
    init(_ task: Task<Void, Never>) { self.task = task }
    deinit { task.cancel() }
}
#endif
