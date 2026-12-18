#if os(macOS)
import CoreModels
import CoreNetworking
import EnginePlozzigenMac
import SharedRendering
import SwiftUI

extension MacSession {
    func configureUpNext(_ player: MacPlayer, item: MediaItem, owner: MacLibrary) {
        guard !item.isExtra, !item.isTrailer else { return }
        if let playlist = videoPlaylist {
            let index = playlist.currentIndex + 1
            guard index < playlist.totalCount else { return }
            player.upNext = { [weak self, weak player, weak owner] in
                guard let self, let player, let owner, self.player === player, self.videoPlaylist === playlist,
                      !self.switchingProfile, self.library?.source(playlist.accountID) === owner, owner.authorized else { return nil }
                return MacNextVideo(label: "Play next video") { [weak self, weak player] in
                    guard let self, let player, !self.switchingProfile else { return }
                    self.playPlaylistSlot(index, in: playlist, from: player)
                }
            }
        } else if item.kind == .episode {
            player.upNext = { [weak self, weak player, weak owner] in
                guard let self, let player, let owner, self.player === player, !self.switchingProfile,
                      self.library?.source(item.sourceAccountID) === owner, owner.authorized,
                      let next = try await owner.followingEpisode(after: item), !Task.isCancelled,
                      self.player === player, !self.switchingProfile, self.viewer === owner.viewer,
                      self.library?.source(owner.account.id) === owner, owner.authorized,
                      MacPlayerShelves.belongs(next, to: owner.account.id), next.kind == .episode,
                      !next.isMetadataOnlyEpisode, next.locallyValidatedPlayableSource, !next.opensExternalSource,
                      !next.isUpcomingUnaired else { return nil }
                let target = next.taggingSource(owner.account.id)
                return MacNextVideo(label: "Play next episode") { [weak self, weak player] in
                    guard let self, let player, !self.switchingProfile else { return }
                    self.switchVideo(to: target, from: player)
                }
            }
        }
    }
}

@MainActor
final class MacPlaybackPanel: MacPlayerPanelContent {
    private let selected: MediaItem
    private let protection: SpoilerSettingsModel
    private let shelves: MacPlayerShelves?
    private weak var owner: MacLibrary?
    private weak var session: MacSession?

    init(item: MediaItem, owner: MacLibrary?, session: MacSession, player: MacPlayer, spoilers: SpoilerSettingsModel) {
        selected = item
        protection = spoilers
        self.owner = owner
        self.session = session
        if let owner, !item.isExtra, !item.isTrailer, owner.provider.kind != .mediaShare {
            shelves = MacPlayerShelves(item: item.taggingSource(owner.account.id), library: owner,
                                       session: session, player: player)
        } else {
            shelves = nil
        }
    }

    private var item: MediaItem { shelves?.item ?? selected }
    var accountID: String? { owner?.account.id }
    private var spoilers: SpoilerSettings { owner?.viewer.spoilers.settings ?? protection.settings }
    var hideSpoilers: Bool { spoilers.shouldHideText(for: item) || spoilers.shouldHideText(for: selected) }

    var info: MacPlayerInfo {
        let media = item
        let parent = media.kind == .episode ? (media.parentTitle ?? selected.parentTitle) : nil
        let name = hideSpoilers ? spoilers.maskedTitle(for: media).macString(locale: .current) : media.title
        let number = media.seasonEpisodeLabel ?? selected.seasonEpisodeLabel
        let secondary = [number, parent != nil && (!hideSpoilers || number == nil) ? name : nil]
            .compactMap { $0 }.joined(separator: " · ")
        let detail = MacHeroCopy(item: media, detail: true, spoilers: spoilers)
        return MacPlayerInfo(title: parent ?? name, subtitle: secondary.isEmpty ? nil : secondary,
                             name: name, facts: hideSpoilers ? number : detail.facts,
                             overview: hideSpoilers ? nil : detail.summary, artwork: artwork)
    }

    struct Artwork: Equatable {
        let urls: [URL]
        let blurred: Bool
    }

    fileprivate var lookupItem: MediaItem? {
        guard let owner, owner.active, !spoilers.shouldHideThumbnail(for: selected),
              !spoilers.shouldHideThumbnail(for: item), MacPlayerShelves.belongs(item, to: owner.account.id) else { return nil }
        return item.taggingSource(owner.account.id)
    }

    fileprivate var placements: [ArtworkPlacement] {
        item.kind == .episode ? [.episodeThumbnail] : [.landscapeCard, .homeHero, .poster]
    }

    var artworkSource: Artwork? {
        guard let owner, owner.active else { return nil }
        let media = item
        let subject = spoilers.shouldHideThumbnail(for: selected) ? selected : media
        let hidden = spoilers.shouldHideThumbnail(for: subject)
        var seen = Set<URL>()
        var urls: [URL] = []
        let accountID = owner.account.id
        for source in [media, selected] where (source.selectedSourceAccountID ?? source.sourceAccountID ?? accountID) == accountID {
            let candidates: [URL]
            if hidden && spoilers.mode == .placeholder {
                candidates = source.protectedSeriesURLs(portrait: false)
            } else {
                let resume = MacResumeSource(item: source, style: .thumbnail, spoilers: spoilers, settings: owner.cards.artwork,
                                             area: .playback)
                candidates = source.kind == .episode
                    ? resume.artwork + source.protectedSeriesURLs(portrait: false)
                    : resume.artwork
            }
            for url in candidates {
                let origin = AuthenticatedArtworkReference(url: url)?.accountID
                    ?? source.artworkSourceAccountID(for: url) ?? source.sourceAccountID ?? accountID
                guard origin == accountID, seen.insert(url).inserted else { continue }
                urls.append(url)
            }
        }
        return urls.isEmpty ? nil : Artwork(urls: urls, blurred: hidden && spoilers.mode == .blur)
    }

    private var artwork: AnyView? {
        guard let session else { return nil }
        if let lookupItem {
            let local = artworkSource?.urls ?? []
            return AnyView(MacPreferredArtwork(item: lookupItem, area: .playback, placements: placements, local: local) { urls in
                MacPanelImage(urls: urls, blurred: false)
            }.environment(session))
        }
        guard let art = artworkSource else { return nil }
        return AnyView(MacPanelImage(urls: art.urls, blurred: art.blurred).environment(session))
    }

    var chapterArt: ((MediaChapter) -> AnyView?)? {
        guard owner?.active == true, !hideSpoilers, let session else { return nil }
        return { [weak session] chapter in
            guard let session, let url = chapter.imageURL else { return nil }
            return AnyView(MacPanelImage(urls: [url], blurred: false).environment(session))
        }
    }

    func load() async { await shelves?.load() }

    func shelf(_ tab: PlayerOptionalTab) -> AnyView? {
        guard let shelves, shelves.hasContent(tab) else { return nil }
        return AnyView(MacPlayerShelf(model: shelves, tab: tab))
    }

    var previous: (() -> Void)? {
        if let shelves, let playlist = shelves.playlist {
            let index = playlist.currentIndex - 1
            guard index >= 0 else { return nil }
            return { shelves.selectSlot(index) }
        }
        guard let shelves, let episode = shelves.previous else { return nil }
        return { shelves.play(episode) }
    }

    var next: (() -> Void)? {
        if let shelves, let playlist = shelves.playlist {
            let index = playlist.currentIndex + 1
            guard index < playlist.totalCount else { return nil }
            return { shelves.selectSlot(index) }
        }
        guard let shelves, let episode = shelves.next else { return nil }
        return { shelves.play(episode) }
    }
}

/// Identity follows the queue and spoiler policy. The engine owns elapsed time,
/// playback state, remote command registration and cleanup on every route.
struct MacSystemMediaUpdates: View {
    let session: MacSession
    let player: MacPlayer

    private struct Identity: Equatable {
        let title: String // l10n:content — current media title
        let subtitle: String? // l10n:content — episode, artist or album metadata
        let urls: [URL]
        let blurred: Bool
    }

    var body: some View {
        let track = player.isMusic ? session.playingTrack : nil
        let panel = player.panelContent as? MacPlaybackPanel
        let info = panel?.info
        let artwork = panel?.artworkSource
        if let panel, let item = panel.lookupItem {
            MacPreferredArtwork(item: item, area: .playback, placements: panel.placements, local: artwork?.urls ?? []) { urls in
                updates(track: nil, panel: panel, info: info, artwork: artwork, urls: urls)
            }
        } else {
            updates(track: track, panel: panel, info: info, artwork: artwork, urls: track?.artworkURL.map { [$0] } ?? artwork?.urls ?? [])
        }
    }

    private func updates(track: MusicTrack?, panel: MacPlaybackPanel?, info: MacPlayerInfo?,
                         artwork: MacPlaybackPanel.Artwork?, urls: [URL]) -> some View {
        let identity = Identity(title: track?.title ?? info?.title ?? player.title, subtitle: track?.subtitle ?? info?.subtitle,
                                urls: urls, blurred: artwork?.blurred == true)
        return Color.clear.allowsHitTesting(false).accessibilityHidden(true)
            .onChange(of: player.restartsSongOnPrevious, initial: true) {
                if session.player === player { session.refreshMusicCommands() }
            }
            .task(id: identity) {
                guard session.player === player, session.unlockRequest == nil, !Task.isCancelled,
                      !player.isMusic || track != nil else { return }
                if panel != nil { player.setSystemMedia(track: nil) }
                guard !identity.urls.isEmpty, let library = session.library,
                      let owner = library.source(track?.sourceAccountID ?? panel?.accountID), owner.authorized else { return }
                for url in identity.urls {
                    guard session.player === player, session.library === library, owner.authorized,
                          !Task.isCancelled, session.unlockRequest == nil else { return }
                    do {
                        let image = try await library.artwork.image(url: url, maxPixels: player.isMusic ? 560 : 448,
                                                                    library: library, blurred: identity.blurred)
                        try Task.checkCancellation()
                        guard session.player === player, session.unlockRequest == nil, session.library === library,
                              library.source(owner.account.id) === owner, owner.authorized,
                              owner.profileID == session.profileID, !player.isMusic || session.musicLibrariesAvailable,
                              panel?.artworkSource == artwork else { return }
                        player.setSystemMedia(track: track, artwork: image)
                        return
                    } catch is CancellationError {
                        return
                    } catch {
                        if (error as? AppError)?.interruptsAccountReads == true { break }
                    }
                }
                if !Task.isCancelled { PlozzLog.playback.error("System playback artwork unavailable.") }
            }
    }
}

private struct MacPanelImage: View {
    let urls: [URL]
    let blurred: Bool

    var body: some View {
        MacArtwork(candidates: urls, maxPixels: 448, blurred: blurred) { image, _, unavailable in
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            else if unavailable { Image(systemName: "film").foregroundStyle(.secondary) }
            else { Rectangle().fill(.quaternary) }
        }
    }
}
#endif
