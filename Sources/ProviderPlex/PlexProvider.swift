import Foundation
import CoreModels
import CoreNetworking

/// `MediaProvider` conformer for Plex.
///
/// Holds an authenticated `PlexClient` and maps Plex `Metadata`/`Directory`
/// onto the provider-agnostic `CoreModels` types. Feature modules depend only on
/// `MediaProvider`; this is the single place Plex specifics live.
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
        // Probe the persisted connection list (or the single saved URL) and stay
        // on whichever is reachable. With only one candidate and no refresh this
        // is a no-op — behaviour matches a fixed URL.
        let advertised = session.server.connectionURLs?.isEmpty == false
            ? session.server.connectionURLs!
            : [session.server.baseURL]
        // Persist whichever connection last answered, keyed by server, so a warm
        // server resolves on the first probe next launch instead of re-discovering
        // through stale/dead addresses (Docker bridges, old relay IPs).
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

    /// Builds the plex.tv connection-refresh closure for a session: when every
    /// connection Plozz knows about for this server is unreachable, re-fetch the
    /// account's current (reachable-ordered) connection list from plex.tv. Lets a
    /// server that has changed networks since the account was added heal itself
    /// without the user re-adding it. Returns `[]` on any failure so the resolver
    /// falls back gracefully.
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

    /// Locality of the connection the resolver actually settled on (not the raw
    /// persisted `baseURL`): a Plex server advertises its own LAN address even to
    /// remote clients, so classifying `session.server.baseURL` would wrongly mark
    /// a server reached over the internet / Tailscale as local. `client.baseURL`
    /// is the best-known **reachable** connection the resolver probed, which is
    /// the truthful basis for best-source selection.
    public var connectionLocality: SourceLocality {
        // Only classify a connection we've actually confirmed reachable. When the
        // resolver has neither a probed (`cached`) nor a persisted last-known-good
        // (`reachableSeed`) connection, `client.baseURL` is an UNPROVEN most-
        // preferred candidate — and since a Plex server advertises its own LAN
        // address even to remote clients, that guess can be a local-looking URL
        // that's actually dead. Reporting `.local` for it would wrongly win
        // best-source selection over a genuinely reachable remote twin. Report
        // `.unknown` until reachability is confirmed. (r6-plex-unreachable-local)
        // ONE lock acquisition: reading the confirmation flag and the URL
        // separately lets a concurrent failure report clear the cache in between,
        // so an unproven LAN-shaped fallback gets classified `.local`.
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
                // A section with no name of its own gets ours, so it is copy.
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

    /// Continue Watching, read from Plex's **own hub** wherever the server offers
    /// it, falling back to the older `/library/onDeck` feed when it does not.
    ///
    /// The two disagree, and the hub is the one the Plex apps themselves render.
    /// It honours "Remove from Continue Watching" — a dismissal records an
    /// exclusion the hub applies and `onDeck` never sees, so a dismissed title
    /// keeps its resume point and returns through `onDeck` indefinitely. It also
    /// retires next-up suggestions for series left alone months ago, which
    /// `onDeck` keeps offering forever. Reading the hub is therefore what makes
    /// this row agree with Plex rather than merely resemble it.
    ///
    /// Use the hub's `/items` endpoint, not `/hubs/home/continueWatching`, which
    /// can omit untouched next episodes. Older servers may not route `/items`;
    /// the plain hub is tried next, and `onDeck` last.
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
        // The native shelf's narrower parent lookup fills artwork and recency only.
        let needingSeries = enrichAll ? items : zip(items, mapped).compactMap { dto, item in
            item.kind == .episode && ContinueWatchingPolicy.isBriefResume(item.resumePosition, duration: item.runtime) ? dto : nil
        }
        let seriesMetadata = try await seriesMetadataBestEffort(for: needingSeries)
        let stamped = mapped.map { stampingSeriesMetadata($0, using: seriesMetadata) }
        logSeriesRecencyLifts(from: mapped, to: stamped)
        return stamped
    }

    /// Names every card the show's activity moved ahead of its own date. The raw
    /// feed line shows only the episode's date, so a card sitting far above where
    /// that date puts it is otherwise unexplained. Gated; free when off.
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

    /// The shared Home/library resume feed, and which endpoint supplied it.
    ///
    /// Only an initial endpoint/response compatibility failure falls through.
    /// Authentication, throttling, transport and paging failures propagate.
    /// An empty hub is a real answer — a viewer genuinely part-way through
    /// nothing — and must not be
    /// second-guessed by re-asking a feed that would happily invent a row out of
    /// dismissed titles.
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

    /// Records the resume feed exactly as Plex returned it, before any mapping.
    ///
    /// `/library/onDeck` is **not** the Continue Watching hub the Plex apps show.
    /// It is the older "on deck" feed, it offers *next up* episodes alongside
    /// genuinely in-progress ones, and it does not honour Plex's "Remove from
    /// Continue Watching" action. So a row built from it can disagree with the
    /// Plex app while every line of client code behaves correctly — and only the
    /// raw feed can tell us that is what happened. Gated and free when off.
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
        // Keep diffing against the legacy feed while the hub is what we serve, so
        // the two can be compared on real servers rather than assumed equivalent.
        // Skipped once we are already reading onDeck — there would be nothing to
        // compare it against. Detached and read-only: nothing waits on it, and
        // nothing but the log consumes it.
        guard endpoint != "/library/onDeck" else { return }
        let client = self.client
        // Ask the legacy feed for materially more than the hub returned. Capping it
        // at the hub's size makes anything past that cut look like a disagreement,
        // which reads as a finding and is only an artefact of the request.
        let limit = requestedLimit == Int.max
            ? Int.max
            : max(items.count * 2, 100)
        Task.detached(priority: .utility) {
            await Self.logHubVersusOnDeck(hub: rows, client: client, limit: limit)
        }
    }

    /// Diffs what we now serve (the hub) against the legacy feed. Anything the old
    /// feed carries that the hub does not is a title the previous implementation
    /// showed and Plex does not — which is the reported symptom, measured.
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
        // Argument order reads "feed vs hub": the legacy feed is the thing under
        // suspicion, the hub is the reference.
        ContinueWatchingDiagnostics.emit(
            ContinueWatchingDiagnostics.feedVersusHubLine(
                feed: onDeck.map { $0.map(diagnosticRow) } ?? [],
                hub: failure == nil ? hub : nil,
                hubEndpoint: "/library/onDeck vs hub",
                hubError: failure
            )
        )
    }

    /// One Plex row in the diagnostics' server-facing vocabulary.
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

    /// Reuses the recency lookup for parent artwork and identity, without retaining
    /// each show's full cast, summary and other unrelated detail metadata.
    /// Only series actually referenced by this feed are
    /// fetched. That keeps both finite and exhaustive Continue Watching loads from
    /// turning into a broad `/library/all` scan or an `Int.max` HTTP request.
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

    /// Uses the newer of an episode's own activity and its exact series' activity
    /// to order Plex's chosen Continue Watching card. The same already-fetched
    /// parent supplies missing artwork and series-scoped external IDs; playable
    /// episode identity and watched/resume state remain unchanged.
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

    /// Titles in this library on which a person worked.
    ///
    /// `MediaPerson.id` is namespaced by role kind (`"actor:12345"`,
    /// `"director:99"`) so cast and crew entries can't collide. That prefix is
    /// load-bearing here rather than noise to be stripped: Plex keeps a separate
    /// filter per role, so a director's tag id has to be asked of `director=`.
    /// Querying `actor=` for it — which is what stripping the prefix and always
    /// using `actor` did — returns an empty page for every director and writer.
    ///
    /// An entry Plex gave no numeric id falls back to the person's name, which
    /// these filters don't accept, so those return nothing rather than matching
    /// the wrong person.
    /// A person's biography, from the Discover service.
    ///
    /// The local server cannot answer this: a PMS has no person records at all,
    /// only actor TAGS on titles, and there is no route — no `ratingKey`, no
    /// include parameter — to anything richer. Plex's own apps render their
    /// person pages from `discover.provider.plex.tv/library/people/<guid>`,
    /// keyed by the account-level guid a `<Role>` carries as `tagKey`. That is
    /// what this uses, with the same account token the watchlist calls use.
    ///
    /// Keyed on `externalID`, never the person's `id`: the latter is a
    /// per-section tag id that means nothing to an account-level service.
    /// Without a guid there is simply no answer, and the caller falls through to
    /// its next rung.
    public func person(id: String) async throws -> MediaPerson? { nil }

    /// The guid-keyed lookup the cast card uses, since `person(id:)` receives a
    /// tag id that no account-level service can resolve.
    public func person(externalID: String, name: String) async -> MediaPerson? {
        // A `<Role>`'s `tagKey` is ALREADY the bare hex — unlike a title's guid,
        // which is a full `plex://movie/<hex>` URI. Both forms are accepted so
        // this cannot break if Plex ever normalises them.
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
        // A record with no summary is still worth returning when it carries the
        // life line — Plex has people it can place but not describe.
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

    /// The same lookup for a person carried in from elsewhere.
    ///
    /// The protocol's by-name entry point, but Plex has no person-by-name route
    /// on any host, so this can only answer for a person this provider itself
    /// described — which the id-keyed path already covers.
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

    /// Plex's per-role filter fields, matching the kinds `map(people:)` emits.
    private static let personFilterFields: Set<String> = ["actor", "director", "writer"]

    /// Plex-native discovery hubs for one library (`/hubs/sections/{id}`), surfaced
    /// as a library's extra rows in unmerged Home mode. Hubs whose content the
    /// uniform base rows already cover (Recently Added, On Deck / Continue
    /// Watching) are dropped, as are hubs with fewer than ``minimumHubItems`` items
    /// (a single-item "Top Movies with <actor>" row isn't worth a full-width shelf),
    /// so what remains is genuinely additive AND populated: "More in <Genre>",
    /// "Because you watched…", "Top Rated", "Start Watching", …
    public func libraryHubs(libraryID: String, kind: MediaItemKind, limit: Int) async throws -> [LibrarySection] {
        guard Self.collectionSectionID(libraryID) == nil else { return [] }
        let hubs = try await client.sectionHubs(sectionID: libraryID, count: limit)
        let counts = try await specialCounts(for: hubs.flatMap { $0.Metadata ?? [] })
        return hubs.compactMap { hub in
            guard !Self.isBaseDuplicateHub(identifier: hub.hubIdentifier, context: hub.context, title: hub.title) else { return nil }
            // Drop Plex's auto-generated person hubs ("Top Movies with <actor>",
            // "Top Movies by <director>"). Plex's own Home screen doesn't promote
            // these — they only live in the per-section "full menu" — and they read
            // as noise (an actor/director the user has never heard of).
            guard !Self.isPersonHub(identifier: hub.hubIdentifier, context: hub.context, title: hub.title) else { return nil }
            let items = (hub.Metadata ?? []).map { map(metadata: $0, libraryID: libraryID, specials: counts) }
            // Require enough items to justify a whole row — a near-empty shelf reads
            // as broken.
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

    /// Minimum items a Plex discovery hub must have to render as its own row. Below
    /// this a hub reads as a broken, near-empty shelf.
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

    /// Whether a hub is one of Plex's auto-generated **person** hubs — "Top Movies
    /// with <actor>", "Top Movies by <director>", writer/producer variants, etc.
    /// These are excluded because Plex itself doesn't surface them on Home (they
    /// only exist in the per-section full menu) and they're low-signal noise.
    ///
    /// Matched on stable `hubIdentifier` / `context` role tokens, with a narrow
    /// title fallback for identifier-less person hubs: the very recognizable
    /// "Top <Movies|Shows> with/by <person>" phrasing. Genre / similar / top-rated
    /// / recently-released hubs match none of these.
    static func isPersonHub(identifier: String?, context: String?, title: String? = nil) -> Bool {  // l10n:content — server-supplied Plex hub title, used only for heuristic matching
        let haystack = [identifier ?? "", context ?? ""].joined(separator: " ").lowercased()
        let roleTokens = ["actor", "director", "writer", "producer", "cast", "crew"]
        if roleTokens.contains(where: { haystack.contains($0) }) { return true }
        let t = (title ?? "").lowercased()
        return t.hasPrefix("top ") && (t.contains(" with ") || t.contains(" by "))
    }

    /// Whether a hub duplicates one of the rows Plozz renders itself for a library
    /// (Recently Added, Continue Watching / On Deck), so it should be dropped from
    /// the *additive* Plex discovery rows — those two are always built from Plozz's
    /// own canonical feeds (the recency-sorted, cross-server-merged, reconciled
    /// Continue Watching slice, and the `items(in:)` Recently Added), never the raw
    /// Plex hub.
    ///
    /// Matched primarily on the hub's **stable** `hubIdentifier` / `context` (so it
    /// survives locale differences), with a localized-`title` fallback because some
    /// Plex servers emit these hubs with a nil/empty identifier — and since these
    /// are rows we always own, a title match here can only ever drop a duplicate,
    /// never a legitimate discovery hub (genre / similar / top-rated / person hubs
    /// don't contain these phrases). "Start Watching" (top *unwatched*) is a genuine
    /// discovery hub and deliberately matches none of the tokens below.
    static func isBaseDuplicateHub(identifier: String?, context: String?, title: String? = nil) -> Bool {  // l10n:content — server-supplied Plex hub title, used only for heuristic matching
        let haystack = [identifier ?? "", context ?? ""].joined(separator: " ").lowercased()
        // Structural identifier/context tokens for the rows we render ourselves.
        let idTokens = ["recentlyadded", "ondeck", "continue", "inprogress", "resume", "keepwatching"]
        if idTokens.contains(where: { haystack.contains($0) }) { return true }
        // Locale-fragile title fallback for identifier-less hubs (see note above).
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
        // PMS can report tmdb:// in the record but return nothing for that GUID
        // filter. Its comma-separated title filter finds candidate rating keys.
        var records: [MediaItem] = []
        for start in stride(from: 0, to: titles.count, by: 20) {
            try Task.checkCancellation()
            let batch = Array(titles[start..<min(start + 20, titles.count)])
            records += try await client.libraryCandidates(titles: batch, types: [type]).map(map(metadata:))
        }
        return records.filter { item in item.libraryID.map { !excludingLibraries.contains($0) } ?? true }
    }

    public func item(id: String) async throws -> MediaItem {
        // A *watchlisted* (account-level) title carries a global Plex Discover id
        // (a `plex://` guid tail / 24-hex id), NOT a per-server `ratingKey`, so the
        // per-server `metadata(ratingKey:)` 404s on it. Resolve library-FIRST so an
        // OWNED copy renders full playable detail (Play + version/server picker),
        // and fall back to the Discover host only when the id is unmistakably a
        // global Discover id or the library can't resolve it — that fetches the full
        // overview/cast/ratings/art so a not-owned watchlist item is no longer a
        // blank hero. The mapped item keeps `providerIDs["PlexGuid"]`, so the
        // watchlist toggle + cross-server discovery (which can still surface an
        // owned copy on another server) keep working.
        if let discoverID = PlexClient.discoverMetadataID(from: id) {
            var item = mapDiscover(
                metadata: try await client.discoverMetadata(
                    metadataID: discoverID
                )
            )
            item.locallyValidatedPlayableSource = false
            return item
        }
        do {
            let record = try await client.metadata(ratingKey: id)
            let counts = try await specialCounts(for: [record])
            return await stampExtra(map(metadata: record, libraryID: nil, specials: counts))
        } catch let error as AppError where error == .notFound {
            // A numeric-looking id the server no longer has *might* actually be a
            // global Discover id (defensive) — retry against Discover if derivable,
            // otherwise surface the original notFound.
            guard let discoverID = PlexClient.discoverMetadataID(from: id) else { throw error }
            var item = mapDiscover(
                metadata: try await client.discoverMetadata(
                    metadataID: discoverID
                )
            )
            item.locallyValidatedPlayableSource = false
            return item
        }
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
        // Collection responses can omit episode aggregates; resolve them once
        // per bounded batch, not through requests from individual poster views.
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
        // Best-effort: marker-less servers/items return [] rather than failing.
        let markers = (try? await client.mediaSegments(ratingKey: itemID)) ?? []
        return markers.compactMap(Self.map(marker:))
    }

    /// Maps a Plex marker onto the provider-agnostic `MediaSegment`. Plex marker
    /// offsets are milliseconds; Plex names the closing segment `credits`.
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
        // Plex's genre and label filters do not represent metadata agents' freeform Tag elements.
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

    // Read the opposite window of Plex's newest-first series order, not a page of episodes.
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

    /// The alphabet fast-scroll index for a name-sorted section. Plex's
    /// `firstCharacter` facet already returns one entry per present letter (in
    /// ascending `titleSort` order) with its item `size`, so a single request
    /// yields every letter's count; cumulating them gives the grid offsets. Non-
    /// name sorts have no letter to jump to → empty (rail hidden).
    public func letterIndex(
        in containerID: String,
        kind: MediaItemKind,
        sort: CoreModels.SortDescriptor
    ) async throws -> [LibraryLetterIndexEntry] {
        guard sort.field == .name, kind != .collection,
              Self.collectionSectionID(containerID) == nil else { return [] }
        let type = Self.sectionType(forContainerKind: kind)
        let directories = try await client.firstCharacter(sectionID: containerID, type: type)
        // Fold the facet onto the canonical "#"/A–Z rail buckets, preserving the
        // server's ascending order and summing any that collapse (e.g. "1-9" and
        // "#" both fall into "#").
        // Keep disjoint non-Latin/symbol buckets in place. Coalescing all "#" rows
        // before accumulating offsets shifts every intervening Latin letter.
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
        // Per-type admission order breaks ties; do not cut away a later exact
        // result before the shared search ranker has seen the whole native pool.
        admit(HomeContentPager.interleave(lanes))
        let usesLegacy = candidates.isEmpty
        var flatMayOmitTitles = false
        if usesLegacy {
            // This is the primary response on an older server. Its errors must
            // reach the caller, not turn into a successful empty search.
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

        // A short hub page is not proof of title coverage: PMS can return a
        // series, its episodes and incidental metadata hits but omit the films.
        let titleRows = candidates.filter { $0.type == "movie" || $0.type == "show" }
        let recoverTitleOrder = trimmed.count >= 3 && (!titleRows.contains(where: exact)
            || (!usesLegacy && titleRows.contains { $0.type == "movie" && leadingTitle($0) }
                && titleRows.contains { $0.type == "show" && leadingTitle($0) }))
        let reserveTypes = [("movie", 1), ("show", 2)].filter { type, _ in
            let atRisk = crowded.contains(type) || (!present.contains(type) && !crowded.isEmpty) || flatMayOmitTitles
            return recoverTitleOrder || (atRisk && !titleRows.contains { $0.type == type && exact($0) })
        }
        // Share one title page on sparse modern responses. Keep separate budgets
        // on crowded or legacy feeds so one type cannot hide the other.
        let pages = !usesLegacy && crowded.isEmpty ? [reserveTypes] : reserveTypes.map { [$0] }
        var titleOrder: [String: Int] = [:]
        for types in pages where !types.isEmpty {
            guard let reserve = try await optionalSearchPage({
                try await client.libraryCandidates(titles: [trimmed], types: types.map(\.1))
            }) else { continue }
            // Some servers broaden/ignore filters (including comma-separated
            // titles). Never accept the request parameters as proof of a hit.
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
            // Keep the richer hub record for a duplicate, but use title-page
            // order rather than hub interleaving to break equal-strength ties.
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
            // A title's name-only Role is a display credit, not a second navigable person.
            page.people.removeAll { Self.personFilter(for: $0.id) == nil }
            return page
        }
        return .init(items: Array(term.ranked(items).prefix(budget)))
    }

    /// Once the native read succeeds, an unavailable optional capability may
    /// reduce recall, not erase native results. Access, rate limits and
    /// cancellation still stop the entire request.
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
        // Original playback needs only metadata. Bounded conversion additionally
        // validates Plex's decision before handing a transcode URL to the player.
        if streaming?.isCinemaPreview == true, !PlexMetadata.isLibraryKey(itemID) { throw AppError.invalidResponse }
        let detail = try await client.metadata(ratingKey: itemID, includeChapters: true)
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
            guard let index = mediaList.firstIndex(where: { $0.id.map(String.init) == mediaSourceID }) else {
                PlozzLog.playback.error("Selected media source is no longer available.")
                throw StreamingQualityError.sourceUnavailable
            }
            mediaIndex = index
        } else {
            mediaIndex = mediaList.indices.first
        }
        guard let mediaIndex,
              let part = mediaList[mediaIndex].Part?.first else {
            throw AppError.notFound
        }
        let media = mediaList[mediaIndex]
        let partIndex = 0
        // Timeline reports and the stream must share a request-owned identity.
        // An item-scoped value cannot distinguish retries or simultaneous plays.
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
        // Player selection uses container indexes; Plex's transcoder takes its
        // database stream IDs. Keep the player's identities out of this mapping.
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
                // Plex's transcoder reads the user's part selection, not just
                // audioStreamID in the decision/start query.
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

        if let trackerWatchHistory, trackerWatchHistory.enabled {
            mappedItem.selectedVersionID = selectedMediaSourceID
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

    /// Builds a Plex scrubbing-preview source from a part's BIF index, when the
    /// server has generated "video preview thumbnails" (signalled by the part's
    /// `indexes` list). Returns `nil` otherwise so the player simply
    /// shows no preview.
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

        // Prefer higher-resolution previews when the server advertises them.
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

    /// Plex reports bitrates in kbps; the diagnostics model wants bits/sec.
    private static func bps(fromKbps kbps: Int?) -> Int? {
        guard let kbps, kbps > 0 else { return nil }
        return kbps * 1000
    }

    /// Derives the provider-agnostic HDR token from Plex's stream/media hints.
    /// Plex can signal range via explicit DoVi fields, transfer characteristics,
    /// and display-title strings such as `DoVi/HDR10` or `HDR10+`.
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
            // A Dolby Vision stream is ALWAYS PQ-encoded and ALWAYS carries a base
            // layer, so neither the PQ transfer nor `DOVIBLPresent` proves an HDR10
            // fallback (Profile 5 is PQ + BLPresent yet has NO HDR10 base). The
            // base-layer compatibility ID is the authoritative cross-compat signal:
            //   0 = none (pure DV, e.g. Profile 5), 1 = HDR10, 2 = SDR, 4 = HLG.
            switch doviBLCompatID {
            case 1: return hasHDR10Plus ? "DOVIWithHDR10Plus" : "DOVIWithHDR10"
            case 2: return "DOVIWithSDR"
            case 4: return "DOVIWithHLG"
            case 0: return "DOVI"
            default: break   // compat ID absent (older Plex) → infer from profile
            }
            // Without a compat ID: Profile 5 never has a fallback; only an explicit
            // HDR10+ hint, Profile 7 (HDR10-compatible base), or an explicit
            // "HDR10" in the server's display title (a genuine dual-format label
            // like "DoVi/HDR10") add a second badge. Do NOT infer HDR10 from the PQ
            // transfer or DOVIBLPresent — every DV stream is PQ + base-layer, so
            // those would wrongly badge a pure Profile 5 file.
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

    /// Builds provider-agnostic source facts from a Plex part's streams so the
    /// diagnostics overlay matches what a direct-play client (e.g. Infuse) shows.
    ///
    /// `mediaAudioProfile` is the parent `<Media audioProfile=…>` summary
    /// (e.g. `"dolby digital plus + dolby atmos"`). Plex frequently signals
    /// Atmos *only* there — the audio Stream's own `profile`/`displayTitle`
    /// often don't mention it — so threading it in is what lets us surface a
    /// Dolby Atmos badge for those servers.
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
            // Stream-level path: when a video Stream is present and shows no
            // HDR/DoVi hints we can confidently assert SDR. The coarse media-
            // level fallback (no Stream array) deliberately does NOT assert
            // SDR — see `mediaLevelMetadata` — because the trimmed children
            // response can strip the HDR hint without meaning the content is
            // SDR.
            //
            // We also fold the parent `<Media>`'s `videoStreamDisplayTitle`
            // (e.g. "4K DoVi/HDR10") into the title-hint list alongside the
            // stream's own titles. Some Plex servers / agents emit a present
            // `<Stream>` with a sparse `displayTitle` (just a profile, no
            // HDR/DoVi tag) while the media-level summary carries the full
            // marketing label — so this is a belt-and-braces hint that lets
            // DoVi/HDR survive even when DOVI*/colorTrc happen to be missing
            // from the stream itself.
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
        // Playback negotiation classifies extras. Do not fetch VOD metadata for
        // unrelated lifecycle reports such as Live TV.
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
        // Plex accepts its canonical unversioned image endpoints; the timestamp
        // suffix it reports in list payloads is a cache-busting revision, not a
        // requirement. Building from `(item id, kind)` matters for durable
        // presentation: saved URLs must not carry credentials, and on the next
        // launch this recreates a valid URL with the CURRENT token without a
        // metadata request.
        // Plex logos are provider-supplied `clearLogo` paths, not an item-id
        // endpoint. Without that metadata path there is nothing honest to build.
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
            // The nested path includes Plex's artwork revision suffix, which is
            // the cache-busting identity we want to preserve. The sanitizer has
            // removed its old token; `imageURL` attaches the current one at both
            // levels.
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

    /// Re-signs artwork hosted by plex.tv Discover with the active profile's
    /// account-level token. Server artwork uses ``reauthenticatedImageURL``.
    public func reauthenticatedDiscoverImageURL(
        _ persistedURL: URL,
        discoverToken: String?
    ) -> URL? {
        client.withDiscoverToken(discoverToken)
            .reauthenticatedDiscoverImageURL(persistedURL)
    }

    /// Returns a provider-relative local path, stripping a reverse proxy's base
    /// prefix when an older nested transcode URL retained it.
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
        // Most saved artwork still uses a live connection. Do not read and
        // parse preferences for every poster and cast credit in a cached Home.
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

    /// Plex's on-demand subtitle search (keyless, server-proxied via the server's
    /// OpenSubtitles.com integration). `itemID` is the ratingKey. The SDH/Forced
    /// preference is passed through natively as Plex's `hearingImpaired`/`forced`
    /// query levels (0–3).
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
        // A title override searches across the whole series, not just this ratingKey.
        try Task.checkCancellation()
        return try await search(title: episode.series).filter { episode.match($0.title) == .confirmed }
            .map(map(remoteSubtitle:))
    }

    /// Asks the server to download the chosen on-demand subtitle and attach it to
    /// the item. `subtitleID` is the search result's `key`.
    public func downloadRemoteSubtitle(itemID: String, subtitleID: String) async throws {
        try await client.downloadRemoteSubtitle(ratingKey: itemID, key: subtitleID)
    }

    /// The item's current subtitle tracks (text sidecars carry delivery sources),
    /// from a single `metadata` fetch — no transcode session. Used to observe a
    /// just-downloaded subtitle so it can be hot-loaded into the running player.
    public func subtitleTracks(forItemID itemID: String) async throws -> [MediaTrack] {
        try await subtitleTracks(context: .init(itemID: itemID))
    }

    public func subtitleTracks(context: RemoteSubtitleContext) async throws -> [MediaTrack] {
        let detail = try await client.metadata(ratingKey: context.itemID)
        let media: PlexMedia?
        if let sourceID = context.mediaSourceID {
            guard let selected = detail.Media?.first(where: { $0.id.map(String.init) == sourceID }) else {
                throw AppError.notFound
            }
            media = selected
        } else {
            media = detail.Media?.first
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
        // For an episode, the series title is the grandparent; otherwise the
        // immediate parent (e.g. a season's show, a movie has none).
        let parentTitle = isEpisode ? (dto.grandparentTitle ?? dto.parentTitle) : dto.parentTitle
        // An episode's own still is `thumb`; `grandparentThumb` is the SHOW's
        // poster, which already has its own home in `seriesPosterURL`. Preferring
        // the show here meant an episode never exposed its still at all — every
        // surface asking for `.episodeThumbnail` got series art instead. Jellyfin
        // maps this the same way (own primary image, series poster separately).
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
        // Containers express progress through leaf counts, not `viewCount` — Plex
        // does not increment `viewCount` on a series or a season, only on the
        // leaves. This previously applied to `.series` alone, which left every
        // *season* reporting unplayed forever however much of it had been
        // watched. That is load-bearing: the season chips show no progress, and
        // anything asking "which season is the viewer on" (`SeriesResume.nextUp`
        // over the seasons) always answered "the first unwatched one" — i.e.
        // Season 1 — so a Plex show watched into Season 5 still opened on
        // Season 1.
        let isContainer = kind == .series || kind == .season
        let completedContainer = isContainer && leafCount > 0 && viewedLeafCount >= leafCount
        let hasBeenPlayed = viewCount > 0 || (isContainer && viewedLeafCount > 0)

        let runtime = PlexTime.seconds(fromMilliseconds: dto.duration)
        let resume = PlexTime.seconds(fromMilliseconds: dto.viewOffset)
        let percentage: Double?
        if isContainer, leafCount > 0, viewedLeafCount > 0 {
            // Fraction of the container's episodes watched. A container has no
            // runtime of its own, so a resume-position ratio is meaningless here.
            // Only when something has actually been watched: a 0 would be a
            // non-nil "no progress", which reads downstream as a progress bar
            // pinned at empty on every untouched season.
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
            // A season's own ordinal lives in `index`; an episode's season number
            // is its parent's index. Populating `seasonNumber` for season items lets
            // SeriesDetailView match a target season by NUMBER across servers (per-
            // server season ids differ) instead of collapsing to the first season.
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
            // Spoiler-safe parent art, mirroring the series backdrop Jellyfin puts
            // in this field. Plex propagates the SHOW's `art` down onto episode
            // nodes — an episode's own image is `thumb` (mapped into `posterURL`
            // above) — so `art` is already series-level here and never the
            // episode's own frame. Episodes only: for a movie or series `art` is
            // the item's own backdrop, which already rides on `backdropURL`.
            //
            // Without this, spoiler `.placeholder` mode had no art to fall back to
            // on Plex at all and rendered a blank placeholder for every hidden
            // episode.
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
        // A local GUID on a movie also occurs in ordinary unmatched movie libraries.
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

    /// Maps metadata returned by plex.tv Discover without routing its image paths
    /// through the viewer's local Plex server.
    private func mapDiscover(metadata dto: PlexMetadata) -> MediaItem {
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

    /// The item's title logo (Plex "clearLogo") from its `Image` array, or `nil`
    /// when the item advertises none. Plex exposes the logo ONLY here — never via
    /// the top-level `thumb`/`art` attributes — so without reading this array the
    /// hero/detail title logo is always missing for Plex titles. The clearLogo is
    /// a transparent PNG, so it's loaded raw (no `/photo/:/transcode`, which would
    /// flatten transparency) via the same http-vs-server-path handling as person
    /// headshots; the hero logo pipeline downsamples it on device.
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

    /// This title's wide artwork, ranked and split between the two hero screens.
    ///
    /// Plex's `art` is one picture, and it was feeding both heroes — the same image
    /// twice for every title. The metadata response *also* carries an `Image` array
    /// (already decoded here for `clearLogo`) whose `background` entries are the
    /// other art Plex holds for the title, so a second picture costs nothing: no
    /// extra request, no extra round trip, it is already in hand.
    ///
    /// `art` leads, because it is the one Plex itself chose. Ranking and the
    /// home/detail split are ``HeroArtworkPlanner``'s, shared with Jellyfin/Emby and
    /// the share so a title behaves the same way on every backend.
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
                    // Behind `art`, and in the order Plex listed them.
                    score: -Double(index + 1)
                )
            )
        }
        // One picture is not a choice — leave both heroes on the legacy ladder.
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

    /// An `Image` entry's URL, handling the absolute-vs-server-path split the same
    /// way the logo and person headshots do.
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

    /// Maps Plex's `<Role>` (cast) plus `<Director>`/`<Writer>` (crew) elements
    /// into provider-agnostic `MediaPerson`s, so a movie opened from a Plex
    /// library shows the same cast row as its Jellyfin counterpart. Each kind is
    /// tagged so `MediaItem.cast` (actors only) and any future crew section can
    /// split them. Person ids are namespaced by kind because Plex reuses one
    /// global person id across roles (e.g. an actor who also directed), which
    /// would otherwise collide in `Identifiable` lists.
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
                    // The account-level guid, carried so a biography lookup has
                    // something global to key on — see `person(id:)`.
                    externalID: entry.tagKey
                )
            }
        }
        return mapped(dto.Role, kind: "Actor")
            + mapped(dto.Director, kind: "Director")
            + mapped(dto.Writer, kind: "Writer")
    }

    /// Resolves a person headshot. Plex serves these either as a server-relative
    /// path (`/library/metadata/…/thumb/…`, needing the token + transcoder) or as
    /// an already-absolute `metadata-static.plex.tv` URL — use the latter directly.
    private func personImageURL(_ thumb: String?) -> URL? {
        guard let thumb, !thumb.isEmpty else { return nil }
        if thumb.hasPrefix("http://") || thumb.hasPrefix("https://") {
            return URL(string: thumb)
        }
        return client.imageURL(path: thumb, maxWidth: 300)
    }

    /// Maps Plex's multiple `Media` elements (the same title in several
    /// qualities) into provider-agnostic `MediaVersion`s. Returns `[]` unless
    /// there's a genuine choice (>1), so the picker only appears when useful. The
    /// first element is flagged `isDefault` to mirror Plex's own ordering.
    ///
    /// Plex records the edition (cut) at the **item** level (`editionTitle`), so
    /// it is applied to every version; the per-file release name (the `Part`'s
    /// file basename) is passed through as `name` so the shared `EditionParser`
    /// can still recover the **source quality** (Remux / BluRay / WEB-DL) that
    /// distinguishes two otherwise-identical 4K files.
    static func versions(from media: [PlexMedia]?, edition: String? = nil) -> [MediaVersion] {
        guard let media, media.count > 1 else { return [] }
        return media.enumerated().map { index, m in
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
                isDefault: index == 0,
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

    /// The release name to parse for source quality: the first part's file
    /// basename without its extension, e.g.
    /// `Movie (2009) Extended Bluray-2160p`. `nil` when no file path is reported.
    static func releaseName(from media: PlexMedia) -> String? {
        guard let base = fileName(from: media) else { return nil }
        let name = (base as NSString).deletingPathExtension
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func fileName(from media: PlexMedia) -> String? {
        MediaSourceDisplayName.fileName(from: media.Part?.first?.file)
    }

    /// Maps Plex `Guid` values (`imdb://...`, `tmdb://...`, …) into the shared
    /// `MediaItem.providerIDs` shape used by artwork and ratings enrichment. The
    /// keys mirror Jellyfin's casing (`Imdb`, `Tmdb`, `AniList`, …) so the
    /// content classifier and `ArtworkRouter` resolve Plex and Jellyfin items the
    /// same way.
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
        // Stash the canonical Plex global guid (e.g. plex://movie/5d77...) so the
        // account-level Watchlist (Discover) writer can address the item even
        // though it's keyed globally rather than by the per-server ratingKey.
        if let guid = dto.guid?.trimmingCharacters(in: .whitespacesAndNewlines), !guid.isEmpty,
           dto.type != "clip" || !guid.lowercased().hasPrefix("https://") {
            ids["PlexGuid"] = guid
        }
        return ids
    }

    /// Builds the playable source's technical metadata from an item's first
    /// media part, so movie/episode detail heroes can show resolution/HDR/audio
    /// badges. Returns `nil` for containers (shows/seasons) that have no part.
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
        // List/children responses can omit the per-stream array; fall back to the
        // coarser Media-level facts so episode rails still earn resolution / HDR /
        // Atmos badges from the summary fields Plex always emits.
        return mediaLevelMetadata(from: media)
    }

    /// Picks the **highest-quality** Media element to badge the hero with, rather
    /// than Plex's first. A title can carry several Media versions — e.g. a 4K
    /// Dolby Vision original *and* a 1080p SDR companion/optimized copy — and Plex
    /// does not guarantee the best one is first. Badging `.first` could therefore
    /// advertise "1080p · SDR" while playback (which selects the recommended
    /// version) actually plays the 4K Dolby Vision file. Rank by effective
    /// resolution lines, then HDR/DoVi presence, so the headline badge reflects the
    /// best available quality and matches what plays.
    static func bestMedia(from medias: [PlexMedia]?) -> PlexMedia? {
        guard let medias, !medias.isEmpty else { return nil }
        return medias.max(by: { mediaQualityRank($0) < mediaQualityRank($1) })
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
            // Classify by effective lines (max of true height and the height the
            // width implies at 16:9) so an ultrawide 2.35:1 4K file (e.g.
            // 3840×1600) ranks by its width (4K), not its cropped height.
            let widthLines = Int((Double(m.width ?? 0) * 9.0 / 16.0).rounded())
            lines = max(m.height ?? 0, widthLines)
        }
        let hdr = mediaSignalsHDR(m) ? 1 : 0
        return (lines, hdr)
    }

    /// A light HDR/DoVi hint for ranking same-resolution versions, drawn from the
    /// Media-level display title and any video stream's DoVi flags / transfer.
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

    /// A coarse `MediaSourceMetadata` from Plex's Media-element attributes, used
    /// when the richer per-stream data isn't present in a listing. Pulls HDR /
    /// DoVi out of `videoStreamDisplayTitle` and Atmos / DTS:X out of `audioProfile`
    /// so episode rails still earn the right badges without a per-item fetch.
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

    /// Maps Plex's native rating fields onto provider-agnostic ratings. Plex
    /// normalises every source to a 0–10 scale and names the source via a rating
    /// image (`rottentomatoes://…`, `imdb://…`, `themoviedb://…`).
    ///
    /// Prefers the full `Rating` **array** (the Plex Movie agent records IMDb,
    /// Rotten Tomatoes critic + audience, and The Movie Database there), falling
    /// back to the two `rating`/`audienceRating` scalars for items scanned with
    /// older agents that only populate the primary pair. Rotten Tomatoes and
    /// RT scores render as percentages; IMDb and TMDB stay on their native 0–10.
    static func ratings(from dto: PlexMetadata) -> [ExternalRating] {
        if let entries = dto.Rating, !entries.isEmpty {
            let parsed = entries.compactMap(rating(fromArrayEntry:))
            if !parsed.isEmpty {
                // One entry per source (first wins), ordered for stable layout.
                var bySource: [RatingSource: ExternalRating] = [:]
                for rating in parsed where bySource[rating.source] == nil {
                    bySource[rating.source] = rating
                }
                return bySource.values.sorted { $0.source.sortRank < $1.source.sortRank }
            }
        }
        return scalarRatings(from: dto)
    }

    /// Maps one `Rating`-array entry onto an `ExternalRating`, reading the source
    /// from its `image` URN and (for Rotten Tomatoes) critic vs audience from the
    /// `type` attribute or the fresh/rotten image variant.
    private static func rating(fromArrayEntry entry: PlexRating) -> ExternalRating? {
        guard let value = entry.value else { return nil }
        let image = (entry.image ?? "").lowercased()
        let type = (entry.type ?? "").lowercased()

        if image.contains("rottentomatoes") {
            // Critic images end `.ripe`/`.rotten`; audience `.upright`/`.spilled`.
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
            // TMDB is a 0–10 user score; keep it in its native decimal.
            return ExternalRating(source: .tmdb, value: value, scale: .outOfTen)
        }
        // Unknown source: keep a generic critic/audience score by `type`.
        switch type {
        case "audience": return ExternalRating(source: .community, value: value, scale: .outOfTen)
        case "critic": return ExternalRating(source: .critic, value: value, scale: .outOfTen)
        default: return nil
        }
    }

    /// The legacy scalar mapping (`rating`/`audienceRating` + their `*Image`),
    /// used when an item exposes no `Rating` array.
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
        let language = dto.languageTag ?? (isSubtitle ? nil : dto.languageCode) ?? dto.language
        let title = dto.extendedDisplayTitle ?? dto.displayTitle ?? language ?? dto.codec ?? "Track"
        // External/sidecar subtitles expose a `key` we can fetch as text and
        // normalise to WebVTT for the native picker. Embedded subs (no key) and
        // image-based subs can't be delivered this way.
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

    /// Whether a Plex subtitle codec token is text-based (deliverable as WebVTT).
    private func isTextSubtitleCodec(_ codec: String?) -> Bool {
        guard let codec = codec?.lowercased() else { return false }
        return ["srt", "subrip", "ass", "ssa", "webvtt", "vtt", "mov_text", "text", "ttml", "smi", "sami"].contains(codec)
    }

    /// Anchored to UTC because Plex's `originallyAvailableAt` is a bare calendar
    /// day with no zone; see ``MediaItem/calendarDayReleaseDate(from:)``.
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

    /// Plex `type` query value for a library section's content kind, used by the
    /// paged `/all` query (1 = movie, 2 = show, 4 = episode).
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
    /// Toggles an item's watched state via Plex scrobble/unscrobble. Scrobbling a
    /// season or series ratingKey marks the contained episodes too.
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
                // Timeline reporting already counts completed playback. Convergence
                // sets a state; another scrobble would invent an additional play.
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
    /// Dismisses the title from Plex's Continue Watching hub, the same act its own
    /// apps perform. Distinct from clearing the saved position: the hub honours the
    /// exclusion, so the title does not come back as an untouched suggestion.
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
        // Never infer a removal from the legacy On Deck fallback.
        let rows = try await client.continueWatchingHub(limit: .max, requireCompleteHub: true)
        guard rows.allSatisfy({ $0.type?.isEmpty == false && $0.ratingKey?.isEmpty == false }) else { throw AppError.invalidResponse }
        return rows.map { ContinueWatchingPolicy.serverMember(map(metadata: $0)) }
    }
}

extension PlexProvider: ResumeStateWriting {
    /// Writes a resume position **out-of-band** (convergence/durability path) via
    /// `/:/progress`, which updates the saved `viewOffset` without opening or
    /// terminating a live `/:/timeline` session. The previous implementation
    /// reported `/:/timeline?state=stopped`, which **ends the session** and would
    /// snap a concurrent now-playing dashboard to 0:00 — the bug this avoids. A
    /// position of `0` clears the resume point.
    /// `capturedAt` (the play's real time) is accepted for protocol parity but not
    /// forwarded: Plex's `/:/progress` stamps its own server-side view timestamp
    /// and exposes no field to backdate it, so an offline-drained Plex write always
    /// converges at the server's clock. (Jellyfin, which *does* accept a
    /// `LastPlayedDate`, honours `capturedAt` — see its `ResumeStateWriting`.)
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
    /// Adds/removes the title from the account Watchlist via the plex.tv Discover
    /// service. Keyed by the item's global `plex://` guid (stashed in
    /// `providerIDs["PlexGuid"]` during mapping), since the Watchlist is an
    /// account-level list addressed globally — not by the per-server ratingKey.
    /// Throws `AppError.notFound` when the item carries no usable guid so the
    /// optimistic UI reverts cleanly rather than silently no-op'ing.
    public func setWatchlisted(_ on: Bool, item: MediaItem) async throws {
        guard let metadataID = PlexClient.watchlistMetadataID(fromGuid: item.providerIDs["PlexGuid"]) else {
            throw AppError.notFound
        }
        try await client.setWatchlisted(on, metadataID: metadataID)
    }

    /// The account's Plex Watchlist, mapped to items flagged `isFavorite` so the
    /// unified Watchlist row renders them as saved. Discover items carry global
    /// ids that won't resolve for playback against a specific server (documented
    /// limitation); they appear in the row but may not direct-play.
    /// The item in THIS server's library matching a global id, if it has one.
    ///
    /// Asks the server per title rather than inferring it from a client-side
    /// catalogue scan. Tries each id in turn because a library item is indexed
    /// under whichever agent matched it, so a watchlist entry knowing a title by
    /// TMDb can still find a copy the server matched by IMDb.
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

    /// Reads the watchlist through a specific client, so the caller can supply
    /// one scoped to the plex.tv identity the active profile plays as.
    public func watchlist(using client: PlexClient) async throws -> [MediaItem] {
        let items =         try await client.watchlist()
            .map { dto -> MediaItem in
                var copy = mapDiscover(metadata: dto)
                copy.watchlistAddedAt = dto.watchlistedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                copy.isFavorite = true
                copy.locallyValidatedPlayableSource = false
                return copy
            }
        logWatchlistOrder(items)
        return items
    }

    /// Records the order the service actually returned.
    ///
    /// Everything downstream preserves this order faithfully, so if the row looks
    /// shuffled the question is whether it arrived shuffled — and that is only
    /// answerable by writing down what arrived. Asking for an order is not the same
    /// as getting one: these endpoints are undocumented, and a sort they do not
    /// recognise can be ignored as easily as honoured. Gated; free when off.
    private func logWatchlistOrder(_ items: [MediaItem]) {
        guard ContinueWatchingDiagnostics.isEnabled else { return }
        var line = "watchlist provider=plex account=\(accountID) count=\(items.count) order=as-returned"
        for (position, item) in items.prefix(30).enumerated() {
            line += "\n  \(position). \"\(item.title)\"" + (item.productionYear.map { " (\($0))" } ?? "")
            // The artwork each row will actually draw, host included.
            //
            // A whole watchlist wearing ONE show's poster while every caption
            // stayed correct is a picture that cannot be reasoned about from the
            // outside: the titles prove identity is fine, so the answer is in the
            // URL, and the only question worth asking is whether two rows are
            // asking for the same one. Printed as host + path so that is legible
            // at a glance — a shared answer, a shared host that shouldn't be, or
            // a path belonging to a server that has never heard of it.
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

extension PlexProvider: MetadataRefreshing {
    /// Triggers a server-side metadata + artwork refresh for the item via the
    /// PMS `/refresh` endpoint. Fire and forget: the server processes it
    /// asynchronously.
    public func refreshMetadata(itemID: String) async throws {
        try await client.refreshMetadata(ratingKey: itemID)
    }
}
