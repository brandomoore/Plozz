#if os(macOS)
import CoreModels
import CoreNetworking
import EnginePlozzigenMac
import SharedRendering
import SwiftUI

@MainActor
final class MacPlaybackPanel: MacPlayerPanelContent {
    private let selected: MediaItem
    private let protection: SpoilerSettingsModel
    private let shelves: MacPlayerShelves?
    private weak var owner: MacLibrary?

    init(item: MediaItem, owner: MacLibrary?, session: MacSession, player: MacPlayer, spoilers: SpoilerSettingsModel) {
        selected = item
        protection = spoilers
        self.owner = owner
        if let owner, !item.isExtra, !item.isTrailer, owner.provider.kind != .mediaShare {
            shelves = MacPlayerShelves(item: item.taggingSource(owner.account.id), library: owner,
                                       session: session, player: player)
        } else {
            shelves = nil
        }
    }

    private var item: MediaItem { shelves?.item ?? selected }
    var accountID: String? { owner?.account.id }
    private var spoilers: SpoilerSettings { protection.settings }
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

    var artworkSource: MacEpisodeArtwork? {
        guard owner?.active == true else { return nil }
        let media = item
        let placement: ArtworkPlacement = media.kind == .episode ? .episodeThumbnail : .landscapeCard
        let url = media.artworkReferences(for: placement).compactMap { reference -> URL? in
            if case .remote(let url) = reference { return url }
            return nil
        }.first ?? media.backdropURL
        let subject = spoilers.shouldHideThumbnail(for: selected) ? selected : media
        return MacEpisodeArtwork(subject, url: url, spoilers: spoilers)
    }

    private var artwork: AnyView? {
        guard let art = artworkSource, let url = art.url else { return nil }
        return AnyView(MacPanelImage(url: url, blurred: art.blurred))
    }

    var chapterArt: ((MediaChapter) -> AnyView?)? {
        guard owner?.active == true, !hideSpoilers else { return nil }
        return { chapter in chapter.imageURL.map { AnyView(MacPanelImage(url: $0, blurred: false)) } }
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
        let url: URL?
        let blurred: Bool
    }

    var body: some View {
        let track = player.isMusic && session.musicLibrariesAvailable ? session.queue[session.queueIndex] : nil
        let panel = player.panelContent as? MacPlaybackPanel
        let info = panel?.info
        let artwork = panel?.artworkSource
        let identity = Identity(title: track?.title ?? info?.title ?? player.title, subtitle: track?.subtitle ?? info?.subtitle,
                                url: track?.artworkURL ?? artwork?.url, blurred: artwork?.blurred == true)
        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
            .onChange(of: player.restartsSongOnPrevious, initial: true) {
                if session.player === player { session.refreshMusicCommands() }
            }
            .task(id: identity) {
                guard session.player === player, session.unlockRequest == nil, !Task.isCancelled,
                      !player.isMusic || track != nil else { return }
                if panel != nil { player.setSystemMedia(track: nil) }
                guard let url = identity.url, let library = session.library,
                      let owner = library.source(track?.sourceAccountID ?? panel?.accountID), owner.authorized else { return }
                do {
                    let image = try await library.artwork.image(url: url, maxPixels: player.isMusic ? 560 : 448,
                                                                library: library, blurred: identity.blurred)
                    try Task.checkCancellation()
                    guard session.player === player, session.unlockRequest == nil, session.library === library,
                          library.source(owner.account.id) === owner, owner.authorized,
                          owner.profileID == session.profileID, !player.isMusic || session.musicLibrariesAvailable,
                          panel?.artworkSource == artwork else { return }
                    player.setSystemMedia(track: track, artwork: image)
                } catch is CancellationError {
                    return
                } catch {
                    if !Task.isCancelled { PlozzLog.playback.error("System playback artwork unavailable.") }
                }
            }
    }
}

private struct MacPanelImage: View {
    let url: URL
    let blurred: Bool

    var body: some View {
        MacArtwork(url: url, maxPixels: 448, blurred: blurred) { image in
            if let image { image.resizable().scaledToFill() }
            else { Rectangle().fill(.quaternary) }
        }
    }
}
#endif
