#if os(macOS)
import CoreModels
import Foundation
import HeroKit
import Observation

@MainActor @Observable
final class MacHeroPlayback {
    private(set) var resolving = false

    static func knownTarget(for item: MediaItem, session: MacSession) -> MediaItem? {
        guard let root = session.library, source(for: item, session: session) != nil else { return nil }
        return knownTarget(for: item, in: root)
    }

    private static func knownTarget(for item: MediaItem, in root: MacLibrary) -> MediaItem? {
        guard item.kind.needsPlaybackTargetResolution else { return item }

        // History is account-wide. Unlike a live child listing, a row must prove
        // its own identity before it can inherit anything from this container.
        for row in root.continuing where row.kind == .episode && !row.isPlayed && row.sourceAccountID == item.sourceAccountID {
            guard item.kind == .series ? row.seriesID == item.id : row.seasonID == item.id,
                  let episode = children([row], of: item, scope: root.discoveryScope).first else { continue }
            return episode
        }
        return nil
    }

    func play(_ item: MediaItem, session: MacSession, quality: StreamingQuality, detail: Bool = false) async {
        guard !Task.isCancelled, !resolving, !session.busy else { return }
        guard let root = session.library, let owner = Self.source(for: item, session: session) else {
            session.failure = "This title isn’t available on this server."
            return
        }
        if let known = Self.knownTarget(for: item, in: root) {
            session.play(known, quality: quality)
            return
        }
        resolving = true
        defer { resolving = false }
        let revision = root.revision
        let scope = root.discoveryScope
        func current() -> Bool {
            !Task.isCancelled && session.library === root && root.revision == revision
                && root.discoveryScope == scope && Self.source(for: item, session: session) === owner
        }
        do {
            let target = try await Self.resolve(item, provider: owner.provider, scope: scope, detail: detail) {
                guard current() else { throw CancellationError() }
            }
            guard current() else { return }
            guard let target, target.kind == .episode else {
                session.failure = "No episodes available."
                return
            }
            session.play(target, quality: quality)
        } catch {
            guard current(), !(error is CancellationError), (error as? AppError) != .cancelled else { return }
            session.failure = (error as? AppError)?.userMessage ?? "Couldn’t load episodes."
        }
    }

    private static func source(for item: MediaItem, session: MacSession) -> MacLibrary? {
        guard let account = item.sourceAccountID, let root = session.library, let owner = root.source(account),
              session.profileID == owner.profileID, session.unlockRequest == nil,
              [.series, .season, .episode, .movie, .video].contains(item.kind),
              !item.id.isEmpty, item.locallyValidatedPlayableSource, !item.opensExternalSource,
              item.scheduledAirDate == nil, !item.isExtra, !item.isTrailer,
              item.kind != .episode || (item.id != item.seriesID && item.id != item.seasonID),
              item.kind != .season || item.id != item.seriesID,
              root.discoveryScope.allows(accountID: account, libraryID: item.libraryID), owner.authorized else { return nil }
        return owner
    }

    private static func children(_ rows: [MediaItem], of parent: MediaItem, scope: LibraryMatchScope) -> [MediaItem] {
        let scoped = rows.compactMap { scope.linkedChild($0, of: parent) }.filter {
            $0.kind != .episode || ($0.id != $0.seriesID && $0.id != $0.seasonID)
        }
        return MacSeriesEpisodes.children(scoped, of: parent, season: parent.kind == .season ? parent : nil)
    }

    private static func resolve(
        _ item: MediaItem, provider: any MediaProvider, scope: LibraryMatchScope, detail: Bool, checkAccess: () throws -> Void
    ) async throws -> MediaItem? {
        if item.kind == .series, let history = provider as? any SeriesResumeProviding {
            let resume = try await history.resumeEpisode(inSeries: item.id)
            try checkAccess()
            if let resume, resume.kind == .episode, resume.seriesID == item.id, !resume.isPlayed,
               let target = children([resume], of: item, scope: scope).first {
                return target
            }
        }
        return try await HeroEpisodeResolver.resolve(for: item, provider: provider, search: detail ? .detail : .current) { rows, parent in
            try checkAccess()
            return EpisodeSequence.sorted(children(rows, of: parent, scope: scope))
        }
    }
}
#endif
