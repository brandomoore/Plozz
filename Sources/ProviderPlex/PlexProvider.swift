import Foundation
import CoreModels
import CoreNetworking

public struct PlexProvider: DownloadVersionBatchProviding, LibraryCatalogCandidateProviding, AuthenticatedHTTPOriginProviding, ServerAddressUpdating, MediaTagProviding {
    public func downloadVersionItems(ids: [String]) async throws -> [MediaItem] {
        try await libraryItems(ids: ids)
    }
    public let kind: ProviderKind = .plex
    public let session: UserSession
    public let trackerWatchHistory: TrackerWatchHistory?
    public let accountID: String
    public let credentialRevision: CredentialRevision
    package let homeInventoryProviderID = UUID()
    let client: PlexClient
    private let specials = SeriesSpecialsIndex()
    let liveTVLeases = PlexLiveTVLeaseStore()
    let playbackFailureDiagnostics: PlaybackFailureDiagnostics
    let libraryGenreCache = PlexLibraryGenreCache()
    private let extraWatchState: PlexExtraWatchState?
    private let videoPlaylistCache = VideoPlaylistSnapshotCache()
    let themeArchiveResolver: @Sendable (String?) async -> URL?
    private let artworkOriginHistoryKey: String
    private let makeConnectionResolver: @Sendable ([URL], [URL]) -> PlexConnectionResolver

    public var authenticatedHTTPOrigin: URL { client.baseURL }

    public func updateServerAddresses(_ alternatives: [URL]) {
        client.updateConnectionResolver { discovered in makeConnectionResolver(alternatives, discovered) }
    }

    public func resolveAuthenticatedHTTPOrigin() async throws -> URL {
        let url = await client.resolvedBaseURL()
        try Task.checkCancellation()
        return url
    }

    public static func verifyAddress(
        _ url: URL, serverID: String,
        http: any HTTPClient = URLSessionHTTPClient(session: .plozzDiscovery)
    ) async throws {
        struct Identity: Decodable {
            struct Container: Decodable { let machineIdentifier: String }
            let MediaContainer: Container
        }
        let identity = try await http.decode(
            Identity.self,
            from: Endpoint(path: "/identity", headers: ["Accept": "application/json"], redirectPolicy: .sameOrigin),
            baseURL: url
        )
        guard !serverID.isEmpty, identity.MediaContainer.machineIdentifier == serverID else {
            throw AppError.conflict
        }
    }

    public init(
        session: UserSession,
        accountID: String? = nil,
        credentialRevision: CredentialRevision = CredentialRevision(),
        cloudTokenResolver: (@Sendable () async throws -> String?)? = nil,
        localMediaContext: LocalMediaContext? = nil,
        trackerWatchHistory: TrackerWatchHistory? = nil,
        durableStore: DurableLocalStateStore? = nil,
        http: HTTPClient = URLSessionHTTPClient(),
        interactiveHTTP: HTTPClient? = nil,
        capabilities: MediaCapabilities = .detected(),
        hybridEngineEnabled: Bool = false,
        connectionRefresh: PlexConnectionResolver.Refresh? = nil,
        cellularOnlyPath: @escaping @Sendable () -> Bool = { false },
        probe: HTTPClient = URLSessionHTTPClient(session: .plozzDiscovery),
        playbackFailureDiagnostics: PlaybackFailureDiagnostics = .shared,
        themeArchiveResolver: @escaping @Sendable (String?) async -> URL? = {
            await ThemeMusicArchive.resolvedURL(tvdbID: $0)
        }
    ) {
        self.session = session
        self.trackerWatchHistory = trackerWatchHistory
        self.accountID = accountID ?? session.server.id
        self.credentialRevision = credentialRevision
        self.extraWatchState = localMediaContext.map {
            PlexExtraWatchState(context: $0, session: session, durableStore: durableStore)
        }
        self.playbackFailureDiagnostics = playbackFailureDiagnostics
        self.themeArchiveResolver = themeArchiveResolver
        let deviceProfile = PlexDeviceProfile(clientIdentifier: session.deviceID)
        let advertised = session.server.connectionURLs?.isEmpty == false
            ? session.server.connectionURLs!
            : [session.server.baseURL]
        let reachableKey = "plex.reachable.\(session.server.id)"
        let artworkOriginHistoryKey =
            "plex.artwork-origins.\(session.server.id)"
        self.artworkOriginHistoryKey = artworkOriginHistoryKey
        let makeResolver: @Sendable ([URL], [URL]) -> PlexConnectionResolver = { manual, discovered in
            let candidates = discovered + manual
            let reachableSeed = UserDefaults.standard.string(forKey: reachableKey).flatMap(URL.init(string:))
                .flatMap { candidates.contains($0) ? $0 : nil }
            return PlexConnectionResolver(
                candidates: discovered,
                manualCandidates: manual,
                deviceProfile: deviceProfile,
                token: session.accessToken,
                probe: probe,
                refresh: connectionRefresh,
                cellularOnlyPath: cellularOnlyPath,
                reachableSeed: reachableSeed,
                onReachable: { url in
                    UserDefaults.standard.set(url.absoluteString, forKey: reachableKey)
                    var origins = UserDefaults.standard.stringArray(
                        forKey: artworkOriginHistoryKey
                    ) ?? []
                    if !origins.contains(url.absoluteString) {
                        origins.append(url.absoluteString)
                        UserDefaults.standard.set(
                            origins,
                            forKey: artworkOriginHistoryKey
                        )
                    }
                }
            )
        }
        self.makeConnectionResolver = makeResolver
        self.client = PlexClient(
            resolver: makeResolver(session.server.alternateConnectionURLs ?? [], advertised),
            deviceProfile: deviceProfile,
            token: session.accessToken,
            serverID: session.server.id,
            cloudTokenResolver: cloudTokenResolver,
            http: http,
            interactiveHTTP: interactiveHTTP,
            capabilities: capabilities,
            hybridEngineEnabled: hybridEngineEnabled
        )
    }

    public static func connectionRefresh(for session: UserSession) -> PlexConnectionResolver.Refresh {
        let serverID = session.server.id
        let token = session.accessToken
        let deviceID = session.deviceID
        return {
            let client = PlexAuthClient(deviceProfile: PlexDeviceProfile(clientIdentifier: deviceID))
            return (try? await client.connectionURLs(forServerID: serverID, authToken: token)) ?? []
        }
    }

    // MARK: Browsing

    public var connectionLocality: SourceLocality {
        guard let url = client.confirmedBaseURL else { return .unknown }
        return SourceLocalityClassifier.classify(url: url)
    }

    public func libraries() async throws -> [MediaLibrary] {
        try await mediaLibraries(client.sections())
    }

    func mediaLibraries(_ sections: [PlexDirectory]) -> [MediaLibrary] {
        sections.compactMap { dir in
            guard let id = dir.key else { return nil }
            return MediaLibrary(
                id: id,
                title: dir.title ?? "Library",
                kind: Self.kind(forSectionType: dir.type),
                synthesizedName: dir.title == nil ? .generic : nil,
                imageURL: client.imageURL(path: dir.thumb ?? dir.composite, maxWidth: 400),
                isMusic: dir.type == "artist"
            )
        }
    }

    static func collectionLibraryID(sectionID: String) -> String {
        "plex:collections:\(sectionID)"
    }

    static func collectionSectionID(_ containerID: String) -> String? {
        let prefix = "plex:collections:"
        guard containerID.hasPrefix(prefix) else { return nil }
        let sectionID = String(containerID.dropFirst(prefix.count))
        return sectionID.isEmpty ? nil : sectionID
    }

    /// The plain Plex hub can omit untouched next episodes. Prefer its `/items` endpoint.
    public func continueWatching(limit: Int) async throws -> [MediaItem] {
        try await continueWatchingItems(limit: limit, forHome: false)
    }

    public func homeContinueWatching(
        limit: Int, inLibraries libraryIDs: [String]?, separateNextUp: Bool
    ) async throws -> [MediaItem] {
        try await continueWatchingItems(limit: limit, forHome: true)
    }

    private func continueWatchingItems(limit: Int, forHome: Bool) async throws -> [MediaItem] {
        let (items, endpoint) = try await resumeFeed(limit: limit)
        logContinueWatchingFeed(
            items,
            endpoint: endpoint,
            requestedLimit: limit
        )
        let stamped = try await historyItems(items)
        return forHome ? stamped.filter(ContinueWatchingPolicy.admits) : stamped
    }

    func historyItems(_ items: [PlexMetadata], enrichAll: Bool = true) async throws -> [MediaItem] {
        let mapped = items.map { ContinueWatchingPolicy.serverMember(map(metadata: $0)) }
        let needingSeries = enrichAll ? items : zip(items, mapped).compactMap { dto, item in
            item.kind == .episode && ContinueWatchingPolicy.isBriefResume(item.resumePosition, duration: item.runtime) ? dto : nil
        }
        let seriesMetadata = try await seriesMetadataBestEffort(for: needingSeries)
        let stamped = mapped.map { stampingSeriesMetadata($0, using: seriesMetadata) }
        logSeriesRecencyLifts(from: mapped, to: stamped)
        return stamped
    }

    private func logSeriesRecencyLifts(from mapped: [MediaItem], to stamped: [MediaItem]) {
        guard ContinueWatchingDiagnostics.isEnabled else { return }
        let lifts = zip(mapped, stamped).filter { $0.lastPlayedAt != $1.lastPlayedAt }
        guard !lifts.isEmpty else { return }
        let iso = ISO8601DateFormatter()
        var line = "series-recency provider=plex account=\(accountID) lifted=\(lifts.count)"
        for (own, lifted) in lifts {
            line += "\n  LIFT id=\(own.id) title=\"\([own.parentTitle, own.title].compactMap { $0 }.joined(separator: " – "))\" "
                + "own=\(own.lastPlayedAt.map(iso.string(from:)) ?? "nil") "
                + "series=\(lifted.lastPlayedAt.map(iso.string(from:)) ?? "nil")"
        }
        ContinueWatchingDiagnostics.emit(line)
    }

    /// An empty hub is authoritative. Falling back to On Deck can restore titles the viewer
    /// dismissed.
    func resumeFeed(limit: Int) async throws -> ([PlexMetadata], String) {
        do {
            return (try await client.continueWatchingHub(limit: limit, itemsVariant: true), "/hubs/continueWatching/items")
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch AppError.cancelled {
            throw AppError.cancelled
        } catch let pagingFailure as PlexClient.ResumeFeedPagingFailure {
            throw pagingFailure.underlying
        } catch AppError.notFound, AppError.invalidResponse, AppError.decoding {
            try Task.checkCancellation()
            PlozzLog.networking.error("Plex Continue Watching items unavailable; trying the plain hub")
        }
        do {
            return (try await client.continueWatchingHub(limit: limit, itemsVariant: false), "/hubs/continueWatching")
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch AppError.cancelled {
            throw AppError.cancelled
        } catch let pagingFailure as PlexClient.ResumeFeedPagingFailure {
            throw pagingFailure.underlying
        } catch AppError.notFound, AppError.invalidResponse, AppError.decoding {
            try Task.checkCancellation()
            PlozzLog.networking.error("Plex Continue Watching hub unavailable; falling back to /library/onDeck")
        }
        do {
            return (try await client.onDeck(limit: limit), "/library/onDeck")
        } catch let pagingFailure as PlexClient.ResumeFeedPagingFailure {
            throw pagingFailure.underlying
        }
    }

    private func logContinueWatchingFeed(
        _ items: [PlexMetadata],
        endpoint: String,
        requestedLimit: Int
    ) {
        guard ContinueWatchingDiagnostics.isEnabled else { return }
        let rows = items.map(Self.diagnosticRow)
        ContinueWatchingDiagnostics.emit(
            ContinueWatchingDiagnostics.serverFeedLine(
                provider: "plex",
                accountID: accountID,
                endpoint: endpoint,
                rows: rows
            )
        )
        guard endpoint != "/library/onDeck" else { return }
        let client = self.client
        let limit = requestedLimit == Int.max
            ? Int.max
            : max(items.count * 2, 100)
        Task.detached(priority: .utility) {
            await Self.logHubVersusOnDeck(hub: rows, client: client, limit: limit)
        }
    }

    private static func logHubVersusOnDeck(
        hub: [ContinueWatchingDiagnostics.ServerRow],
        client: PlexClient,
        limit: Int
    ) async {
        var onDeck: [PlexMetadata]?
        var failure: String?
        do {
            onDeck = try await client.onDeck(limit: limit)
        } catch {
            failure = String(describing: error)
        }
        ContinueWatchingDiagnostics.emit(
            ContinueWatchingDiagnostics.feedVersusHubLine(
                feed: onDeck.map { $0.map(diagnosticRow) } ?? [],
                hub: failure == nil ? hub : nil,
                hubEndpoint: "/library/onDeck vs hub",
                hubError: failure
            )
        )
    }

    private static func diagnosticRow(_ meta: PlexMetadata) -> ContinueWatchingDiagnostics.ServerRow {
        ContinueWatchingDiagnostics.ServerRow(
            id: meta.ratingKey ?? "nil",
            kind: meta.type ?? "nil",
            title: [meta.grandparentTitle, meta.title].compactMap { $0 }.joined(separator: " – "),
            viewOffsetMS: meta.viewOffset,
            durationMS: meta.duration,
            viewCount: meta.viewCount,
            lastViewedAt: meta.lastViewedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        )
    }

    private struct ContinueWatchingSeriesMetadata {
        let lastPlayedAt: Date?
        let posterURL: URL?
        let backdropURL: URL?
        let logoURL: URL?
        let providerIDs: [String: String]
    }

    private func seriesMetadataBestEffort(
        for items: [PlexMetadata]
    ) async throws -> [String: ContinueWatchingSeriesMetadata] {
        let seriesIDs = Set(
            items.compactMap { item -> String? in
                guard item.type == "episode" else {
                    return nil
                }
                guard let seriesID = item.grandparentRatingKey,
                      !seriesID.isEmpty else { return nil }
                return seriesID
            }
        ).sorted()
        guard !seriesIDs.isEmpty else { return [:] }

        let batchSize = 50
        var result: [String: ContinueWatchingSeriesMetadata] = [:]
        for start in stride(from: 0, to: seriesIDs.count, by: batchSize) {
            try Task.checkCancellation()
            let end = min(start + batchSize, seriesIDs.count)
            let requestedIDs = Array(seriesIDs[start..<end])
            let shows: [PlexMetadata]
            do {
                shows = try await client.metadata(
                    ratingKeys: requestedIDs
                )
            } catch let cancellation as CancellationError {
                throw cancellation
            } catch AppError.cancelled {
                throw AppError.cancelled
            } catch {
                try Task.checkCancellation()
                PlozzLog.networking.error(
                    "Plex Continue Watching series metadata enrichment failed: \(String(describing: error))"
                )
                return result
            }
            for show in shows {
                guard let ratingKey = show.ratingKey,
                      requestedIDs.contains(ratingKey),
                      Self.kind(forItemType: show.type) == .series else {
                    PlozzLog.networking.error("Plex Continue Watching returned unrelated or non-series parent metadata")
                    continue
                }
                result[ratingKey] = ContinueWatchingSeriesMetadata(
                    lastPlayedAt: show.lastViewedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                    posterURL: client.imageURL(path: Self.posterPath(for: show, kind: .series), maxWidth: 500),
                    backdropURL: client.imageURL(path: show.art, maxWidth: 1280),
                    logoURL: logoURL(from: show),
                    providerIDs: Self.providerIDs(from: show)
                )
            }
        }
        return result
    }

    private func stampingSeriesMetadata(
        _ item: MediaItem, using seriesMetadata: [String: ContinueWatchingSeriesMetadata]
    ) -> MediaItem {
        guard item.kind == .episode,
              let seriesID = item.seriesID,
              let series = seriesMetadata[seriesID] else { return item }
        var copy = item
        if let date = series.lastPlayedAt, copy.lastPlayedAt.map({ date > $0 }) ?? true {
            copy.lastPlayedAt = date
        }
        if copy.seriesPosterURL == nil { copy.seriesPosterURL = series.posterURL }
        if copy.fallbackArtworkURL == nil { copy.fallbackArtworkURL = series.backdropURL }
        if copy.logoURL == nil { copy.logoURL = series.logoURL }
        copy.providerIDs.mergeSeriesProviderIDs(from: series.providerIDs)
        return copy
    }

    public func latest(limit: Int) async throws -> [MediaItem] {
        try await mapCards(client.recentlyAdded(limit: limit))
    }

    public func person(id: String) async throws -> MediaPerson? { nil }

    public func person(externalID: String, name: String) async -> MediaPerson? {
        // A person’s `tagKey` can already be bare hex, unlike a title’s full Plex GUID.
        let hex = PlexClient.watchlistMetadataID(fromGuid: externalID) ?? externalID
        guard !hex.isEmpty else {
            PersonDiagnostics.emit("plex.person name=\(name) guid=\(externalID) result=NO-HEX")
            return nil
        }
        let record: PlexPersonRecord
        do {
            record = try await client.discoverPerson(id: hex)
        } catch {
            PersonDiagnostics.emit("plex.person name=\(name) hex=\(hex) result=THREW err=\(error)")
            return nil
        }
        let summary = record.summary.flatMap { $0.isEmpty ? nil : $0 }
        let life = [record.birthYear, record.birthPlace]
            .compactMap { $0?.isEmpty == false ? $0 : nil }
            .joined(separator: " · ")
        guard summary != nil || !life.isEmpty else {
            PersonDiagnostics.emit("plex.person name=\(name) hex=\(hex) result=NO-SUMMARY")
            return nil
        }
        return MediaPerson(
            id: externalID,
            name: record.displayName ?? name,
            biography: summary,
            externalID: externalID,
            lifeSummary: life.isEmpty ? nil : life
        )
    }

    public func person(named name: String) async throws -> MediaPerson? { nil }

    public func items(withPerson personID: String, limit: Int) async throws -> [MediaItem] {
        guard let (field, tagID) = Self.personFilter(for: personID) else { return [] }
        return try await mapCards(client.itemsWithPersonTag(
            field: field, id: tagID, limit: limit
        ))
    }

    private static func personFilter(for personID: String) -> (String, String)? {
        let parts = personID.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let field = String(parts[0]).lowercased()
        let tagID = String(parts[1])
        guard personFilterFields.contains(field), !tagID.isEmpty, tagID.allSatisfy(\.isNumber) else { return nil }
        return (field, tagID)
    }

    private static let personFilterFields: Set<String> = ["actor", "director", "writer"]

    public func libraryHubs(libraryID: String, kind: MediaItemKind, limit: Int) async throws -> [LibrarySection] {
        guard Self.collectionSectionID(libraryID) == nil else { return [] }
        let hubs = try await client.sectionHubs(sectionID: libraryID, count: limit)
        let counts = try await specialCounts(for: hubs.flatMap { $0.Metadata ?? [] })
        return hubs.compactMap { hub in
            guard !Self.isBaseDuplicateHub(identifier: hub.hubIdentifier, context: hub.context, title: hub.title) else { return nil }
            guard !Self.isPersonHub(identifier: hub.hubIdentifier, context: hub.context, title: hub.title) else { return nil }
            let items = (hub.Metadata ?? []).map { map(metadata: $0, libraryID: libraryID, specials: counts) }
            guard items.count >= Self.minimumHubItems else { return nil }
            let title = hub.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else { return nil }
            let id = hub.hubIdentifier ?? hub.context ?? title
            return LibrarySection(
                id: id,
                title: title,
                style: .poster,
                items: Array(items.prefix(max(1, limit))),
                browseID: PlexClient.homeShelfKey(hub.key) ?? "hub:\(id)"
            )
        }
    }

    static let minimumHubItems = 3

    public func homeHubs(
        libraryID: String, kind: MediaItemKind, limit: Int, includeUnpromoted: Bool
    ) async throws -> [LibrarySection] {
        guard Self.collectionSectionID(libraryID) == nil else { return [] }
        let promoted = try await client.promotedHubs(sectionID: libraryID, count: limit)
        let optional = includeUnpromoted
            ? try await client.sectionHubs(sectionID: libraryID, count: limit) : []
        let counts = try await specialCounts(for: (promoted + optional).flatMap { $0.Metadata ?? [] })
        var seen = Set<String>()
        var slots: [String: Int] = [:]
        return (promoted.map { ($0, true) } + optional.map { ($0, false) }).compactMap { hub, isDefault in
            guard !Self.isBaseDuplicateHub(identifier: hub.hubIdentifier, context: hub.context, title: hub.title),
                  let rawID = [hub.hubIdentifier, hub.context].compactMap({ $0 })
                   .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  let title = hub.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty, seen.insert(rawID).inserted else { return nil }
            let tokens = [rawID, hub.context ?? ""].joined(separator: ".").lowercased()
            let family = ["similar", "actor", "director", "writer", "producer", "cast", "crew"]
                .first { tokens.contains($0) }
            let id: String
            if let family {
                let slot = slots[family, default: 0]
                slots[family] = slot + 1
                id = "recommendation:\(family):\(slot)"
            } else {
                id = rawID
            }
            let items = (hub.Metadata ?? []).filter {
                $0.librarySectionID.map(String.init).map { $0 == libraryID } ?? true
            }.map { map(metadata: $0, libraryID: libraryID, specials: counts) }
            guard !items.isEmpty else { return nil }
            return LibrarySection(
                id: id, title: title, items: Array(items.prefix(max(1, limit))),
                isHomeDefault: isDefault,
                isLegacyHomeDefault: items.count >= Self.minimumHubItems
                    && !Self.isPersonHub(identifier: hub.hubIdentifier, context: hub.context, title: hub.title),
                browseID: PlexClient.homeShelfKey(hub.key) ?? "hub:\(rawID)"
            )
        }
    }

    static func isPersonHub(identifier: String?, context: String?, title: String? = nil) -> Bool {  // l10n:content — server-supplied Plex hub title, used only for heuristic matching
        let haystack = [identifier ?? "", context ?? ""].joined(separator: " ").lowercased()
        let roleTokens = ["actor", "director", "writer", "producer", "cast", "crew"]
        if roleTokens.contains(where: { haystack.contains($0) }) { return true }
        let t = (title ?? "").lowercased()
        return t.hasPrefix("top ") && (t.contains(" with ") || t.contains(" by "))
    }

    static func isBaseDuplicateHub(identifier: String?, context: String?, title: String? = nil) -> Bool {  // l10n:content — server-supplied Plex hub title, used only for heuristic matching
        let haystack = [identifier ?? "", context ?? ""].joined(separator: " ").lowercased()
        let idTokens = ["recentlyadded", "ondeck", "continue", "inprogress", "resume", "keepwatching"]
        if idTokens.contains(where: { haystack.contains($0) }) { return true }
        let t = (title ?? "").lowercased()
        let titlePhrases = ["continue watching", "keep watching", "on deck", "recently added"]
        return titlePhrases.contains { t.contains($0) }
    }

    public func libraryItems(ids: [String]) async throws -> [MediaItem] {
        try Task.checkCancellation()
        let requested = Set(ids)
        guard !requested.isEmpty else { return [] }
        guard requested.count <= 50,
              requested.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } })
        else { throw AppError.invalidResponse }
        let metadata = try await client.metadata(ratingKeys: requested.sorted())
        try Task.checkCancellation()
        var seen = Set<String>()
        for record in metadata {
            guard let id = record.ratingKey, requested.contains(id), seen.insert(id).inserted else {
                throw AppError.invalidResponse
            }
        }
        return try await stampExtras(mapCards(metadata))
    }

    public func libraryCandidates(for items: [MediaItem], kind: MediaItemKind, excludingLibraries: [String]) async throws -> [MediaItem] {
        guard items.count <= 20, kind == .movie || kind == .series,
              let type = Self.sectionType(forContainerKind: kind) else { throw AppError.invalidResponse }
        let titles = Set(items.flatMap(\.catalogLookupTitles)).sorted()
        // Plex can return a TMDB GUID in metadata yet find nothing when filtering by that
        // same GUID.
        var records: [MediaItem] = []
        for start in stride(from: 0, to: titles.count, by: 20) {
            try Task.checkCancellation()
            let batch = Array(titles[start..<min(start + 20, titles.count)])
            records += try await client.libraryCandidates(titles: batch, types: [type]).map(map(metadata:))
        }
        return records.filter { item in item.libraryID.map { !excludingLibraries.contains($0) } ?? true }
    }

    public func item(id: String) async throws -> MediaItem {
        if let discoverID = PlexClient.discoverMetadataID(from: id) {
            let cloud = try await client.resolvingAccountToken()
            var item = mapDiscover(
                metadata: try await cloud.discoverMetadata(metadataID: discoverID), client: cloud
            )
            item.locallyValidatedPlayableSource = false
            return item
        }
        let record = try await client.metadata(ratingKey: id, checkFiles: true)
        let counts = try await specialCounts(for: [record])
        return await stampExtra(map(metadata: record, libraryID: nil, specials: counts))
    }

    public func trailers(for itemID: String) async throws -> [MediaItem] {
        let trailers = try await client.extras(ratingKey: itemID)
            .filter { Self.extraKind(for: $0) == .trailer }
            .enumerated()
            .sorted { left, right in
                let leftLocal = Self.isLocalExtra(left.element)
                let rightLocal = Self.isLocalExtra(right.element)
                return leftLocal == rightLocal ? left.offset < right.offset : leftLocal
            }
        guard trailers.count > 1,
              let parent = try? await client.metadata(ratingKey: itemID)
        else { return await stampExtras(trailers.map { map(metadata: $0.element) }) }
        guard let primary = Self.ratingKey(fromPrimaryExtraKey: parent.primaryExtraKey),
              let preferred = trailers.first(where: { $0.element.ratingKey == primary })
        else { return await stampExtras(trailers.map { map(metadata: $0.element) }) }
        return await stampExtras([map(metadata: preferred.element)]
            + trailers
                .filter { $0.element.ratingKey != primary }
                .map { map(metadata: $0.element) })
    }

    public func extras(for itemID: String) async throws -> [MediaExtra] {
        var extras = try await client.extras(ratingKey: itemID, includeExternalMedia: false)
            .filter(Self.isLocalExtra)
            .map { dto in
                let rawType = dto.subtype ?? dto.extraType.map(String.init)
                return MediaExtra(
                    item: map(metadata: dto),
                    kind: Self.extraKind(for: dto),
                    rawProviderType: rawType,
                    supportsResume: true
                )
            }
        for index in extras.indices {
            extras[index].item = await stampExtra(extras[index].item)
        }
        return extras
    }

    func stampExtra(_ item: MediaItem) async -> MediaItem {
        if let trackerWatchHistory, trackerWatchHistory.enabled { return trackerWatchHistory.project(item) }
        guard let extraWatchState else { return item }
        return projectingWatchHistory(await extraWatchState.stamp(item))
    }

    private func stampExtras(_ items: [MediaItem]) async -> [MediaItem] {
        var result: [MediaItem] = []
        for item in items { result.append(await stampExtra(item)) }
        return result
    }

    public func themeMusic(for itemID: String) async throws -> ThemeMusic? {
        let metadata = try await client.metadata(ratingKey: itemID)
        if let path = metadata.theme?.trimmingCharacters(in: .whitespacesAndNewlines),
           !path.isEmpty {
            return ThemeMusic(
                itemID: itemID,
                playbackSource: .authenticatedHTTP(
                    try authenticatedPlaybackLocator(
                        itemID: itemID,
                        mediaSourceID: nil,
                        serverPath: path,
                        deliveryMode: .directFile,
                        purpose: .themeMusic,
                        playSessionID: nil,
                        formatHint: "mp3"
                    )
                ),
                title: metadata.title
            )
        }

        let tvdbID = Self.providerIDs(from: metadata)["Tvdb"]
        guard let archiveURL = await themeArchiveResolver(tvdbID) else { return nil }
        return ThemeMusic(
            itemID: itemID,
            playbackSource: .publicURL(
                try SecretFreeURLSource(url: archiveURL)
            ),
            title: metadata.title
        )
    }

    public func children(of itemID: String) async throws -> [MediaItem] {
        try await mapCards(client.children(ratingKey: itemID))
    }

    public func collectionMembers(of collectionID: String, page: PageRequest) async throws -> MediaPage {
        guard !collectionID.hasPrefix("plex:collections:"),
              page.startIndex >= 0, page.limit > 0 else { throw AppError.invalidResponse }
        let container = try await client.collectionMembers(
            ratingKey: collectionID, start: page.startIndex, size: page.limit
        )
        try Self.validateCollectionPage(container, startIndex: page.startIndex)
        let members = container.Metadata ?? []
        var items = try await mapCards(members)
        let incompleteIDs = Array(Set(members.compactMap { member -> String? in
            guard trackerWatchHistory?.enabled != true else { return nil }
            let kind = Self.kind(forItemType: member.type)
            guard kind == .series || kind == .season,
                  member.leafCount == nil || member.viewedLeafCount == nil,
                  let id = member.ratingKey, !id.isEmpty else { return nil }
            return id
        })).sorted()
        for start in stride(from: 0, to: incompleteIDs.count, by: 50) {
            try Task.checkCancellation()
            let ids = Array(incompleteIDs[start..<min(start + 50, incompleteIDs.count)])
            let metadata = try await client.metadata(ratingKeys: ids)
            let resolved = try metadata.map { record in
                var record = record
                guard let id = record.ratingKey, ids.contains(id),
                      let member = members.first(where: { $0.ratingKey == id }) else { throw AppError.invalidResponse }
                record.leafCount = record.leafCount ?? member.leafCount
                record.viewedLeafCount = record.viewedLeafCount ?? member.viewedLeafCount
                guard let total = record.leafCount, let watched = record.viewedLeafCount,
                      total >= 0, watched >= 0, watched <= total else { throw AppError.invalidResponse }
                return record
            }
            var watchStates: [String: MediaItem] = [:]
            for state in try await mapCards(resolved) {
                guard state.kind == .series || state.kind == .season,
                      watchStates.updateValue(state, forKey: state.id) == nil else { throw AppError.invalidResponse }
            }
            guard watchStates.count == ids.count else { throw AppError.invalidResponse }
            for index in items.indices {
                guard let state = watchStates[items[index].id] else { continue }
                guard state.kind == items[index].kind else { throw AppError.invalidResponse }
                items[index].isPlayed = state.isPlayed
                items[index].hasBeenPlayed = state.hasBeenPlayed
                items[index].playedPercentage = state.playedPercentage
                items[index].unwatchedEpisodeCount = state.unwatchedEpisodeCount
                items[index].resumePosition = state.resumePosition
                items[index].lastPlayedAt = state.lastPlayedAt
                items[index].librarySortValues?.watched = state.librarySortValues?.watched
                items[index].librarySortValues?.playCount = state.librarySortValues?.playCount
            }
        }
        return MediaPage(
            items: items,
            startIndex: page.startIndex,
            totalCount: container.totalSize
                ?? (page.startIndex + items.count
                    + (items.count == page.limit && !items.isEmpty ? 1 : 0))
        )
    }

    private static func validateCollectionPage(_ container: PlexMediaContainer, startIndex: Int) throws {
        if container.Metadata?.isEmpty != false {
            guard (container.size ?? 0) == 0,
                  (container.totalSize ?? startIndex) <= startIndex,
                  container.Directory?.isEmpty != false else {
                throw AppError.invalidResponse
            }
        }
    }

    public func videoPlaylists(in libraryID: String, page: PageRequest) async throws -> MediaPage {
        guard !libraryID.isEmpty, page.startIndex >= 0, page.limit > 0 else {
            throw AppError.invalidResponse
        }
        let key = "\(libraryID)#\(page.sort.direction.rawValue)"
        let snapshot = try await videoPlaylistCache.snapshot(
            key: key, refresh: page.startIndex == 0
        ) {
            let playlists = try await self.client.videoPlaylists()
            let client = self.client
            let matches = try await withThrowingTaskGroup(of: (Int, Bool).self) { group in
                var nextIndex = min(4, playlists.count)
                for index in 0..<nextIndex {
                    let id = playlists[index].ratingKey
                    group.addTask {
                        (index, try await Self.playlist(id: id, contains: libraryID, client: client))
                    }
                }
                var found = Set<Int>()
                for try await (index, matching) in group {
                    if matching { found.insert(index) }
                    if nextIndex < playlists.count {
                        let index = nextIndex
                        let id = playlists[index].ratingKey
                        nextIndex += 1
                        group.addTask {
                            (index, try await Self.playlist(id: id, contains: libraryID, client: client))
                        }
                    }
                }
                return found
            }
            let scoped = playlists.enumerated().compactMap { index, dto in
                matches.contains(index) ? self.map(metadata: dto).taggingLibrary(libraryID) : nil
            }
            return scoped.sorted {
                let comparison = $0.title.localizedStandardCompare($1.title)
                return page.sort.direction == .ascending
                    ? comparison == .orderedAscending : comparison == .orderedDescending
            }
        }
        return MediaPage(
            items: Array(snapshot.dropFirst(page.startIndex).prefix(page.limit)),
            startIndex: page.startIndex, totalCount: snapshot.count
        )
    }

    private static func playlist(id: String?, contains libraryID: String, client: PlexClient) async throws -> Bool {
        guard let id, !id.isEmpty else { throw AppError.invalidResponse }
        var start = 0
        var previousIDs: [String]?
        while true {
            try Task.checkCancellation()
            let response = try await client.videoPlaylistItems(ratingKey: id, start: start, size: 100)
            let entries = response.Metadata ?? []
            if entries.contains(where: { $0.librarySectionID.map(String.init) == libraryID }) { return true }
            let ids = entries.compactMap(\.ratingKey)
            guard ids.count == entries.count, ids.allSatisfy({ !$0.isEmpty }),
                  (response.totalSize != nil || ids != previousIDs),
                  !entries.isEmpty || response.totalSize.map({ start >= $0 }) != false else {
                throw AppError.invalidResponse
            }
            previousIDs = ids
            start += entries.count
            if entries.isEmpty || response.totalSize.map({ start >= $0 }) == true { return false }
        }
    }

    public func videoPlaylistMembers(of playlistID: String, page: PageRequest) async throws -> MediaPage {
        guard !playlistID.isEmpty, page.startIndex >= 0, page.limit > 0 else {
            throw AppError.invalidResponse
        }
        let response = try await client.videoPlaylistItems(
            ratingKey: playlistID, start: page.startIndex, size: page.limit
        )
        let items = try await mapCards(response.Metadata ?? [])
        return MediaPage(
            items: items,
            startIndex: page.startIndex,
            totalCount: response.totalSize
                ?? (page.startIndex + items.count + (items.count == page.limit && !items.isEmpty ? 1 : 0))
        )
    }

    public func mediaSegments(for itemID: String) async throws -> [MediaSegment] {
        let markers = (try? await client.mediaSegments(ratingKey: itemID)) ?? []
        return markers.compactMap(Self.map(marker:))
    }

    private static func map(marker dto: PlexMarker) -> MediaSegment? {
        guard let start = dto.startTimeOffset, let end = dto.endTimeOffset, end > start else {
            return nil
        }
        let kind: MediaSegment.Kind
        switch dto.type?.lowercased() {
        case "intro": kind = .intro
        case "credits", "outro": kind = .credits
        case "commercial": kind = .commercial
        default: kind = .unknown
        }
        return MediaSegment(
            id: "\(dto.type ?? "marker")-\(start)",
            kind: kind,
            start: Double(start) / 1000.0,
            end: Double(end) / 1000.0
        )
    }

    public func collections(in libraryID: String, page: PageRequest) async throws -> MediaPage {
        guard !libraryID.isEmpty, page.startIndex >= 0, page.limit > 0 else {
            throw AppError.invalidResponse
        }
        if libraryID.hasPrefix("plex:collections:"), Self.collectionSectionID(libraryID) == nil {
            throw AppError.invalidResponse
        }
        let sectionID = Self.collectionSectionID(libraryID) ?? libraryID
        if let projected = try await projectedLibraryPage(
            in: Self.collectionLibraryID(sectionID: sectionID), kind: .collection, page: page
        ) { return projected }
        let container = try await client.sectionCollections(
            sectionID: sectionID, start: page.startIndex, size: page.limit, sort: page.sort
        )
        try Self.validateCollectionPage(container, startIndex: page.startIndex)
        let items = (container.Metadata ?? []).map(map(metadata:)).map { $0.taggingLibrary(sectionID) }
        let total = container.totalSize
            ?? (page.startIndex + items.count
                + (items.count == page.limit && !items.isEmpty ? 1 : 0))
        PlozzLog.networking.info(
            "Plex collection browse: section=\(sectionID) route=collections start=\(page.startIndex) returned=\(items.count) total=\(total)"
        )
        return MediaPage(items: items, startIndex: page.startIndex, totalCount: total)
    }

    public func tagCandidates(_ tag: String, in libraryID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        let container = try await client.sectionItems(
            sectionID: libraryID, type: Self.sectionType(forContainerKind: kind), start: page.startIndex,
            size: page.limit, sort: page.sort, includeStreams: false
        )
        guard container.offset == nil || container.offset == page.startIndex,
              let total = container.totalSize else { throw AppError.invalidResponse }
        return MediaPage(items: try await mapCards(container.Metadata ?? [], libraryID: libraryID),
                         startIndex: page.startIndex, totalCount: total)
    }

    public func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        if page.sort.field == .lastEpisodeDateAdded,
           !supportedSortFields(in: containerID, kind: kind).contains(.lastEpisodeDateAdded) {
            throw AppError.invalidResponse
        }
        if containerID.hasPrefix("plex:collections:") {
            guard let sectionID = Self.collectionSectionID(containerID) else {
                throw AppError.invalidResponse
            }
            return try await collections(in: sectionID, page: page)
        }
        if kind == .collection {
            return try await collectionMembers(of: containerID, page: page)
        }
        if let projected = try await projectedLibraryPage(in: containerID, kind: kind, page: page) { return projected }
        let type = Self.sectionType(forContainerKind: kind)
        PlozzLog.networking.info(
            "Plex library browse: section=\(containerID) kind=\(kind.rawValue) type=\(type.map(String.init) ?? "-") start=\(page.startIndex) size=\(page.limit) sort=\(page.sort.field.rawValue)/\(page.sort.direction.rawValue)"
        )
        do {
            let genreID = try await libraryGenreID(page.filters.genre, in: containerID, kind: kind)
            if page.filters.genre != nil, genreID == nil {
                return MediaPage(items: [], startIndex: page.startIndex, totalCount: 0)
            }
            if page.sort.field == .lastEpisodeDateAdded && page.sort.direction == .ascending {
                return try await reversedEpisodeAddedPage(in: containerID, page: page, genreID: genreID)
            }
            let container = try await client.sectionItems(
                sectionID: containerID, type: type, start: page.startIndex,
                size: page.limit, sort: page.sort, filters: page.filters, genreID: genreID,
                includeCollections: page.usesServerCollections(for: kind),
                includeStreams: kind != .series && !IdentityEnrichment.isBackgroundScan
            )
            if page.usesServerCollections(for: kind) {
                try Self.validateCollectionPage(container, startIndex: page.startIndex)
            }
            let items = try await mapCards(container.Metadata ?? [], libraryID: containerID)
            let total = container.totalSize ?? container.size ?? (page.startIndex + items.count)
            PlozzLog.networking.info("Plex library browse: section=\(containerID) returned=\(items.count) total=\(total)")
            return MediaPage(items: items, startIndex: page.startIndex, totalCount: total)
        } catch {
            PlozzLog.networking.error("Plex library browse failed: section=\(containerID) error=\(String(describing: error))")
            throw error
        }
    }

    private func reversedEpisodeAddedPage(in sectionID: String, page: PageRequest, genreID: String?) async throws -> MediaPage {
        guard page.startIndex >= 0, page.limit > 0 else { throw AppError.invalidResponse }
        func window(start: Int, size: Int) async throws -> PlexMediaContainer {
            try await client.sectionItems(
                sectionID: sectionID, type: 2, start: start, size: size,
                sort: .init(field: .lastEpisodeDateAdded, direction: .descending),
                filters: page.filters, genreID: genreID
            )
        }
        let first = try await window(start: 0, size: 1)
        guard let total = first.totalSize, total >= 0 else { throw AppError.invalidResponse }
        guard page.startIndex < total else {
            return MediaPage(items: [], startIndex: page.startIndex, totalCount: total)
        }
        let end = total - page.startIndex
        let size = min(page.limit, end)
        let start = end - size
        try Task.checkCancellation()
        let batch = start == 0 && size == 1 ? first : try await window(start: start, size: size)
        guard batch.totalSize == total, batch.offset == nil || batch.offset == start,
              let rows = batch.Metadata, rows.count == size else { throw AppError.invalidResponse }
        return MediaPage(items: try await mapCards(Array(rows.reversed()), libraryID: sectionID),
                         startIndex: page.startIndex, totalCount: total)
    }

    public func letterIndex(
        in containerID: String,
        kind: MediaItemKind,
        sort: CoreModels.SortDescriptor
    ) async throws -> [LibraryLetterIndexEntry] {
        guard sort.field == .name, kind != .collection,
              Self.collectionSectionID(containerID) == nil else { return [] }
        let type = Self.sectionType(forContainerKind: kind)
        let directories = try await client.firstCharacter(sectionID: containerID, type: type)
        let bucketCounts = directories.map {
            (letter: LibraryLetterIndex.bucket(forPrefix: $0.titleSort ?? $0.title ?? "#"),
             count: max(0, $0.size ?? 0))
        }
        let entries = LibraryLetterIndex.entries(
            bucketCountsAscending: bucketCounts, direction: sort.direction
        )
        PlozzLog.networking.info(
            "Plex letter index: section=\(containerID) letters=\(entries.count) dir=\(sort.direction.rawValue)"
        )
        return entries
    }

    // MARK: Search

    public func search(query: String, limit: Int) async throws -> [MediaItem] {
        try await search(query: query, limit: limit, excludingLibraries: [])
    }

    public func search(query: String, limit: Int, excludingLibraries disabledLibraryIDs: [String]) async throws -> [MediaItem] {
        try await search(query: query, limit: limit, excludingLibraries: disabledLibraryIDs, includeCredits: false).items
    }

    public func searchIncludingCredits(query: String, limit: Int, excludingLibraries disabledLibraryIDs: [String]) async throws -> MediaSearchPage {
        try await search(query: query, limit: limit, excludingLibraries: disabledLibraryIDs, includeCredits: true)
    }

    private func search(query: String, limit: Int, excludingLibraries disabledLibraryIDs: [String], includeCredits: Bool) async throws -> MediaSearchPage {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let budget = min(limit, 100)
        guard !trimmed.isEmpty, budget > 0 else { return .init() }
        let disabled = Set(disabledLibraryIDs)
        func eligible(_ dto: PlexMetadata) -> Bool {
            guard dto.type == "movie" || dto.type == "show" || dto.type == "episode",
                  dto.ratingKey?.isEmpty == false else { return false }
            guard !disabled.isEmpty else { return true }
            guard let section = dto.librarySectionID, section > 0 else { return false }
            return !disabled.contains(String(section))
        }

        func exact(_ row: PlexMetadata) -> Bool {
            [row.title, row.originalTitle].contains { $0?.caseInsensitiveCompare(trimmed) == .orderedSame }
        }

        func leadingTitle(_ row: PlexMetadata) -> Bool {
            [row.title, row.originalTitle].compactMap { $0 }.contains { title in
                guard let end = title.range(of: trimmed, options: [.anchored, .caseInsensitive, .diacriticInsensitive])?.upperBound
                else { return false }
                return end == title.endIndex || (!title[end].isLetter && !title[end].isNumber)
            }
        }

        let perHub = min(24, (budget + 1) / 2)
        var lanes: [[PlexMetadata]] = []
        var present = Set<String>()
        var crowded = Set<String>()
        var truncated = false
        let term = LibrarySearchQuery(trimmed)
        var people: [(field: String, id: Int, person: MediaPerson)] = []
        if let hubs = try await client.searchHubs(query: trimmed, limitPerHub: perHub) {
            for hub in hubs {
                if includeCredits, term.canSearchCredits, let type = hub.type, Self.personFilterFields.contains(type) {
                    for tag in (hub.Directory ?? []).compactMap(\.personTag) {
                        guard let id = tag.id, id > 0, let name = tag.tag, term.matchesPerson(name) else { continue }
                        people.append((type, id, MediaPerson(id: "\(type):\(id)", name: name, kind: type,
                                                             imageURL: personImageURL(tag.thumb), externalID: tag.tagKey)))
                    }
                }
                guard let type = hub.type, ["movie", "show", "episode"].contains(type) else { continue }
                present.insert(type)
                var rows = hub.Metadata ?? []
                var reported = rows.count
                if type == "show", let directories = hub.Directory {
                    rows += directories.compactMap(\.show)
                    reported += directories.count
                }
                let accepted = rows.filter { $0.type == type && eligible($0) }
                let full = hub.more == true || reported >= perHub || (hub.size ?? 0) > reported
                if full || accepted.count < reported { crowded.insert(type) }
                truncated = truncated || full
                lanes.append(accepted)
            }
        }

        var seen = Set<String>()
        var candidates: [PlexMetadata] = []
        func admit(_ rows: [PlexMetadata]) {
            for row in rows {
                if let id = row.ratingKey, seen.insert(id).inserted { candidates.append(row) }
            }
        }
        admit(HomeContentPager.interleave(lanes))
        let usesLegacy = candidates.isEmpty
        var flatMayOmitTitles = false
        if usesLegacy {
            let flat = try await client.search(query: trimmed, limit: budget * 2)
            admit(flat.filter(eligible))
            flatMayOmitTitles = !flat.isEmpty && (flat.count >= budget || flat.count > candidates.count
                || !candidates.contains(where: exact))
            for row in candidates where ![row.title, row.originalTitle].contains(where: {
                $0?.range(of: trimmed, options: [.anchored, .caseInsensitive]) != nil
            }) {
                if let type = row.type { crowded.insert(type) }
            }
        }

        // Even a short Plex search page can omit matching films while returning a series
        // and its episodes.
        let titleRows = candidates.filter { $0.type == "movie" || $0.type == "show" }
        let recoverTitleOrder = trimmed.count >= 3 && (!titleRows.contains(where: exact)
            || (!usesLegacy && titleRows.contains { $0.type == "movie" && leadingTitle($0) }
                && titleRows.contains { $0.type == "show" && leadingTitle($0) }))
        let reserveTypes = [("movie", 1), ("show", 2)].filter { type, _ in
            let atRisk = crowded.contains(type) || (!present.contains(type) && !crowded.isEmpty) || flatMayOmitTitles
            return recoverTitleOrder || (atRisk && !titleRows.contains { $0.type == type && exact($0) })
        }
        let pages = !usesLegacy && crowded.isEmpty ? [reserveTypes] : reserveTypes.map { [$0] }
        var titleOrder: [String: Int] = [:]
        for types in pages where !types.isEmpty {
            guard let reserve = try await optionalSearchPage({
                try await client.libraryCandidates(titles: [trimmed], types: types.map(\.1))
            }) else { continue }
            // Some Plex servers broaden or ignore title filters, so the query alone
            // does not establish a match.
            for (type, _) in types {
                let matches = reserve.filter { $0.type == type && eligible($0) && (recoverTitleOrder ? leadingTitle($0) : exact($0)) }
                if recoverTitleOrder {
                    for row in matches {
                        if let id = row.ratingKey, titleOrder[id] == nil { titleOrder[id] = titleOrder.count }
                    }
                }
                admit(matches)
            }
        }
        if !usesLegacy, truncated, candidates.count < budget {
            if let flat = try await optionalSearchPage({ try await client.search(query: trimmed, limit: budget * 2) }) {
                admit(flat.filter(eligible))
            }
        }
        try Task.checkCancellation()
        if !titleOrder.isEmpty {
            candidates.sort { (titleOrder[$0.ratingKey ?? ""] ?? .max) < (titleOrder[$1.ratingKey ?? ""] ?? .max) }
        }
        var items = try await mapCards(candidates)
        for (field, id, person) in people.prefix(4) {
            try Task.checkCancellation()
            guard let credits = try await optionalSearchPage({
                try await client.itemsWithPersonTag(field: field, id: String(id), limit: budget)
            }) else { continue }
            for var item in try await mapCards(credits.filter(eligible)) {
                if !item.people.contains(where: { $0.id == person.id }) { item.people.append(person) }
                if let index = items.firstIndex(where: { $0.id == item.id }) {
                    if !items[index].people.contains(where: { $0.id == person.id }) { items[index].people.append(person) }
                    items[index].providerIDs.merge(item.providerIDs) { first, _ in first }
                } else { items.append(item) }
            }
        }
        if includeCredits {
            var page = MediaSearchPage(candidates: items, query: term, limit: budget, personRecords: people.map(\.person))
            page.people.removeAll { Self.personFilter(for: $0.id) == nil }
            return page
        }
        return .init(items: Array(term.ranked(items).prefix(budget)))
    }

    private func optionalSearchPage(_ load: () async throws -> [PlexMetadata]) async throws -> [PlexMetadata]? {
        do {
            return try await load()
        } catch AppError.notFound, AppError.invalidResponse, AppError.decoding, AppError.serverUnreachable {
            try Task.checkCancellation()
            return nil
        }
    }

    // MARK: Playback

    public func playbackInfo(for itemID: String) async throws -> PlaybackRequest {
        try await playbackInfo(for: itemID, forceTranscode: false)
    }

    public func playbackInfo(for itemID: String, forceTranscode: Bool) async throws -> PlaybackRequest {
        try await playbackInfo(for: itemID, mediaSourceID: nil, forceTranscode: forceTranscode)
    }

    public func playbackInfo(for itemID: String, mediaSourceID: String?, forceTranscode: Bool) async throws -> PlaybackRequest {
        try await resolvePlayback(for: itemID, mediaSourceID: mediaSourceID, forceTranscode: forceTranscode)
    }

    func resolvePlayback(
        for itemID: String, mediaSourceID: String?, forceTranscode: Bool,
        streaming: StreamingPlaybackOptions? = nil
    ) async throws -> PlaybackRequest {
        try streaming?.quality.validate()
        if streaming?.isCinemaPreview == true, !PlexMetadata.isLibraryKey(itemID) { throw AppError.invalidResponse }
        let detail = try await client.metadata(
            ratingKey: itemID, includeChapters: true, checkFiles: streaming?.isCinemaPreview != true
        )
        let hostedPreview = streaming?.isCinemaPreview == true && !detail.isServerClip
        if streaming?.isCinemaPreview == true {
            guard detail.ratingKey == itemID, detail.isPlayableCinemaClip,
                  streaming?.promotionalAssetID == detail.promotion.map({ "iva:\($0.asset)" }) else {
                throw StreamingQualityError.sourceUnavailable
            }
            if let promotion = detail.promotion, let streaming {
                guard !forceTranscode, !streaming.forceTranscoding, let first = detail.Media?.first,
                      mediaSourceID == nil || first.id.map(String.init) == mediaSourceID,
                      streaming.quality.permitsOriginal(
                          bitrate: promotion.bitrate * 1000 + streaming.quality.audioBitrate,
                          width: first.width, height: first.height
                      ) else {
                    throw StreamingQualityError.sourceUnavailable
                }
                var request = PlaybackRequest(item: map(metadata: detail).taggingSource(accountID),
                                              streamURL: promotion.url, sourceProvider: .plex)
                request.suppressOrdinaryWatchReporting = true
                return request
            }
        }
        let mediaList = detail.Media ?? []
        let mediaIndex: Int?
        if let mediaSourceID {
            guard let index = mediaList.firstIndex(where: { $0.id.map(String.init) == mediaSourceID }),
                  !mediaList[index].isUnavailable else {
                PlozzLog.playback.error("Selected media source is no longer available.")
                throw StreamingQualityError.sourceUnavailable
            }
            mediaIndex = index
        } else {
            mediaIndex = mediaList.firstIndex { !$0.isUnavailable && $0.Part?.first != nil }
        }
        guard let mediaIndex,
              let part = mediaList[mediaIndex].Part?.first else {
            throw AppError.notFound
        }
        let media = mediaList[mediaIndex]
        let partIndex = 0
        let playbackSessionID =
            "plozz-\(session.deviceID)-\(itemID)-\(UUID().uuidString)"
        var streaming = streaming
        let audio = try (part.Stream ?? []).filter { $0.streamType == 2 }.map {
            try map(stream: $0, itemID: itemID, mediaSourceID: media.id.map(String.init))
        }
        let hasAudioSelection = streaming?.audioTrack != nil
        if let options = streaming {
            streaming?.audioTrack = options.selectedAudio(in: audio, sourceID: part.id.map(String.init))
            let subtitles = try (part.Stream ?? []).filter { $0.streamType == 3 }.map {
                try map(stream: $0, itemID: itemID, mediaSourceID: media.id.map(String.init))
            }
            let selected = options.selectedSubtitle(in: subtitles)
            streaming?.subtitleTrack = selected
            streaming?.subtitlesOff = selected == nil
        }
        // The player selects tracks by container index, but the Plex transcoder expects
        // database stream IDs.
        var transcodeOptions = streaming
        let audioStream = streaming?.audioTrack.flatMap { audio in
            (part.Stream ?? []).first {
                $0.streamType == 2 && ($0.index ?? $0.id) == audio.id
            }
        }
        if let streamID = audioStream?.id {
            transcodeOptions?.audioTrack?.id = streamID
        }
        if let subtitle = streaming?.subtitleTrack {
            transcodeOptions?.subtitleTrack?.id = (part.Stream ?? []).first {
                $0.streamType == 3 && ($0.index ?? $0.id) == subtitle.id
            }?.id ?? subtitle.id
        }
        let compatibleAudio = client.compatibleAudio(
            media: media, part: part, tracks: audio, preferred: streaming?.audioTrack, explicit: hasAudioSelection
        )
        guard let resolved = client.playbackURL(
            ratingKey: itemID,
            media: media,
            part: part,
            sessionID: playbackSessionID,
            mediaIndex: mediaIndex,
            partIndex: partIndex,
            forceTranscode: forceTranscode || hostedPreview,
            streaming: transcodeOptions, compatibleAudio: compatibleAudio
        ) else {
            throw AppError.notFound
        }
        var negotiatedCodec: DirectPlayVideoCodec?
        var deliveryMode: PlaybackDiagnostics.PlaybackMode = resolved.isTranscoding ? .transcode : .directPlay
        if let streaming, resolved.isTranscoding {
            if streaming.audioTrack != nil {
                guard let partID = part.id, partID > 0,
                      let streamID = audioStream?.id, streamID > 0 else {
                    PlozzLog.playback.error("Plex audio selection is missing a native part or stream identifier.")
                    throw StreamingQualityError.sourceUnavailable
                }
                // Passing `audioStreamID` alone is insufficient because the
                // transcoder also reads the user’s selection on the part.
                try await client.selectAudioStream(streamID, partID: partID)
            }
            do {
                let decision = try await client.validateStreamingTranscode(url: resolved.url, options: streaming)
                negotiatedCodec = decision.codec
                deliveryMode = decision.delivery
                try Task.checkCancellation()
            } catch {
                do { try await client.stopStreamingTranscode(sessionID: playbackSessionID) }
                catch { PlozzLog.playback.error("Unable to release the rejected Plex streaming decision.") }
                throw error
            }
        }
        var mappedItem = await stampExtra(map(metadata: detail))
        let streams = part.Stream ?? []
        let selectedMediaSourceID = media.id.map(String.init)
        let subs = try streams.filter { $0.streamType == 3 }.map {
            try map(
                stream: $0,
                itemID: itemID,
                mediaSourceID: selectedMediaSourceID
            )
        }
        let playbackLocator = try authenticatedPlaybackLocator(
            itemID: itemID,
            mediaSourceID: selectedMediaSourceID,
            url: resolved.url,
            deliveryMode: deliveryMode == .remux ? .serverRemux
                : resolved.isTranscoding ? .serverTranscode : .directFile,
            purpose: .mediaStream,
            playSessionID: resolved.isTranscoding ? playbackSessionID : nil,
            formatHint: media.container ?? part.container
        )
        let referenceURL = client.transcodeURL(
            ratingKey: itemID,
            sessionID: playbackSessionID,
            mediaIndex: mediaIndex,
            partIndex: partIndex
        ) ?? resolved.url
        let originalFileSource = hostedPreview ? nil : originalPartSource(
            itemID: itemID,
            mediaSourceID: selectedMediaSourceID,
            client: client,
            part: part,
            container: media.container ?? part.container,
            forDownload: true
        )
        let originalPlaybackSource = hostedPreview ? nil : originalPartSource(
            itemID: itemID,
            mediaSourceID: selectedMediaSourceID,
            client: client,
            part: part,
            container: media.container ?? part.container,
            forDownload: false
        )
        let localRemuxSource = localRemuxSourceDescriptor(
            itemID: itemID,
            mediaSourceID: media.id.map(String.init),
            originalSource: originalPlaybackSource,
            referencePlaybackURL: referenceURL,
            referencePlaySessionID: playbackSessionID,
            durationSeconds: mappedItem.runtime,
            container: media.container ?? part.container,
            streams: streams,
            mediaAudioProfile: media.audioProfile,
            mediaVideoDisplayTitle: media.videoStreamDisplayTitle
        )

        if mediaList.count > 1 || trackerWatchHistory?.enabled == true {
            mappedItem.selectedVersionID = selectedMediaSourceID
        }
        if let trackerWatchHistory, trackerWatchHistory.enabled {
            mappedItem.runtime = PlexTime.seconds(fromMilliseconds: media.duration ?? part.duration)
                ?? ((detail.Media?.count ?? 0) <= 1 ? mappedItem.runtime : nil)
            mappedItem = trackerWatchHistory.project(mappedItem)
        }
        var request = PlaybackRequest(
            item: mappedItem,
            playbackSource: .authenticatedHTTP(playbackLocator),
            playSessionID: playbackSessionID,
            audioTracks: audio,
            subtitleTracks: subs,
            startPosition: mappedItem.resumePosition ?? 0,
            isTranscoding: resolved.isTranscoding,
            deliveryMode: deliveryMode,
            sourceMetadata: Self.sourceMetadata(
                container: media.container ?? part.container,
                streams: streams,
                mediaAudioProfile: media.audioProfile,
                mediaVideoDisplayTitle: media.videoStreamDisplayTitle,
                mediaAspectRatio: media.aspectRatio?.value,
                fileSizeBytes: part.size
            ),
            originalFileSource: originalFileSource,
            localRemuxSource: localRemuxSource,
            scrubPreview: hostedPreview ? nil : scrubPreview(
                for: part,
                itemID: itemID,
                mediaSourceID: selectedMediaSourceID
            ),
            sourceProvider: .plex,
            serverName: session.server.name,
            sourceFileName: hostedPreview ? nil : (PlaybackRequest.sourceFileName(from: part.file)
                ?? PlaybackRequest.sourceFileName(from: part.key))
        )
        request.scrubStillSource = originalPlaybackSource
        request.audioSourceID = part.id.map(String.init)
        if !resolved.isTranscoding, let compatibleAudio {
            request.compatibleAudioTrackID = compatibleAudio.id
            if let selected = streaming?.audioTrack, selected.codec.map(PlozzigenMediaFormats.supports(audioCodec:)) == false {
                streaming?.audioTrack = compatibleAudio
            }
        }
        let chapterEntries: [PlexChapter] = detail.Chapter ?? []
        request.chapters = MediaChapter.normalized(chapterEntries.compactMap { chapter -> MediaChapter? in
            guard let milliseconds = chapter.startTimeOffset else {
                PlozzLog.playback.error("Ignoring Plex chapter without a start position.")
                return nil
            }
            return MediaChapter(
                start: TimeInterval(milliseconds) / 1_000,
                title: chapter.tag,
                imageURL: client.imageURL(path: chapter.thumb, maxWidth: 480)
            )
        }, duration: mappedItem.runtime)
        request.streamingSessionID = resolved.isTranscoding ? playbackSessionID : nil
        if let streaming {
            request.streamingOptions = streaming
            request.negotiatedStreamingVideoCodec = negotiatedCodec
            if resolved.isTranscoding {
                request.localRemuxSource = nil
                request.originalFileSource = nil
            }
        }
        return request
    }

    func scrubPreview(
        for part: PlexPart,
        itemID: String,
        mediaSourceID: String?
    ) -> ScrubPreviewSource? {
        guard let partID = part.id else {
            PlozzLog.playback.debug("Plex scrub preview unavailable: missing part id")
            return nil
        }
        guard let rawIndexes = part.indexes, !rawIndexes.isEmpty else {
            PlozzLog.playback.debug("Plex scrub preview unavailable: no BIF indexes partID=\(partID)")
            return nil
        }
        let availableQualities = rawIndexes
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !availableQualities.isEmpty else {
            PlozzLog.playback.debug("Plex scrub preview unavailable: malformed BIF indexes partID=\(partID)")
            return nil
        }

        let preferredOrder = ["hd", "sd"]
        let quality = preferredOrder.first(where: { availableQualities.contains($0) }) ?? availableQualities.first
        guard let quality else { return nil }
        let serverPath = "/library/parts/\(partID)/indexes/\(quality)"
        guard let locator = try? authenticatedPlaybackLocator(
            itemID: itemID,
            mediaSourceID: mediaSourceID,
            serverPath: serverPath,
            deliveryMode: .directFile,
            purpose: .scrubPreview,
            playSessionID: nil,
            formatHint: "bif"
        ) else {
            PlozzLog.playback.debug(
                "Plex scrub preview unavailable: failed to build BIF resource partID=\(partID)"
            )
            return nil
        }

        PlozzLog.playback.debug("Plex scrub preview selected partID=\(partID) quality=\(quality)")
        return .plexBIF(resource: .authenticatedHTTP(locator))
    }

    private static func bps(fromKbps kbps: Int?) -> Int? {
        guard let kbps, kbps > 0 else { return nil }
        return kbps * 1000
    }

    private static func dynamicRangeType(
        colorTransfer: String?,
        doviPresent: Bool?,
        doviProfile: Int?,
        doviLevel: Int?,
        doviBLPresent: Bool?,
        doviBLCompatID: Int?,
        displayTitles: [String?]
    ) -> String? {
        let transfer = (colorTransfer ?? "").lowercased()
        let titleHint = displayTitles
            .compactMap { $0?.uppercased() }
            .joined(separator: " ")

        let hasDovi = (doviPresent ?? false)
            || (doviProfile ?? 0) > 0
            || (doviLevel ?? 0) > 0
            || doviBLPresent == true
            || titleHint.contains("DOVI")
            || titleHint.contains("DOLBY VISION")
        let hasHDR10Plus = transfer.contains("2094")
            || titleHint.contains("HDR10+")
            || titleHint.contains("HDR10PLUS")
            || titleHint.contains("HDR10 PLUS")
        let hasHDR10 = transfer.contains("2084")
            || transfer == "pq"
            || transfer.contains("pq")
            || titleHint.contains("HDR10")
        let hasHLG = transfer.contains("b67")
            || transfer.contains("hlg")
            || titleHint.contains("HLG")

        if hasDovi {
            // Profile 5 can signal both PQ and a base layer without an HDR10 fallback.
            // The compatibility ID distinguishes none (0), HDR10 (1), SDR (2) and HLG
            // (4).
            switch doviBLCompatID {
            case 1: return hasHDR10Plus ? "DOVIWithHDR10Plus" : "DOVIWithHDR10"
            case 2: return "DOVIWithSDR"
            case 4: return "DOVIWithHLG"
            case 0: return "DOVI"
            default: break   // compat ID absent (older Plex) → infer from profile
            }
            if doviProfile == 5 { return "DOVI" }
            if hasHDR10Plus { return "DOVIWithHDR10PLUS" }
            if doviProfile == 7 { return "DOVIWithHDR10" }
            if titleHint.contains("HDR10") { return "DOVIWithHDR10" }
            if hasHLG { return "DOVIWithHLG" }
            return "DOVI"
        }
        if hasHDR10Plus { return "HDR10+" }
        if hasHDR10 { return "HDR10" }
        if hasHLG { return "HLG" }
        if titleHint.contains("HDR") { return "HDR" }
        return nil
    }

    private static func videoRangeToken(for rangeType: String?) -> String? {
        guard let rangeType, !rangeType.isEmpty else { return nil }
        let upper = rangeType.uppercased()
        if upper.hasPrefix("DOVI") { return "DOVI" }
        if upper == "SDR" { return "SDR" }
        return "HDR"
    }

    /// Plex can signal Atmos only in the parent media’s `audioProfile`, even when audio streams
    /// are present.
    static func sourceMetadata(
        container: String?,
        streams: [PlexStream],
        mediaAudioProfile: String? = nil,
        mediaVideoDisplayTitle: String? = nil,
        mediaAspectRatio: Double? = nil,
        fileSizeBytes: Int64? = nil,
        fileName: String? = nil
    ) -> MediaSourceMetadata? {
        let video = streams.first { $0.streamType == 1 }
        let audio = streams.first { ($0.streamType == 2) && ($0.selected ?? $0.default ?? false) }
            ?? streams.first { $0.streamType == 2 }
        let subtitle = streams.first { ($0.streamType == 3) && ($0.selected ?? false) }
            ?? streams.first { $0.streamType == 3 }

        let videoStream = video.map { v in
            let detectedRange = Self.dynamicRangeType(
                colorTransfer: v.colorTrc,
                doviPresent: v.DOVIPresent,
                doviProfile: v.DOVIProfile,
                doviLevel: v.DOVILevel,
                doviBLPresent: v.DOVIBLPresent,
                doviBLCompatID: v.DOVIBLCompatID,
                displayTitles: [v.displayTitle, v.extendedDisplayTitle, mediaVideoDisplayTitle]
            )
            let rangeType = detectedRange ?? "SDR"
            let displayRatio: Double?
            if let pixelRatio = v.pixelAspectRatio?.value, let width = v.width, let height = v.height,
               width > 0, height > 0 {
                displayRatio = Double(width) * pixelRatio / Double(height)
            } else {
                displayRatio = mediaAspectRatio
            }
            return MediaSourceMetadata.VideoStream(
                codec: v.codec,
                profile: v.profile,
                isInterlaced: Self.isInterlacedVideo(v),
                width: v.width,
                height: v.height,
                displayAspectRatio: displayRatio,
                bitDepth: v.bitDepth,
                bitrate: bps(fromKbps: v.bitrate),
                frameRate: v.frameRate,
                videoRange: videoRangeToken(for: rangeType),
                videoRangeType: rangeType,
                colorTransfer: v.colorTrc,
                dolbyVisionProfile: v.DOVIProfile
            )
        }
        let audioStream = audio.map { a in
            return MediaSourceMetadata.AudioStream(
                codec: a.codec,
                profile: MediaSourceMetadata.audioProfile(
                    a.profile,
                    displayTitles: [a.displayTitle, a.extendedDisplayTitle, mediaAudioProfile]
                ),
                channels: a.channels,
                channelLayout: a.audioChannelLayout,
                sampleRate: a.samplingRate,
                bitrate: bps(fromKbps: a.bitrate),
                language: a.languageTag ?? a.languageCode ?? a.language
            )
        }
        let subtitleStream = subtitle.map { s in
            MediaSourceMetadata.SubtitleStream(
                codec: s.codec,
                language: s.languageTag ?? s.language,
                title: s.extendedDisplayTitle ?? s.displayTitle
            )
        }

        let metadata = MediaSourceMetadata(
            container: container,
            fileSizeBytes: fileSizeBytes,
            fileName: fileName,
            video: videoStream,
            audio: audioStream,
            subtitle: subtitleStream,
            audioLanguages: streams.filter { $0.streamType == 2 }
                .compactMap { $0.languageTag ?? $0.languageCode ?? $0.language }
        )
        return metadata.isEmpty ? nil : metadata
    }

    func localRemuxSourceDescriptor(
        itemID: String,
        mediaSourceID: String?,
        originalSource: PlaybackSource?,
        referencePlaybackURL: URL?,
        referencePlaySessionID: String,
        durationSeconds: TimeInterval?,
        container: String?,
        streams: [PlexStream],
        mediaAudioProfile: String?,
        mediaVideoDisplayTitle: String?
    ) -> LocalRemuxSourceDescriptor? {
        guard let originalSource,
              let metadata = Self.sourceMetadata(
                container: container,
                streams: streams,
                mediaAudioProfile: mediaAudioProfile,
                mediaVideoDisplayTitle: mediaVideoDisplayTitle
              ) else {
            return nil
        }
        guard let referencePlaybackURL,
              let referenceLocator = try? authenticatedPlaybackLocator(
                  itemID: itemID,
                  mediaSourceID: mediaSourceID,
                  url: referencePlaybackURL,
                  deliveryMode: .serverTranscode,
                  purpose: .mediaStream,
                  playSessionID: referencePlaySessionID,
                  formatHint: "m3u8"
              ) else {
            return nil
        }
        return LocalRemuxSourceDescriptor(
            itemID: itemID,
            mediaSourceID: mediaSourceID,
            provider: .plex,
            originalSource: originalSource,
            referencePlaybackSource: .authenticatedHTTP(referenceLocator),
            durationSeconds: durationSeconds,
            byteRangeSupported: true,
            sourceMetadata: metadata
        )
    }

    private func originalPartSource(
        itemID: String,
        mediaSourceID: String?,
        client: PlexClient,
        part: PlexPart,
        container: String?,
        forDownload: Bool
    ) -> PlaybackSource? {
        guard let key = part.key,
              let originalURL = forDownload
                ? client.downloadURL(forPartKey: key) : client.streamURL(forPartKey: key),
              let locator = try? authenticatedPlaybackLocator(
                  itemID: itemID,
                  mediaSourceID: mediaSourceID,
                  url: originalURL,
                  deliveryMode: .directFile,
                  purpose: forDownload ? .originalFile : .mediaStream,
                  playSessionID: nil,
                  formatHint: container
              ) else {
            return nil
        }
        return .authenticatedHTTP(locator)
    }

    func authenticatedPlaybackLocator(
        itemID: String,
        mediaSourceID: String?,
        url: URL,
        deliveryMode: AuthenticatedHTTPDeliveryMode,
        purpose: AuthenticatedHTTPResourcePurpose,
        playSessionID: String?,
        formatHint: String?
    ) throws -> AuthenticatedHTTPPlaybackLocator {
        guard var components = URLComponents(
            url: url,
            resolvingAgainstBaseURL: false
        ), let base = MediaProviderURLIdentity.matchingBaseURL(
            for: url, among: client.knownBaseURLs + [session.server.baseURL]),
           let relative = MediaProviderURLIdentity.relativeEncodedResourcePath(of: url, under: base) else {
            throw AppError.invalidResponse
        }
        components.percentEncodedPath = relative
        return try authenticatedPlaybackLocator(
            itemID: itemID,
            mediaSourceID: mediaSourceID,
            deliveryMode: deliveryMode,
            purpose: purpose,
            playSessionID: playSessionID,
            formatHint: formatHint,
            pathBase: .configuredBaseURL,
            components: components
        )
    }

    private func authenticatedPlaybackLocator(
        itemID: String,
        mediaSourceID: String?,
        serverPath: String,
        deliveryMode: AuthenticatedHTTPDeliveryMode,
        purpose: AuthenticatedHTTPResourcePurpose,
        playSessionID: String?,
        formatHint: String?
    ) throws -> AuthenticatedHTTPPlaybackLocator {
        guard let components = URLComponents(string: serverPath),
              components.scheme == nil,
              components.host == nil,
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              !components.percentEncodedPath.isEmpty else {
            throw AppError.invalidResponse
        }
        return try authenticatedPlaybackLocator(
            itemID: itemID,
            mediaSourceID: mediaSourceID,
            deliveryMode: deliveryMode,
            purpose: purpose,
            playSessionID: playSessionID,
            formatHint: formatHint,
            pathBase: .configuredBaseURL,
            components: components
        )
    }

    private func authenticatedPlaybackLocator(
        itemID: String,
        mediaSourceID: String?,
        deliveryMode: AuthenticatedHTTPDeliveryMode,
        purpose: AuthenticatedHTTPResourcePurpose,
        playSessionID: String?,
        formatHint: String?,
        pathBase: AuthenticatedHTTPResource.PathBase,
        components: URLComponents
    ) throws -> AuthenticatedHTTPPlaybackLocator {
        var queryItems: [AuthenticatedHTTPQueryItem] = []
        for item in components.queryItems ?? [] {
            let normalized = item.name.lowercased()
            if normalized.contains("token")
                || normalized == "session"
                || normalized == "x-plex-session-identifier" {
                continue
            }
            queryItems.append(
                try AuthenticatedHTTPQueryItem(name: item.name, value: item.value)
            )
        }
        let path: String
        switch pathBase {
        case .configuredBaseURL:
            path = String(
                components.percentEncodedPath.drop(while: { $0 == "/" })
            )
        case .serverRoot:
            path = components.percentEncodedPath
        }
        let resource = try AuthenticatedHTTPResource(
            pathBase: pathBase,
            path: path,
            queryItems: queryItems
        )
        return try AuthenticatedHTTPPlaybackLocator(
            provider: .plex,
            accountID: accountID,
            credentialRevision: credentialRevision,
            itemID: itemID,
            mediaSourceID: mediaSourceID,
            deliveryMode: deliveryMode,
            formatHint: MediaFormatHint(container: formatHint),
            purpose: purpose,
            resource: resource,
            playSessionID: playSessionID
        )
    }

    private func recordExtraPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {
        guard let extraWatchState, await extraWatchState.isKnownExtra(progress.itemID) else { return }
        if event == .start, progress.positionSeconds == 0 {
            try await extraWatchState.setResume(0, itemID: progress.itemID, capturedAt: Date()) {
                map(metadata: try await client.metadata(ratingKey: progress.itemID))
            }
        }
        if event == .progress || event == .pause || event == .stop {
            let capturedAt = Date()
            if event == .stop, let duration = progress.durationSeconds, duration.isFinite, duration > 0,
               progress.positionSeconds / duration >= 0.9 {
                try await extraWatchState.setPlayed(true, itemID: progress.itemID, capturedAt: capturedAt) {
                    map(metadata: try await client.metadata(ratingKey: progress.itemID))
                }
            } else if progress.positionSeconds > 1 {
                try await extraWatchState.setResume(
                    progress.positionSeconds, itemID: progress.itemID, capturedAt: capturedAt,
                    duration: progress.durationSeconds
                ) {
                    map(metadata: try await client.metadata(ratingKey: progress.itemID))
                }
            }
        }
    }

    public func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {
        var localStateFailure: Error?
        do {
            try await recordExtraPlayback(progress, event: event)
        } catch {
            localStateFailure = error
            PlozzLog.playback.error("Plex extra watch state could not be recorded; still reporting the playback lifecycle.")
        }
        let state: String
        switch event {
        case .pause: state = "paused"
        case .stop: state = "stopped"
        default: state = "playing"
        }
        let timeMS = PlexTime.milliseconds(fromSeconds: progress.positionSeconds)
        let durationMS = progress.durationSeconds.flatMap { seconds -> Int? in
            guard seconds.isFinite, seconds > 0,
                  let milliseconds = Int(exactly: (seconds * 1_000).rounded()),
                  milliseconds > 0 else { return nil }
            return milliseconds
        }
        let detail = "state=\(state) time=\(timeMS)ms duration=\(durationMS.map(String.init) ?? "unknown")"
        do {
            try await client.reportTimeline(
                ratingKey: progress.itemID,
                playSessionID: progress.playSessionID,
                state: state,
                timeMs: timeMS,
                durationMs: durationMS
            )
            ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.writeLine(
                provider: "plex",
                endpoint: "/:/timeline",
                itemID: progress.itemID,
                detail: detail,
                ok: true
            ))
        } catch {
            ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.writeLine(
                provider: "plex",
                endpoint: "/:/timeline",
                itemID: progress.itemID,
                detail: detail,
                ok: false,
                error: String(describing: error)
            ))
            throw error
        }
        if let localStateFailure { throw localStateFailure }
    }

    public func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? {
        let segment: String
        switch kind {
        case .primary, .thumb: segment = "thumb"
        case .backdrop: segment = "art"
        case .logo: return nil
        }
        return client.imageURL(
            path: "/library/metadata/\(itemID)/\(segment)",
            maxWidth: maxWidth
        )
    }

    public func reauthenticatedImageURL(
        _ persistedURL: URL,
        maxWidth: Int?
    ) -> URL? {
        guard let components = URLComponents(
            url: persistedURL,
            resolvingAgainstBaseURL: false
        ), let resource = persistedArtworkResource(for: persistedURL)
        else { return nil }

        let storedWidth = components.queryItems?
            .first { $0.name.lowercased() == "width" }?
            .value.flatMap(Int.init)
        let width = maxWidth ?? storedWidth

        if resource.path.hasPrefix("/photo/:/transcode"),
           let nested = components.queryItems?
               .first(where: { $0.name.lowercased() == "url" })?
               .value,
           let nestedComponents = URLComponents(string: nested),
           let nestedPath = localArtworkPath(
               from: nestedComponents,
               sourceBaseURL: resource.baseURL
           ) {
            return client.imageURL(
               path: nestedPath,
                maxWidth: width
            )
        }

        if isLocalArtworkPath(resource.path) {
            return client.imageURL(
               path: resource.path,
               maxWidth: width
            )
        }
        return nil
    }

    public func ownsPersistedImageURL(_ persistedURL: URL) -> Bool {
        guard let resource = persistedArtworkResource(for: persistedURL)
        else { return false }
        guard resource.path.hasPrefix("/photo/:/transcode") else {
            return true
        }
        guard let components = URLComponents(
            url: persistedURL,
            resolvingAgainstBaseURL: false
        ), let nested = components.queryItems?
            .first(where: { $0.name.lowercased() == "url" })?
            .value,
           let nestedComponents = URLComponents(string: nested)
        else { return false }
        return localArtworkPath(
            from: nestedComponents,
            sourceBaseURL: resource.baseURL
        ) != nil
    }

    public func reauthenticatedDiscoverImageURL(
        _ persistedURL: URL,
        discoverToken: String?
    ) -> URL? {
        client.withDiscoverToken(discoverToken)
            .reauthenticatedDiscoverImageURL(persistedURL)
    }

    private func localArtworkPath(
        from components: URLComponents,
        sourceBaseURL: URL
    ) -> String? {
        let path: String?
        if components.scheme != nil || components.host != nil {
            path = components.url.flatMap { nestedURL in
                firstKnownArtworkResource { baseURL in
                    guard let path = MediaProviderURLIdentity.relativeResourcePath(
                        of: nestedURL,
                        under: baseURL
                    ), isLocalArtworkPath(path) else { return nil }
                    return path
                }
            }
        } else {
            var candidate = components.path
            if !isLocalArtworkPath(candidate) {
               var basePath = sourceBaseURL.path
               while basePath.count > 1, basePath.hasSuffix("/") {
                   basePath.removeLast()
               }
               if basePath != "/", !basePath.isEmpty,
                  candidate == basePath
                   || candidate.hasPrefix(basePath + "/") {
                   candidate = String(candidate.dropFirst(basePath.count))
               }
            }
            path = candidate
        }
        guard let path, isLocalArtworkPath(path) else { return nil }
        return path
    }

    private struct PersistedArtworkResource {
        let path: String
        let baseURL: URL
    }

    private func firstKnownArtworkResource<Resource>(
        _ resolve: (URL) -> Resource?
    ) -> Resource? {
        for baseURL in client.knownBaseURLs {
            if let resource = resolve(baseURL) { return resource }
        }
        let remaining = (UserDefaults.standard.stringArray(
                forKey: artworkOriginHistoryKey
            ) ?? []).compactMap(URL.init(string:))
            + [client.baseURL]
            + (session.server.connectionURLs ?? [])
            + [session.server.baseURL]
        for baseURL in remaining {
            if let resource = resolve(baseURL) { return resource }
        }
        return nil
    }

    private func persistedArtworkResource(
        for url: URL
    ) -> PersistedArtworkResource? {
        firstKnownArtworkResource { baseURL in
            guard let path =
                    MediaProviderURLIdentity.relativeResourcePath(
                        of: url,
                        under: baseURL
                    ),
                  path.hasPrefix("/photo/:/transcode")
                    || isLocalArtworkPath(path)
            else { return nil }
            return PersistedArtworkResource(
                path: path,
                baseURL: baseURL
            )
        }
    }

    private func isLocalArtworkPath(_ path: String) -> Bool {
        MediaProviderURLIdentity.isPlexArtworkResourcePath(path)
    }

    // MARK: Remote subtitles

    public func remoteSubtitleSearch(itemID: String, language: String, preference: SubtitleSearchPreference) async throws -> [RemoteSubtitle] {
        func search(title: String? = nil) async throws -> [PlexSubtitleSearchStream] {  // l10n:content — Plex series title used as a subtitle search query
            try await client.remoteSubtitleSearch(
                ratingKey: itemID, language: language,
                hearingImpaired: preference.hearingImpaired.plexParameterValue,
                forced: preference.forced.plexParameterValue, title: title
            )
        }
        let item = try await client.metadata(ratingKey: itemID)
        let rows = try await search()
        guard let episode = PlexSubtitleEpisode(item) else { return rows.map(map(remoteSubtitle:)) }

        let candidates = rows.map { ($0, episode.match($0.title)) }
        if !rows.isEmpty, !candidates.contains(where: { $0.1 == .conflict }) {
            return rows.map(map(remoteSubtitle:))
        }
        let confirmed = candidates.filter { $0.1 == .confirmed }
        if !confirmed.isEmpty { return confirmed.map { map(remoteSubtitle: $0.0) } }
        try Task.checkCancellation()
        return try await search(title: episode.series).filter { episode.match($0.title) == .confirmed }
            .map(map(remoteSubtitle:))
    }

    public func downloadRemoteSubtitle(itemID: String, subtitleID: String) async throws {
        try await client.downloadRemoteSubtitle(ratingKey: itemID, key: subtitleID)
    }

    public func subtitleTracks(forItemID itemID: String) async throws -> [MediaTrack] {
        try await subtitleTracks(context: .init(itemID: itemID))
    }

    public func subtitleTracks(context: RemoteSubtitleContext) async throws -> [MediaTrack] {
        let detail = try await client.metadata(ratingKey: context.itemID, checkFiles: true)
        let media: PlexMedia?
        if let sourceID = context.mediaSourceID {
            guard let selected = detail.Media?.first(where: { $0.id.map(String.init) == sourceID }),
                  !selected.isUnavailable else {
                throw AppError.notFound
            }
            media = selected
        } else {
            media = detail.Media?.first { !$0.isUnavailable && $0.Part?.first != nil }
        }
        let streams = media?.Part?.first?.Stream ?? []
        return try streams.filter { $0.streamType == 3 }.map {
            try map(
                stream: $0,
                itemID: context.itemID,
                mediaSourceID: media?.id.map(String.init)
            )
        }
    }

    // MARK: - Mapping

    static func episodeOrdering(_ value: String?) -> EpisodeOrdering? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        switch value {
        case "tvdbAiring": return .aired
        case "tvdbDvd": return .dvd
        case "tvdbAbsolute": return .absolute
        case "tmdbAiring": return .tmdb
        default: return .unknown
        }
    }

    func map(metadata dto: PlexMetadata) -> MediaItem {
        map(metadata: dto, libraryID: nil)
    }

    func specialCounts(for records: [PlexMetadata]) async throws -> [String: SeriesEpisodeCounts] {
        guard SeriesSpecialsIndex.shouldLoad, trackerWatchHistory?.enabled != true else { return [:] }
        let series = Set(records.compactMap { dto -> String? in
            guard dto.type == "show", let id = dto.ratingKey, PlexMetadata.isLibraryKey(id),
                  let total = dto.leafCount, total > 1,
                  let watched = dto.viewedLeafCount, watched >= 0, watched < total else { return nil }
            return id
        })
        guard !series.isEmpty else { return [:] }
        return try await specials.counts(for: series, page: { start, limit in
            try await client.specialSeasons(start: start, limit: limit)
        }, read: { ids in
            try await client.metadata(ratingKeys: ids).compactMap { dto in
                guard dto.type == "season", dto.index == 0, let id = dto.ratingKey, let parent = dto.parentRatingKey,
                      let counts = SeriesEpisodeCounts(total: dto.leafCount, watched: dto.viewedLeafCount) else { return nil }
                return (.init(id: id, seriesID: parent), counts)
            }
        })
    }

    func mapCards(_ records: [PlexMetadata], libraryID: String? = nil) async throws -> [MediaItem] {
        let counts = try await specialCounts(for: records)
        return records.map { map(metadata: $0, libraryID: libraryID, specials: counts) }
    }

    func map(metadata dto: PlexMetadata, libraryID: String?, specials: [String: SeriesEpisodeCounts] = [:]) -> MediaItem {
        let kind = Self.kind(forItemType: dto.type)
        let sectionID = dto.librarySectionID.map(String.init) ?? libraryID
        let personalVideo = isPersonalVideo(dto, kind: kind, sectionID: sectionID)
        let isEpisode = kind == .episode
        let parentTitle = isEpisode ? (dto.grandparentTitle ?? dto.parentTitle) : dto.parentTitle
        let posterPath = Self.posterPath(for: dto, kind: kind, personalVideo: personalVideo)
        let viewCount = dto.viewCount ?? 0
        let viewedLeafCount = dto.viewedLeafCount ?? 0
        let leafCount = dto.leafCount ?? 0
        let unwatchedEpisodeCount: Int? = {
            guard kind == .series || kind == .season,
                  let total = dto.leafCount, let watched = dto.viewedLeafCount,
                  total >= 0, watched >= 0, watched <= total else { return nil }
            return total - watched
        }()
        // Plex increments `viewCount` on episodes, not seasons or series. Container
        // progress comes from watched leaf counts.
        let isContainer = kind == .series || kind == .season
        let completedContainer = isContainer && leafCount > 0 && viewedLeafCount >= leafCount
        let hasBeenPlayed = viewCount > 0 || (isContainer && viewedLeafCount > 0)

        let runtime = PlexTime.seconds(fromMilliseconds: dto.duration)
        let resume = PlexTime.seconds(fromMilliseconds: dto.viewOffset)
        let percentage: Double?
        if isContainer, leafCount > 0, viewedLeafCount > 0 {
            percentage = min(1, max(0, Double(viewedLeafCount) / Double(leafCount)))
        } else if let runtime, runtime > 0, let resume {
            percentage = min(1, max(0, resume / runtime))
        } else if viewCount > 0 {
            percentage = 1
        } else {
            percentage = nil
        }

        let item = MediaItem(
            id: dto.ratingKey ?? "",
            title: dto.title ?? "Untitled",
            originalTitle: dto.originalTitle,
            kind: kind,
            isTrailer: Self.extraKind(for: dto) == .trailer,
            isExtra: dto.type == "clip" && (dto.extraType != nil || dto.subtype != nil),
            isPersonalVideo: personalVideo,
            overview: dto.summary,
            parentTitle: parentTitle,
            seasonNumber: isEpisode ? dto.parentIndex : (kind == .season ? dto.index : nil),
            episodeNumber: isEpisode ? dto.index : nil,
            episodeOrdering: Self.episodeOrdering(
                dto.Preferences?.Setting?.first(where: { $0.id == "episodeOrdering" })?.episodeOrdering
            ),
            productionYear: dto.year,
            releaseDate: Self.releaseDate(from: dto.originallyAvailableAt),
            officialRating: dto.contentRating,
            familyGuidance: (kind == .movie || kind == .series)
                ? dto.CommonSenseMedia?.first?.summary : nil,
            genres: dto.Genre?.compactMap(\.tag) ?? [],
            people: people(from: dto),
            studios: dto.studio.flatMap { $0.isEmpty ? nil : [$0] } ?? [],
            tags: dto.Tag?.compactMap(\.tag).filter { !$0.isEmpty } ?? [],
            taglines: dto.tagline.flatMap { $0.isEmpty ? nil : [$0] } ?? [],
            seriesID: isEpisode ? dto.grandparentRatingKey : (kind == .season ? dto.parentRatingKey : nil),
            seasonID: isEpisode ? dto.parentRatingKey : nil,
            runtime: runtime,
            resumePosition: resume,
            playedPercentage: percentage,
            unwatchedEpisodeCount: unwatchedEpisodeCount,
            isPlayed: completedContainer || (viewCount > 0 && (resume ?? 0) == 0),
            hasBeenPlayed: hasBeenPlayed,
            posterURL: client.imageURL(path: posterPath, maxWidth: 500),
            seriesPosterURL: isEpisode ? client.imageURL(path: dto.grandparentThumb, maxWidth: 500) : nil,
            backdropURL: client.imageURL(path: dto.art, maxWidth: 1280),
            heroBackdropURL: client.imageURL(path: dto.art, maxWidth: 3840),
            // On Plex episodes, `art` is the show backdrop. The episode’s `thumb` can
            // reveal spoilers.
            fallbackArtworkURL: isEpisode ? client.imageURL(path: dto.art, maxWidth: 1280) : nil,
            logoURL: logoURL(from: dto),
            ratings: Self.ratings(from: dto),
            providerIDs: Self.providerIDs(from: dto),
            artworkSelections: heroArtworkSelections(from: dto),
            mediaInfo: Self.sourceMetadata(from: dto),
            libraryID: sectionID,
            edition: dto.editionTitle,
            versions: Self.versions(from: dto.Media, edition: dto.editionTitle),
            isFavorite: false,
            lastPlayedAt: dto.lastViewedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            librarySortValues: LibrarySortValues(
                sortName: dto.titleSort,
                dateAdded: dto.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                audienceRating: dto.audienceRating.map { $0 * 10 },
                criticRating: dto.rating.map { $0 * 10 },
                userRating: dto.userRating.map { $0 * 10 },
                playCount: dto.viewCount ?? 0,
                watched: isContainer ? completedContainer : viewCount > 0
            )
        )
        if kind == .series, let special = specials[item.id],
           let all = SeriesEpisodeCounts(total: dto.leafCount, remaining: unwatchedEpisodeCount),
           let regular = all.excluding(special) {
            return projectingWatchHistory(regular.applying(to: item))
        }
        return projectingWatchHistory(item)
    }

    private func isPersonalVideo(_ dto: PlexMetadata, kind: MediaItemKind, sectionID: String?) -> Bool {
        guard kind == .movie || kind == .video, dto.extraType == nil, dto.subtype == nil else { return false }
        let guid = dto.guid?.lowercased() ?? ""
        if let scheme = guid.range(of: "://"), PlexDirectory.isPersonalAgent(String(guid[..<scheme.lowerBound])) {
            return true
        }
        if let personal = client.isPersonalVideoSection(sectionID) { return personal }
        guard dto.Guid?.isEmpty != false else { return false }
        return kind == .video && (guid.isEmpty || guid.hasPrefix("local://"))
    }

    private static func posterPath(for dto: PlexMetadata, kind: MediaItemKind, personalVideo: Bool = false) -> String? {
        if kind == .playlist, let composite = dto.composite, !composite.isEmpty { return composite }
        if let thumb = dto.thumb, !thumb.isEmpty { return thumb }
        let imageTypes = personalVideo ? ["snapshot", "coverposter"] : [kind == .episode ? "snapshot" : "coverposter"]
        for imageType in imageTypes {
            if let path = dto.Image?.first(where: {
                $0.type?.lowercased() == imageType && $0.url?.isEmpty == false
            })?.url { return path }
        }
        return kind == .episode ? dto.grandparentThumb : nil
    }

    private func mapDiscover(metadata dto: PlexMetadata, client: PlexClient) -> MediaItem {
        var item = map(metadata: dto)
        let isEpisode = item.kind == .episode
        let posterPath = Self.posterPath(for: dto, kind: item.kind)
        item.posterURL = client.discoverImageURL(path: posterPath)
        item.seriesPosterURL = isEpisode
            ? client.discoverImageURL(path: dto.grandparentThumb)
            : nil
        item.backdropURL = client.discoverImageURL(path: dto.art)
        item.heroBackdropURL = item.backdropURL
        item.fallbackArtworkURL = isEpisode
            ? client.discoverImageURL(path: dto.art)
            : nil
        item.logoURL = logoURL(from: dto) {
            client.discoverImageURL(path: $0)
        }
        item.artworkSelections = heroArtworkSelections(from: dto) {
            client.discoverImageURL(path: $0)
        }
        return item
    }

    /// Plex’s photo transcoder flattens transparency, so fetch clearLogo images directly.
    private func logoURL(
        from dto: PlexMetadata,
        relativeURL: ((String) -> URL?)? = nil
    ) -> URL? {
        guard let entry = dto.Image?.first(where: {
            $0.type?.lowercased() == "clearlogo"
        }), let path = entry.url, !path.isEmpty else { return nil }
        if path.hasPrefix("http://") || path.hasPrefix("https://") {
            return URL(string: path)
        }
        if let relativeURL { return relativeURL(path) }
        return client.imageURL(path: path, maxWidth: nil)
    }

    private func heroArtworkSelections(
        from dto: PlexMetadata,
        relativeURL: ((String) -> URL?)? = nil
    ) -> [ArtworkSelection] {
        let squareReferences = (dto.Image ?? [])
            .filter { $0.type?.lowercased() == "backgroundsquare" }
            .compactMap { backgroundURL($0, relativeURL: relativeURL) }
            .map(ArtworkReference.remote)
        let squareSelections: [ArtworkSelection] = squareReferences.isEmpty
            ? [] : [.init(placement: .squareHero, references: squareReferences)]
        var candidates: [HeroArtworkCandidate] = []
        if let art = artworkURL(
            dto.art,
            maxWidth: 3840,
            relativeURL: relativeURL
        ) {
            candidates.append(
                HeroArtworkCandidate(reference: .remote(art), origin: .server, text: .unknown, score: 0)
            )
        }
        for (index, entry) in (dto.Image ?? []).enumerated()
        where entry.type?.lowercased() == "background" {
            guard let url = backgroundURL(
                entry,
                relativeURL: relativeURL
            ) else { continue }
            candidates.append(
                HeroArtworkCandidate(
                    reference: .remote(url),
                    origin: .server,
                    text: .unknown,
                    score: -Double(index + 1)
                )
            )
        }
        guard candidates.count >= 2 else {
            HeroArtDiagnostics.emitOnce(stage: "plex-pool", key: dto.ratingKey ?? "?") {
                "plex pool=\(candidates.count) art=\(dto.art != nil) "
                + "images=\((dto.Image ?? []).count) "
                + "types=[\((dto.Image ?? []).compactMap(\.type).joined(separator: ","))] "
                + "title=\(dto.title ?? "?") — NO SELECTION"
            }
            return squareSelections
        }
        HeroArtDiagnostics.emitOnce(stage: "plex-pool", key: dto.ratingKey ?? "?") {
            "plex pool=\(candidates.count) art=\(dto.art != nil) "
            + "images=\((dto.Image ?? []).count) title=\(dto.title ?? "?")"
        }
        return HeroArtworkPlanner.selections(for: candidates) + squareSelections
    }

    private func backgroundURL(
        _ entry: PlexImage,
        relativeURL: ((String) -> URL?)? = nil
    ) -> URL? {
        guard let path = entry.url, !path.isEmpty else { return nil }
        if path.hasPrefix("http://") || path.hasPrefix("https://") {
            return URL(string: path)
        }
        return artworkURL(
            path,
            maxWidth: 3840,
            relativeURL: relativeURL
        )
    }

    private func artworkURL(
        _ path: String?,
        maxWidth: Int,
        relativeURL: ((String) -> URL?)?
    ) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("http://") || path.hasPrefix("https://") {
            return URL(string: path)
        }
        if let relativeURL { return relativeURL(path) }
        return client.imageURL(path: path, maxWidth: maxWidth)
    }

    func people(from dto: PlexMetadata) -> [MediaPerson] {
        func mapped(_ entries: [PlexRole]?, kind: String) -> [MediaPerson] {
            (entries ?? []).compactMap { entry in
                guard let name = entry.tag, !name.isEmpty else { return nil }
                let identity = entry.id.map(String.init) ?? name
                return MediaPerson(
                    id: "\(kind.lowercased()):\(identity)",
                    name: name,
                    role: entry.role.flatMap { $0.isEmpty ? nil : $0 },
                    kind: kind,
                    imageURL: personImageURL(entry.thumb),
                    externalID: entry.tagKey
                )
            }
        }
        return mapped(dto.Role, kind: "Actor")
            + mapped(dto.Director, kind: "Director")
            + mapped(dto.Writer, kind: "Writer")
    }

    private func personImageURL(_ thumb: String?) -> URL? {
        guard let thumb, !thumb.isEmpty else { return nil }
        if thumb.hasPrefix("http://") || thumb.hasPrefix("https://") {
            return URL(string: thumb)
        }
        return client.imageURL(path: thumb, maxWidth: 300)
    }

    static func versions(from media: [PlexMedia]?, edition: String? = nil) -> [MediaVersion] {
        guard let media, media.count > 1 else { return [] }
        let firstAvailable = media.firstIndex { !$0.isUnavailable }
        return media.enumerated().compactMap { index, m in
            guard !m.isUnavailable else { return nil }
            let metadata = Self.sourceMetadata(from: m)
            return MediaVersion(
                id: m.id.map(String.init) ?? "\(index)",
                name: Self.releaseName(from: m),
                fileName: Self.fileName(from: m),
                edition: edition,
                width: m.width,
                height: m.height,
                bitrate: Self.bitrateBitsPerSecond(from: m),
                sizeBytes: fileSizeBytes(from: m),
                duration: m.duration.map { TimeInterval($0) / 1_000 },
                isDefault: index == firstAvailable,
                videoCodec: m.videoCodec,
                videoRange: metadata?.video?.videoRangeType ?? metadata?.video?.videoRange,
                audioCodec: m.audioCodec,
                audioChannels: m.audioChannels,
                audioProfile: metadata?.audio?.profile,
                container: m.container,
                sourceMetadata: metadata
            )
        }
    }

    private static func fileSizeBytes(from media: PlexMedia) -> Int64? {
        guard let parts = media.Part, !parts.isEmpty else { return nil }
        var total: Int64 = 0
        for part in parts {
            guard let size = part.size, size > 0 else { return nil }
            let result = total.addingReportingOverflow(size)
            guard !result.overflow else { return nil }
            total = result.partialValue
        }
        return total
    }

    private static func bitrateBitsPerSecond(from media: PlexMedia) -> Int? {
        guard let bitrate = media.bitrate, bitrate > 0 else { return nil }
        let result = bitrate.multipliedReportingOverflow(by: 1_000)
        return result.overflow ? nil : result.partialValue
    }

    static func releaseName(from media: PlexMedia) -> String? {
        guard let base = fileName(from: media) else { return nil }
        let name = (base as NSString).deletingPathExtension
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func fileName(from media: PlexMedia) -> String? {
        MediaSourceDisplayName.fileName(from: media.Part?.first?.file)
    }

    static func providerIDs(from dto: PlexMetadata) -> [String: String] {
        var ids: [String: String] = [:]
        for guid in dto.Guid ?? [] {
            guard let raw = guid.id?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let schemeRange = raw.range(of: "://")
            else { continue }
            let scheme = raw[..<schemeRange.lowerBound].lowercased()
            let value = String(raw[schemeRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            switch scheme {
            case "imdb":
                if ids["Imdb"] == nil { ids["Imdb"] = value }
            case "tmdb", "themoviedb":
                if ids["Tmdb"] == nil { ids["Tmdb"] = value }
            case "tvdb", "thetvdb":
                if ids["Tvdb"] == nil { ids["Tvdb"] = value }
            case "tvmaze":
                if ids["Tvmaze"] == nil { ids["Tvmaze"] = value }
            case "anidb":
                if ids["AniDB"] == nil { ids["AniDB"] = value }
            case "anilist":
                if ids["AniList"] == nil { ids["AniList"] = value }
            case "myanimelist", "mal":
                if ids["Mal"] == nil { ids["Mal"] = value }
            case "mbid":
                if ids["MusicBrainzRelease"] == nil { ids["MusicBrainzRelease"] = value }
            default:
                continue
            }
        }
        if let guid = dto.guid?.trimmingCharacters(in: .whitespacesAndNewlines), !guid.isEmpty,
           dto.type != "clip" || !guid.lowercased().hasPrefix("https://") {
            ids["PlexGuid"] = guid
        }
        return ids
    }

    static func sourceMetadata(from dto: PlexMetadata) -> MediaSourceMetadata? {
        guard let media = bestMedia(from: dto.Media) else { return nil }
        return sourceMetadata(from: media)
    }

    static func sourceMetadata(from media: PlexMedia) -> MediaSourceMetadata? {
        let part = media.Part?.first
        let streams = part?.Stream ?? []
        if !streams.isEmpty {
            return sourceMetadata(
                container: part?.container ?? media.container,
                streams: streams,
                mediaAudioProfile: media.audioProfile,
                mediaVideoDisplayTitle: media.videoStreamDisplayTitle,
                mediaAspectRatio: media.aspectRatio?.value,
                fileSizeBytes: fileSizeBytes(from: media),
                fileName: Self.fileName(from: media)
            )
        }
        return mediaLevelMetadata(from: media)
    }

    static func bestMedia(from medias: [PlexMedia]?) -> PlexMedia? {
        guard let medias, !medias.isEmpty else { return nil }
        return medias.lazy.filter { !$0.isUnavailable }.max(by: { mediaQualityRank($0) < mediaQualityRank($1) })
    }

    private static func mediaQualityRank(_ m: PlexMedia) -> (Int, Int) {
        let lines: Int
        switch (m.videoResolution ?? "").lowercased() {
        case "8k": lines = 4320
        case "4k": lines = 2160
        case "1080": lines = 1080
        case "720": lines = 720
        case "480", "576", "sd": lines = 480
        default:
            let widthLines = Int((Double(m.width ?? 0) * 9.0 / 16.0).rounded())
            lines = max(m.height ?? 0, widthLines)
        }
        let hdr = mediaSignalsHDR(m) ? 1 : 0
        return (lines, hdr)
    }

    private static func mediaSignalsHDR(_ m: PlexMedia) -> Bool {
        let title = (m.videoStreamDisplayTitle ?? "").lowercased()
        if title.contains("dovi") || title.contains("dolby vision")
            || title.contains("hdr") || title.contains("hlg") {
            return true
        }
        let videoStreams = (m.Part?.first?.Stream ?? []).filter { $0.streamType == 1 }
        return videoStreams.contains { v in
            v.DOVIPresent == true
                || (v.colorTrc?.lowercased().contains("smpte2084") ?? false)
                || (v.colorTrc?.lowercased().contains("arib-std-b67") ?? false)
                || (v.colorTrc?.lowercased().contains("smpte2094") ?? false)
        }
    }

    private static func isInterlacedVideo(_ stream: PlexStream) -> Bool? {
        guard let scanType = stream.scanType?.lowercased(), !scanType.isEmpty else { return nil }
        if scanType.contains("interlac") { return true }
        if scanType.contains("progress") { return false }
        return nil
    }

    static func mediaLevelMetadata(from media: PlexMedia) -> MediaSourceMetadata? {
        let lines: Int?
        switch (media.videoResolution ?? "").lowercased() {
        case "8k": lines = 4320
        case "4k": lines = 2160
        case "1080": lines = 1080
        case "720": lines = 720
        case "480", "576", "sd": lines = 480
        default: lines = media.height
        }
        let rangeType = dynamicRangeType(
            colorTransfer: nil,
            doviPresent: nil,
            doviProfile: nil,
            doviLevel: nil,
            doviBLPresent: nil,
            doviBLCompatID: nil,
            displayTitles: [media.videoStreamDisplayTitle, media.videoProfile]
        )
        let video: MediaSourceMetadata.VideoStream?
        if media.width != nil || lines != nil || media.videoCodec != nil || media.aspectRatio?.value != nil {
            video = MediaSourceMetadata.VideoStream(
                codec: media.videoCodec,
                profile: media.videoProfile,
                width: media.width,
                height: media.height ?? lines,
                displayAspectRatio: media.aspectRatio?.value,
                videoRange: videoRangeToken(for: rangeType),
                videoRangeType: rangeType
            )
        } else {
            video = nil
        }
        let audio: MediaSourceMetadata.AudioStream?
        if media.audioCodec != nil || media.audioChannels != nil || media.audioProfile != nil {
            audio = MediaSourceMetadata.AudioStream(
                codec: media.audioCodec,
                profile: MediaSourceMetadata.audioProfile(
                    nil, displayTitles: [media.audioProfile]
                ),
                channels: media.audioChannels
            )
        } else {
            audio = nil
        }
        let metadata = MediaSourceMetadata(
            container: media.container,
            fileSizeBytes: fileSizeBytes(from: media),
            fileName: Self.fileName(from: media),
            video: video,
            audio: audio
        )
        return metadata.isEmpty ? nil : metadata
    }

    static func ratings(from dto: PlexMetadata) -> [ExternalRating] {
        if let entries = dto.Rating, !entries.isEmpty {
            let parsed = entries.compactMap(rating(fromArrayEntry:))
            if !parsed.isEmpty {
                var bySource: [RatingSource: ExternalRating] = [:]
                for rating in parsed where bySource[rating.source] == nil {
                    bySource[rating.source] = rating
                }
                return bySource.values.sorted { $0.source.sortRank < $1.source.sortRank }
            }
        }
        return scalarRatings(from: dto)
    }

    private static func rating(fromArrayEntry entry: PlexRating) -> ExternalRating? {
        guard let value = entry.value else { return nil }
        let image = (entry.image ?? "").lowercased()
        let type = (entry.type ?? "").lowercased()

        if image.contains("rottentomatoes") {
            let isAudience = type == "audience"
                || image.contains("upright") || image.contains("spilled")
            let source: RatingSource = isAudience ? .rottenTomatoesAudience : .rottenTomatoes
            let verdict: RatingVerdict?
            if image.contains("rating.ripe") { verdict = .fresh }
            else if image.contains("rating.rotten") { verdict = .rotten }
            else if image.contains("rating.upright") { verdict = .positive }
            else if image.contains("rating.spilled") { verdict = .negative }
            else { verdict = nil }
            return ExternalRating(
                source: source,
                value: value * 10,
                scale: .percent,
                verdict: verdict
            )
        }
        if image.contains("imdb") {
            return ExternalRating(source: .imdb, value: value, scale: .outOfTen)
        }
        if image.contains("themoviedb") || image.contains("tmdb") {
            return ExternalRating(source: .tmdb, value: value, scale: .outOfTen)
        }
        switch type {
        case "audience": return ExternalRating(source: .community, value: value, scale: .outOfTen)
        case "critic": return ExternalRating(source: .critic, value: value, scale: .outOfTen)
        default: return nil
        }
    }

    static func scalarRatings(from dto: PlexMetadata) -> [ExternalRating] {
        var ratings: [ExternalRating] = []
        if let critic = dto.rating {
            let image = (dto.ratingImage ?? "").lowercased()
            if image.contains("rottentomatoes") {
                ratings.append(ExternalRating(
                    source: .rottenTomatoes,
                    value: critic * 10,
                    scale: .percent,
                    verdict: image.contains("rating.rotten")
                        ? .rotten
                        : (image.contains("rating.ripe") ? .fresh : nil)
                ))
            } else if image.contains("imdb") {
                ratings.append(ExternalRating(source: .imdb, value: critic, scale: .outOfTen))
            } else {
                ratings.append(ExternalRating(source: .critic, value: critic, scale: .outOfTen))
            }
        }
        if let audience = dto.audienceRating {
            let image = (dto.audienceRatingImage ?? "").lowercased()
            if image.contains("rottentomatoes") {
                ratings.append(ExternalRating(
                    source: .rottenTomatoesAudience,
                    value: audience * 10,
                    scale: .percent,
                    verdict: image.contains("rating.spilled")
                        ? .negative
                        : (image.contains("rating.upright") ? .positive : nil)
                ))
            } else if image.contains("imdb") {
                ratings.append(ExternalRating(source: .imdb, value: audience, scale: .outOfTen))
            } else {
                ratings.append(ExternalRating(source: .community, value: audience, scale: .outOfTen))
            }
        }
        return ratings
    }

    private func map(remoteSubtitle dto: PlexSubtitleSearchStream) -> RemoteSubtitle {
        RemoteSubtitle(
            id: dto.key ?? "",
            name: dto.title ?? dto.providerTitle ?? dto.languageCode ?? dto.language ?? "Subtitle",
            providerName: dto.providerTitle,
            language: dto.languageCode ?? dto.language,
            format: dto.format,
            communityRating: nil,
            downloadCount: dto.score,
            isForced: dto.forced ?? false,
            isHearingImpaired: dto.hearingImpaired ?? false
        )
    }

    func map(
        stream dto: PlexStream,
        itemID: String,
        mediaSourceID: String?
    ) throws -> MediaTrack {
        let isSubtitle = dto.streamType == 3
        let language = dto.languageTag ?? dto.languageCode ?? dto.language
        let title = dto.extendedDisplayTitle ?? dto.displayTitle ?? language ?? dto.codec ?? "Track"
        let deliverySource: SubtitleDeliverySource?
        if isSubtitle,
           isTextSubtitleCodec(dto.codec),
           let serverPath = dto.key {
            deliverySource = .authenticatedHTTP(
                try authenticatedPlaybackLocator(
                    itemID: itemID,
                    mediaSourceID: mediaSourceID,
                    serverPath: serverPath,
                    deliveryMode: .directFile,
                    purpose: .subtitle,
                    playSessionID: nil,
                    formatHint: dto.codec
                )
            )
        } else {
            deliverySource = nil
        }
        return MediaTrack(
            id: dto.index ?? dto.id ?? 0,
            kind: isSubtitle ? .subtitle : .audio,
            displayTitle: TrackLabeling.trackDisplayTitle(
                title, sourceTitles: [dto.title, dto.displayTitle]
            ),
            sourceTitle: dto.title,
            language: language,
            codec: dto.codec,
            profile: isSubtitle ? nil : MediaSourceMetadata.audioProfile(
                dto.profile, displayTitles: [dto.extendedDisplayTitle, dto.displayTitle, dto.title]
            ),
            isDefault: dto.default ?? dto.selected ?? false,
            isForced: dto.forced ?? false,
            channels: isSubtitle ? nil : dto.channels,
            isHearingImpaired: dto.hearingImpaired == true
                || TrackLabeling.isHearingImpaired(dto.title)
                || TrackLabeling.isHearingImpaired(dto.extendedDisplayTitle)
                || TrackLabeling.isHearingImpaired(dto.displayTitle),
            isCommentary: !isSubtitle && [dto.title, dto.displayTitle, dto.extendedDisplayTitle].contains {
                $0?.localizedCaseInsensitiveContains("commentary") == true
            },
            isVisualImpaired: !isSubtitle && dto.visualImpaired == true,
            deliverySource: deliverySource,
            isImageBasedSubtitle: isSubtitle && !isTextSubtitleCodec(dto.codec),
            isExternal: isSubtitle && dto.key != nil
        )
    }

    private func isTextSubtitleCodec(_ codec: String?) -> Bool {
        guard let codec = codec?.lowercased() else { return false }
        return ["srt", "subrip", "ass", "ssa", "webvtt", "vtt", "mov_text", "text", "ttml", "smi", "sami"].contains(codec)
    }

    static func releaseDate(from originallyAvailableAt: String?) -> Date? {
        MediaItem.calendarDayReleaseDate(from: originallyAvailableAt)
    }

    static func kind(forItemType type: String?) -> MediaItemKind {
        switch type {
        case "movie": return .movie
        case "show": return .series
        case "season": return .season
        case "episode": return .episode
        case "clip", "video": return .video
        case "collection": return .collection
        case "playlist": return .playlist
        default: return .unknown
        }
    }

    private static func isLocalExtra(_ dto: PlexMetadata) -> Bool {
        dto.isServerClip && dto.Media?.contains(where: { media in
            media.Part?.contains(where: { $0.file?.isEmpty == false }) == true
        }) == true
    }

    private static func extraKind(for dto: PlexMetadata) -> MediaExtraKind {
        if let subtype = dto.subtype {
            return MediaExtraKind(rawProviderValue: subtype)
        }
        switch dto.extraType {
        case 1: return .trailer
        case 2: return .deletedScene
        case 3: return .interview
        case 5: return .behindTheScenes
        case 6: return .scene
        case 10: return .featurette
        case 11: return .short
        default: return .unknown
        }
    }

    private static func ratingKey(fromPrimaryExtraKey key: String?) -> String? {
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty
        else { return nil }
        return key.split(separator: "/").last.map(String.init)
    }

    private static func kind(forSectionType type: String?) -> MediaItemKind {
        switch type {
        case "movie": return .movie
        case "show": return .series
        default: return .folder
        }
    }

    static func sectionType(forContainerKind kind: MediaItemKind) -> Int? {
        switch kind {
        case .movie: return 1
        case .series: return 2
        case .episode: return 4
        default: return nil
        }
    }
}

// MARK: - Watched state

extension PlexProvider: PlayedStateWriting {
    public func setPlayed(_ played: Bool, itemID: String) async throws {
        try await setPlayed(played, itemID: itemID, capturedAt: Date())
    }

    public func setPlayed(_ played: Bool, itemID: String, capturedAt: Date) async throws {
        let shouldWrite = try await extraWatchState?.setPlayed(played, itemID: itemID, capturedAt: capturedAt) {
            map(metadata: try await client.metadata(ratingKey: itemID))
        }
        guard shouldWrite != false else {
            PlozzLog.playback.debug("Ignoring stale Plex extra played write.")
            return
        }
        var endpoint = played ? "/library/metadata" : "/:/unscrobble"
        do {
            if played {
                let current = try await client.metadata(ratingKey: itemID)
                guard current.ratingKey == itemID else { throw AppError.invalidResponse }
                try Task.checkCancellation()
                if (current.type == "movie" || current.type == "episode"),
                   (current.viewCount ?? 0) > 0, (current.viewOffset ?? 0) == 0 {
                    ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.writeLine(
                        provider: "plex",
                        endpoint: endpoint,
                        itemID: itemID,
                        detail: "played=true alreadyComplete=true",
                        ok: true
                    ))
                    return
                }
            }
            endpoint = played ? "/:/scrobble" : "/:/unscrobble"
            try await client.setWatched(played, ratingKey: itemID)
            ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.writeLine(
                provider: "plex",
                endpoint: endpoint,
                itemID: itemID,
                detail: "played=\(played)",
                ok: true
            ))
        } catch {
            ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.writeLine(
                provider: "plex",
                endpoint: endpoint,
                itemID: itemID,
                detail: "played=\(played)",
                ok: false,
                error: String(describing: error)
            ))
            throw error
        }
    }
}

extension PlexProvider: ContinueWatchingRemovable {
    public func removeFromContinueWatching(itemID: String) async throws {
        do {
            try await client.removeFromContinueWatching(ratingKey: itemID)
            ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.writeLine(
                provider: "plex",
                endpoint: "/actions/removeFromContinueWatching",
                itemID: itemID,
                detail: "dismiss",
                ok: true
            ))
        } catch {
            ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.writeLine(
                provider: "plex",
                endpoint: "/actions/removeFromContinueWatching",
                itemID: itemID,
                detail: "dismiss",
                ok: false,
                error: String(describing: error)
            ))
            throw error
        }
    }
}

extension PlexProvider: CompleteWatchHistoryProviding {
    public func completeWatchHistory() async throws -> [MediaItem] {
        let rows = try await client.continueWatchingHub(limit: .max, requireCompleteHub: true)
        guard rows.allSatisfy({ $0.type?.isEmpty == false && $0.ratingKey?.isEmpty == false }) else { throw AppError.invalidResponse }
        return rows.map { ContinueWatchingPolicy.serverMember(map(metadata: $0)) }
    }
}

extension PlexProvider: ResumeStateWriting {
    /// A stopped timeline report ends live playback tracking. `/:/progress` updates the offset
    /// without ending the session but cannot backdate the write.
    public func setResumePosition(_ seconds: TimeInterval, itemID: String, capturedAt: Date = Date()) async throws {
        let shouldWrite = try await extraWatchState?.setResume(seconds, itemID: itemID, capturedAt: capturedAt) {
            map(metadata: try await client.metadata(ratingKey: itemID))
        }
        guard shouldWrite != false else {
            PlozzLog.playback.debug("Ignoring stale Plex extra resume write.")
            return
        }
        let timeMS = PlexTime.milliseconds(fromSeconds: max(seconds, 0))
        do {
            try await client.reportProgress(ratingKey: itemID, timeMs: timeMS)
            ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.writeLine(
                provider: "plex",
                endpoint: "/:/progress",
                itemID: itemID,
                detail: "time=\(timeMS)ms",
                ok: true
            ))
        } catch {
            ContinueWatchingDiagnostics.emit(ContinueWatchingDiagnostics.writeLine(
                provider: "plex",
                endpoint: "/:/progress",
                itemID: itemID,
                detail: "time=\(timeMS)ms",
                ok: false,
                error: String(describing: error)
            ))
            throw error
        }
    }
}

// MARK: - Watchlist

extension PlexProvider: WatchlistProviding {
    public func setWatchlisted(_ on: Bool, item: MediaItem) async throws {
        guard let metadataID = PlexClient.watchlistMetadataID(fromGuid: item.providerIDs["PlexGuid"]) else {
            throw AppError.notFound
        }
        try await client.setWatchlisted(on, metadataID: metadataID)
    }

    public func libraryItem(matchingAnyOf guids: [String]) async -> MediaItem? {
        for guid in guids where !guid.isEmpty {
            guard let match = try? await client.libraryItems(matchingGuid: guid),
                  let first = match.first else { continue }
            return map(metadata: first)
        }
        return nil
    }

    public func watchlist() async throws -> [MediaItem] {
        try await watchlist(using: client)
    }

    public func watchlist(using client: PlexClient) async throws -> [MediaItem] {
        let client = try await client.resolvingAccountToken()
        let items = try await client.watchlist()
            .map { dto -> MediaItem in
                var copy = mapDiscover(metadata: dto, client: client)
                copy.watchlistAddedAt = dto.watchlistedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                copy.isFavorite = true
                copy.locallyValidatedPlayableSource = false
                return copy
            }
        logWatchlistOrder(items)
        return items
    }

    private func logWatchlistOrder(_ items: [MediaItem]) {
        guard ContinueWatchingDiagnostics.isEnabled else { return }
        var line = "watchlist provider=plex account=\(accountID) count=\(items.count) order=as-returned"
        for (position, item) in items.prefix(30).enumerated() {
            line += "\n  \(position). \"\(item.title)\"" + (item.productionYear.map { " (\($0))" } ?? "")
            if let poster = item.posterURL {
                line += "\n      art=\(poster.host ?? "?")\(poster.path)"
            } else {
                line += "\n      art=none"
            }
        }
        if items.count > 30 { line += "\n  … \(items.count - 30) more" }
        ContinueWatchingDiagnostics.emit(line)
    }
}

// MARK: - Metadata refresh

extension PlexProvider: MetadataRefreshing {}
