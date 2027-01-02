#if os(macOS)
import CoreModels
import EngineTransport
import Foundation
import HeroKit
import Observation
import PlaybackSelectionKit

extension MacLibrary {
    func mergedPlayItem(_ item: MediaItem) -> MediaItem? {
        let accounts = customRowAccounts
        guard let origin = item.sourceAccountID, accounts.contains(where: { $0.account.id == origin }),
              item.locallyValidatedPlayableSource, !item.opensExternalSource, !item.isUpcomingUnaired else { return nil }
        let scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: home.visibility.disabledKeys)
        var card = item
        card.sources = item.sources.filter { ref in
            guard !ref.itemID.isEmpty, !item.rejectedSourceIDs.contains(ref.id) else { return false }
            if ref.accountID == origin, ref.itemID == item.id,
               item.usesPlaybackOriginForHistory || item.isServerWatchHistoryMember { return true }
            return scope.allows(accountID: ref.accountID, libraryID: ref.libraryID)
        }
        guard !card.sources.isEmpty else { return nil }
        let selected = PlaybackSourceSelection.bestPlayItem(card, accounts: accounts, identitySources: { _ in [] })
        guard card.sources.contains(where: {
            $0.accountID == selected.sourceAccountID && $0.itemID == selected.id &&
                ($0.kind == item.kind || ($0.kind == nil && $0.accountID == origin && $0.itemID == item.id))
        }) else { return nil }
        return selected
    }
}

struct MacHeroLibraryRequest: Equatable {
    let item: MediaItem
    let revision: UUID
    let scope: LibraryMatchScope

    @MainActor init?(_ item: MediaItem, in root: MacLibrary?) {
        guard let root, root.active, root.hero.allowsDiscovery, root.source(item.sourceAccountID) != nil,
              !item.hasPlayableLibraryTarget(), !item.opensExternalSource, !item.isUpcomingUnaired,
              item.kind == .movie || item.kind == .series,
              MediaItemIdentity.hasStrongRetargetIdentity(item) else { return nil }
        self.item = item
        revision = root.revision
        scope = root.discoveryScope
    }

    @MainActor func resolve(in root: MacLibrary) async -> MediaItem? {
        let accounts = root.customRowAccounts
        guard item.sourceAccountID.map({ id in accounts.contains { $0.account.id == id } }) ?? true else { return nil }
        let current: @MainActor @Sendable () -> Bool = {
            root.active && root.revision == revision && root.discoveryScope == scope && root.hero.allowsDiscovery
                && accounts.allSatisfy { root.source($0.account.id)?.authorized == true }
        }
        guard current(), let resolve = makeHeroLibraryTargetResolver(
            in: accounts, identitySources: { _ in [] },
            exactCandidate: { account, item in await MacLibrary.watchlistCandidate(for: item, provider: account.provider) },
            visibility: { await root.home.visibility }, allowsDiscovery: { await current() }
        ) else { return nil }
        guard let copy = await resolve(item), !Task.isCancelled, current(),
              let owner = copy.sourceAccountID, !copy.id.isEmpty, copy.hasLibraryPrimary,
              !copy.opensExternalSource, !copy.isUpcomingUnaired, !copy.isTrailer, !copy.isExtra,
              scope.allows(accountID: owner, libraryID: copy.libraryID),
              HeroDiscoveryIdentityVerification.matches(item, copy) else { return nil }
        return copy
    }
}

extension MacSession {
    func preparePlaybackFile(for item: MediaItem, in inventory: PreparedPlaybackInventory) async {
        guard let owner = library?.source(item.sourceAccountID), owner.authorized else { return }
        let settings = owner.playback.settings
        externalPlayer.migrateIfNeeded(from: settings.externalPlayer)
        guard let file = await PlaybackFilePreparation.originalFile(
            for: item, in: inventory, mode: settings.versionSelectionMode,
            streaming: owner.streamingOptions(for: item), externalPlayer: externalPlayer.settings,
            preferences: owner.viewer.versionPreferences
        ) else { return }
        await PlaybackFileWarmer.shared.warm(file, resolver: owner.resolver) {
            library?.source(item.sourceAccountID) === owner && owner.authorized && !switchingProfile
        }
    }
}

@MainActor @Observable
final class MacHeroPlayback {
    private(set) var resolving = false

    static func knownTarget(for item: MediaItem, session: MacSession) -> MediaItem? {
        guard let root = session.library, source(for: item, session: session) != nil else { return nil }
        return knownTarget(for: item, in: root)
    }

    private static func knownTarget(for item: MediaItem, in root: MacLibrary) -> MediaItem? {
        guard item.kind.needsPlaybackTargetResolution else { return item }

        for row in root.continuing where row.kind == .episode && !row.isPlayed && row.sourceAccountID == item.sourceAccountID {
            guard item.kind == .series ? row.seriesID == item.id : row.seasonID == item.id,
                  let episode = children([row], of: item, scope: root.discoveryScope).first else { continue }
            return episode
        }
        return nil
    }

    static func target(for item: MediaItem, session: MacSession, detail: Bool) async throws -> MediaItem? {
        guard let root = session.library, let owner = source(for: item, session: session) else { return nil }
        if let known = knownTarget(for: item, in: root) { return known }
        let revision = root.revision
        let scope = root.discoveryScope
        func checkAccess() throws {
            guard !Task.isCancelled, session.library === root, root.revision == revision,
                  root.discoveryScope == scope, source(for: item, session: session) === owner else { throw CancellationError() }
        }
        do {
            let target = try await resolve(item, provider: owner.provider, scope: scope, detail: detail, checkAccess: checkAccess)
            try checkAccess()
            return target?.kind == .episode ? target : nil
        } catch {
            try checkAccess()
            throw error
        }
    }

    func play(_ item: MediaItem, session: MacSession, quality: StreamingQuality?, detail: Bool = false) async {
        guard !Task.isCancelled, !resolving, !session.busy else { return }
        guard Self.source(for: item, session: session) != nil else {
            session.failure = "Title unavailable"
            return
        }
        resolving = true
        defer { resolving = false }
        do {
            guard let target = try await Self.target(for: item, session: session, detail: detail) else {
                session.failure = "No episodes available."
                return
            }
            session.play(target, quality: quality)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), (error as? AppError) != .cancelled else { return }
            session.failure = (error as? AppError)?.userMessage ?? "Couldn’t Load Episodes"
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
