import Foundation
import CoreModels
import CoreNetworking

public struct TVmazeResolved: Sendable, Equatable {
    public var showID: Int
    public var imdbID: String?
    public var tvdbID: String?
    public var posterURL: URL?
    public var episodeStillURL: URL?
    public var overview: String?

    public init(
        showID: Int,
        imdbID: String? = nil,
        tvdbID: String? = nil,
        posterURL: URL? = nil,
        episodeStillURL: URL? = nil,
        overview: String? = nil
    ) {
        self.showID = showID
        self.imdbID = imdbID
        self.tvdbID = tvdbID
        self.posterURL = posterURL
        self.episodeStillURL = episodeStillURL
        self.overview = overview
    }
}

public protocol TVmazeEnriching: Sendable {
    func resolve(_ query: MetadataQuery, wantEpisodeStill: Bool, wantOverview: Bool) async -> TVmazeResolved?
    func nextEpisode(_ query: MetadataQuery) async -> TVmazeNextEpisode?
    func upcomingEpisodes(_ query: MetadataQuery, limit: Int) async -> TVmazeUpcoming?
    func calendarEpisodes(_ query: MetadataQuery) async throws -> TVmazeUpcoming?
}

public extension TVmazeEnriching {
    func calendarEpisodes(_ query: MetadataQuery) async throws -> TVmazeUpcoming? {
        guard let result = await upcomingEpisodes(query, limit: .max) else { throw AppError.serverUnreachable }
        return result
    }
}

public struct TVmazeUpcoming: Sendable, Equatable {
    public var showID: Int
    public var episodes: [ProviderNextEpisode]
    public var cadence: AirCadence?

    public init(showID: Int, episodes: [ProviderNextEpisode], cadence: AirCadence? = nil) {
        self.showID = showID
        self.episodes = episodes
        self.cadence = cadence
    }
}

public struct TVmazeNextEpisode: Sendable, Equatable {
    public var showID: Int
    public var next: ProviderNextEpisode

    public init(showID: Int, next: ProviderNextEpisode) {
        self.showID = showID
        self.next = next
    }
}

public struct TVmazeClient: TVmazeEnriching {
    private let http: MetadataDiscoveryHTTPClient

    public init(http: MetadataDiscoveryHTTPClient = .init()) {
        self.http = http
    }

    func seasonOverviews(for series: MetadataQuery, season: Int) async throws -> [Int: SourcedValue<String>] {
        struct Season: Decodable, Sendable { let id: Int; let number: Int? }
        struct Summary: Decodable, Sendable { let id: Int; let season, number: Int?; let summary: String? }
        guard series.kind == .series, season > 0 else { return [:] }
        let identity = Self.showIdentity(for: series)
        var showID = series.providerIDs.providerID(.tvmaze).flatMap(Int.init)
        if showID == nil {
            for url in Self.lookupURLs(for: identity) {
                do {
                    let show = try await http.decode(Show.self, from: URLRequest(url: url))
                    guard Self.isConsistentIdentity(candidateIMDb: show.externals?.imdb,
                                                    candidateTVDB: show.externals?.thetvdb, known: identity)
                    else { return [:] }
                    showID = show.id
                    break
                } catch MetadataDiscoveryHTTPError.status(404, _) { continue }
            }
        }
        guard let showID, showID > 0 else { return [:] }
        let seasons = try await http.decode([Season].self, from: URLRequest(
            url: URL(string: "https://api.tvmaze.com/shows/\(showID)/seasons")!
        ))
        let matches = seasons.filter { $0.number == season }
        guard matches.count == 1, let id = matches.first?.id, id > 0 else { return [:] }
        let episodes = try await http.decode([Summary].self, from: URLRequest(
            url: URL(string: "https://api.tvmaze.com/seasons/\(id)/episodes")!
        ))
        var result: [Int: SourcedValue<String>] = [:]
        var seen = Set<Int>()
        for episode in episodes {
            guard let number = episode.number, number > 0 else { continue } // Unnumbered specials.
            guard episode.season == season, episode.id > 0, seen.insert(number).inserted else {
                throw MetadataDiscoveryHTTPError.invalidResponse
            }
            if let text = OverviewRouter.strippedHTML(episode.summary) {
                result[number] = .init(value: text, source: .tvmaze, sourceURL: URL(string: "https://www.tvmaze.com/episodes/\(episode.id)"))
            }
        }
        return result
    }

    public func calendarEpisodes(_ query: MetadataQuery) async throws -> TVmazeUpcoming? {
        let showID: Int
        if let known = query.providerIDs.providerID(.tvmaze).flatMap(Int.init), known > 0 {
            showID = known
        } else {
            let identity = Self.showIdentity(for: query)
            var show: Show?
            var lookupFailure: Error?
            for url in Self.lookupURLs(for: identity) {
                do {
                    show = try await http.decode(Show.self, from: URLRequest(url: url))
                    break
                } catch MetadataDiscoveryHTTPError.status(404, _) {
                    continue
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    lookupFailure = error
                }
            }
            if show == nil {
                do {
                    show = try await searchShow(for: query, known: identity)
                } catch MetadataDiscoveryHTTPError.status(404, _) {
                    if let lookupFailure { throw lookupFailure }
                    return nil
                }
            }
            guard let show else {
                if let lookupFailure { throw lookupFailure }
                return nil
            }
            showID = show.id
        }
        let listing = try await http.decode(
            [ListedEpisode].self,
            from: URLRequest(url: URL(string: "https://api.tvmaze.com/shows/\(showID)/episodes")!)
        )
        return TVmazeUpcoming(
            showID: showID,
            episodes: Self.scheduledEpisodes(
                listing, showID: showID,
                startingAt: query.scheduleStartDate ?? Calendar.current.startOfDay(for: Date()), limit: .max
            )
        )
    }

    public func resolve(
        _ query: MetadataQuery,
        wantEpisodeStill: Bool,
        wantOverview: Bool
    ) async -> TVmazeResolved? {
        guard query.contentType == .tvShow, let show = await fetchShow(for: query) else { return nil }
        var out = TVmazeResolved(showID: show.id)
        out.imdbID = show.externals?.imdb.flatMap { $0.isEmpty ? nil : $0 }
        out.tvdbID = show.externals?.thetvdb.map(String.init)
        out.posterURL = show.image?.original.flatMap { URL(string: $0) }

        if let season = query.seasonNumber, let episode = query.episodeNumber,
           wantEpisodeStill || wantOverview,
           let ep = await fetchEpisode(showID: show.id, season: season, episode: episode) {
            if wantEpisodeStill { out.episodeStillURL = ep.image?.original.flatMap { URL(string: $0) } }
            if wantOverview { out.overview = OverviewRouter.strippedHTML(ep.summary) }
        }
        if wantOverview, out.overview == nil {
            out.overview = OverviewRouter.strippedHTML(show.summary)
        }
        return out
    }

    private func fetchShow(for query: MetadataQuery) async -> Show? {
        let known = Self.showIdentity(for: query)
        if let id = query.seriesScoped.providerIDs.providerID(.tvmaze).flatMap(Int.init), id > 0 {
            return await MetadataHTTP.get(Show.self, url: URL(string: "https://api.tvmaze.com/shows/\(id)")!)
        }
        for url in Self.lookupURLs(for: known) {
            if let show = await MetadataHTTP.get(Show.self, url: url) { return show }
        }
        do {
            return try await searchShow(for: query, known: known)
        } catch MetadataDiscoveryHTTPError.status(404, _), is CancellationError {
            return nil
        } catch {
            PlozzLog.networking.error("TVmaze show search failed.")
            return nil
        }
    }

    private func searchShow(for query: MetadataQuery, known: ShowIdentity) async throws -> Show? {
        guard let escaped = metadataEscaped(query.title) else { return nil }
        func consistent(_ show: Show) -> Bool {
            Self.isConsistentIdentity(candidateIMDb: show.externals?.imdb,
                                      candidateTVDB: show.externals?.thetvdb, known: known)
        }
        if let year = query.year {
            let url = URL(string: "https://api.tvmaze.com/search/shows?q=\(escaped)")!
            let hits = try await http.decode([SearchHit].self, from: URLRequest(url: url))
            let title = MediaItemIdentity.normalizedTitle(query.title)
            for hit in hits {
                let show = hit.show
                guard let premiere = show.premiered, Int(premiere.prefix(4)) == year,
                      let name = show.name, MediaItemIdentity.normalizedTitle(name) == title,
                      consistent(show) else { continue }
                return show
            }
            return nil
        }
        let url = URL(string: "https://api.tvmaze.com/singlesearch/shows?q=\(escaped)")!
        let show = try await http.decode(Show.self, from: URLRequest(url: url))
        return consistent(show) ? show : nil
    }

    static func lookupURLs(for known: ShowIdentity) -> [URL] {
        var urls: [URL] = []
        if let imdb = known.imdb, isIMDbID(imdb),
           let url = URL(string: "https://api.tvmaze.com/lookup/shows?imdb=\(imdb)") {
            urls.append(url)
        }
        if let tvdb = known.tvdb, Int(tvdb) != nil,
           let url = URL(string: "https://api.tvmaze.com/lookup/shows?thetvdb=\(tvdb)") {
            urls.append(url)
        }
        return urls
    }

    static func showIdentity(for query: MetadataQuery) -> ShowIdentity {
        let ids = query.providerIDs
        switch query.kind {
        case .season, .episode:
            return ShowIdentity(
                imdb: ids.providerID(.seriesImdb)?.nonEmptyOrNil,
                tvdb: ids.providerID(.seriesTvdb)?.nonEmptyOrNil
            )
        default:
            return ShowIdentity(
                imdb: ids.providerID(.imdb)?.nonEmptyOrNil,
                tvdb: ids.providerID(.tvdb)?.nonEmptyOrNil
            )
        }
    }

    struct ShowIdentity: Equatable {
        var imdb: String?
        var tvdb: String?
    }

    /// Servers may store a TVDB slug where TVmaze reports a numeric ID. Comparing them as
    /// conflicting IDs would reject every candidate.
    static func isConsistentIdentity(
        candidateIMDb: String?,
        candidateTVDB: Int?,
        known: ShowIdentity
    ) -> Bool {
        if let mine = known.imdb, let theirs = candidateIMDb?.nonEmptyOrNil,
           Self.isIMDbID(mine), Self.isIMDbID(theirs),
           mine.caseInsensitiveCompare(theirs) != .orderedSame {
            return false
        }
        if let mine = known.tvdb.flatMap(Int.init), let theirs = candidateTVDB, mine != theirs {
            return false
        }
        return true
    }

    static func isIMDbID(_ value: String) -> Bool {
        value.count > 2 && value.lowercased().hasPrefix("tt")
            && value.dropFirst(2).allSatisfy(\.isNumber)
    }

    private func fetchEpisode(showID: Int, season: Int, episode: Int) async -> Episode? {
        guard let url = URL(string: "https://api.tvmaze.com/shows/\(showID)/episodebynumber?season=\(season)&number=\(episode)") else {
            return nil
        }
        return await MetadataHTTP.get(Episode.self, url: url)
    }

    public func upcomingEpisodes(_ query: MetadataQuery, limit: Int = 24) async -> TVmazeUpcoming? {
        guard query.contentType == .tvShow || query.contentType == .anime,
              let showID = await fetchShowID(for: query) else { return nil }

        async let listingTask = MetadataHTTP.get(
            [ListedEpisode].self,
            url: URL(string: "https://api.tvmaze.com/shows/\(showID)/episodes")!
        )
        async let showTask = MetadataHTTP.get(
            ShowWithSchedule.self,
            url: URL(string: "https://api.tvmaze.com/shows/\(showID)")!
        )
        let (listing, show) = await (listingTask, showTask)
        if query.scheduleStartDate != nil, listing == nil { return nil }

        let today = query.scheduleStartDate ?? Calendar.current.startOfDay(for: Date())
        let upcoming = Self.scheduledEpisodes(listing ?? [], showID: showID, startingAt: today, limit: limit)
        let cadence = AirCadence(
            weekdays: Self.weekdayIndices(from: show?.schedule?.days),
            airsTime: show?.schedule?.time?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
        )
        guard query.scheduleStartDate != nil || !upcoming.isEmpty || !cadence.isEmpty else { return nil }
        return TVmazeUpcoming(
            showID: showID,
            episodes: upcoming,
            cadence: cadence.isEmpty ? nil : cadence
        )
    }

    private static func scheduledEpisodes(
        _ listing: [ListedEpisode], showID: Int, startingAt today: Date, limit: Int
    ) -> [ProviderNextEpisode] {
        let sourceURL = URL(string: "https://api.tvmaze.com/shows/\(showID)")
        let upcoming = listing.compactMap { ep -> ProviderNextEpisode? in
            guard let resolved = Self.scheduleDate(
                airstamp: ep.airstamp,
                airdate: ep.airdate,
                airtime: ep.airtime
            ) else { return nil }
            guard ScheduleEntryPolicy.isRegularEpisode(seasonNumber: ep.season),
                  resolved.date >= today
            else { return nil }
            return ProviderNextEpisode(
                seasonNumber: ep.season,
                episodeNumber: ep.number,
                title: ep.name?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil,
                airDate: resolved.date,
                datePrecision: resolved.precision,
                sourceURL: sourceURL
            )
        }
        .sorted { $0.airDate < $1.airDate }
        .prefix(limit)

        return Array(upcoming)
    }

    /// When airtime is blank, TVmaze synthesizes airstamp at noon in the channel's time zone.
    /// Only the calendar day is reliable.
    static func scheduleDate(
        airstamp: String?,
        airdate: String?,
        airtime: String?
    ) -> (date: Date, precision: AirDatePrecision)? {
        if airtime?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
           let stamp = ScheduleDateParsing.instant(airstamp) {
            return (stamp, .dateAndTime)
        }
        if let day = ScheduleDateParsing.calendarDate(airdate) {
            return (day, .dateOnly)
        }
        return nil
    }

    static func weekdayIndices(from days: [String]?) -> [Int] {
        let order = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        return (days ?? []).compactMap { day in
            order.firstIndex(of: day.lowercased()).map { $0 + 1 }
        }.sorted()
    }

    public func nextEpisode(_ query: MetadataQuery) async -> TVmazeNextEpisode? {
        guard query.contentType == .tvShow, let showID = await fetchShowID(for: query) else { return nil }
        guard let url = URL(string: "https://api.tvmaze.com/shows/\(showID)?embed=nextepisode"),
              let show = await MetadataHTTP.get(ShowWithNext.self, url: url),
              let next = show.embedded?.nextepisode else { return nil }

        let airDate: Date
        let precision: AirDatePrecision
        if let stamp = ScheduleDateParsing.instant(next.airstamp) {
            airDate = stamp
            precision = .dateAndTime
        } else if let day = ScheduleDateParsing.calendarDate(next.airdate) {
            airDate = day
            precision = .dateOnly
        } else {
            return nil
        }

        let raw = ProviderNextEpisode(
            seasonNumber: next.season,
            episodeNumber: next.number,
            title: next.name?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil,
            airDate: airDate,
            datePrecision: precision,
            sourceURL: URL(string: "https://api.tvmaze.com/shows/\(showID)")
        )
        return TVmazeNextEpisode(showID: showID, next: raw)
    }

    private func fetchShowID(for query: MetadataQuery) async -> Int? {
        await fetchShow(for: query)?.id
    }

    private struct SearchHit: Decodable { let show: Show }

    private struct Show: Decodable {
        let id: Int
        let name: String?
        let premiered: String?
        let summary: String?
        let image: Image?
        let externals: Externals?
        struct Externals: Decodable {
            let imdb: String?
            let thetvdb: Int?
        }
    }

    private struct Episode: Decodable {
        let summary: String?
        let image: Image?
    }

    private struct ListedEpisode: Decodable {
        let season: Int?
        let number: Int?
        let name: String?
        let airdate: String?
        let airtime: String?
        let airstamp: String?
    }

    private struct ShowSchedule: Decodable {
        let days: [String]?
        let time: String?
    }

    private struct ShowWithSchedule: Decodable {
        let id: Int
        let schedule: ShowSchedule?
    }

    private struct ShowWithNext: Decodable {
        let embedded: Embedded?
        enum CodingKeys: String, CodingKey {
            case embedded = "_embedded"
        }
        struct Embedded: Decodable {
            let nextepisode: NextEpisode?
        }
        struct NextEpisode: Decodable {
            let season: Int?
            let number: Int?
            let name: String?
            let airstamp: String?
            let airdate: String?
        }
    }

    private struct Image: Decodable {
        let original: String?
    }
}

private extension String {
    var nonEmptyOrNil: String? { isEmpty ? nil : self }
}

public struct TVmazeEnrichmentProvider: MetadataEnrichmentProvider {
    public let id: MetadataSource = .tvmaze
    public let capabilities: Set<MetadataCapability> = [.externalIDs, .canonicalText, .episodeStill, .poster, .nextAiringEpisode]
    public let policy: ProviderPolicy
    private let client: any TVmazeEnriching

    public init(
        client: any TVmazeEnriching = TVmazeClient(),
        policy: ProviderPolicy = ProviderPolicy(version: 7)
    ) {
        self.client = client
        self.policy = policy
    }

    public func enrich(_ query: MetadataQuery, missing: Set<MetadataField>) async -> MetadataEnrichment {
        let wantsSchedule = missing.contains(.nextAiringEpisode)
        switch query.contentType {
        case .tvShow: break
        case .anime where wantsSchedule: break
        default: return MetadataEnrichment()
        }
        var out = MetadataEnrichment()

        if wantsSchedule {
            let now = Date()
            let listed: TVmazeUpcoming?
            if query.scheduleStartDate != nil {
                do {
                    listed = try await client.calendarEpisodes(query)
                    if listed == nil {
                        out.calendarScheduleNotFound = true
                    } else {
                        out.calendarScheduleAvailable = true
                        out.calendarScheduleComplete = true
                    }
                } catch {
                    PlozzLog.networking.debug("TVmaze calendar request unavailable")
                    out.calendarScheduleAvailable = false
                    listed = nil
                }
            } else {
                listed = await client.upcomingEpisodes(query, limit: 24)
            }
            if let listed, query.scheduleStartDate != nil || !listed.episodes.isEmpty {
                let identity = MediaIdentity.external(source: "tvmaze", value: String(listed.showID))
                let mapped = listed.episodes.map {
                    $0.upcomingEpisode(seriesIdentity: identity, source: .tvmaze, refreshedAt: now)
                }
                out.upcomingEpisodes = mapped
                out.upcomingEpisode = mapped.first
                out.cadence = listed.cadence
            } else if query.scheduleStartDate == nil, let schedule = await client.nextEpisode(query) {
                out.upcomingEpisode = schedule.next.upcomingEpisode(
                    seriesIdentity: .external(source: "tvmaze", value: String(schedule.showID)),
                    source: .tvmaze,
                    refreshedAt: now
                )
            }
        }

        let wantStill = missing.contains(.episodeThumbnail)
        let wantOverview = missing.contains(.overview)
        let wantsShowResolve = wantStill || wantOverview || missing.contains(.posterURL)
            || missing.contains { $0.rawValue.hasPrefix("providerID.") }
        guard wantsShowResolve, let resolved = await client.resolve(
            query, wantEpisodeStill: wantStill, wantOverview: wantOverview
        ) else { return out }

        let sourceURL = URL(string: "https://api.tvmaze.com/shows/\(resolved.showID)")
        if let imdb = resolved.imdbID {
            out.externalIDs["Imdb"] = SourcedValue(value: imdb, source: .tvmaze, sourceURL: sourceURL)
        }
        if let tvdb = resolved.tvdbID {
            out.externalIDs["Tvdb"] = SourcedValue(value: tvdb, source: .tvmaze, sourceURL: sourceURL)
        }
        if wantOverview, let overview = resolved.overview, !overview.isEmpty {
            out.overview = SourcedValue(value: overview, source: .tvmaze, sourceURL: sourceURL)
        }
        if missing.contains(.posterURL), let poster = resolved.posterURL {
            out.posterURL = SourcedValue(value: poster, source: .tvmaze, sourceURL: sourceURL)
        }
        if wantStill, let still = resolved.episodeStillURL {
            out.episodeStillURL = SourcedValue(value: still, source: .tvmaze, sourceURL: sourceURL)
        }
        return out
    }
}
