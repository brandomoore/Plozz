import CoreModels
import CoreNetworking
import Foundation
import MetadataKit

/// One fresh play intent. Supply only resolved active accounts and revalidate
/// authorization through the playback session or its `isCurrent` callback.
@MainActor
public final class CinemaPreviewDiscovery {
    private let settings: CinemaPreviewSettings
    private let accounts: [ResolvedAccount]
    private let isKids: Bool
    private let scope: LibraryMatchScope
    private let history: CinemaPreviewHistory
    private let metadata: DetailMetadataResolver?
    private let isCurrent: @MainActor () -> Bool

    public init(
        settings: CinemaPreviewSettings, accounts: [ResolvedAccount], profileID: String,
        isKids: Bool, disabledLibraryKeys: Set<String>, defaults: UserDefaults = .standard,
        metadata: DetailMetadataResolver? = nil, isCurrent: @escaping @MainActor () -> Bool = { true }
    ) {
        self.settings = settings
        self.metadata = metadata
        self.accounts = accounts
        self.isKids = isKids
        scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: disabledLibraryKeys)
        history = CinemaPreviewHistory(profileID: profileID, defaults: defaults)
        self.isCurrent = isCurrent
    }

    public func previews(for item: MediaItem, startPosition: TimeInterval) async throws -> [CinemaPreview] {
        guard settings.isEnabled, !isKids, !history.profileID.isEmpty, startPosition == 0, Self.isFeature(item),
              item.kind == .movie ? settings.playBefore != .episodes : settings.playBefore != .movies,
              let owner = item.sourceAccountID, item.selectedSourceAccountID.map({ $0 == owner }) != false,
              let origin = accounts.first(where: { $0.account.id == owner }), Self.isOnlineVideo(origin)
        else { return [] }
        try checkCurrent()

        let catalog = CinemaPreviewCatalog(
            origin: origin, accounts: accounts.filter(Self.isOnlineVideo), scope: scope,
            libraries: settings.libraries, metadata: metadata,
            checkCurrent: { try self.checkCurrent() }
        )
        guard let item = try await catalog.authorizedFeature(item, on: origin) else { return [] }
        try checkCurrent()
        var result: [CinemaPreview] = []
        let kind = origin.provider.kind
        if settings.source == .discover || settings.source == .mixed {
            let outside = try await discover(for: item, kind: kind, catalog: catalog)
            try checkCurrent()
            guard settings.source == .mixed, settings.trailerCount > 1 || outside.isEmpty else { return outside }
            let local = try await curated(for: item, catalog: catalog)
            try checkCurrent()
            let combined = (0..<max(outside.count, local.count)).flatMap { index in
                [outside, local].compactMap { $0.indices.contains(index) ? $0[index] : nil }
            }
            return queue(await catalog.authorized(combined), excluding: [], limit: settings.trailerCount)
        }
        if settings.source != .plozz, kind.usesMediaBrowserAPI || (kind == .plex && item.kind == .movie) {
            let native: [CinemaPreview]
            do {
                let count = settings.source == .automatic && kind == .plex ? 5 : settings.trailerCount
                native = try await catalog.serverPreviews(for: item, trailerCount: count)
            } catch AppError.notFound where settings.source == .automatic {
                // An optional queue endpoint may not be installed. Do not treat
                // cancellation or denied access as permission to try another source.
                native = []
            }
            let eligible = native.compactMap { validated($0, owner: owner, feature: item) }
            let candidates = try await catalog.identifyingPromotions(eligible).filter {
                $0.advertised.map { !Self.duplicate($0, item) } ?? true
            }
            let watched = try await watchedCopies(of: candidates, catalog: catalog)
            let limit = settings.source == .server && kind == .plex ? settings.trailerCount : Int.max
            result = queue(candidates, excluding: watched, limit: limit)
        }
        if settings.source == .automatic {
            var trailers = result.filter(\.isTrailer)
            if let folder = settings.trailerFolder {
                trailers += try await standalone(in: folder, for: item, catalog: catalog)
            }
            if kind != .plex, result.isEmpty, trailers.isEmpty {
                trailers += try await discover(for: item, kind: kind, catalog: catalog, includeOrigin: false)
            }
            try checkCurrent()
            let authorized = await catalog.authorized(trailers)
            var picks = queue(Self.prioritized(authorized), excluding: [], limit: settings.trailerCount)[...]
            // Keep bumpers in their server-defined positions, independent of the trailer count.
            result = result.compactMap { $0.isTrailer ? picks.popFirst() : $0 }
            let insertion = result.lastIndex(where: \.isTrailer).map { $0 + 1 } ?? 0
            result.insert(contentsOf: picks, at: insertion)
            result = await catalog.authorized(result)
        }
        if result.isEmpty, settings.source != .server {
            try checkCurrent()
            result = try await curated(for: item, catalog: catalog)
        }
        try checkCurrent()
        return result
    }

    /// Completion only, never skip, failure or an ordinary server intro. This
    /// must not mark the advertised movie watched or enqueue a server mutation.
    public func markWatched(_ preview: CinemaPreview) {
        guard settings.isEnabled, !isKids, !history.profileID.isEmpty, !Task.isCancelled, isCurrent(), preview.isTrailer,
              let owner = preview.clip.sourceAccountID,
              let account = accounts.first(where: { $0.account.id == owner }), Self.isOnlineVideo(account),
              scope.allows(accountID: owner, libraryID: preview.clip.libraryID) else { return }
        history.record(clipID: preview.historyID, on: account)
    }

    private func checkCurrent() throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
    }

    nonisolated private static func isOnlineVideo(_ account: ResolvedAccount) -> Bool {
        let provider = account.provider
        return !account.account.id.isEmpty && provider.kind != .subsonic
            && provider.session.server.id == account.account.server.id && provider.session.userID == account.account.userID
            && provider.kind == account.account.server.provider && provider.sharesLibraryInventoryAcrossProfiles
    }

    nonisolated private static func inApp(_ item: MediaItem) -> Bool {
        !item.id.isEmpty && !item.isYouTubeTrailer && !item.opensExternalSource
            && item.locallyValidatedPlayableSource && item.scheduledAirDate == nil
            && (item.externalPlayerOverride == nil || item.externalPlayerOverride == .builtIn)
    }

    nonisolated private static func isFeature(_ item: MediaItem) -> Bool {
        (item.kind == .movie || item.kind == .episode) && !item.isTrailer && !item.isExtra
            && !item.isPersonalVideo && inApp(item)
    }

    private func validated(_ preview: CinemaPreview, owner: String, feature: MediaItem) -> CinemaPreview? {
        let trailer = preview.isTrailer || preview.clip.isTrailer
        let clip = preview.clip
        guard clip.kind == .video, Self.inApp(clip), Self.belongs(clip, to: owner),
              !(clip.id == feature.id && owner == feature.sourceAccountID),
              let account = accounts.first(where: { $0.account.id == owner }) else { return nil }
        var movie: MediaItem?
        if trailer, let advertised = preview.advertised {
            guard advertised.kind == .movie, !advertised.isExtra, !advertised.isTrailer,
                  !advertised.isPersonalVideo, Self.belongs(advertised, to: owner),
                  scope.allows(accountID: owner, libraryID: advertised.libraryID) else { return nil }
            movie = advertised.locallyValidatedPlayableSource
                ? Self.localCopy(advertised, account: account) : advertised.removingDiscoveryOwnership()
            if let movie, Self.duplicate(movie, feature) { return nil }
        }
        // An attached extra can inherit its verified parent's library. An
        // unrelated trailer cannot inherit the feature's access grant.
        let library = clip.libraryID ?? (trailer ? preview.advertised?.libraryID : feature.libraryID)
        guard scope.allows(accountID: owner, libraryID: library) else { return nil }
        if trailer, settings.hideWatchedTrailers,
           clip.hasBeenPlayed || clip.isPlayed || history.contains(clipID: preview.historyID, on: account) { return nil }
        var playable = clip.taggingSource(owner).taggingLibrary(library)
        playable.isExtra = true
        playable.isTrailer = trailer
        playable.resumePosition = nil
        playable.sources = []
        playable.additionalSourceAccountIDs = []
        return CinemaPreview(clip: playable, advertised: movie, isTrailer: trailer,
                             promotionalAssetID: preview.promotionalAssetID)
    }

    private static func prioritized(_ previews: [CinemaPreview]) -> [CinemaPreview] {
        let today = Date()
        func rank(_ preview: CinemaPreview) -> Int {
            guard let movie = preview.advertised else { return 1 }
            guard !movie.locallyValidatedPlayableSource else { return 0 }
            return movie.releaseDate.map { $0 > today ? 3 : 2 } ?? 2
        }
        return previews.sorted { lhs, rhs in
            let left = rank(lhs), right = rank(rhs)
            if left != right { return left > right }
            guard left >= 2 else { return false }
            let a = lhs.advertised?.releaseDate ?? .distantPast
            let b = rhs.advertised?.releaseDate ?? .distantPast
            return left == 3 ? a < b : a > b
        }
    }

    private func standalone(in folder: CinemaTrailerFolder, for feature: MediaItem, catalog: CinemaPreviewCatalog) async throws -> [CinemaPreview] {
        let clips = try await catalog.standaloneTrailers(in: folder)
        let eligible = clips.compactMap { preview -> CinemaPreview? in
            guard let owner = preview.clip.sourceAccountID else { return nil }
            return validated(preview, owner: owner, feature: feature)
        }
        let identified = try await catalog.identifyingFolderMovies(eligible).filter {
            $0.advertised.map { !Self.duplicate($0, feature) } ?? true
        }
        let watched = try await watchedCopies(of: identified, catalog: catalog)
        return queue(Self.prioritized(await catalog.authorized(identified)), excluding: watched, limit: settings.trailerCount)
    }

    private func discover(
        for feature: MediaItem, kind: ProviderKind, catalog: CinemaPreviewCatalog, includeOrigin: Bool = true
    ) async throws -> [CinemaPreview] {
        func promotions(before item: MediaItem) async throws -> [CinemaPreview] {
            guard let owner = item.sourceAccountID else { return [] }
            let previews: [CinemaPreview]
            do {
                previews = try await catalog.serverPreviews(for: item, trailerCount: 5)
            } catch AppError.notFound {
                return []
            }
            let eligible = previews.compactMap { validated($0, owner: owner, feature: feature) }
                .filter { $0.isTrailer && $0.advertised?.locallyValidatedPlayableSource != true }
            let identified = try await catalog.identifyingPromotions(eligible)
            try checkCurrent()
            let candidates = identified.filter {
                guard let movie = $0.advertised else { return false }
                return movie.requestTMDbID != nil && !Self.duplicate(movie, feature)
            }
            guard !candidates.isEmpty else { return [] }
            let copies: [MediaItem]
            do {
                copies = try await catalog.otherCopies(of: candidates.compactMap(\.advertised), forDiscovery: true)
            } catch AppError.serverUnreachable {
                return []
            }
            let missing = candidates.filter { preview in
                guard let movie = preview.advertised else { return false }
                return !copies.contains {
                    Self.sameTitle(movie, $0) || (movie.productionYear == $0.productionYear &&
                        MediaItemIdentity.normalizedTitle(movie.title) == MediaItemIdentity.normalizedTitle($0.title))
                }
            }
            return queue(Self.prioritized(await catalog.authorized(missing)), excluding: [], limit: settings.trailerCount)
        }
        if includeOrigin, kind.usesMediaBrowserAPI || (kind == .plex && feature.kind == .movie) {
            let native = try await promotions(before: feature)
            if !native.isEmpty || kind == .plex { return native }
        }
        // A different server can supply its own authorized queue only for an
        // exact copy. Never pass a foreign rating key or use a random movie.
        guard feature.kind == .movie, !catalog.expired else { return [] }
        let copies = try await catalog.otherCopies(of: [feature], forDiscovery: true, plexOnly: true)
        guard let copy = copies.first(where: { Self.sameTitle(feature, $0) }) else { return [] }
        return try await promotions(before: copy)
    }

    nonisolated private static func belongs(_ item: MediaItem, to accountID: String) -> Bool {
        item.sourceAccountID.map { $0 == accountID } != false && item.selectedSourceAccountID.map { $0 == accountID } != false
    }

    nonisolated static func movie(_ item: MediaItem, on account: ResolvedAccount, scope: LibraryMatchScope) -> MediaItem? {
        guard item.kind == .movie, isFeature(item), belongs(item, to: account.account.id),
              scope.allows(accountID: account.account.id, libraryID: item.libraryID) else { return nil }
        return localCopy(item, account: account)
    }

    nonisolated private static func localCopy(_ item: MediaItem, account: ResolvedAccount) -> MediaItem {
        // An aggregate's embedded refs are not fresh watch evidence for this viewer.
        var copy = item.taggingSource(account.account.id)
        copy.sources = []
        copy.additionalSourceAccountIDs = []
        return account.provider.projectingWatchHistory(copy)
    }

    nonisolated private static func sameTitle(_ lhs: MediaItem, _ rhs: MediaItem) -> Bool {
        guard lhs.kind == rhs.kind else { return false }
        if let owner = lhs.sourceAccountID {
            if owner == rhs.sourceAccountID, lhs.id == rhs.id { return true }
            if rhs.sources.contains(where: {
                $0.kind == lhs.kind && $0.accountID == owner && $0.itemID == lhs.id
            }) { return true }
        }
        return HeroDiscoveryIdentityVerification.matches(lhs, rhs)
    }

    /// A year-qualified movie fallback can suppress a duplicate, but never
    /// transfer watched state or override conflicting external identities.
    nonisolated private static func duplicate(_ lhs: MediaItem, _ rhs: MediaItem) -> Bool {
        if sameTitle(lhs, rhs) { return true }
        guard lhs.kind == .movie, rhs.kind == .movie, lhs.productionYear != nil,
              lhs.productionYear == rhs.productionYear else { return false }
        let ids = MediaItemIdentity.identities(for: lhs)
        guard case .title? = ids.first else { return false }
        return ids == MediaItemIdentity.identities(for: rhs)
    }

    private func queue(_ candidates: [CinemaPreview], excluding watched: [MediaItem], limit: Int) -> [CinemaPreview] {
        var result: [CinemaPreview] = []
        var advertised: [MediaItem] = []
        var clips = Set<MediaItemSourceIdentity>()
        var trailers = 0
        for candidate in candidates {
            guard let owner = candidate.clip.sourceAccountID else { continue }
            let key = MediaItemSourceIdentity(accountID: owner, itemID: candidate.historyID)
            guard !clips.contains(key) else { continue }
            if candidate.isTrailer {
                guard trailers < limit else { continue }
                if let movie = candidate.advertised {
                    guard !watched.contains(where: { Self.sameTitle(movie, $0) }),
                          !advertised.contains(where: { Self.duplicate(movie, $0) }) else { continue }
                    advertised.append(movie)
                }
                trailers += 1
            }
            clips.insert(key)
            result.append(candidate)
        }
        return result
    }

    private func watchedCopies(of previews: [CinemaPreview], catalog: CinemaPreviewCatalog) async throws -> [MediaItem] {
        guard settings.hideWatchedMovies else { return [] }
        let movies = previews.compactMap(\.advertised)
        let copies = try await catalog.otherCopies(of: movies)
        return (movies + copies).filter { $0.hasBeenPlayed || $0.isPlayed }
    }

    nonisolated private static func ranked(
        _ items: [[MediaItem]], for feature: MediaItem, hideWatched: Bool
    ) async -> [MediaItem] {
        var watched: [MediaIdentity: [MediaItem]] = [:]
        if hideWatched {
            for movie in items.joined() where movie.hasBeenPlayed || movie.isPlayed {
                for id in MediaItemIdentity.identities(for: movie) {
                    guard case .external = id else { continue }
                    watched[id, default: []].append(movie)
                }
            }
        }
        let genres = Set(feature.genres.map { $0.lowercased() })
        func rank(_ movie: MediaItem) -> Int {
            let saved = movie.isFavorite || movie.watchlistAddedAt != nil
            return (saved ? 2 : 0) + (movie.genres.contains { genres.contains($0.lowercased()) } ? 1 : 0)
        }
        let shelves = items.map { movies in
            movies.filter { movie in
                guard !hideWatched || (!movie.hasBeenPlayed && !movie.isPlayed),
                      !Self.duplicate(movie, feature) else { return false }
                return watched.isEmpty || !MediaItemIdentity.identities(for: movie).contains { id in
                    watched[id]?.contains { Self.sameTitle(movie, $0) } == true
                }
            }.sorted { rank($0) > rank($1) }
        }
        // Interleave providers before probing extras so one large catalog
        // cannot spend the whole request budget. Preserve each shelf's order.
        return (0..<CinemaPreviewCatalog.probeLimit).flatMap { index in
            shelves.compactMap { $0.indices.contains(index) ? $0[index] : nil }
        }
    }

    private func curated(for feature: MediaItem, catalog: CinemaPreviewCatalog) async throws -> [CinemaPreview] {
        var result: [CinemaPreview] = []
        if settings.source != .automatic, let folder = settings.trailerFolder {
            let clips = try await standalone(in: folder, for: feature, catalog: catalog)
            result = queue(clips, excluding: [], limit: settings.trailerCount)
            if result.count == settings.trailerCount { return result }
        }
        let recent = try await catalog.recentMovies()
        var candidates = await Self.ranked(recent, for: feature, hideWatched: settings.hideWatchedMovies)
        var askedForRecommendations = false
        var attempted = Set<String>()
        var watched: [MediaItem] = []
        while !catalog.expired, attempted.count < CinemaPreviewCatalog.probeLimit {
            try checkCurrent()
            if !askedForRecommendations && (candidates.isEmpty || attempted.count >= CinemaPreviewCatalog.probeLimit / 2) {
                askedForRecommendations = true
                let extra = try await catalog.recommendations(for: feature)
                let combined = extra + recent
                candidates = await Self.ranked(combined, for: feature, hideWatched: settings.hideWatchedMovies)
                if settings.hideWatchedMovies, !result.isEmpty {
                    watched += extra.flatMap { $0 }.filter { $0.isPlayed || $0.hasBeenPlayed }
                    result = queue(result, excluding: watched, limit: settings.trailerCount)
                }
            }
            let count = min(CinemaPreviewCatalog.width, CinemaPreviewCatalog.probeLimit - attempted.count)
            var batch: [MediaItem] = []
            while !candidates.isEmpty, batch.count < count {
                let movie = candidates.removeFirst()
                guard !result.contains(where: { $0.advertised.map { Self.duplicate(movie, $0) } == true }),
                      attempted.insert(movie.stablePresentationID).inserted else { continue }
                batch.append(movie)
            }
            if batch.isEmpty {
                if askedForRecommendations { break }
                continue
            }
            let probes = try await catalog.trailers(for: batch)
            let usable = probes.compactMap { preview -> CinemaPreview? in
                guard let owner = preview.advertised?.sourceAccountID else { return nil }
                if let library = preview.clip.libraryID, settings.libraries.hidden.contains("\(owner):\(library)") {
                    return nil
                }
                return validated(preview, owner: owner, feature: feature)
            }
            watched += try await watchedCopies(of: usable, catalog: catalog)
            let authorized = await catalog.authorized(result + usable)
            result = queue(authorized, excluding: watched, limit: settings.trailerCount)
            if result.count >= settings.trailerCount { break }
        }
        return await catalog.authorized(result)
    }
}
