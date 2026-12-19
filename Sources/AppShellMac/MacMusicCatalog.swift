#if os(macOS)
import CoreModels
import FeatureMusicCore
import Foundation
import Observation

extension MusicTrack {
    /// A playlist row can omit the metadata needed for lyrics and album links.
    /// Never replace its occurrence or its curated fields with playback metadata.
    func fillingMusicDetails(from details: MusicTrack) -> MusicTrack {
        guard id == details.id, sourceAccountID == nil || details.sourceAccountID == nil ||
                sourceAccountID == details.sourceAccountID else { return self }
        var track = self
        if track.artworkURL == nil { track.artworkURL = details.artworkURL }
        if track.artistName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            track.artistName = details.artistName
        }
        if track.albumTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            track.albumTitle = details.albumTitle
        }
        if track.artistID == nil, track.artistName == details.artistName { track.artistID = details.artistID }
        if track.albumID == nil, track.albumTitle == details.albumTitle { track.albumID = details.albumID }
        if (track.duration ?? 0) <= 0 { track.duration = details.duration }
        return track
    }
}

@MainActor
struct MacMusicScope {
    let owner: MacLibrary
    let provider: any MusicProvider
    let section: MediaLibrary

    var accountID: String { owner.account.id }

    func isCurrent(in session: MacSession) -> Bool {
        guard !section.id.isEmpty, !session.switchingProfile, let library = session.library, library.source(accountID) === owner,
              session.viewer === owner.viewer, owner.profileID == session.profileID, owner.authorized else { return false }
        return library.visibleLibraries(of: owner).contains { $0.isMusic && $0.id == section.id }
    }

    func play(_ tracks: [MusicTrack], startingAt index: Int, shuffled: Bool = false, in session: MacSession) {
        guard isCurrent(in: session) else { return }
        session.playTracks(tracks, startingAt: index, shuffled: shuffled, from: self)
    }

    func tracks(in id: String, playlist: Bool, session: MacSession) async throws -> [MusicTrack] {
        guard !id.isEmpty, isCurrent(in: session) else { throw AppError.accessRestricted }
        let songs = try await provider.tracks(in: id)
        try Task.checkCancellation()
        guard isCurrent(in: session), songs.allSatisfy({
            !$0.id.isEmpty && ($0.sourceAccountID == nil || $0.sourceAccountID == accountID)
        }) else { throw AppError.accessRestricted }
        return songs.enumerated().map { index, song in
            var entry = song.taggingSource(accountID)
            if playlist, entry.playlistEntryID == nil { entry.playlistEntryID = "\(id):\(index)" }
            return entry
        }
    }

    func songs(for match: SpokenMusicMatch, session: MacSession,
               check: @MainActor () throws -> Void) async throws -> [MusicTrack] {
        switch match {
        case .song(let song): return [song]
        case .album(let album): return try await tracks(in: album.id, playlist: false, session: session)
        case .playlist(let playlist): return try await tracks(in: playlist.id, playlist: true, session: session)
        case .artist(let artist):
            guard isCurrent(in: session) else { throw AppError.accessRestricted }
            let songs = try await provider.tracks(by: artist.id, in: section.id)
            try check()
            guard isCurrent(in: session), songs.allSatisfy({
                !$0.id.isEmpty && ($0.sourceAccountID == nil || $0.sourceAccountID == accountID)
            }) else { throw AppError.accessRestricted }
            return songs.map { $0.taggingSource(accountID) }
        }
    }
}

/// Keep browsable pages only while searching this library so refining a
/// partial query doesn't fetch them again. Voice uses exact lookup instead.
@MainActor @Observable
final class MacMusicCatalog {
    private var items = MusicPage()
    private(set) var failure: LocalizedStringResource?
    private(set) var loading = true
    private var offsets: [MusicItemKind: Int] = [:]
    private var finished: Set<MusicItemKind> = []
    @ObservationIgnored private var seen: [MusicItemKind: Set<String>] = [:]
    @ObservationIgnored private var interrupted = false
    private static let searchKinds: [MusicItemKind] = [.artist, .album, .playlist, .track]

    var hasUnsearchedPages: Bool { finished.count < Self.searchKinds.count }
    func hasMore(_ kind: MusicItemKind) -> Bool { !finished.contains(kind) }
    func offset(_ kind: MusicItemKind) -> Int { offsets[kind, default: 0] }

    func results(matching term: String) -> MusicPage {
        guard !term.isEmpty else { return items }
        func matches(_ text: String?) -> Bool { text?.localizedStandardContains(term) == true }
        return MusicPage(
            artists: items.artists.filter { matches($0.name) },
            albums: items.albums.filter { matches($0.title) || matches($0.artistName) },
            tracks: items.tracks.filter { matches($0.title) || matches($0.artistName) || matches($0.albumTitle) },
            playlists: items.playlists.filter { matches($0.title) }
        )
    }

    func resume() {
        interrupted = false
        failure = nil
        loading = true
    }

    func search(scope: MacMusicScope, session: MacSession) async {
        guard loading else { return }
        do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        await withTaskGroup(of: Void.self) { group in
            for kind in Self.searchKinds where hasMore(kind) {
                group.addTask {
                    // Some music servers enumerate individual albums to page songs.
                    // Bound each pass and resume at the provider's cursor on demand.
                    for _ in 0..<5 {
                        guard await self.loadPage(kind, scope: scope, session: session) else { break }
                    }
                }
            }
        }
        if !Task.isCancelled { loading = false }
    }

    @discardableResult
    func loadPage(_ kind: MusicItemKind, scope: MacMusicScope, session: MacSession,
                  container: String = "") async -> Bool {
        guard !Task.isCancelled, !interrupted, hasMore(kind) else { return false }
        let start = offset(kind)
        do {
            guard scope.isCurrent(in: session) else { throw AppError.unauthorized }
            let page = try await scope.provider.musicItems(in: container, kind: kind, page: .init(startIndex: start),
                                                          libraryIDs: [scope.section.id])
            try Task.checkCancellation()
            guard !interrupted else { return false }
            guard scope.isCurrent(in: session) else { throw AppError.unauthorized }
            guard page.startIndex == start, page.count > 0 || !page.hasMore else { throw AppError.invalidResponse }
            let account = scope.accountID
            let sources = page.artists.compactMap(\.sourceAccountID) + page.albums.compactMap(\.sourceAccountID)
                + page.playlists.compactMap(\.sourceAccountID) + page.tracks.compactMap(\.sourceAccountID)
            guard sources.allSatisfy({ $0 == account }) else { throw AppError.accessRestricted }
            func unseen(_ id: String) -> Bool { !id.isEmpty && seen[kind, default: []].insert(id).inserted }
            switch kind {
            case .artist:
                items.artists += page.artists.filter { unseen($0.id) }.map { $0.taggingSource(account) }
            case .album:
                items.albums += page.albums.filter { unseen($0.id) }.map { $0.taggingSource(account) }
            case .playlist:
                items.playlists += page.playlists.filter { unseen($0.id) }.map { $0.taggingSource(account) }
            case .track:
                items.tracks += page.tracks.filter { unseen($0.id) }.map { $0.taggingSource(account) }
            case .genre: break
            }
            offsets[kind] = page.endIndex
            if !page.hasMore { finished.insert(kind) }
            return page.hasMore
        } catch {
            guard !Task.isCancelled, !interrupted else { return false }
            let issue = error as? AppError
            if issue?.deniesLibraryAccess == true || !scope.isCurrent(in: session) {
                interrupted = true
                items = MusicPage()
                seen.removeAll()
                offsets.removeAll()
                finished.removeAll()
            } else if issue?.interruptsAccountReads == true {
                interrupted = true
            }
            failure = issue?.userMessage ?? "Couldn’t load music."
            return false
        }
    }
}
#endif
