import Foundation
import CoreModels

public struct MetadataEnrichment: Sendable, Equatable, Codable {
    public var externalIDs: [String: SourcedValue<String>]
    public var title: SourcedValue<String>?
    public var overview: SourcedValue<String>?
    public var genres: SourcedValue<[String]>?
    public var tagline: SourcedValue<String>?
    public var posterURL: SourcedValue<URL>?
    public var logoURL: SourcedValue<URL>?
    public var episodeStillURL: SourcedValue<URL>?
    public var bannerURL: SourcedValue<URL>?
    public var score: SourcedValue<Double>?
    public var backdropCandidates: [SourcedValue<URL>]
    public var upcomingEpisode: UpcomingEpisode?
    public var upcomingEpisodes: [UpcomingEpisode]
    /// An empty calendar can be a successful lookup. False means the listing is unavailable and
    /// must remain retryable.
    public var calendarScheduleAvailable: Bool?
    public var calendarScheduleComplete: Bool?
    public var calendarScheduleNotFound: Bool?
    public var cast: SourcedValue<[MediaPerson]>?
    public var directors: SourcedValue<[MediaPerson]>?
    public var writers: SourcedValue<[MediaPerson]>?
    public var producers: SourcedValue<[MediaPerson]>?
    public var composers: SourcedValue<[MediaPerson]>?
    public var creditReferences: SourcedValue<[MediaPerson]>?
    public var studios: SourcedValue<[String]>?
    public var originalLanguage: SourcedValue<String>?
    public var seriesStatus: SourcedValue<MediaSeriesStatus>?
    public var catalogSeasonCount: SourcedValue<Int>?
    public var catalogEpisodeCount: SourcedValue<Int>?
    public var cadence: AirCadence?

    public init(
        externalIDs: [String: SourcedValue<String>] = [:],
        title: SourcedValue<String>? = nil,
        overview: SourcedValue<String>? = nil,
        genres: SourcedValue<[String]>? = nil,
        tagline: SourcedValue<String>? = nil,
        posterURL: SourcedValue<URL>? = nil,
        logoURL: SourcedValue<URL>? = nil,
        episodeStillURL: SourcedValue<URL>? = nil,
        bannerURL: SourcedValue<URL>? = nil,
        score: SourcedValue<Double>? = nil,
        backdropCandidates: [SourcedValue<URL>] = [],
        upcomingEpisode: UpcomingEpisode? = nil,
        upcomingEpisodes: [UpcomingEpisode] = [],
        cadence: AirCadence? = nil,
        cast: SourcedValue<[MediaPerson]>? = nil,
        directors: SourcedValue<[MediaPerson]>? = nil,
        writers: SourcedValue<[MediaPerson]>? = nil,
        producers: SourcedValue<[MediaPerson]>? = nil,
        composers: SourcedValue<[MediaPerson]>? = nil,
        studios: SourcedValue<[String]>? = nil,
        originalLanguage: SourcedValue<String>? = nil,
        seriesStatus: SourcedValue<MediaSeriesStatus>? = nil,
        catalogSeasonCount: SourcedValue<Int>? = nil,
        catalogEpisodeCount: SourcedValue<Int>? = nil,
        creditReferences: SourcedValue<[MediaPerson]>? = nil
    ) {
        self.externalIDs = externalIDs
        self.title = title
        self.overview = overview
        self.genres = genres
        self.tagline = tagline
        self.posterURL = posterURL
        self.logoURL = logoURL
        self.episodeStillURL = episodeStillURL
        self.bannerURL = bannerURL
        self.score = score
        self.backdropCandidates = backdropCandidates
        self.upcomingEpisode = upcomingEpisode
        self.upcomingEpisodes = upcomingEpisodes
        self.cadence = cadence
        self.cast = cast
        self.directors = directors
        self.writers = writers
        self.producers = producers
        self.composers = composers
        self.creditReferences = creditReferences
        self.studios = studios
        self.originalLanguage = originalLanguage
        self.seriesStatus = seriesStatus
        self.catalogSeasonCount = catalogSeasonCount
        self.catalogEpisodeCount = catalogEpisodeCount
    }

    public var isEmpty: Bool {
        externalIDs.isEmpty && title == nil && overview == nil && genres == nil
            && tagline == nil && posterURL == nil && logoURL == nil
            && episodeStillURL == nil && bannerURL == nil && score == nil
            && backdropCandidates.isEmpty && upcomingEpisode == nil
            && upcomingEpisodes.isEmpty && calendarScheduleAvailable != true
            && calendarScheduleNotFound != true && cast == nil && cadence == nil
            && directors == nil && writers == nil && producers == nil && composers == nil && studios == nil
            && creditReferences == nil
            && originalLanguage == nil && seriesStatus == nil
            && catalogSeasonCount == nil && catalogEpisodeCount == nil
    }

    public var homeHero: SourcedValue<URL>? { backdropCandidates.first }

    public var detailBackdrop: SourcedValue<URL>? {
        backdropCandidates.count >= 2 ? backdropCandidates[1] : backdropCandidates.first
    }

    public var filledFields: Set<MetadataField> {
        var fields: Set<MetadataField> = []
        for key in externalIDs.keys { fields.insert(.providerID(key)) }
        if title != nil { fields.insert(.title) }
        if overview != nil { fields.insert(.overview) }
        if genres != nil { fields.insert(.genres) }
        if tagline != nil { fields.insert(.taglines) }
        if posterURL != nil { fields.insert(.posterURL) }
        if logoURL != nil { fields.insert(.logoURL) }
        if episodeStillURL != nil { fields.insert(.episodeThumbnail) }
        if !backdropCandidates.isEmpty {
            fields.formUnion([.backdropURL, .homeHero, .detailBackdrop])
        }
        // A single next episode isn't a complete calendar.
        if !upcomingEpisodes.isEmpty || calendarScheduleComplete == true { fields.insert(.nextAiringEpisode) }
        if cast != nil { fields.insert(.cast) }
        if directors != nil { fields.insert(.directors) }
        if writers != nil { fields.insert(.writers) }
        if producers != nil { fields.insert(.producers) }
        if composers != nil { fields.insert(.composers) }
        if studios != nil { fields.insert(.studios) }
        if originalLanguage != nil { fields.insert(.originalLanguage) }
        if seriesStatus != nil { fields.insert(.seriesStatus) }
        if catalogSeasonCount != nil { fields.insert(.catalogSeasonCount) }
        if catalogEpisodeCount != nil { fields.insert(.catalogEpisodeCount) }
        return fields
    }

    public mutating func fillMissing(
        from other: MetadataEnrichment,
        skipping present: Set<MetadataField> = []
    ) {
        for (key, value) in other.externalIDs {
            let field = MetadataField.providerID(key)
            guard !present.contains(field), externalIDs[key] == nil else { continue }
            externalIDs[key] = value
        }
        fill(&title, from: other.title, field: .title, present: present)
        fill(&overview, from: other.overview, field: .overview, present: present)
        fill(&genres, from: other.genres, field: .genres, present: present)
        fill(&tagline, from: other.tagline, field: .taglines, present: present)
        fill(&posterURL, from: other.posterURL, field: .posterURL, present: present)
        fill(&logoURL, from: other.logoURL, field: .logoURL, present: present)
        fill(&episodeStillURL, from: other.episodeStillURL, field: .episodeThumbnail, present: present)
        fill(&cast, from: other.cast, field: .cast, present: present)
        fill(&directors, from: other.directors, field: .directors, present: present)
        fill(&writers, from: other.writers, field: .writers, present: present)
        fill(&producers, from: other.producers, field: .producers, present: present)
        fill(&composers, from: other.composers, field: .composers, present: present)
        if creditReferences == nil { creditReferences = other.creditReferences }
        fill(&studios, from: other.studios, field: .studios, present: present)
        fill(&originalLanguage, from: other.originalLanguage, field: .originalLanguage, present: present)
        fill(&seriesStatus, from: other.seriesStatus, field: .seriesStatus, present: present)
        fill(&catalogSeasonCount, from: other.catalogSeasonCount, field: .catalogSeasonCount, present: present)
        fill(&catalogEpisodeCount, from: other.catalogEpisodeCount, field: .catalogEpisodeCount, present: present)
        if bannerURL == nil { bannerURL = other.bannerURL }
        if score == nil { score = other.score }
        if !present.contains(.nextAiringEpisode) {
            if other.calendarScheduleAvailable == true,
               calendarScheduleAvailable != false || other.calendarScheduleComplete == true {
                calendarScheduleAvailable = true
            }
            if other.calendarScheduleAvailable == false, calendarScheduleComplete != true {
                calendarScheduleAvailable = false
            }
            if other.calendarScheduleNotFound == true { calendarScheduleNotFound = true }
            if other.calendarScheduleComplete == true, calendarScheduleComplete != true {
                calendarScheduleComplete = true
                upcomingEpisodes = other.upcomingEpisodes
                if let airing = upcomingEpisode, let id = airing.aniListAiringID {
                    reconcileBroadcast(airing, id: id)
                }
                upcomingEpisode = upcomingEpisodes.first ?? other.upcomingEpisode
                cadence = other.cadence
            } else if !other.upcomingEpisodes.isEmpty, upcomingEpisodes.isEmpty {
                upcomingEpisodes = other.upcomingEpisodes
                upcomingEpisode = other.upcomingEpisode ?? upcomingEpisode
                cadence = other.cadence ?? cadence
            } else if upcomingEpisode == nil {
                upcomingEpisode = other.upcomingEpisode
                cadence = other.cadence
            }
        }
        if backdropCandidates.isEmpty,
           !present.contains(.backdropURL),
           !other.backdropCandidates.isEmpty {
            backdropCandidates = other.backdropCandidates
        }
    }

    private mutating func reconcileBroadcast(_ airing: UpcomingEpisode, id: Int) {
        let episodes = upcomingEpisodes
        func distance(_ index: Int) -> TimeInterval {
            abs(episodes[index].airDate.timeIntervalSince(airing.airDate))
        }
        // A split season can restart numbering on AniList alone.
        let number = airing.episodeNumber ?? airing.absoluteEpisodeNumber
        let nearby = episodes.indices.filter { distance($0) <= 36 * 3600 }
        let numbered = nearby.filter { number != nil && episodes[$0].episodeNumber == number }
        let broadcasts = nearby.filter { index in
            let tolerance: TimeInterval = episodes[index].datePrecision == .dateOnly ? 24 * 3600 : 2 * 3600
            return distance(index) < tolerance
        }
        if let match = numbered.min(by: { distance($0) < distance($1) })
            ?? (broadcasts.count == 1 ? broadcasts.first : nil) {
            upcomingEpisodes[match].aniListAiringID = id
            return
        }
        // A tentative premiere can move by a week.
        if airing.episodeNumber == 1, let last = episodes.last,
           last.episodeNumber == 1, (last.seasonNumber ?? 0) > 1, last.datePrecision == .dateOnly,
           last.airDate > airing.refreshedAt, last.airDate < airing.airDate,
           airing.airDate.timeIntervalSince(last.airDate) < 8 * 86_400,
           episodes.dropLast().allSatisfy({ $0.airDate < airing.refreshedAt }) {
            var premiere = airing
            premiere.seasonNumber = last.seasonNumber
            upcomingEpisodes[episodes.count - 1] = premiere
            return
        }
        let index = upcomingEpisodes.firstIndex { $0.airDate > airing.airDate } ?? upcomingEpisodes.endIndex
        upcomingEpisodes.insert(airing, at: index)
    }

    private func fill<Value>(
        _ slot: inout SourcedValue<Value>?,
        from incoming: SourcedValue<Value>?,
        field: MetadataField,
        present: Set<MetadataField>
    ) {
        guard slot == nil, !present.contains(field), let incoming else { return }
        slot = incoming
    }
}
