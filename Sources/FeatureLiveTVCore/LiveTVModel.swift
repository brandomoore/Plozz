import CoreModels
import CoreNetworking
import Foundation
import MetadataKit
import Observation
import os

public enum LiveTVSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case iptv
    case jellyfin
    case plex
    case emby
    case plozz

    public var id: String { rawValue }
}

public enum LiveTVScenario: String, CaseIterable, Identifiable, Sendable {
    case noGuide
    case mixedGuide
    case fullGuide
    case staleGuide
    case failedGuide

    public var id: String { rawValue }
}

public enum LiveTVSort: String, CaseIterable, Identifiable, Sendable {
    case channelNumber
    case name

    public var id: String { rawValue }
}

public enum LiveTVDataError: Error {
    case duplicateChannelID
    case invalidProgram
}

public enum LiveTVPreferencesIssue: Equatable, Sendable {
    case loadFailed
    case saveFailed
}

public struct LiveTVChannel: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let number: Int
    public let providerNumber: String?
    public var displayNumber: String { providerNumber ?? String(number) }
    public private(set) var name: String
    public let category: String
    public let symbol: String
    public let accent: Int
    public let source: LiveTVSource
    public let tagline: String
    public let logoURL: URL?
    public let streamURL: URL?
    public let logoNeedsDarkBackground: Bool
    public private(set) var guideID: String?
    public private(set) var guideName: String?

    fileprivate func applyingName(_ replacement: String?) -> Self {
        guard source == .iptv, let replacement else { return self }
        var copy = self
        copy.name = replacement
        copy.guideName = replacement
        return copy
    }
    func droppingGuideID() -> Self {
        var copy = self
        copy.guideID = nil
        return copy
    }

    func labelled(_ reading: LiveTVCountryConvention.Reading) -> Self {
        var copy = self
        copy.name = reading.name
        copy.country = reading.country
        return copy
    }
    public let httpHeaders: [String: String]
    public let playlistSourceID: String?
    public let language: String?
    public private(set) var country: String?
    public let groups: [String]?
    public let plozzChannelMood: LibraryChannelArtworkMood?
    public let replayAvailability: LiveTVReplayAvailability?

    public func canReplay(_ program: LiveTVProgram, at now: Date) -> Bool {
        replayInterval(for: program, at: now) != nil
    }

    func replayInterval(for program: LiveTVProgram, at now: Date) -> DateInterval? {
        guard source == .iptv, program.channelID == id, program.libraryItem == nil else { return nil }
        return replayAvailability?.playableInterval(start: program.start, end: program.end, at: now)
    }
    public let guideLogoURL: URL?
    public let tags: [IPTVChannelTag]
    public let eventSlot: LiveTVEventSlot?
    public let loopTitle: String?
    public var isAdult: Bool
    private enum CodingKeys: String, CodingKey {
        case id, number, providerNumber, name, category, symbol, accent, source, tagline, logoURL, streamURL
        case logoNeedsDarkBackground, guideID, guideName, httpHeaders, playlistSourceID
        case language, country, groups, plozzChannelMood, replayAvailability, guideLogoURL, isAdult
    }
    public var isSectionMarker: Bool {
        guard source == .iptv, IPTVChannelName.opensLikeSectionMarker(name) else { return false }
        return categories.contains { IPTVChannelName.isSectionMarker(name: name, groupTitle: $0) }
    }
    public var languages: [String] { Self.metadataValues(language) }
    public var countries: [String] { Self.metadataValues(country) }
    public var categories: [String] { groups?.isEmpty == false ? (groups ?? []) : [category] }
    public var configuredSourceID: String? { playlistSourceID }
    public var organizationMetadata: LiveTVChannelOrganizationMetadata? {
        organizationMetadata(values: Self.metadataValues)
    }

    fileprivate func organizationMetadata(values: (String?) -> [String]) -> LiveTVChannelOrganizationMetadata? {
        guard source == .iptv else { return nil }
        return .init(sourceID: configuredSourceID, categories: categories, countries: values(country), languages: values(language))
    }

    public init(
        id: String,
        number: Int,
        name: String,
        category: String,
        symbol: String,
        accent: Int,
        source: LiveTVSource,
        tagline: String,
        logoURL: URL? = nil,
        streamURL: URL? = nil,
        logoNeedsDarkBackground: Bool = false,
        guideID: String? = nil,
        guideName: String? = nil,
        httpHeaders: [String: String] = [:],
        playlistSourceID: String? = nil,
        configuredSourceID: String? = nil,
        language: String? = nil,
        country: String? = nil,
        groups: [String]? = nil,
        plozzChannelMood: LibraryChannelArtworkMood? = nil,
        tags: [IPTVChannelTag] = [],
        eventSlot: LiveTVEventSlot? = nil,
        guideLogoURL: URL? = nil,
        loopTitle: String? = nil,
        replayAvailability: LiveTVReplayAvailability? = nil,
        providerNumber: String? = nil,
        isAdult: Bool = false
    ) {
        precondition((0...5).contains(accent), "Live TV fixture accent must be between 0 and 5.")
        self.id = id
        self.number = number
        self.providerNumber = providerNumber
        self.name = name
        self.category = category
        self.symbol = symbol
        self.accent = accent
        self.source = source
        self.tagline = tagline
        self.logoURL = logoURL
        self.streamURL = streamURL
        self.logoNeedsDarkBackground = logoNeedsDarkBackground
        self.guideID = guideID
        self.guideName = guideName
        self.httpHeaders = httpHeaders
        self.playlistSourceID = configuredSourceID ?? playlistSourceID
        self.language = language
        self.country = country
        self.groups = groups
        self.plozzChannelMood = plozzChannelMood
        self.replayAvailability = replayAvailability
        self.tags = tags
        self.eventSlot = eventSlot
        self.guideLogoURL = guideLogoURL
        self.loopTitle = loopTitle
        self.isAdult = isAdult
    }

    public func withNumber(_ number: Int) -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: number, name: name, category: category, symbol: symbol, accent: accent, source: source,
            tagline: tagline, logoURL: logoURL, streamURL: streamURL, logoNeedsDarkBackground: logoNeedsDarkBackground,
            guideID: guideID, guideName: guideName, httpHeaders: httpHeaders, playlistSourceID: playlistSourceID,
            language: language, country: country, groups: groups, plozzChannelMood: plozzChannelMood, tags: tags,
            eventSlot: eventSlot, guideLogoURL: guideLogoURL, loopTitle: loopTitle,
            replayAvailability: replayAvailability, providerNumber: providerNumber, isAdult: isAdult
        )
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(String.self, forKey: .id), number: try values.decode(Int.self, forKey: .number),
            name: try values.decode(String.self, forKey: .name), category: try values.decode(String.self, forKey: .category),
            symbol: try values.decode(String.self, forKey: .symbol), accent: try values.decode(Int.self, forKey: .accent),
            source: try values.decode(LiveTVSource.self, forKey: .source),
            tagline: try values.decode(String.self, forKey: .tagline),
            logoURL: try values.decodeIfPresent(URL.self, forKey: .logoURL),
            streamURL: try values.decodeIfPresent(URL.self, forKey: .streamURL),
            logoNeedsDarkBackground: try values.decode(Bool.self, forKey: .logoNeedsDarkBackground),
            guideID: try values.decodeIfPresent(String.self, forKey: .guideID),
            guideName: try values.decodeIfPresent(String.self, forKey: .guideName),
            httpHeaders: try values.decode([String: String].self, forKey: .httpHeaders),
            playlistSourceID: try values.decodeIfPresent(String.self, forKey: .playlistSourceID),
            language: try values.decodeIfPresent(String.self, forKey: .language),
            country: try values.decodeIfPresent(String.self, forKey: .country),
            groups: try values.decodeIfPresent([String].self, forKey: .groups),
            plozzChannelMood: try values.decodeIfPresent(LibraryChannelArtworkMood.self, forKey: .plozzChannelMood),
            guideLogoURL: try values.decodeIfPresent(URL.self, forKey: .guideLogoURL),
            replayAvailability: try values.decodeIfPresent(LiveTVReplayAvailability.self, forKey: .replayAvailability),
            providerNumber: try values.decodeIfPresent(String.self, forKey: .providerNumber),
            isAdult: try values.decodeIfPresent(Bool.self, forKey: .isAdult) ?? false
        )
    }

    static func metadataValues(_ value: String?) -> [String] {
        (value ?? "").split { $0 == ";" || $0 == "," || $0 == "/" }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}

public struct LiveTVProgram: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let channelID: String
    public let title: String
    public let subtitle: String
    public let start: Date
    public let end: Date
    public let details: LiveTVProgramDetails?
    public let libraryItem: LibraryChannelItem?

    public static let loopTag = "24/7"
    private static let loopIDPrefix = "plozz-loop-"
    public static func loopID(channelID: String) -> String { loopIDPrefix + channelID }
    public var isContinuousLoop: Bool { id.hasPrefix(Self.loopIDPrefix) }

    public init(
        id: String,
        channelID: String,
        title: String,
        subtitle: String,
        start: Date,
        end: Date,
        details: LiveTVProgramDetails? = nil,
        libraryItem: LibraryChannelItem? = nil
    ) {
        self.id = id
        self.channelID = channelID
        self.title = title
        self.subtitle = subtitle
        self.start = start
        self.end = end
        self.details = details
        self.libraryItem = libraryItem
    }

    public func progress(at date: Date) -> Double {
        let duration = end.timeIntervalSince(start)
        guard duration > 0 else { return date < start ? 0 : 1 }
        return min(max(date.timeIntervalSince(start) / duration, 0), 1)
    }
}

extension LiveTVChannel {
    public func playerItem(program: LiveChannelProgramInfo?, resolvedLogoURL: URL?) -> LiveChannelOnNowItem {
        LiveChannelOnNowItem(
            channelID: id, channelName: name, number: number, logoURL: resolvedLogoURL,
            plozzChannelID: source == .plozz ? id : nil,
            plozzChannelMood: source == .plozz ? plozzChannelMood : nil, program: program
        )
    }

    public func playerItem(program: LiveChannelProgramInfo?, logoURL: URL? = nil) -> LiveChannelOnNowItem {
        LiveChannelOnNowItem(
            channelID: id, channelName: name, number: number, logoURL: logoURL ?? displayedLogoURL,
            plozzChannelID: source == .plozz ? id : nil,
            plozzChannelMood: source == .plozz ? plozzChannelMood : nil, program: program
        )
    }
}

extension LiveTVProgram {
    public var playerInfo: LiveChannelProgramInfo {
        LiveChannelProgramInfo(
            title: title,
            subtitle: subtitle.isEmpty ? details?.episode : subtitle,
            description: details?.description,
            start: start, end: end,
            artworkURL: details?.artworkURL
        )
    }
}

public struct LiveTVProgramDetails: Codable, Equatable, Sendable {
    public var description: String?
    public var episode: String?
    public var categories: [String]
    public var languages: [String]
    public var rating: String?
    public var artworkURL: URL?
    public var endWasInferred: Bool

    var retainedTextBytes: Int {
        var count = description?.utf8.count ?? 0
        count += categories.reduce(0) { $0 + $1.utf8.count }
        count += languages.reduce(0) { $0 + $1.utf8.count }
        count += episode?.utf8.count ?? 0
        count += rating?.utf8.count ?? 0
        count += artworkURL?.absoluteString.utf8.count ?? 0
        return count
    }

    public init(
        description: String? = nil, episode: String? = nil, categories: [String] = [],
        languages: [String] = [], rating: String? = nil, artworkURL: URL? = nil,
        endWasInferred: Bool = false
    ) {
        self.description = description
        self.episode = episode
        self.categories = categories
        self.languages = languages
        self.rating = rating
        self.artworkURL = artworkURL
        self.endWasInferred = endWasInferred
    }
}

@MainActor
@Observable
private final class LiveTVPreferencesState {
    var recentChannelIDs: [String] = []
    var favoriteIDs: Set<String> = []
    var favoriteMultiviews: [LiveTVMultiviewFavorite] = []
    var favoriteOrder: [String] = []
    var favoriteChannels: [LiveTVHiddenChannel] = []
    var channelOverrides: [String: LiveTVChannelMetadataOverride] = [:]
    var hiddenChannels: [LiveTVHiddenChannel] = []
    var cleanChannelNames = LiveTVViewSettings().cleanChannelNames
    var issue: LiveTVPreferencesIssue?
}

@MainActor
@Observable
private final class LiveTVDeduplicationState {
    var deduplicateChannels = false
    var providerPriority: [String] = []
    var logicalChannels: [LiveTVLogicalChannel] = []
}

@MainActor
@Observable
private final class LiveTVGuideState {
    var programs: [String: [LiveTVProgram]] = [:]
    var knownChannelIDs: Set<String> = []
    var pendingChannelIDs: Set<String> = []
    var discontinuedChannelIDs: Set<String> = []
}

@MainActor
@Observable
private final class LiveTVPrototypeLogoState {
    var urls: [LiveTVChannelLogoKey: URL] = [:]
    var revision = 0
    var regionRevision = 0
    var crests: [LiveTVChannelLogoKey: [URL?]] = [:]
}

private struct LiveTVCatalogIndex<Entry: Identifiable> {
    var entries: [Entry]
    var ordinals: [Entry.ID: Int]

    init(_ entries: [Entry] = []) {
        self.entries = entries
        ordinals = Dictionary(uniqueKeysWithValues: entries.enumerated().lazy.map { ($0.element.id, $0.offset + 1) })
    }

    subscript(id: Entry.ID) -> Entry? {
        guard let ordinal = ordinals[id] else { return nil }
        return entries[ordinal - 1]
    }

    mutating func replacePrefix(_ replacement: [Entry]) -> Bool {
        guard replacement.count <= entries.count else { return false }
        for index in replacement.indices {
            ordinals.removeValue(forKey: entries[index].id)
        }
        for index in replacement.indices {
            entries[index] = replacement[index]
            ordinals[replacement[index].id] = index + 1
        }
        return true
    }
}

extension LiveTVCatalogIndex: Sendable where Entry: Sendable, Entry.ID: Sendable {}

public struct LiveTVBrowseCategory: Identifiable, Equatable, Sendable {
    public let name: String
    public let channelCount: Int
    public var id: String { name }
}

@MainActor
@Observable
private final class LiveTVSearchGuideState {
    var guide: LiveTVSearchGuide?
    var searchesMyChannels = false
}

@Observable
private final class LiveTVLineupRevisionState {
    var channelsRevision = 0
    var guideChannelsRevision = 0
    var lineupRevision = 0
    var listingsRevision = 0
    var catalogRevision = 0
    var includesLibraryChannels = false
}

@MainActor
@Observable
public final class LiveTVModel {
    public let reminders = LiveTVReminderSession()

    public var favoriteMultiviews: [LiveTVMultiviewFavorite] { preferences.favoriteMultiviews }
    public var cleanChannelNames: Bool {
        get { preferences.cleanChannelNames }
        set {
            guard preferences.cleanChannelNames != newValue else { return }
            preferences.cleanChannelNames = newValue
            #if !os(tvOS)
            rebuildCatalog()
            #endif
        }
    }

    @discardableResult
    public func saveMultiviewFavorite(_ favorite: LiveTVMultiviewFavorite) -> Bool {
        guard favorite.isValid else {
            preferencesIssue = .saveFailed
            return false
        }
        var updated = favoriteMultiviews
        updated.removeAll { $0.id == favorite.id }
        updated.append(favorite)
        return persistMultiviewFavorites(updated)
    }

    @discardableResult
    public func removeMultiviewFavorite(_ id: String) -> Bool {
        persistMultiviewFavorites(favoriteMultiviews.filter { $0.id != id })
    }

    private func persistMultiviewFavorites(_ favorites: [LiveTVMultiviewFavorite]) -> Bool {
        persistPreferences(LiveTVPreferences(
            favoriteIDs: preferences.favoriteIDs, recentChannelIDs: recentChannelIDs, hiddenChannels: hiddenChannels,
            favoriteOrder: favoriteOrder, favoriteChannels: favoriteChannels, channelOverrides: channelOverrides,
            browse: browsePreferences, favoriteMultiviews: favorites, organization: organization))
    }

    public var query: String = "" {
        didSet {
            guard query != oldValue else { return }
            refreshVisibleChannels(refreshCategoryCounts: false)
        }
    }

    public var category: String? {
        didSet {
            guard category != oldValue else { return }
            refreshVisibleChannels(refreshCategoryCounts: false)
        }
    }

    public var source: LiveTVSource? {
        didSet {
            guard source != oldValue else { return }
            refreshVisibleChannels()
        }
    }

    public var language: String? {
        didSet { if language != oldValue { refreshVisibleChannels() } }
    }
    public var country: String? {
        didSet { if country != oldValue { refreshVisibleChannels() } }
    }

    public var playlistSourceID: String? {
        didSet {
            guard playlistSourceID != oldValue else { return }
            refreshVisibleChannels()
        }
    }

    public var configuredSourceID: String? {
        get { playlistSourceID }
        set { playlistSourceID = newValue }
    }

    public var favoritesOnly = false {
        didSet {
            guard favoritesOnly != oldValue else { return }
            refreshVisibleChannels()
        }
    }

    public var guideOnly = false {
        didSet {
            guard guideOnly != oldValue else { return }
            refreshVisibleChannels()
        }
    }

    public var searchesMyChannels: Bool {
        get { searchGuideState.searchesMyChannels }
        set {
            guard newValue != searchGuideState.searchesMyChannels else { return }
            searchGuideState.searchesMyChannels = newValue
            guard favoriteFilters.selectedFilterID != nil else { return }
            refreshVisibleChannels()
        }
    }

    public var showsRecentChannels = true {
        didSet {
            guard showsRecentChannels != oldValue else { return }
            refreshGuideChannels()
        }
    }

    private let deduplicationState = LiveTVDeduplicationState()

    public var deduplicateChannels: Bool {
        get { deduplicationState.deduplicateChannels }
        set {
            guard deduplicationState.deduplicateChannels != newValue else { return }
            deduplicationState.deduplicateChannels = newValue
            preparedBuild = nil
            rebuildCatalog()
        }
    }

    public var providerPriority: [String] {
        get { deduplicationState.providerPriority }
        set {
            let sanitized = LiveTVViewSettings.sanitizedProviderPriority(newValue)
            guard deduplicationState.providerPriority != sanitized else { return }
            deduplicationState.providerPriority = sanitized
            if deduplicationState.deduplicateChannels {
                preparedBuild = nil
                rebuildCatalog()
            }
        }
    }

    public private(set) var logicalChannels: [LiveTVLogicalChannel] {
        get { deduplicationState.logicalChannels }
        set { deduplicationState.logicalChannels = newValue }
    }
    @ObservationIgnored private var logicalByChannelID: [String: LiveTVLogicalChannel] = [:]
    @ObservationIgnored private var rawChannelsByID = LiveTVCatalogIndex<LiveTVChannel>()

    public var sort: LiveTVSort = .channelNumber {
        didSet {
            guard sort != oldValue else { return }
            refreshVisibleChannels(refreshCategoryCounts: false)
        }
    }

    public var scenario: LiveTVScenario {
        didSet {
            if guideOnly && scenario != oldValue { refreshVisibleChannels() }
        }
    }

    public var isLargeCatalog: Bool {
        didSet {
            guard isLargeCatalog != oldValue else { return }
            rebuildCatalog()
        }
    }

    private struct FilteredCatalog: Sendable {
        let channels: [LiveTVChannel]
        let categories: [String]
        var categoryCounts: [String: Int] = [:]
        var totalCount = 0
        var lineupCount = 0
        var activeEventCount = 0
        var candidatesExamined = 0
    }
    private var filteredCatalog = FilteredCatalog(channels: [], categories: [])
    public var showsEvents: Bool { category == LiveTVEventSlotClassifier.filterName }
    public var activeEventCount: Int { filteredCatalog.activeEventCount }
    var filterCandidatesExamined: Int { filteredCatalog.candidatesExamined }
    var filterCountPassesOnMainActor: Int { favoriteFilters.mainActorCountPasses }
    public var visibleChannels: [LiveTVChannel] { filteredCatalog.channels }
    public var myChannelsLineupCount: Int { filteredCatalog.lineupCount }
    public var matchingCategories: [String] { filteredCatalog.categories }
    public var browsingCategories: [LiveTVBrowseCategory] {
        let summary = provisionalBrowse ?? browseSummary
        return summary.categories.compactMap { name in
            guard let count = summary.categoryCounts[name], count > 0 else { return nil }
            return LiveTVBrowseCategory(name: name, channelCount: count)
        }
    }
    public private(set) var provisionalBrowse: LiveTVBrowseSummary? {
        get { organizationState.provisionalBrowse }
        set { organizationState.provisionalBrowse = newValue }
    }
    public func setProvisionalBrowse(_ summary: LiveTVBrowseSummary?) {
        if provisionalBrowse != summary { provisionalBrowse = summary }
    }
    public var browseSummary: LiveTVBrowseSummary {
        LiveTVBrowseSummary(
            categories: categories, categoryCounts: filteredCatalog.categoryCounts,
            totalCount: filteredCatalog.totalCount
        )
    }
    public var matchingCategoryResults: [LiveTVBrowseCategory] {
        matchingCategories.map { LiveTVBrowseCategory(name: $0, channelCount: categoryChannelCount($0)) }
    }
    public func categoryChannelCount(_ category: String?) -> Int {
        let summary = provisionalBrowse ?? browseSummary
        return category.map { summary.categoryCounts[$0, default: 0] } ?? summary.totalCount
    }
    @ObservationIgnored private let lineupRevisions = LiveTVLineupRevisionState()

    public private(set) var guideChannels: [LiveTVGuideChannel] = [] {
        didSet { lineupRevisions.guideChannelsRevision &+= 1 }
    }
    public var guideChannelsRevision: Int { lineupRevisions.guideChannelsRevision }
    @ObservationIgnored private var orderedGuideRowIDs: [LiveTVGuideRowID] = []
    @ObservationIgnored private var guideEntries = LiveTVCatalogIndex<LiveTVGuideChannel>()
    public var guideRowIDs: [LiveTVGuideRowID] {
        _ = guideChannels
        return orderedGuideRowIDs
    }

    public func guideEntry(for row: LiveTVGuideRowID) -> LiveTVGuideChannel? {
        _ = lineupRevisions.guideChannelsRevision
        return guideEntries[row]
    }

    public func guideRowIndex(near row: LiveTVGuideRowID?) -> Int? {
        _ = guideChannels
        guard let row else { return nil }
        if let ordinal = guideEntries.ordinals[row] { return ordinal - 1 }
        for section in [LiveTVGuideSection.airing, .recent, .favorites, .channels] {
            if let ordinal = guideEntries.ordinals[.init(channelID: row.channelID, section: section)] {
                return ordinal - 1
            }
        }
        return nil
    }
    private let preferences = LiveTVPreferencesState()
    public private(set) var recentChannelIDs: [String] {
        get { preferences.recentChannelIDs }
        set { preferences.recentChannelIDs = newValue }
    }
    @ObservationIgnored private var precomputedIncludesLibraryChannels: Bool?
    public private(set) var channels: [LiveTVChannel] = [] {
        didSet {
            lineupRevisions.channelsRevision &+= 1
            if let precomputed = precomputedIncludesLibraryChannels {
                precomputedIncludesLibraryChannels = nil
                lineupRevisions.includesLibraryChannels = precomputed
            } else {
                lineupRevisions.includesLibraryChannels = channels.contains { $0.source == .plozz }
            }
        }
    }
    public var channelsRevision: Int { lineupRevisions.channelsRevision }
    public var lineupRevision: Int { lineupRevisions.lineupRevision }
    public var listingsRevision: Int { lineupRevisions.listingsRevision }
    public var includesLibraryChannels: Bool { lineupRevisions.includesLibraryChannels }
    public private(set) var catalogRevision: Int {
        get { lineupRevisions.catalogRevision }
        set { lineupRevisions.catalogRevision = newValue }
    }
    @ObservationIgnored public var onProgramChannelsChanged: ((Set<String>) -> Void)?
    @ObservationIgnored public var onProgramsChanged: ((Set<String>) -> Void)?
    @ObservationIgnored var filterCountTask: Task<Void, Never>?
    @ObservationIgnored var allowsAdultChannelsCheck: (@MainActor () -> Bool)?
    public var allowsAdultChannels = false {
        didSet {
            guard allowsAdultChannels != oldValue else { return }
            refreshOrganization()
        }
    }
    private var effectiveAllowsAdultChannels: Bool {
        allowsAdultChannelsCheck?() ?? allowsAdultChannels
    }

    private func bumpLineupRevision() {
        lineupRevisions.lineupRevision &+= 1
        scheduleFilterCountPrewarm()
    }

    private func notifyProgramChannelsChanged(_ channelIDs: Set<String>) {
        guard !channelIDs.isEmpty else { return }
        if onProgramChannelsChanged == nil && onProgramsChanged == nil { return }
        var expanded = channelIDs
        if !logicalByChannelID.isEmpty {
            for id in channelIDs { expanded.insert(listedChannelID(for: id)) }
        }
        onProgramChannelsChanged?(expanded)
        onProgramsChanged?(expanded)
    }

    func channelPosition(for id: String) -> Int? {
        channelsByID.ordinals[listedChannelID(for: id)].map { $0 - 1 }
    }
    public private(set) var favoriteIDs: Set<String> {
        get { organizationState.effectiveFavoriteIDs }
        set {
            preferences.favoriteIDs = newValue
            organizationState.effectiveFavoriteIDs = Self.expandedFavoriteIDs(
                explicit: newValue, category: categoryFavoriteIDs, logicalChannels: logicalChannels
            )
        }
    }
    private let organizationState = LiveTVChannelOrganizationState()
    public private(set) var organization: LiveTVChannelOrganization {
        get { organizationState.organization }
        set { organizationState.organization = newValue }
    }
    public private(set) var categorySummaries: [LiveTVCategorySummary] {
        get { organizationState.categories }
        set { organizationState.categories = newValue }
    }
    public private(set) var hiddenChannelEntries: [LiveTVHiddenChannelEntry] {
        get {
            let entries = organizationState.hiddenChannels
            guard !effectiveAllowsAdultChannels else { return entries }
            return entries.filter { rawChannelsByID[$0.id]?.isAdult != true && !LiveTVLineupClassifier.isAdultDisplayName($0.name) }
        }
        set { organizationState.hiddenChannels = newValue }
    }
    public private(set) var organizationCountries: [String] {
        get { organizationState.countries }
        set { organizationState.countries = newValue }
    }
    public private(set) var organizationLanguages: [String] {
        get { organizationState.languages }
        set { organizationState.languages = newValue }
    }
    private var categoryFavoriteIDs: Set<String> {
        get { organizationState.favoriteIDs }
        set {
            organizationState.favoriteIDs = newValue
            organizationState.effectiveFavoriteIDs = Self.expandedFavoriteIDs(
                explicit: preferences.favoriteIDs, category: newValue, logicalChannels: logicalChannels
            )
        }
    }
    private var organizationHiddenChannelIDs: Set<String> {
        get { organizationState.hiddenIDs }
        set { organizationState.hiddenIDs = newValue }
    }
    public private(set) var favoriteOrder: [String] {
        get { preferences.favoriteOrder }
        set { preferences.favoriteOrder = newValue }
    }
    public private(set) var favoriteChannels: [LiveTVHiddenChannel] {
        get { preferences.favoriteChannels }
        set { preferences.favoriteChannels = newValue }
    }
    public var homeFavoriteChannelIDs: [String] {
        let hidden = effectiveHiddenChannelIDs
        let explicit = favoriteOrder.filter { !hidden.contains($0) }
        let limit = HomeLiveTVSnapshot.maximumCandidateCount
        if explicit.count >= limit { return Array(explicit.prefix(limit)) }
        let categoryFavoriteIDs = categoryFavoriteIDs
        if categoryFavoriteIDs.isEmpty { return explicit }
        let explicitFavoriteIDs = preferences.favoriteIDs
        return Array((explicit + channels.lazy
            .filter { categoryFavoriteIDs.contains($0.id) && !hidden.contains($0.id) && !explicitFavoriteIDs.contains($0.id) }
            .prefix(limit - explicit.count).map(\.id)).prefix(limit))
    }
    public private(set) var channelOverrides: [String: LiveTVChannelMetadataOverride] {
        get { preferences.channelOverrides }
        set { preferences.channelOverrides = newValue }
    }
    public var unavailableFavorites: [LiveTVHiddenChannel] {
        let saved = Dictionary(uniqueKeysWithValues: favoriteChannels.map { ($0.id, $0) })
        let allowsAdult = effectiveAllowsAdultChannels
        return favoriteOrder.filter { channelsByID[$0] == nil && rawChannelsByID[$0] == nil }.compactMap { id in
            let entry = saved[id] ?? LiveTVHiddenChannel(id: id, name: "Unavailable channel")
            guard allowsAdult || !LiveTVLineupClassifier.isAdultDisplayName(entry.name) else { return nil }
            return entry
        }
    }
    public var programmeSearchChannelIDs: Set<String> {
        let hidden = effectiveHiddenChannelIDs
        let category = self.category
        let showsEvents = category == LiveTVEventSlotClassifier.filterName
            || (!searchesMyChannels && favoriteFilters.selectionIncludesEvents)
        let selectedCategory = showsEvents ? nil : category.map(Self.normalized)
        let tagMembers = searchesMyChannels ? nil : favoriteFilters.selectedMembers(
            channels: channels, live: liveTagMembers, positionOf: channelPosition(for:)
        )
        let source = self.source
        let playlistSourceID = self.playlistSourceID
        let language = self.language.map(Self.normalized)
        let country = self.country.map(Self.normalized)
        let favoritesOnly = self.favoritesOnly
        let favoriteIDs = favoritesOnly ? self.favoriteIDs : []
        let guideOnly = self.guideOnly
        return Set(channels.lazy.filter { channel in
            !hidden.contains(channel.id)
                && (channel.eventSlot != nil) == showsEvents
                && (tagMembers == nil || tagMembers?.contains(channel.id) == true)
                && (selectedCategory == nil || showsEvents || channel.categories.contains { Self.normalized($0) == selectedCategory })
                && Self.matchesSource(channel, logical: self.logicalByChannelID[channel.id],
                                      kind: source, configuredID: playlistSourceID)
                && (language == nil || channel.languages.contains { Self.normalized($0) == language })
                && (country == nil || channel.countries.contains { Self.normalized($0) == country })
                && (!favoritesOnly || favoriteIDs.contains(channel.id))
                && (!guideOnly || self.hasGuide(for: channel))
        }.map(\.id))
    }
    public private(set) var languages: [String] = []
    public private(set) var countries: [String] = []
    public private(set) var hiddenChannels: [LiveTVHiddenChannel] {
        get { preferences.hiddenChannels }
        set { preferences.hiddenChannels = newValue }
    }
    public var hiddenChannelIDs: Set<String> { Set(hiddenChannels.map(\.id)) }
    public private(set) var scanHiddenChannelIDs: Set<String> = []
    public private(set) var guideDiscontinuedChannelIDs: Set<String> {
        get { guideState.discontinuedChannelIDs }
        set { guideState.discontinuedChannelIDs = newValue }
    }
    @ObservationIgnored private var indexedDiscontinuedChannelIDs: Set<String> = []
    @ObservationIgnored private var indexedOpenChannelIDs: Set<String> = []
    public var effectiveHiddenChannelIDs: Set<String> {
        Self.everyCopyHiddenIDs(
            hiddenChannelIDs.union(scanHiddenChannelIDs).union(guideDiscontinuedChannelIDs),
            logical: logicalByChannelID
        ).union(organizationHiddenChannelIDs)
    }

    private nonisolated static func everyCopyHiddenIDs(_ ids: Set<String>, logical: [String: LiveTVLogicalChannel]) -> Set<String> {
        var hidden = ids
        for id in ids {
            guard let group = logical[id], group.isCollapsed else { continue }
            if group.backingChannels.allSatisfy({ ids.contains($0.id) }) { hidden.insert(group.primary.id) }
            else { hidden.remove(group.primary.id) }
        }
        return hidden
    }

    public func setScanHiddenChannelIDs(_ ids: Set<String>) {
        guard scanHiddenChannelIDs != ids else { return }
        scanHiddenChannelIDs = ids
        catalogRevision &+= 1
        bumpLineupRevision()
        refreshOrganization()
        refreshCategories()
        refreshVisibleChannels()
    }

    public func setIndexedDiscontinuedChannelIDs(_ ids: Set<String>, open: Set<String> = []) {
        guard indexedDiscontinuedChannelIDs != ids || indexedOpenChannelIDs != open else { return }
        indexedDiscontinuedChannelIDs = ids
        indexedOpenChannelIDs = open
        guard updateGuideDiscontinuedChannelIDs() else { return }
        catalogRevision &+= 1
        bumpLineupRevision()
        refreshOrganization()
        refreshCategories()
        refreshVisibleChannels()
    }

    private func derivedGuideDiscontinuedChannelIDs(contains: (String) -> Bool) -> Set<String> {
        var derived = indexedDiscontinuedChannelIDs.filter(contains)
        for (channelID, programs) in importedPrograms where !programs.isEmpty && contains(channelID) {
            if !indexedOpenChannelIDs.contains(channelID), programs.allSatisfy({
                LiveTVDiscontinuedChannel.isDiscontinuedProgramme(title: $0.title, description: $0.details?.description)
            }) {
                derived.insert(channelID)
            } else {
                derived.remove(channelID)
            }
        }
        return derived
    }

    @discardableResult
    private func updateGuideDiscontinuedChannelIDs() -> Bool {
        let derived = derivedGuideDiscontinuedChannelIDs(contains: { rawChannelsByID[$0] != nil || channelsByID[$0] != nil })
        guard derived != guideDiscontinuedChannelIDs else { return false }
        guideDiscontinuedChannelIDs = derived
        return true
    }

    @discardableResult
    private func updateGuideDiscontinuedChannelIDs(for changedChannelIDs: Set<String>) -> Bool {
        var updated = guideDiscontinuedChannelIDs
        var changed = false
        for channelID in changedChannelIDs {
            let known = rawChannelsByID[channelID] != nil || channelsByID[channelID] != nil
            let discontinued: Bool
            if !known {
                discontinued = false
            } else if let programs = importedPrograms[channelID], !programs.isEmpty {
                discontinued = !indexedOpenChannelIDs.contains(channelID) && programs.allSatisfy {
                    LiveTVDiscontinuedChannel.isDiscontinuedProgramme(title: $0.title, description: $0.details?.description)
                }
            } else {
                discontinued = indexedDiscontinuedChannelIDs.contains(channelID)
            }
            if discontinued {
                if updated.insert(channelID).inserted { changed = true }
            } else if updated.remove(channelID) != nil {
                changed = true
            }
        }
        guard changed else { return false }
        guideDiscontinuedChannelIDs = updated
        return true
    }
    public var unhiddenCatalogChannels: [LiveTVChannel] {
        let hidden = effectiveHiddenChannelIDs
        return channels.filter { !hidden.contains($0.id) }
    }

    package enum ChannelList: Hashable { case all, favorites, recent, hidden }

    package func channelIDs(sourceID: String, list: ChannelList, query: String) async throws -> [String] {
        guard preferencesIssue == nil else { return [] }
        let filter = BrowseFilter(query: query, playlistSourceID: sourceID, favoritesOnly: list == .favorites,
                                  guideOnly: false, sort: sort)
        let hidden = effectiveHiddenChannelIDs
        let work = Task.detached(priority: .userInitiated) { [channels, favoriteIDs, favoriteOrder, recentChannelIDs, logicalByChannelID] in
            try Task.checkCancellation()
            let candidates = list == .hidden ? channels.filter { hidden.contains($0.id) } : channels
            let matches = Self.filteredCatalog(
                channels: candidates, searchIndex: nil, filter: filter, hidden: list == .hidden ? [] : hidden,
                favoriteIDs: favoriteIDs, tagMembers: nil, categories: [], categoryIndices: [:],
                previous: .init(channels: [], categories: []), refreshCategoryCounts: false, hasGuide: { _ in false }, logicalByChannelID: logicalByChannelID
            ).channels
            try Task.checkCancellation()
            switch list {
            case .all, .hidden: return matches.map(\.id)
            case .favorites, .recent:
                let ordered = Self.orderedSections(visible: matches, recentIDs: recentChannelIDs,
                                                   favoriteOrder: favoriteOrder, favoriteIDs: favoriteIDs, logicalByChannelID: logicalByChannelID)
                return (list == .favorites ? ordered.favorites : ordered.recent).map(\.id)
            }
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// This authorization covers IPTV only. Server and library catalogs must already have
    /// passed their own provider checks.
    public func catalogChannels(
        authorizedBy authorization: LiveTVSourceAuthorization, excluding additionalHiddenIDs: Set<String> = []
    ) -> [LiveTVChannel] {
        unhiddenCatalogChannels.filter {
            !additionalHiddenIDs.contains($0.id)
                && ($0.source != .iptv || authorization.allowsPlaylist($0.playlistSourceID))
        }
    }

    public private(set) var preferencesIssue: LiveTVPreferencesIssue? {
        get { preferences.issue }
        set { preferences.issue = newValue }
    }
    public private(set) var now: Date
    public var guideWindowStart: Date { guideClockState.windowStart }
    let guideClockState = LiveTVGuideClockState()
    var lastGuideInteraction: Date? {
        get { guideClockState.lastInteraction }
        set { guideClockState.lastInteraction = newValue }
    }
    public private(set) var categories: [String] = []

    public private(set) var playingChannelID: String?
    public private(set) var previousChannelID: String?
    public private(set) var isPaused = false
    public private(set) var behindLiveSeconds: TimeInterval = 0
    #if DEBUG
    public var simulateTunerBusy = false
    #endif
    public private(set) var tuneFailed = false

    @ObservationIgnored private var channelsByID = LiveTVCatalogIndex<LiveTVChannel>()
    @ObservationIgnored private var categoryChannelIndices: [String: [Int]] = [:]
    @ObservationIgnored var isBatchingFilterChanges = false
    @ObservationIgnored private var suppliedChannels: [LiveTVChannel]? {
        didSet {
            if let derived = derivedPlaceholderLogos {
                derivedPlaceholderLogos = nil
                placeholderLogos = derived
                return
            }
            placeholderLogos = LiveTVLogoPlaceholders.placeholders(in: suppliedChannels ?? [])
        }
    }
    @ObservationIgnored private var derivedPlaceholderLogos: Set<LiveTVPlaceholderLogo>?
    private struct PreparedLineup: Sendable {
        let source: [LiveTVChannel]
        let baseline: [LiveTVChannel]?
        let numbersBefore: LiveTVStableChannelNumbers?
        let numbersAfter: LiveTVStableChannelNumbers?
        let numbered: [LiveTVChannel]
        let changed: Bool
        let ids: Set<String>
        let placeholders: Set<LiveTVPlaceholderLogo>
    }
    @ObservationIgnored private var preparedLineup: PreparedLineup?
    private struct LastAdoption {
        let source: [LiveTVChannel]
        let numbers: LiveTVStableChannelNumbers?
        let numbered: [LiveTVChannel]?
        let ids: Set<String>
    }
    @ObservationIgnored private var lastAdoption: LastAdoption?
    @ObservationIgnored private var placeholderLogos: Set<LiveTVPlaceholderLogo> = [] {
        didSet { (logoService ?? .shared).rejectGuideIcons(Set(placeholderLogos.map(\.url))) }
    }
    @ObservationIgnored private var preparedBuild: CatalogBuild?
    @ObservationIgnored private var lastDeduplication: DeduplicatedCatalog?
    @ObservationIgnored private var deduplicationTask: Task<Void, Never>?
    @ObservationIgnored private var filterIndexTask: Task<Void, Never>?
    @ObservationIgnored private var suppliedLineupIsComplete = true
    nonisolated static let synchronousDeduplicationLimit = 500
    @ObservationIgnored private(set) var preparedInstallCount = 0
    @ObservationIgnored private let preferencesStore: (any LiveTVPreferencesStoring)?
    @ObservationIgnored private var preferencesLoaded = false
    @ObservationIgnored private var pendingPreferences: LiveTVPreferences?
    @ObservationIgnored private var savedBrowse = LiveTVBrowsePreferences()
    @ObservationIgnored private var stableChannelNumbers = LiveTVStableChannelNumbers.empty
    private let guideState = LiveTVGuideState()
    public let favoriteFilters: LiveTVFavoriteFilterState
    private let logoState = LiveTVPrototypeLogoState()
    @ObservationIgnored private let logoService: LiveTVChannelLogoService?
    @ObservationIgnored private var logoTask: Task<Void, Never>?
    @ObservationIgnored private var didEmitLogoSeamSummary = false
    @ObservationIgnored private var drawnGuideIconCount = 0
    @ObservationIgnored private var logoLineupIsComplete = false
    @ObservationIgnored private(set) var isResolvingLogos = false
    @ObservationIgnored private var logoRequests: [LiveTVLogoRequest] = []
    @ObservationIgnored private var remoteLogoObserver: NSObjectProtocol?
    @ObservationIgnored private var logoGeneration = 0
    private var importedPrograms: [String: [LiveTVProgram]] {
        get { guideState.programs }
        set { guideState.programs = newValue }
    }
    private var knownGuideChannelIDs: Set<String> {
        get { guideState.knownChannelIDs }
        set { guideState.knownChannelIDs = newValue }
    }

    public var usesPublicStreams: Bool { suppliedChannels != nil }
    public var guideChannelCount: Int { importedPrograms.count }

    public init(
        now: Date = Date(timeIntervalSince1970: 1_788_719_400),
        scenario: LiveTVScenario = .mixedGuide,
        isLargeCatalog: Bool = false,
        channels: [LiveTVChannel]? = nil,
        preferencesStore: (any LiveTVPreferencesStoring)? = nil,
        logoService: LiveTVChannelLogoService? = nil,
        favoriteFilterStore: (any LiveTVFavoriteFilterStoring)? = nil
    ) {
        self.logoService = logoService
        favoriteFilters = LiveTVFavoriteFilterState(store: favoriteFilterStore)
        self.now = now
        guideClockState.windowStart = LiveTVGuideClock.windowStart(for: now)
        self.scenario = scenario
        self.isLargeCatalog = isLargeCatalog
        self.preferencesStore = preferencesStore
        #if DEBUG
        suppliedChannels = channels
        placeholderLogos = LiveTVLogoPlaceholders.placeholders(in: channels ?? [])
        favoriteIDs = channels == nil && preferencesStore == nil ? Set((1...5).map(Self.channelID)) : []
        #else
        suppliedChannels = channels ?? []
        placeholderLogos = LiveTVLogoPlaceholders.placeholders(in: channels ?? [])
        #endif
        (logoService ?? .shared).rejectGuideIcons(Set(placeholderLogos.map(\.url)))
        if preferencesStore != nil {
            loadPreferences()
            if let supplied = suppliedChannels { suppliedChannels = adoptStableNumbers(supplied) }
        }
        rebuildCatalog()
        resolveLogos(isCompleteLineup: true)
        if let logoService {
            remoteLogoObserver = NotificationCenter.default.addObserver(
                forName: LiveTVChannelLogoStore.didApplyRemoteChangesNotification,
                object: logoService.store, queue: nil
            ) { [weak self] _ in
                Task { @MainActor in self?.refreshStoredLogos() }
            }
        }
    }

    deinit {
        logoTask?.cancel()
        deduplicationTask?.cancel()
        filterIndexTask?.cancel()
        filterCountTask?.cancel()
        regionalCountsTask?.cancel()
        if let remoteLogoObserver { NotificationCenter.default.removeObserver(remoteLogoObserver) }
    }

    public func replaceChannels(_ channels: [LiveTVChannel], isCompleteLineup: Bool = true) throws {
        let lineup = try adoptedLineup(channels)
        let (ids, channels, changed) = (lineup.ids, lineup.channels, lineup.changed)
        derivedPlaceholderLogos = lineup.placeholders
        suppliedChannels = channels
        suppliedLineupIsComplete = isCompleteLineup
        if channels.isEmpty { Self.clearCachedDeduplication() }
        if !importedPrograms.isEmpty {
            let filtered = importedPrograms.filter { ids.contains($0.key) }
            if filtered.count != importedPrograms.count {
                let removed = Set(importedPrograms.keys).subtracting(filtered.keys)
                importedPrograms = filtered
                lineupRevisions.listingsRevision &+= 1
                notifyProgramChannelsChanged(removed)
            }
        }
        guideDiscontinuedChannelIDs = derivedGuideDiscontinuedChannelIDs(contains: { ids.contains($0) })
        rebuildCatalog()
        if changed || (isCompleteLineup && !logoLineupIsComplete) { resolveLogos(isCompleteLineup: isCompleteLineup) }
    }

    public func replacePrograms(_ programs: [LiveTVProgram]) throws {
        guard Set(programs.map(\.id)).count == programs.count,
              programs.allSatisfy({
                  (channelsByID[$0.channelID] != nil || rawChannelsByID[$0.channelID] != nil)
                      && $0.start.timeIntervalSince1970.isFinite
                      && $0.end.timeIntervalSince1970.isFinite
                      && $0.start < $0.end
              }) else {
            throw LiveTVDataError.invalidProgram
        }

        let updatedPrograms = Dictionary(grouping: programs, by: \.channelID)
            .mapValues { values in
                values.sorted { lhs, rhs in
                    lhs.start == rhs.start ? lhs.id < rhs.id : lhs.start < rhs.start
                }
            }
        var changedChannelIDs = Set<String>()
        for (id, list) in updatedPrograms where importedPrograms[id] != list {
            changedChannelIDs.insert(id)
        }
        for id in importedPrograms.keys where updatedPrograms[id] == nil {
            changedChannelIDs.insert(id)
        }
        guard !changedChannelIDs.isEmpty else { return }
        importedPrograms = updatedPrograms
        finishProgramUpdate(changedChannelIDs: changedChannelIDs)
    }

    @discardableResult
    public func mergeProgramsWindow(
        _ incoming: [LiveTVProgram],
        replacing replacedChannelIDs: Set<String>,
        from: Date,
        to: Date,
        dropping droppedChannelIDs: Set<String> = []
    ) throws -> Set<String> {
        guard Set(incoming.map(\.id)).count == incoming.count,
              incoming.allSatisfy({
                  (channelsByID[$0.channelID] != nil || rawChannelsByID[$0.channelID] != nil)
                      && $0.start.timeIntervalSince1970.isFinite
                      && $0.end.timeIntervalSince1970.isFinite
                      && $0.start < $0.end
              }) else {
            throw LiveTVDataError.invalidProgram
        }
        let incomingByChannel = Dictionary(grouping: incoming, by: \.channelID)
        let affected = replacedChannelIDs.union(incomingByChannel.keys).union(droppedChannelIDs)
        guard !affected.isEmpty else { return [] }
        var updated = importedPrograms
        var changedChannelIDs = Set<String>()
        for channelID in droppedChannelIDs {
            if updated.removeValue(forKey: channelID) != nil {
                changedChannelIDs.insert(channelID)
            }
        }
        for channelID in replacedChannelIDs.union(incomingByChannel.keys) where !droppedChannelIDs.contains(channelID) {
            let existing = updated[channelID] ?? []
            let batch = incomingByChannel[channelID] ?? []
            let replaceSet: Set<String> = replacedChannelIDs.contains(channelID) ? [channelID] : []
            guard let merged = LiveTVProgram.mergingGuide(
                existing, incoming: batch, replacing: replaceSet, from: from, to: to
            ) else { continue }
            updated[channelID] = merged.isEmpty ? nil : merged
            changedChannelIDs.insert(channelID)
        }
        guard !changedChannelIDs.isEmpty else { return [] }
        importedPrograms = updated
        finishProgramUpdate(changedChannelIDs: changedChannelIDs)
        return changedChannelIDs
    }

    private func finishProgramUpdate(changedChannelIDs: Set<String>) {
        let discontinuedChanged = updateGuideDiscontinuedChannelIDs(for: changedChannelIDs)
        lineupRevisions.listingsRevision &+= 1
        catalogRevision &+= 1
        if discontinuedChanged { bumpLineupRevision() }
        let genresChanged = refreshGuideGenres(for: changedChannelIDs)
        notifyProgramChannelsChanged(changedChannelIDs)
        if discontinuedChanged {
            refreshOrganization()
            refreshCategories()
            refreshVisibleChannels()
        } else if guideOnly || genresChanged {
            refreshVisibleChannels()
        }
    }

    private func refreshGuideGenres(for channelIDs: Set<String>? = nil) -> Bool {
        let subset: [String: [LiveTVProgram]]
        if let channelIDs {
            var filtered: [String: [LiveTVProgram]] = [:]
            filtered.reserveCapacity(channelIDs.count)
            for id in channelIDs {
                if let list = importedPrograms[id] { filtered[id] = list }
            }
            subset = filtered
        } else {
            subset = importedPrograms
        }
        let votes = LiveTVChannelTagging.guideGenreVotes(subset)
        guard !votes.isEmpty else { return false }
        let changedTags = favoriteFilters.mergeGuideGenres(votes, positionOf: channelPosition(for:))
        guard !changedTags.isEmpty else { return false }
        return favoriteFilters.selectedTagIDs.contains {
            LiveTVFilterTagCatalog.tag(id: $0)?.section == .genre && changedTags.contains($0)
        }
    }

    public func setKnownGuideChannels(_ ids: Set<String>, pending: Set<String> = []) {
        guard knownGuideChannelIDs != ids || guideState.pendingChannelIDs != pending else { return }
        knownGuideChannelIDs = ids
        guideState.pendingChannelIDs = pending
        lineupRevisions.listingsRevision &+= 1
        catalogRevision &+= 1
        if guideOnly { refreshVisibleChannels() }
    }

    public func replaceCatalog(
        channels: [LiveTVChannel], programs: [LiveTVProgram], isCompleteLineup: Bool = true
    ) throws {
        let lineup = try adoptedLineup(channels)
        let (ids, channels) = (lineup.ids, lineup.channels)
        if !lineup.changed {
            try replacePrograms(programs)
            if isCompleteLineup, !suppliedLineupIsComplete {
                suppliedLineupIsComplete = true
                if deduplicateChannels { rebuildCatalog() }
            }
            if isCompleteLineup, !logoLineupIsComplete { resolveLogos(isCompleteLineup: true) }
            return
        }
        guard Set(programs.map(\.id)).count == programs.count, programs.allSatisfy({
            ids.contains($0.channelID) && $0.start.timeIntervalSince1970.isFinite
                && $0.end.timeIntervalSince1970.isFinite && $0.start < $0.end
        }) else { throw LiveTVDataError.invalidProgram }
        derivedPlaceholderLogos = lineup.placeholders
        suppliedChannels = channels
        suppliedLineupIsComplete = isCompleteLineup
        let previousKeys = Set(importedPrograms.keys)
        importedPrograms = Dictionary(grouping: programs, by: \.channelID).mapValues {
            $0.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        }
        lineupRevisions.listingsRevision &+= 1
        guideDiscontinuedChannelIDs = derivedGuideDiscontinuedChannelIDs(contains: { ids.contains($0) })
        favoriteFilters.setGuideGenres(LiveTVChannelTagging.guideGenreVotes(importedPrograms), channels: [])
        rebuildCatalog()
        let changedKeys = previousKeys.union(importedPrograms.keys)
        notifyProgramChannelsChanged(changedKeys)
        resolveLogos(isCompleteLineup: isCompleteLineup)
    }

    public func synchronizeClock(to date: Date = Date()) {
        now = date
        advanceGuideWindowIfIdle()
    }

    public func returnCatchUp(at date: Date = Date()) -> LiveTVGuideClock.ReturnCatchUp {
        let age = date.timeIntervalSince(now)
        let sameSlot = LiveTVGuideClock.windowStart(for: date) == LiveTVGuideClock.windowStart(for: now)
        return age >= 0 && age < LiveTVGuideClock.labelRefresh && sameSlot ? .deferred : .immediate
    }

    func cachedNativeProgramLists(allowedChannelIDs: Set<String>) -> [[LiveTVProgram]] {
        allowedChannelIDs.compactMap { id in
            guard let channel = backingChannel(id: id), channel.source != .iptv else { return nil }
            return importedPrograms[id]
        }
    }

    public func channel(id: String) -> LiveTVChannel? {
        channelsByID[id] ?? logicalByChannelID[id]?.presentedChannel
    }

    public func listedChannelID(for id: String) -> String {
        channelsByID[id] == nil ? logicalByChannelID[id]?.presentedChannel.id ?? id : id
    }

    public func backingChannel(id: String) -> LiveTVChannel? {
        rawChannelsByID[id] ?? channelsByID[id]
    }

    public func logicalChannel(for channelID: String) -> LiveTVLogicalChannel? {
        logicalByChannelID[channelID]
    }

    public func backingChannels(for channelID: String) -> [LiveTVChannel] {
        if let logical = logicalByChannelID[channelID] { return logical.backingChannels }
        return channelsByID[channelID].map { [$0] } ?? []
    }

    func playbackChannels(for channelID: String) -> [LiveTVChannel] {
        let backing = backingChannels(for: channelID)
        let excluded = hiddenChannelIDs.union(scanHiddenChannelIDs).union(guideDiscontinuedChannelIDs)
        let eligible = backing.filter { !excluded.contains($0.id) }
        let candidates = eligible.isEmpty ? backing : eligible
        guard configuredSourceID != nil || source != nil else { return candidates }
        let preferred = candidates.filter { Self.matchesSource($0, logical: nil, kind: source, configuredID: configuredSourceID) }
        let preferredIDs = Set(preferred.map(\.id))
        return preferred + candidates.filter { !preferredIDs.contains($0.id) }
    }

    public func listingChannelIDs(for channelID: String) -> [String] {
        guard let logical = logicalByChannelID[channelID], logical.isCollapsed else { return [channelID] }
        return [channelID] + logical.backingChannels.map(\.id).filter { $0 != channelID }
    }

    private nonisolated static func expandedFavoriteIDs(
        explicit: Set<String>, category: Set<String>, logicalChannels: [LiveTVLogicalChannel]
    ) -> Set<String> {
        var combined = explicit.union(category)
        guard !logicalChannels.isEmpty, !explicit.isEmpty else { return combined }
        for logical in logicalChannels where logical.isCollapsed {
            if logical.backingChannels.contains(where: { explicit.contains($0.id) }) {
                combined.insert(logical.primary.id)
            }
        }
        return combined
    }

    public func effectiveLogoURL(for channel: LiveTVChannel) -> URL? {
        _ = logoState.revision
        return logoState.urls[LiveTVChannelLogoKey(channel: channel)] ?? (logoService ?? .shared).displayedLogoURL(for: channel)
    }

    @ObservationIgnored private var regionalLogoCounts: (revision: Int, channelCount: Int, counts: [URL: Int])?
    @ObservationIgnored private var regionalCountsTask: Task<Void, Never>?

    public func regionLabel(for channel: LiveTVChannel) -> String? {
        _ = logoState.regionRevision
        let revision = logoState.revision
        if regionalLogoCounts?.revision != revision || regionalLogoCounts?.channelCount != channels.count {
            scheduleRegionalLogoCounts()
        }
        guard let counts = regionalLogoCounts?.counts, let url = effectiveLogoURL(for: channel),
              let label = LiveTVChannelRegion.region(for: channel) else { return nil }
        return (counts[url] ?? 0) >= 2 ? label : nil
    }

    private func scheduleRegionalLogoCounts() {
        guard regionalCountsTask == nil else { return }
        regionalCountsTask = Task { [weak self] in
            try? await LiveTVTimer.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else {
                self?.regionalCountsTask = nil
                return
            }
            let revision = logoState.revision
            let expectedCount = channels.count
            let channels = channels
            let urls = logoState.urls
            let service = logoService ?? .shared
            let persists = logoLineupIsComplete
            let counts = await Task.detached(priority: .utility) {
                let tmdbEnabled = service.isTMDbEnabled
                var inputs = LiveTVStableHash()
                var assigned: [(channel: LiveTVChannel, url: URL)] = []
                for other in channels where !other.isSectionMarker && other.source != .plozz {
                    inputs.add(other.id)
                    inputs.add(other.name)
                    for group in other.groups ?? [other.category] { inputs.add(group) }
                    guard let url = urls[LiveTVChannelLogoKey(channel: other)] ?? service.displayedLogoURL(for: other, tmdbEnabled: tmdbEnabled)
                    else { inputs.add("-"); continue }
                    inputs.add(url.absoluteString)
                    assigned.append((other, url))
                }
                let inputKey = inputs.value
                if persists, let stored = service.storedRegionalLogoCounts(inputKey: inputKey) { return stored }
                var counts: [URL: Int] = [:]
                for (other, url) in assigned where LiveTVChannelRegion.region(for: other) != nil {
                    counts[url, default: 0] += 1
                }
                counts = counts.filter { $0.value >= 2 }
                if persists { service.saveRegionalLogoCounts(counts, inputKey: inputKey) }
                return counts
            }.value
            regionalCountsTask = nil
            guard !Task.isCancelled else { return }
            guard logoState.revision == revision && self.channels.count == expectedCount else {
                regionalLogoCounts = nil
                scheduleRegionalLogoCounts()
                return
            }
            regionalLogoCounts = (revision, expectedCount, counts)
            logoState.regionRevision &+= 1
        }
    }

    public func placeholderScreeningKey(for channel: LiveTVChannel) -> String? {
        guard channel.source != .plozz,
              logoState.urls[LiveTVChannelLogoKey(channel: channel)] == nil, channel.guideLogoURL != nil,
              (logoService ?? .shared).displayedLogoURL(for: channel) == channel.guideLogoURL else { return nil }
        return LiveTVLogoPlaceholders.brandKey(channel.name)
    }

    public static func fallbackLogoName(for channel: LiveTVChannel) -> String {
        let cleaned = LiveTVTMDbLogoMatcher.primaryKey(channel.name)
        return cleaned.isEmpty ? channel.name : cleaned
    }

    public func sportsComposition(for channel: LiveTVChannel) -> LiveTVSportsComposition? {
        let groups = channel.groups ?? []
        guard channel.source != .plozz, !hasLogoOverride(channel),
              LiveTVChannelKind.isEvent(name: channel.name, groups: groups) else { return nil }
        let crestCount = logoState.crests[LiveTVChannelLogoKey(channel: channel)]?.compactMap { $0 }.count ?? 0
        return LiveTVSportsComposition.compose(
            name: channel.name, groups: groups, crestCount: crestCount,
            broadcasterLogoAvailable: logoState.urls[LiveTVChannelLogoKey(channel: channel)] != nil
        )
    }

    public func sportsMatchup(for channel: LiveTVChannel) -> LiveTVSportsMatchup? {
        guard sportsComposition(for: channel) != nil else { return nil }
        return LiveTVSportsMatchup.matchup(name: channel.name, groups: channel.groups ?? [])
    }

    public func sportsCrests(for channel: LiveTVChannel) -> [URL?] {
        logoState.crests[LiveTVChannelLogoKey(channel: channel)] ?? []
    }

    public func sportsGlyphSymbol(for channel: LiveTVChannel) -> String? {
        switch sportsComposition(for: channel) {
        case .glyph(let glyph)?: glyph.symbolName
        case .leagueBadge(let league)? where logoState.urls[LiveTVChannelLogoKey(channel: channel)] == nil: league.glyphSymbolName
        default: nil
        }
    }

    public var canChangeLogos: Bool { logoService != nil }
    public var isTMDbLogoAccessEnabled: Bool { logoService?.isTMDbEnabled ?? false }

    public func canChangeLogo(of channel: LiveTVChannel) -> Bool {
        logoService != nil && channel.source != .plozz
    }

    public func canChangeLogo(of channel: LiveTVChannel, allowsManaging: Bool) -> Bool {
        allowsManaging && canChangeLogo(of: channel)
    }

    public func hasLogoOverride(_ channel: LiveTVChannel) -> Bool {
        logoService?.store.hasOverride(LiveTVChannelLogoKey(channel: channel)) ?? false
    }

    private struct LogoPlan: Sendable {
        let requests: [LiveTVLogoRequest]
        let stored: [LiveTVChannelLogoKey: URL]
        let pending: [LiveTVLogoRequest]
        let guideIcons: [(key: LiveTVChannelLogoKey, url: URL)]
        let events: [(key: LiveTVChannelLogoKey, event: LiveTVSportsEvent)]
        let channelIDsBySource: [String: Set<String>]

        static func make(
            channels: [LiveTVChannel], visible: [LiveTVChannel], favoriteIDs: Set<String>,
            service: LiveTVChannelLogoService, matching: Bool
        ) -> LogoPlan {
            let ordered = LiveTVModel.logoPriorityOrder(channels: channels, visible: visible, favoriteIDs: favoriteIDs)
                .filter { $0.source != .plozz && !$0.isSectionMarker }
            let requests = ordered.map(LiveTVLogoRequest.init(channel:))
            var idsBySource: [String: Set<String>] = [:]
            for request in requests { idsBySource[request.key.sourceID, default: []].insert(request.key.channelID) }
            guard matching else {
                return LogoPlan(
                    requests: requests, stored: service.storedLogoURLs(for: requests.map(\.identity)),
                    pending: [], guideIcons: [], events: [], channelIDsBySource: idsBySource)
            }
            let icons = ordered.compactMap { channel in channel.guideLogoURL.map { (LiveTVChannelLogoKey(channel: channel), $0) } }
            let events: [(key: LiveTVChannelLogoKey, event: LiveTVSportsEvent)] = ordered.compactMap { channel in
                LiveTVSportsEventParser.parse(channel.name, groups: channel.groups ?? []).map { (LiveTVChannelLogoKey(channel: channel), $0) }
            }
            return LogoPlan(
                requests: requests, stored: service.storedLogoURLs(for: requests.map(\.identity)),
                pending: service.pendingRequests(requests), guideIcons: icons, events: events, channelIDsBySource: idsBySource)
        }
    }

    public func resolveLogos(isCompleteLineup: Bool = true) {
        logoTask?.cancel()
        logoGeneration &+= 1
        logoLineupIsComplete = isCompleteLineup
        guard let logoService, let channels = suppliedChannels, !channels.isEmpty else {
            logoTask = nil
            logoRequests = []
            isResolvingLogos = false
            return
        }
        let overrides = channelOverrides
        let generation = logoGeneration
        let visible = visibleChannels
        let favorites = favoriteIDs
        isResolvingLogos = true
        logoTask = Task.detached(priority: .utility) { [weak self] in
            let channels = Self.applyingNames(channels, overrides: overrides)
            let fingerprint = Self.logoFingerprint(channels, tmdbEnabled: logoService.isTMDbEnabled, complete: isCompleteLineup)
            if await self?.logoPassIsCurrent(fingerprint) == true {
                await self?.finishResolvingLogos(generation: generation)
                return
            }
            let plan = LogoPlan.make(
                channels: channels, visible: visible, favoriteIDs: favorites, service: logoService, matching: isCompleteLineup)
            guard !Task.isCancelled else { return }
            await self?.installLogoPlan(plan, generation: generation)
            guard isCompleteLineup else {
                await self?.finishResolvingLogos(generation: generation, fingerprint: fingerprint)
                return
            }
            let iconURLs = Set(plan.guideIcons.map(\.url))
            logoService.noteCompleteLineup(channelIDsBySource: plan.channelIDsBySource, iconURLs: iconURLs)
            async let guideIconsMeasured: Void = { await self?.measureGuideIcons(
                of: plan.guideIcons, using: logoService, generation: generation) }()
            if !plan.pending.isEmpty {
                await logoService.resolve(plan.pending) { urls in
                    await self?.applyLogos(urls, generation: generation)
                }
                await logoService.preferColourLogos(plan.pending) { urls in
                    await self?.applyLogos(urls, generation: generation)
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    NotificationCenter.default.post(name: LiveTVChannelLogoStore.didResolveArtworkChoices, object: logoService.store)
                }
            }
            await guideIconsMeasured
            logoService.store.requestWrite()
            #if DEBUG
            if await self?.didEmitLogoSeamSummary == false {
                let counts = logoService.logoSeamCounts(for: channels).line
                await self?.emitLogoSeamSummary(counts, generation: generation)
            }
            #endif
            await self?.finishResolvingLogos(generation: generation, fingerprint: fingerprint)
            await logoService.resolveCrests(plan.events) { crests in
                await self?.applyCrests(crests, generation: generation)
            }
        }
    }

    private func installLogoPlan(_ plan: LogoPlan, generation: Int) {
        guard generation == logoGeneration, !Task.isCancelled else { return }
        logoRequests = plan.requests
        setLogoURLs(plan.stored)
    }

    private func refreshStoredLogos() {
        guard let logoService, !logoRequests.isEmpty else { return }
        let requests = logoRequests
        let generation = logoGeneration
        Task.detached(priority: .utility) { [weak self] in
            let stored = logoService.storedLogoURLs(for: requests.map(\.identity))
            await self?.applyStoredLogos(stored, generation: generation)
        }
    }

    private func applyStoredLogos(_ stored: [LiveTVChannelLogoKey: URL], generation: Int) {
        guard generation == logoGeneration else { return }
        setLogoURLs(stored)
    }

    private func matchLogos(of channel: LiveTVChannel) {
        guard let logoService, channel.source != .plozz, !channel.isSectionMarker else { return }
        let generation = logoGeneration
        Task.detached(priority: .utility) { [weak self] in
            let pending = logoService.pendingRequests([LiveTVLogoRequest(channel: channel)])
            guard !pending.isEmpty else { return }
            await logoService.resolve(pending) { urls in await self?.applyLogos(urls, generation: generation) }
        }
    }

    private func measureGuideIcons(of icons: [(key: LiveTVChannelLogoKey, url: URL)], using service: LiveTVChannelLogoService, generation: Int) async {
        let known = logoState.urls
        let pending = await Task.detached(priority: .utility) {
            var seen = Set<URL>()
            return icons.filter { known[$0.key] == nil }.map(\.url).filter { seen.insert($0).inserted }
        }.value
        guard !pending.isEmpty else { return }
        let drawableBefore = service.drawableGuideIconCount
        drawnGuideIconCount = drawableBefore
        _ = await service.guideIconSizes(for: pending) { [weak self] in
            await self?.noteGuideIconsDrawable(using: service, generation: generation)
        }
        guard service.drawableGuideIconCount != drawableBefore else { return }
        service.store.noteDrawableArtworkChanged()
        NotificationCenter.default.post(name: LiveTVChannelLogoStore.didResolveArtworkChoices, object: service.store)
    }

    private func noteGuideIconsDrawable(using service: LiveTVChannelLogoService, generation: Int) {
        let count = service.drawableGuideIconCount
        guard generation == logoGeneration, !Task.isCancelled, count != drawnGuideIconCount else { return }
        drawnGuideIconCount = count
        logoState.revision &+= 1
    }

    private func emitLogoSeamSummary(_ line: String, generation: Int) {
        #if DEBUG
        guard generation == logoGeneration, !Task.isCancelled, !didEmitLogoSeamSummary else { return }
        didEmitLogoSeamSummary = true
        LiveTVLogoSeamLog.emit(line)
        #endif
    }

    private func finishResolvingLogos(generation: Int, fingerprint: Int? = nil) {
        guard generation == logoGeneration else { return }
        isResolvingLogos = false
        if let fingerprint { lastLogoFingerprint = fingerprint }
    }

    @ObservationIgnored private var lastLogoFingerprint: Int?

    private func logoPassIsCurrent(_ fingerprint: Int) -> Bool { lastLogoFingerprint == fingerprint }

    nonisolated static func logoFingerprint(_ channels: [LiveTVChannel], tmdbEnabled: Bool, complete: Bool) -> Int {
        var total = 0
        for channel in channels where channel.source != .plozz {
            var hasher = Hasher()
            hasher.combine(channel.id)
            hasher.combine(channel.name)
            hasher.combine(channel.groups)
            hasher.combine(channel.country)
            hasher.combine(channel.language)
            hasher.combine(channel.guideLogoURL)
            hasher.combine(channel.playlistSourceID)
            total = total &+ hasher.finalize()
        }
        var hasher = Hasher()
        hasher.combine(total)
        hasher.combine(channels.count)
        hasher.combine(tmdbEnabled)
        hasher.combine(complete)
        return hasher.finalize()
    }

    nonisolated static func logoPriorityOrder(
        channels: [LiveTVChannel], visible: [LiveTVChannel], favoriteIDs: Set<String>
    ) -> [LiveTVChannel] {
        var seen = Set<String>()
        var ordered: [LiveTVChannel] = []
        ordered.reserveCapacity(channels.count)
        for channel in visible where seen.insert(channel.id).inserted { ordered.append(channel) }
        for channel in channels where favoriteIDs.contains(channel.id) && seen.insert(channel.id).inserted {
            ordered.append(channel)
        }
        for channel in channels where seen.insert(channel.id).inserted { ordered.append(channel) }
        return ordered
    }

    private func applyCrests(_ crests: [LiveTVChannelLogoKey: [URL?]], generation: Int) {
        guard generation == logoGeneration, !Task.isCancelled else { return }
        logoState.crests.merge(crests) { _, new in new }
        logoState.revision &+= 1
    }

    private func applyLogos(_ urls: [LiveTVChannelLogoKey: URL], generation: Int) {
        guard generation == logoGeneration, !Task.isCancelled else { return }
        var changed = false
        for (key, url) in urls where logoState.urls[key] != url {
            logoState.urls[key] = url
            changed = true
        }
        if changed { logoState.revision &+= 1 }
    }

    func setLogoURLs(_ urls: [LiveTVChannelLogoKey: URL]) {
        guard urls != logoState.urls else { return }
        logoState.urls = urls
        logoState.revision &+= 1
    }

    private func setLogoURL(_ url: URL?, for key: LiveTVChannelLogoKey) {
        var urls = logoState.urls
        urls[key] = url
        setLogoURLs(urls)
    }

    public var logoRevision: Int { logoState.revision }

    public func searchLogoNetworks(_ query: String) async -> [LiveTVLogoNetworkResult] {
        await logoService?.searchNetworks(query) ?? []
    }

    public func logoNetwork(id: Int) async -> TMDbNetworkLogo? {
        await logoService?.networkLogo(id: id)
    }

    public func chooseLogoNetwork(_ id: Int, for channel: LiveTVChannel) async -> Bool {
        guard let logoService, channel.source != .plozz else { return false }
        let key = LiveTVChannelLogoKey(channel: channel)
        guard let url = await logoService.chooseNetwork(id: id, for: key) else { return false }
        setLogoURL(url, for: key)
        return true
    }

    public func chooseLogoURL(_ text: String, for channel: LiveTVChannel) -> Bool {
        guard let logoService, channel.source != .plozz else { return false }
        let key = LiveTVChannelLogoKey(channel: channel)
        guard let url = logoService.chooseURL(text, for: key) else { return false }
        setLogoURL(url, for: key)
        return true
    }

    public func resetLogo(for channel: LiveTVChannel) {
        guard let logoService else { return }
        let identity = LiveTVChannelLogoIdentity(channel: channel)
        setLogoURL(logoService.resetOverride(for: identity), for: identity.key)
        matchLogos(of: channel)
    }

    public func guideRow(for channelID: String, preferring section: LiveTVGuideSection? = nil) -> LiveTVGuideRowID? {
        let channelID = listedChannelID(for: channelID)
        if let section, let entry = guideEntry(for: .init(channelID: channelID, section: section)) {
            return entry.id
        }
        return guideEntry(for: .init(channelID: channelID, section: .channels))?.id
            ?? guideEntry(for: .init(channelID: channelID, section: .recent))?.id
            ?? guideEntry(for: .init(channelID: channelID, section: .favorites))?.id
    }

    public func toggleFavorite(_ id: String) {
        var favorites = preferences.favoriteIDs
        var organization = organization
        let groupIDs = logicalByChannelID[id]?.allChannelIDs ?? [id]
        if favoriteIDs.contains(id) {
            favorites.subtract(groupIDs)
            organization.excludedFavoriteIDs.formUnion(groupIDs)
        } else {
            favorites.insert(id)
            organization.excludedFavoriteIDs.subtract(groupIDs)
        }
        guard persistPreferences(LiveTVPreferences(
            favoriteIDs: favorites,
            recentChannelIDs: recentChannelIDs,
            hiddenChannels: hiddenChannels,
            favoriteOrder: favoriteOrder + (favorites.contains(id) ? [id] : []),
            favoriteChannels: favoriteChannels + (channelsByID[id].map { [.init(id: id, name: savedName(for: $0))] } ?? []),
            channelOverrides: channelOverrides, browse: browsePreferences, favoriteMultiviews: favoriteMultiviews,
            organization: organization
        )) else { return }
        refreshOrganization()
        catalogRevision &+= 1
        bumpLineupRevision()
        if favoritesOnly || favoriteFilters.selectionUsesFavourites() {
            refreshVisibleChannels()
        } else {
            refreshGuideChannels()
        }
        reclassifySectionMarker(id)
    }

    private func reclassifySectionMarker(_ id: String?) {
        guard !isRebuildingCatalog, let id,
              suppliedChannels?.contains(where: { $0.id == id && $0.isSectionMarker }) == true else { return }
        rebuildCatalog()
    }
    @ObservationIgnored private var isRebuildingCatalog = false

    @discardableResult
    public func recordWatched(_ id: String) -> Bool {
        let resolvedID = channelsByID[id] != nil ? id : (logicalByChannelID[id]?.primary.id ?? id)
        guard (id == playingChannelID || resolvedID == playingChannelID), channelsByID[resolvedID] != nil else { return false }
        guard recentChannelIDs.first != resolvedID else { return true }
        let recent = [resolvedID] + recentChannelIDs.filter { $0 != resolvedID }.prefix(2)
        guard persistPreferences(LiveTVPreferences(
            favoriteIDs: preferences.favoriteIDs,
            recentChannelIDs: recent,
            hiddenChannels: hiddenChannels, favoriteOrder: favoriteOrder, favoriteChannels: favoriteChannels,
            channelOverrides: channelOverrides, browse: browsePreferences, favoriteMultiviews: favoriteMultiviews,
            organization: organization
        )) else { return false }
        if favoriteFilters.selectionUsesRecents() { refreshVisibleChannels() } else { refreshRecentGuideRows() }
        return true
    }

    @discardableResult
    public func hideChannel(_ channel: LiveTVChannel) -> Bool {
        let current = currentPreferences
        let known = backingChannels(for: channel.id)
        let copies = known.isEmpty ? [channel] : known
        guard !copies.allSatisfy({ current.hiddenChannelIDs.contains($0.id) }) else { return true }
        guard persistPreferences(copies.reduce(current) { $0.hidingChannel(id: $1.id, name: savedName(for: $1)) }) else {
            return false
        }
        bumpLineupRevision()
        refreshOrganization()
        refreshCategories()
        refreshVisibleChannels()
        return true
    }

    public func dismissPreferencesIssue() {
        preferencesIssue = nil
    }

    private func savedName(for channel: LiveTVChannel) -> String {
        channelOverrides[channel.id]?.name
            ?? suppliedChannels?.first(where: { $0.id == channel.id })?.name
            ?? channel.name
    }

    @discardableResult
    public func setCategoryRule(_ rule: LiveTVCategoryRule) -> Bool {
        var updated = organization
        updated.setCategory(rule)
        return setOrganization(updated)
    }

    @discardableResult
    public func setRegionalFilter(_ filter: LiveTVRegionalFilter) -> Bool {
        var updated = organization
        updated.region = filter
        return setOrganization(updated)
    }

    @discardableResult
    public func showChannel(_ id: String) -> Bool {
        guard !Self.everyCopyHiddenIDs(
            scanHiddenChannelIDs.union(guideDiscontinuedChannelIDs), logical: logicalByChannelID
        ).contains(id) else { return false }
        var updated = backingChannels(for: id).reduce(currentPreferences.restoringChannel(id: id)) { $0.restoringChannel(id: $1.id) }
        if channelsByID[id]?.source == .iptv {
            updated.organization.shownChannelIDs.insert(id)
        }
        guard persistPreferences(updated) else { return false }
        refreshOrganization()
        refreshCategories()
        refreshVisibleChannels()
        catalogRevision &+= 1
        bumpLineupRevision()
        return true
    }

    @discardableResult
    public func resetOrganizationVisibility() -> Bool {
        setOrganization(organization.resettingVisibility())
    }

    private func setOrganization(_ updated: LiveTVChannelOrganization) -> Bool {
        guard updated != organization else { return true }
        var saved = currentPreferences
        saved.organization = updated
        guard persistPreferences(saved) else { return false }
        refreshOrganization()
        refreshCategories()
        if let category, category != LiveTVEventSlotClassifier.filterName, !categories.contains(category) { self.category = nil }
        refreshVisibleChannels()
        catalogRevision &+= 1
        bumpLineupRevision()
        return true
    }

    @discardableResult
    public func migrateChannelIDs(_ migration: [String: String]) -> Bool {
        let migrated = currentPreferences.migratingChannelIDs(migration)
        guard migrated != currentPreferences else { return true }
        guard persistPreferences(migrated) else { return false }
        bumpLineupRevision()
        refreshOrganization()
        refreshCategories()
        refreshVisibleChannels()
        return true
    }

    public func providerName(of channelID: String) -> String? {
        guard let channel = suppliedChannels?.first(where: { $0.id == channelID }) else { return nil }
        return channel.source == .iptv ? IPTVChannelName.split(channel.name, groups: channel.categories).name : channel.name
    }

    public func metadataOverride(for channelID: String) -> LiveTVChannelMetadataOverride? {
        guard let group = logicalByChannelID[channelID], group.isCollapsed else { return channelOverrides[channelID] }
        return Self.combinedEdit(of: group, overrides: channelOverrides)
    }

    @discardableResult
    public func renameChannel(_ channelID: String, to name: String?) -> Bool {
        var value = metadataOverride(for: channelID) ?? .init()
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        value.name = trimmed?.isEmpty == false ? trimmed : nil
        value.parseName = value.name == nil ? nil : true
        return setMetadataOverride(value == LiveTVChannelMetadataOverride() ? nil : value, channelID: channelID)
    }

    @discardableResult
    public func setMetadataOverride(_ value: LiveTVChannelMetadataOverride?, channelID: String) -> Bool {
        if let value {
            guard [value.name, value.category, value.language, value.country].compactMap({ $0 }).allSatisfy({
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 512
            }) else { return false }
        }
        let current = metadataOverride(for: channelID)
        let nameChanged = current?.name != value?.name || current?.parseName != value?.parseName
        var updated = channelOverrides
        for copy in backingChannels(for: channelID) { updated[copy.id] = nil }
        updated[channelID] = value
        guard persistPreferences(LiveTVPreferences(
            favoriteIDs: preferences.favoriteIDs, recentChannelIDs: recentChannelIDs, hiddenChannels: hiddenChannels,
            favoriteOrder: favoriteOrder, favoriteChannels: favoriteChannels, channelOverrides: updated,
            browse: browsePreferences, favoriteMultiviews: favoriteMultiviews, organization: organization
        )) else { return false }
        rebuildCatalog()
        if nameChanged { resolveLogos(isCompleteLineup: logoLineupIsComplete) }
        return true
    }

    public func retryPreferences() {
        reloadPreferences()
    }

    public func reloadPreferences() {
        let previousInputs = suppliedChannels.flatMap(catalogInputs(supplied:))
        if let pendingPreferences, let preferencesStore {
            do {
                let latest = try preferencesStore.load()
                _ = persistPreferences(rebasing(pendingPreferences, onto: latest), retrying: true)
            } catch {
                preferencesIssue = .loadFailed
            }
        } else {
            loadPreferences()
        }
        if usesStableChannelNumbers, let supplied = suppliedChannels {
            suppliedChannels = Self.renumbered(supplied, using: stableChannelNumbers)
        }
        if let previousInputs, let suppliedChannels, preparedBuild == nil,
           previousInputs == catalogInputs(supplied: suppliedChannels) { return }
        rebuildCatalog()
    }

    private func loadPreferences() {
        guard let preferencesStore else { return }
        do {
            let preferences = try preferencesStore.load()
            favoriteIDs = preferences.favoriteIDs
            self.preferences.favoriteMultiviews = preferences.favoriteMultiviews
            recentChannelIDs = preferences.recentChannelIDs
            hiddenChannels = preferences.hiddenChannels
            favoriteOrder = preferences.favoriteOrder
            favoriteChannels = preferences.favoriteChannels
            channelOverrides = preferences.channelOverrides
            organization = preferences.organization
            stableChannelNumbers = preferences.stableChannelNumbers
            isBatchingFilterChanges = true
            category = preferences.browse.category
            language = preferences.browse.language
            country = preferences.browse.country
            source = preferences.browse.sourceType.flatMap(LiveTVSource.init(rawValue:))
            playlistSourceID = preferences.browse.configuredSourceID
            sort = LiveTVSort(rawValue: preferences.browse.sort) ?? .channelNumber
            #if os(tvOS)
            favoritesOnly = false
            guideOnly = false
            #else
            favoritesOnly = preferences.browse.favoritesOnly
            guideOnly = preferences.browse.guideOnly
            #endif
            savedBrowse = preferences.browse
            isBatchingFilterChanges = false
            preferencesLoaded = true
            preferencesIssue = nil
        } catch {
            preferencesIssue = .loadFailed
        }
    }

    private func persistPreferences(_ preferences: LiveTVPreferences, retrying: Bool = false) -> Bool {
        var preferences = preferences
        if let preferencesStore {
            guard preferencesLoaded else {
                preferencesIssue = .loadFailed
                return false
            }
            if !retrying { pendingPreferences = preferences }
            do {
                if let stored = try? preferencesStore.load() {
                    preferences.stableChannelNumbers = stableChannelNumbers
                        .merging(preferences.stableChannelNumbers).merging(stored.stableChannelNumbers)
                } else {
                    preferences.stableChannelNumbers = stableChannelNumbers.merging(preferences.stableChannelNumbers)
                }
                try preferencesStore.save(preferences)
            } catch {
                preferencesIssue = .saveFailed
                return false
            }
        }
        favoriteIDs = preferences.favoriteIDs
        self.preferences.favoriteMultiviews = preferences.favoriteMultiviews
        recentChannelIDs = preferences.recentChannelIDs
        hiddenChannels = preferences.hiddenChannels
        favoriteOrder = preferences.favoriteOrder
        favoriteChannels = preferences.favoriteChannels
        channelOverrides = preferences.channelOverrides
        organization = preferences.organization
        stableChannelNumbers = preferences.stableChannelNumbers.isEmpty
            ? stableChannelNumbers : stableChannelNumbers.merging(preferences.stableChannelNumbers)
        savedBrowse = preferences.browse
        preferencesIssue = nil
        pendingPreferences = nil
        return true
    }

    private var currentPreferences: LiveTVPreferences {
        LiveTVPreferences(
            favoriteIDs: preferences.favoriteIDs,
            recentChannelIDs: recentChannelIDs,
            hiddenChannels: hiddenChannels, favoriteOrder: favoriteOrder, favoriteChannels: favoriteChannels,
            channelOverrides: channelOverrides, browse: browsePreferences, favoriteMultiviews: favoriteMultiviews,
            organization: organization, stableChannelNumbers: stableChannelNumbers
        )
    }

    private var browsePreferences: LiveTVBrowsePreferences {
        .init(
            category: category == LiveTVEventSlotClassifier.filterName ? nil : category,
            language: language, country: country, sourceType: source?.rawValue,
            configuredSourceID: playlistSourceID, sort: sort.rawValue, favoritesOnly: favoritesOnly, guideOnly: guideOnly
        )
    }

    private func rebasing(_ pending: LiveTVPreferences, onto latest: LiveTVPreferences) -> LiveTVPreferences {
        let base = currentPreferences
        let favorites = latest.favoriteIDs
            .subtracting(base.favoriteIDs.subtracting(pending.favoriteIDs))
            .union(pending.favoriteIDs.subtracting(base.favoriteIDs))
        let removedHidden = base.hiddenChannelIDs.subtracting(pending.hiddenChannelIDs)
        let knownHidden = base.hiddenChannelIDs.union(latest.hiddenChannelIDs)
        let hidden = latest.hiddenChannels.filter { !removedHidden.contains($0.id) }
            + pending.hiddenChannels.filter { !knownHidden.contains($0.id) }
        var recent = latest.recentChannelIDs
        if pending.recentChannelIDs != base.recentChannelIDs, let watched = pending.recentChannelIDs.first {
            recent = [watched] + recent.filter { $0 != watched }
        }
        let removedMultiviews = Set(base.favoriteMultiviews.map(\.id)).subtracting(pending.favoriteMultiviews.map(\.id))
        let changedMultiviews = pending.favoriteMultiviews.filter { item in
            base.favoriteMultiviews.first(where: { $0.id == item.id }) != item
        }
        let changedIDs = Set(changedMultiviews.map(\.id))
        let multiviews = latest.favoriteMultiviews.filter {
            !removedMultiviews.contains($0.id) && !changedIDs.contains($0.id)
        } + changedMultiviews
        // Settings can restore channels between a failed write and its retry, so replay
        // only the failed changes.
        return LiveTVPreferences(
            favoriteIDs: favorites, recentChannelIDs: recent, hiddenChannels: hidden,
            favoriteOrder: pending.favoriteOrder == base.favoriteOrder ? latest.favoriteOrder : pending.favoriteOrder,
            favoriteChannels: latest.favoriteChannels + pending.favoriteChannels,
            channelOverrides: pending.channelOverrides == base.channelOverrides ? latest.channelOverrides : pending.channelOverrides,
            browse: pending.browse == base.browse ? latest.browse : pending.browse,
            favoriteMultiviews: multiviews,
            organization: pending.organization.rebasing(onto: latest.organization, from: base.organization)
        )
    }

    public func resetFilters() {
        isBatchingFilterChanges = true
        query = ""
        category = nil
        source = nil
        language = nil
        country = nil
        playlistSourceID = nil
        favoritesOnly = false
        guideOnly = false
        favoriteFilters.select(nil)
        isBatchingFilterChanges = false
        refreshVisibleChannels()
    }

    public func currentProgram(for channelID: String) -> LiveTVProgram? {
        programs(for: channelID, from: now, hours: 1).first {
            $0.start <= now && now < $0.end
        }
    }

    public func nextProgram(for channelID: String, hours: Int = 6) -> LiveTVProgram? {
        let current = currentProgram(for: channelID)
        let boundary = current?.end ?? now
        let candidates = programs(for: channelID, from: now, hours: hours)
            .filter { $0.id != current?.id && $0.end > boundary }
        if let following = candidates.filter({ $0.start >= boundary }).min(by: { $0.start < $1.start }) {
            return following
        }
        return candidates.filter { $0.start > (current?.start ?? now) }.min { $0.start < $1.start }
    }

    public func earlierPrograms(for channelID: String, hours: Int = 4) -> [LiveTVProgram] {
        let current = currentProgram(for: channelID)
        let boundary = current?.start ?? now
        return programs(for: channelID, from: now.addingTimeInterval(-TimeInterval(hours) * 3_600), hours: hours)
            .filter { $0.end <= boundary && $0.id != current?.id }
            .sorted { $0.start < $1.start }
    }

    public func programs(
        for channelID: String,
        from date: Date,
        hours: Int = 3
    ) -> [LiveTVProgram] {
        guard hours > 0, let channel = channelsByID[channelID] else { return [] }
        if let slot = channel.eventSlot {
            guard case let .active(title, start?) = slot.state else { return [] }
            let end = slot.end ?? start.addingTimeInterval(LiveTVEventSlot.defaultDuration)
            guard start < date.addingTimeInterval(TimeInterval(min(hours, 7 * 24)) * 3_600), end > date else { return [] }
            return [LiveTVProgram(id: "event-\(channelID)", channelID: channelID, title: title, subtitle: "", start: start, end: end)]
        }
        let requestedEnd = date.addingTimeInterval(TimeInterval(min(hours, 7 * 24)) * 3_600)
        if channel.loopTitle != nil, !LiveTVChannelKind.hasExplicitLoopName(channel.name),
           let donor = guideDonorChannelID(for: channelID, from: date, to: requestedEnd) {
            return (importedPrograms[donor] ?? []).filter { $0.start < requestedEnd && $0.end > date }
        }
        if let title = channel.loopTitle {
            let start = min(date, now)
            let end = max(date.addingTimeInterval(TimeInterval(min(hours, 7 * 24)) * 3_600), now.addingTimeInterval(3_600))
            return [LiveTVProgram(
                id: LiveTVProgram.loopID(channelID: channelID), channelID: channelID, title: title, subtitle: "",
                start: start, end: end)]
        }
        guard hasGuide(for: channel) else { return [] }

        if usesPublicStreams {
            let donorID = guideDonorChannelID(for: channelID, from: date, to: requestedEnd) ?? channelID
            return (importedPrograms[donorID] ?? []).filter {
                $0.start < requestedEnd && $0.end > date
            }
        }
        #if DEBUG
        let duration = programDuration(for: channelID)
        var slotStartSeconds = floor(date.timeIntervalSince1970 / duration) * duration
        var result: [LiveTVProgram] = []
        result.reserveCapacity(
            Int(ceil((requestedEnd.timeIntervalSince1970 - slotStartSeconds) / duration))
        )

        while slotStartSeconds < requestedEnd.timeIntervalSince1970 {
            let start = Date(timeIntervalSince1970: slotStartSeconds)
            let end = start.addingTimeInterval(duration)
            result.append(program(for: channel, start: start, end: end))
            slotStartSeconds += duration
        }
        return result
        #else
        return []
        #endif
    }

    #if DEBUG
    public func advanceClock(by interval: TimeInterval) {
        precondition(interval.isFinite && interval >= 0, "The Live TV clock only advances forward.")
        now = now.addingTimeInterval(interval)
        advanceGuideWindowIfIdle()
        if isPaused, playingChannelID != nil {
            behindLiveSeconds += interval
        }
    }
    #endif

    public func tune(_ id: String) {
        let resolvedID = channelsByID[id] != nil ? id : (logicalByChannelID[id]?.primary.id ?? id)
        guard let channel = channelsByID[resolvedID] else {
            tuneFailed = true
            return
        }
        guard channel.eventSlot?.isIdle != true else { return }
        if playingChannelID == resolvedID {
            tuneFailed = false
            return
        }
        #if DEBUG
        guard !simulateTunerBusy else {
            tuneFailed = true
            return
        }
        #endif

        previousChannelID = playingChannelID
        playingChannelID = resolvedID
        isPaused = false
        behindLiveSeconds = 0
        tuneFailed = false
    }

    public func stop() {
        let stopped = playingChannelID
        defer { reclassifySectionMarker(stopped) }
        playingChannelID = nil
        previousChannelID = nil
        isPaused = false
        behindLiveSeconds = 0
        tuneFailed = false
    }

    public func togglePause() {
        guard playingChannelID != nil else { return }
        isPaused.toggle()
    }

    public func goLive() {
        guard playingChannelID != nil else { return }
        isPaused = false
        behindLiveSeconds = 0
    }

    public func tunePrevious() {
        guard let previousChannelID else { return }
        tune(previousChannelID)
    }

    public func clearTuneFailure() {
        tuneFailed = false
    }

    @ObservationIgnored private var searchIndex: SearchIndex?

    private func cancelFilterIndexBuild() {
        filterIndexTask?.cancel()
        filterIndexTask = nil
        favoriteFilters.inFlightTagIndex?.cancel()
        favoriteFilters.inFlightTagIndex = nil
    }

    private func rebuildCatalog(using finished: CatalogBuild? = nil) {
        cancelFilterIndexBuild()
        searchIndex = nil
        isRebuildingCatalog = true
        defer { isRebuildingCatalog = false }
        catalogRevision &+= 1
        lineupRevisions.lineupRevision &+= 1
        let prepared = finished ?? preparedBuild
        if finished == nil { preparedBuild = nil }
        favoriteFilters.invalidateTagIndex()
        if let prepared, let suppliedChannels,
           prepared.inputs == catalogInputs(supplied: suppliedChannels) {
            install(prepared)
            preparedInstallCount += 1
            scheduleFilterCountPrewarm()
            return
        }
        let sourceRows: [LiveTVChannel]
        #if DEBUG
        if let suppliedChannels {
            if isLargeCatalog, !suppliedChannels.isEmpty {
                sourceRows = (0..<5_000).map { index in
                    let channel = suppliedChannels[index % suppliedChannels.count]
                    let copy = index / suppliedChannels.count
                    guard copy > 0 else { return channel }
                    return LiveTVChannel(
                        id: "\(channel.id)-copy-\(copy)", number: index + 1,
                        name: "\(channel.name) (copy \(copy + 1))", category: channel.category,
                        symbol: channel.symbol, accent: channel.accent, source: channel.source,
                        tagline: channel.tagline, logoURL: channel.logoURL, streamURL: channel.streamURL,
                        logoNeedsDarkBackground: channel.logoNeedsDarkBackground,
                        guideID: channel.guideID, guideName: channel.guideName,
                        httpHeaders: channel.httpHeaders,
                        playlistSourceID: channel.playlistSourceID, language: channel.language, country: channel.country,
                        groups: channel.groups, plozzChannelMood: channel.plozzChannelMood,
                        guideLogoURL: channel.guideLogoURL, isAdult: channel.isAdult
                    )
                }
            } else {
                sourceRows = suppliedChannels
            }
        } else {
            let count = isLargeCatalog ? 5_000 : Self.baseStations.count
            sourceRows = (1...count).map(Self.makeChannel)
        }
        #else
        sourceRows = suppliedChannels ?? []
        #endif
        let dedup = Self.applying(channelOverrides, to: currentDeduplication(of: Self.named(sourceRows)), supplied: sourceRows)
        channels = dedup.presented
        logicalChannels = dedup.logical
        logicalByChannelID = dedup.byChannelID
        rawChannelsByID = LiveTVCatalogIndex(dedup.rawNamed)
        channelsByID = LiveTVCatalogIndex(channels)
        organizationState.effectiveFavoriteIDs = Self.expandedFavoriteIDs(
            explicit: preferences.favoriteIDs, category: categoryFavoriteIDs, logicalChannels: logicalChannels
        )
        refreshOrganization()
        refreshCategories()
        dropRemovedPlayback()
        refreshVisibleChannels()
        prepareFilterIndexesInBackground()
        scheduleFilterCountPrewarm()
    }

    private func currentDeduplication(of rawNamed: [LiveTVChannel]) -> DeduplicatedCatalog {
        guard deduplicateChannels, Self.hasSeveralProviders(rawNamed) else {
            return DeduplicatedCatalog(rawNamed: rawNamed, providerPriority: providerPriority)
        }
        if let last = lastDeduplication, last.matches(rawNamed, providerPriority: providerPriority) { return last }
        guard suppliedLineupIsComplete else {
            return DeduplicatedCatalog(rawNamed: rawNamed, providerPriority: providerPriority)
        }
        if let last = DeduplicationRunner.shared.last, last.matches(rawNamed, providerPriority: providerPriority) {
            lastDeduplication = last
            return last
        }
        guard rawNamed.count > Self.synchronousDeduplicationLimit else {
            let result = Self.deduplicatedCatalog(
                rawNamed: rawNamed, enabled: true, providerPriority: providerPriority, reusing: nil)
            lastDeduplication = result
            return result
        }
        scheduleDeduplication(of: rawNamed)
        return DeduplicatedCatalog(
            rawNamed: rawNamed, providerPriority: providerPriority, carryingOver: logicalByChannelID)
    }

    private func scheduleDeduplication(of rawNamed: [LiveTVChannel]) {
        guard deduplicationTask == nil else { return }
        let priority = providerPriority
        deduplicationTask = Task.detached(priority: .utility) { [weak self] in
            guard let grouping = await DeduplicationRunner.shared.grouping(of: rawNamed, providerPriority: priority),
                  !Task.isCancelled else {
                await self?.clearDeduplicationTaskIfCurrent()
                return
            }
            for attempt in 0..<4 {
                guard !Task.isCancelled, let snapshot = await self?.snapshotDeduplicationInputs() else {
                    await self?.clearDeduplicationTaskIfCurrent()
                    return
                }
                guard snapshot.enabled else {
                    await self?.clearDeduplicationTaskIfCurrent()
                    return
                }
                let build = snapshot.inputs.flatMap { Self.build($0, reusing: grouping) }
                guard !Task.isCancelled else {
                    await self?.clearDeduplicationTaskIfCurrent()
                    return
                }
                let forceInstall = attempt == 3
                if await self?.tryPublish(grouping, build: build, forceInstall: forceInstall) == true {
                    return
                }
            }
        }
    }

    private func clearDeduplicationTaskIfCurrent() {
        deduplicationTask = nil
    }

    private func snapshotDeduplicationInputs() -> (enabled: Bool, inputs: CatalogInputs?) {
        guard deduplicateChannels else { return (false, nil) }
        return (true, suppliedChannels.flatMap(catalogInputs(supplied:)))
    }

    private func tryPublish(_ grouping: DeduplicatedCatalog, build: CatalogBuild?, forceInstall: Bool) -> Bool {
        guard deduplicateChannels else {
            deduplicationTask = nil
            return true
        }
        if !forceInstall, let build, let supplied = suppliedChannels,
           let current = catalogInputs(supplied: supplied), build.inputs != current {
            return false
        }
        deduplicationTask = nil
        let replaced = (
            lastDeduplication, channels, logicalChannels, logicalByChannelID, rawChannelsByID, channelsByID, searchIndex, filteredCatalog)
        lastDeduplication = grouping
        rebuildCatalog(using: build)
        Task.detached(priority: .utility) { withExtendedLifetime(replaced) {} }
        return true
    }

    private actor DeduplicationRunner {
        static let shared = DeduplicationRunner()
        private let latest = OSAllocatedUnfairLock<DeduplicatedCatalog?>(initialState: nil)

        nonisolated var last: DeduplicatedCatalog? { latest.withLock { $0 } }

        private(set) var passCount = 0

        func grouping(of rows: [LiveTVChannel], providerPriority: [String]) -> DeduplicatedCatalog? {
            guard !Task.isCancelled else { return nil }
            passCount += 1
            let result = LiveTVModel.deduplicatedCatalog(
                rawNamed: rows, enabled: true, providerPriority: providerPriority, reusing: last)
            latest.withLock { $0 = result }
            return result
        }

        nonisolated func clear() {
            latest.withLock { $0 = nil }
        }
    }

    public static func clearCachedDeduplication() {
        DeduplicationRunner.shared.clear()
    }

    static var deduplicationPassCount: Int { get async { await DeduplicationRunner.shared.passCount } }

    func waitForDeduplication() async {
        while let task = deduplicationTask { await task.value }
    }

    private func dropRemovedPlayback() {
        if let playingChannelID, channelsByID[playingChannelID] == nil, rawChannelsByID[playingChannelID] == nil {
            stop()
        } else if let previousChannelID, channelsByID[previousChannelID] == nil, rawChannelsByID[previousChannelID] == nil {
            self.previousChannelID = nil
        }
    }

    private var usesStableChannelNumbers: Bool {
        #if os(tvOS)
        return preferencesStore != nil
        #else
        return false
        #endif
    }

    nonisolated static func numberingOrder(_ channels: [LiveTVChannel]) -> [String] {
        var last = Int.min
        var sorted = true
        for channel in channels {
            if channel.number < last { sorted = false; break }
            last = channel.number
        }
        if sorted { return channels.filter { !$0.isSectionMarker }.map(\.id) }
        return channels.enumerated().filter { !$0.element.isSectionMarker }
            .sorted { ($0.element.number, $0.offset) < ($1.element.number, $1.offset) }
            .map(\.element.id)
    }

    nonisolated static func renumbered(
        _ channels: [LiveTVChannel], using numbers: LiveTVStableChannelNumbers
    ) -> [LiveTVChannel] {
        guard !numbers.isEmpty else { return channels }
        let highest = numbers.assignments.values.map(\.number).max() ?? 0
        func number(of channel: LiveTVChannel) -> Int {
            if let assigned = numbers.number(for: channel.id) { return assigned }
            return channel.number > highest || channel.isSectionMarker ? channel.number : highest + max(channel.number, 1)
        }
        guard channels.contains(where: { number(of: $0) != $0.number }) else { return channels }
        return channels.map { channel in
            let number = number(of: channel)
            return number == channel.number ? channel : channel.withNumber(number)
        }
    }

    private func adoptStableNumbers(_ channels: [LiveTVChannel]) -> [LiveTVChannel] {
        guard usesStableChannelNumbers else { return channels }
        let updated = stableChannelNumbers.assigning(orderedChannelIDs: Self.numberingOrder(channels), at: Date())
        adoptNumbers(updated)
        return Self.renumbered(channels, using: stableChannelNumbers)
    }

    private func adoptNumbers(_ updated: LiveTVStableChannelNumbers) {
        guard updated != stableChannelNumbers else { return }
        stableChannelNumbers = stableChannelNumbers.merging(updated)
        guard preferencesLoaded, let preferencesStore else { return }
        do {
            var latest = try preferencesStore.load()
            let merged = stableChannelNumbers.merging(latest.stableChannelNumbers)
            latest.stableChannelNumbers = merged
            try preferencesStore.save(latest)
            stableChannelNumbers = merged
        } catch {
            preferencesIssue = .saveFailed
            if pendingPreferences == nil { pendingPreferences = currentPreferences }
        }
    }

    private func adoptedLineup(_ channels: [LiveTVChannel]) throws -> (
        channels: [LiveTVChannel], ids: Set<String>, changed: Bool,
        placeholders: Set<LiveTVPlaceholderLogo>?
    ) {
        let prepared = preparedLineup
        preparedLineup = nil
        let numbers = usesStableChannelNumbers ? stableChannelNumbers : nil
        if let last = lastAdoption, let supplied = suppliedChannels, last.numbered == supplied,
           last.numbers == numbers, last.source == channels {
            return (supplied, last.ids, false, nil)
        }
        if let prepared, prepared.source == channels, prepared.baseline == suppliedChannels,
           prepared.numbersBefore == numbers {
            guard prepared.ids.count == channels.count else { throw LiveTVDataError.duplicateChannelID }
            if let after = prepared.numbersAfter { adoptNumbers(after) }
            rememberAdoption(of: channels, numbered: prepared.numbered, changed: prepared.changed, ids: prepared.ids)
            return (prepared.numbered, prepared.ids, prepared.changed, prepared.placeholders)
        }
        let ids = Set(channels.map(\.id))
        guard ids.count == channels.count else { throw LiveTVDataError.duplicateChannelID }
        let numbered = adoptStableNumbers(channels)
        let changed = suppliedChannels != numbered
        rememberAdoption(of: channels, numbered: numbered, changed: changed, ids: ids)
        return (numbered, ids, changed, nil)
    }

    private func rememberAdoption(
        of channels: [LiveTVChannel], numbered: [LiveTVChannel], changed: Bool, ids: Set<String>
    ) {
        lastAdoption = LastAdoption(
            source: channels, numbers: usesStableChannelNumbers ? stableChannelNumbers : nil,
            numbered: changed ? numbered : suppliedChannels, ids: ids)
    }

    // MARK: Background catalogue build

    private struct BrowseFilter: Equatable, Sendable {
        var query: String
        var category: String?
        var source: LiveTVSource?
        var language: String?
        var country: String?
        var playlistSourceID: String?
        var favoritesOnly: Bool
        var guideOnly: Bool
        var sort: LiveTVSort
        var tagIDs: [String] = []
        var fallbackQueries: [String] = []
    }

    private struct CatalogInputs: Equatable, Sendable {
        var supplied: [LiveTVChannel]
        var overrides: [String: LiveTVChannelMetadataOverride]
        var organization: LiveTVChannelOrganization
        var hiddenChannels: [LiveTVHiddenChannel]
        var scanHidden: Set<String>
        var guideDiscontinued: Set<String>
        var explicitFavorites: Set<String>
        var filter: BrowseFilter
        var recentIDs: [String]
        var favoriteOrder: [String]
        var playingChannelID: String?
        var watchedIDs: [String]
        var deduplicateChannels: Bool
        var providerPriority: [String]
    }

    struct SearchIndex: Sendable {
        struct Entry: Sendable { let name: String; let number: String; let categories: String; let source: String }
        let entries: [Entry]
        let blob: [UInt8]
        let starts: [Int32]

        nonisolated init(_ channels: [LiveTVChannel]) {
            var foldedCategories: [String: String] = [:]
            let entries: [Entry] = channels.map { channel in
                let text = channel.categories.joined(separator: " ")
                let folded: String
                if let known = foldedCategories[text] { folded = known } else {
                    folded = LiveTVModel.normalized(text)
                    foldedCategories[text] = folded
                }
                return Entry(
                    name: LiveTVModel.normalized(channel.name), number: String(channel.number), categories: folded,
                    source: LiveTVModel.normalized(channel.source.rawValue))
            }
            var blob: [UInt8] = []
            blob.reserveCapacity(entries.count * 64)
            var starts: [Int32] = []
            starts.reserveCapacity(entries.count + 1)
            for entry in entries {
                starts.append(Int32(truncatingIfNeeded: blob.count))
                blob.append(contentsOf: entry.name.utf8); blob.append(1)
                blob.append(contentsOf: entry.number.utf8); blob.append(1)
                blob.append(contentsOf: entry.categories.utf8); blob.append(1)
                blob.append(contentsOf: entry.source.utf8); blob.append(2)
            }
            starts.append(Int32(truncatingIfNeeded: blob.count))
            self.entries = entries
            self.blob = blob
            self.starts = starts
        }

        nonisolated func channelIndices(containing query: [UInt8]) -> [Int] {
            guard !query.isEmpty else { return Array(entries.indices) }
            var result: [Int] = []
            blob.withUnsafeBufferPointer { buffer in
                query.withUnsafeBufferPointer { needle in
                    guard let base = buffer.baseAddress, let needleBase = needle.baseAddress else { return }
                    var position = 0
                    while position < buffer.count,
                          let hit = memmem(base + position, buffer.count - position, needleBase, needle.count) {
                        let offset = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                        var low = 0, high = starts.count - 1
                        while low < high {
                            let middle = (low + high + 1) / 2
                            if Int(starts[middle]) <= offset { low = middle } else { high = middle - 1 }
                        }
                        result.append(low)
                        position = Int(starts[low + 1])
                    }
                }
            }
            return result
        }
    }

    private struct CatalogBuild: Sendable {
        let searchIndex: SearchIndex?
        let inputs: CatalogInputs
        let tagIndex: LiveTVChannelTagIndex?
        let channels: [LiveTVChannel]
        let includesLibraryChannels: Bool
        let rawIndex: LiveTVCatalogIndex<LiveTVChannel>
        let grouping: DeduplicatedCatalog
        let deduplication: DeduplicatedCatalog
        let deduplicationIsProvisional: Bool
        let index: LiveTVCatalogIndex<LiveTVChannel>
        let organization: OrganizationResult
        let categories: CategoryResult
        let filtered: FilteredCatalog
        let rows: GuideRows
    }

    private var browseFilter: BrowseFilter {
        let phrase = LiveTVSearchPhrase(query)
        return BrowseFilter(
            query: phrase.name, category: category, source: source, language: language, country: country,
            playlistSourceID: playlistSourceID, favoritesOnly: favoritesOnly, guideOnly: guideOnly, sort: sort,
            tagIDs: favoriteFilters.selectedTagIDs, fallbackQueries: Array(phrase.readings.dropFirst())
        )
    }

    private func catalogInputs(supplied: [LiveTVChannel]) -> CatalogInputs? {
        guard !guideOnly, !isBatchingFilterChanges, !isLargeCatalog else { return nil }
        return CatalogInputs(
            supplied: supplied, overrides: channelOverrides,
            organization: organization, hiddenChannels: hiddenChannels, scanHidden: scanHiddenChannelIDs,
            guideDiscontinued: guideDiscontinuedChannelIDs, explicitFavorites: preferences.favoriteIDs, filter: browseFilter,
            recentIDs: showsRecentChannels ? recentChannelIDs : [], favoriteOrder: favoriteOrder,
            playingChannelID: playingChannelID, watchedIDs: recentChannelIDs,
            deduplicateChannels: deduplicateChannels, providerPriority: providerPriority
        )
    }

    private struct CatalogPreparationTiming {
        private let start: ContinuousClock.Instant?
        private var previous: ContinuousClock.Instant?
        private var phases: [(name: String, elapsed: Duration)] = []

        init() {
            start = HandoffDiagnostics.isEnabled ? .now : nil
            previous = start
        }

        mutating func mark(_ phase: String) {
            guard let previous else { return }
            let now = ContinuousClock.now
            phases.append((phase, previous.duration(to: now)))
            self.previous = now
        }

        func emit(stage: String, count: Int) {
            guard let start else { return }
            let total = Self.milliseconds(start.duration(to: .now))
            let intervals = phases.map { "\($0.name)=\(Self.milliseconds($0.elapsed))ms" }.joined(separator: " ")
            HandoffDiagnostics.emit("LIVE_TV event=prepareCatalog stage=\(stage) channels=\(count) total=\(total)ms \(intervals)")
        }

        private static func milliseconds(_ elapsed: Duration) -> Int64 {
            let parts = elapsed.components
            return parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000
        }
    }

    public func prepareCatalog(channels: [LiveTVChannel], includeFilterIndexes: Bool = true) async {
        var timing = CatalogPreparationTiming()
        let numbers = usesStableChannelNumbers ? stableChannelNumbers : nil
        let current = suppliedChannels
        let source = channels
        defer { timing.emit(stage: "prepare", count: source.count) }
        let derived = await Self.detached { () -> ([LiveTVChannel], Bool, PreparedLineup)? in
            var timing = CatalogPreparationTiming()
            var assigned: LiveTVStableChannelNumbers?
            let numbered: [LiveTVChannel]
            if let numbers {
                let updated = numbers.assigning(orderedChannelIDs: Self.numberingOrder(source), at: Date())
                assigned = updated
                numbered = Self.renumbered(source, using: updated != numbers ? numbers.merging(updated) : numbers)
            } else {
                numbered = source
            }
            timing.mark("numbering")
            guard !Task.isCancelled else { return nil }
            let changed = current != numbered
            timing.mark("compare")
            let ids = Set(source.map(\.id))
            timing.mark("ids")
            guard !Task.isCancelled else { return nil }
            let placeholders = LiveTVLogoPlaceholders.placeholders(in: numbered)
            timing.mark("placeholders")
            let lineup = PreparedLineup(
                source: source, baseline: current, numbersBefore: numbers, numbersAfter: assigned, numbered: numbered,
                changed: changed, ids: ids, placeholders: placeholders)
            timing.emit(stage: "lineup", count: source.count)
            return (numbered, changed, lineup)
        }
        timing.mark("awaitLineup")
        guard let (channels, isNew, lineup) = derived else { return }
        if !Task.isCancelled { preparedLineup = lineup }
        guard isNew, !Task.isCancelled, let inputs = catalogInputs(supplied: channels) else { return }
        timing.mark("inputs")
        let last = lastDeduplication ?? DeduplicationRunner.shared.last
        let groups = logicalByChannelID
        let build = await Self.detached {
            Self.build(inputs, reusing: last, carryingOver: groups, includeFilterIndexes: includeFilterIndexes)
        }
        timing.mark("awaitBuild")
        guard !Task.isCancelled, let build else { return }
        preparedBuild = build
        timing.mark("storeBuild")
    }

    nonisolated static func detached<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        let task = Task.detached(priority: .userInitiated) { work() }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private struct DeduplicatedCatalog: Sendable {
        let rawNamed: [LiveTVChannel]
        let providerPriority: [String]
        let presented: [LiveTVChannel]
        let logical: [LiveTVLogicalChannel]
        let byChannelID: [String: LiveTVLogicalChannel]

        nonisolated init(rawNamed: [LiveTVChannel], providerPriority: [String]) {
            self.rawNamed = rawNamed
            self.providerPriority = providerPriority
            presented = rawNamed
            logical = []
            byChannelID = [:]
        }

        nonisolated init(rawNamed: [LiveTVChannel], providerPriority: [String], logical: [LiveTVLogicalChannel]) {
            self.rawNamed = rawNamed
            self.providerPriority = providerPriority
            self.logical = logical
            presented = logical.map(\.presentedChannel)
            var byID: [String: LiveTVLogicalChannel] = [:]
            byID.reserveCapacity(rawNamed.count + logical.count)
            for item in logical {
                byID[item.id] = item
                for backing in item.backingChannels { byID[backing.id] = item }
            }
            byChannelID = byID
        }

        nonisolated init(
            rawNamed: [LiveTVChannel], providerPriority: [String], carryingOver previous: [String: LiveTVLogicalChannel],
            edits: [String: LiveTVChannelMetadataOverride] = [:]
        ) {
            guard !previous.isEmpty else {
                self.init(rawNamed: rawNamed, providerPriority: providerPriority)
                return
            }
            let rows = Dictionary(rawNamed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var published = Set<String>()
            var logical: [LiveTVLogicalChannel] = []
            for row in rawNamed {
                let group = previous[row.id]
                guard published.insert(group?.id ?? row.id).inserted else { continue }
                let backing = group?.backingChannels.compactMap { rows[$0.id] } ?? [row]
                let primary = backing.first ?? row
                let categorized = edits[primary.id]?.category == nil ? backing : [primary]
                var categories = Set<String>(), sources = Set<String>()
                logical.append(LiveTVLogicalChannel(
                    id: group?.id ?? row.id, primary: primary, backingChannels: backing,
                    matchReason: backing.count > 1 ? group?.matchReason ?? .unique : .unique,
                    guideDonorChannelID: group?.guideDonorChannelID.flatMap { rows[$0] == nil ? nil : $0 },
                    programs: group?.programs ?? [],
                    mergedCategories: categorized.flatMap(\.categories).filter { categories.insert($0).inserted },
                    mergedLogoURL: backing.lazy.compactMap { $0.guideLogoURL ?? $0.logoURL }.first,
                    sourceIDs: backing.map { $0.configuredSourceID ?? $0.source.rawValue }.filter { sources.insert($0).inserted }
                ))
            }
            self.init(rawNamed: rawNamed, providerPriority: providerPriority, logical: logical)
        }

        nonisolated func matches(_ rows: [LiveTVChannel], providerPriority priority: [String]) -> Bool {
            providerPriority == priority && rawNamed == rows
        }
    }

    nonisolated static func hasSeveralProviders(_ rows: [LiveTVChannel]) -> Bool {
        func provider(_ row: LiveTVChannel) -> String { row.configuredSourceID ?? row.source.rawValue }
        guard let first = rows.first(where: { $0.source != .plozz }).map(provider) else { return false }
        return rows.contains { $0.source != .plozz && provider($0) != first }
    }

    private nonisolated static func deduplicatedCatalog(
        rawNamed: [LiveTVChannel], enabled: Bool, providerPriority: [String], reusing last: DeduplicatedCatalog?
    ) -> DeduplicatedCatalog {
        guard enabled, hasSeveralProviders(rawNamed) else {
            return DeduplicatedCatalog(rawNamed: rawNamed, providerPriority: providerPriority)
        }
        if let last, last.matches(rawNamed, providerPriority: providerPriority) { return last }
        let result = LiveTVChannelDeduplicator.deduplicate(
            channels: rawNamed,
            options: LiveTVDeduplicationOptions(isEnabled: true, providerPriority: providerPriority),
            measuredQuality: .shared
        )
        return DeduplicatedCatalog(rawNamed: rawNamed, providerPriority: providerPriority, logical: result.logicalChannels)
    }

    private nonisolated static func build(
        _ inputs: CatalogInputs, reusing last: DeduplicatedCatalog?,
        carryingOver groups: [String: LiveTVLogicalChannel]? = nil,
        includeFilterIndexes: Bool = true
    ) -> CatalogBuild? {
        var timing = CatalogPreparationTiming()
        let rawNamed = named(inputs.supplied)
        guard !Task.isCancelled else { return nil }
        let needsMatching = inputs.deduplicateChannels && rawNamed.count > synchronousDeduplicationLimit && hasSeveralProviders(rawNamed)
            && last?.matches(rawNamed, providerPriority: inputs.providerPriority) != true
        let grouping: DeduplicatedCatalog
        let isProvisional: Bool
        if let groups, needsMatching {
            grouping = DeduplicatedCatalog(rawNamed: rawNamed, providerPriority: inputs.providerPriority, carryingOver: groups)
            isProvisional = true
        } else {
            grouping = deduplicatedCatalog(
                rawNamed: rawNamed, enabled: inputs.deduplicateChannels, providerPriority: inputs.providerPriority,
                reusing: last
            )
            isProvisional = false
        }
        let dedup = applying(inputs.overrides, to: grouping, supplied: inputs.supplied)
        let channels = dedup.presented
        let includesLibraryChannels = channels.contains { $0.source == .plozz }
        timing.mark("named")
        guard !Task.isCancelled else { return nil }
        let needsTagIndex = includeFilterIndexes || !inputs.filter.tagIDs.isEmpty
        let needsSearchIndex = includeFilterIndexes || !inputs.filter.query.isEmpty || inputs.filter.sort == .name
        let isAbandoned = OSAllocatedUnfairLock(initialState: false)
        defer { isAbandoned.withLock { $0 = true } }
        let tagIndexBox = OSAllocatedUnfairLock<LiveTVChannelTagIndex?>(initialState: nil)
        let searchIndexBox = OSAllocatedUnfairLock<SearchIndex?>(initialState: nil)
        let pendingIndexes = DispatchGroup()
        let qos: DispatchQoS.QoSClass = Task.currentPriority <= .utility ? .utility : .userInitiated
        if needsTagIndex {
            DispatchQueue.global(qos: qos).async(group: pendingIndexes) {
                var timing = CatalogPreparationTiming()
                guard !isAbandoned.withLock({ $0 }) else { return }
                let tags = LiveTVChannelTagIndex.buildInParallel(channels: channels)
                tagIndexBox.withLock { $0 = tags }
                timing.mark("tagIndex")
                timing.emit(stage: "tagIndex", count: channels.count)
            }
        }
        if needsSearchIndex {
            DispatchQueue.global(qos: qos).async(group: pendingIndexes) {
                var timing = CatalogPreparationTiming()
                guard !isAbandoned.withLock({ $0 }) else { return }
                let search = SearchIndex(channels)
                searchIndexBox.withLock { $0 = search }
                timing.mark("searchIndex")
                timing.emit(stage: "searchIndex", count: channels.count)
            }
        }
        let rawIndex = LiveTVCatalogIndex(dedup.rawNamed)
        let index = dedup.logical.isEmpty ? rawIndex : LiveTVCatalogIndex(channels)
        timing.mark("catalogIndex")
        guard !Task.isCancelled else { return nil }
        let rawManual = Set(inputs.hiddenChannels.map(\.id))
        let rawHealth = inputs.scanHidden.union(inputs.guideDiscontinued)
        let combinedHidden = everyCopyHiddenIDs(rawManual.union(rawHealth), logical: dedup.byChannelID)
        let pureHealth = everyCopyHiddenIDs(rawHealth, logical: dedup.byChannelID)
        let manuallyHidden = combinedHidden.subtracting(pureHealth)
        let organization = organizationResult(
            channels: channels, index: index, organization: inputs.organization,
            manuallyHidden: manuallyHidden, scanHidden: pureHealth,
            guideDiscontinued: [], hiddenChannels: inputs.hiddenChannels, logical: dedup.byChannelID
        )
        let hidden = combinedHidden.union(organization.hidden)
        timing.mark("organization")
        guard !Task.isCancelled else { return nil }
        let categories = categoryResult(channels: channels, hidden: hidden)
        timing.mark("categories")
        guard !Task.isCancelled else { return nil }
        let favoriteIDs = expandedFavoriteIDs(
            explicit: inputs.explicitFavorites, category: organization.favorites, logicalChannels: dedup.logical
        )
        if needsTagIndex || needsSearchIndex { pendingIndexes.wait() }
        let tagIndex = tagIndexBox.withLock { $0 }
        let searchIndex = searchIndexBox.withLock { $0 }
        if needsTagIndex { precondition(tagIndex != nil, "Tag index must finish before filtering") }
        if needsSearchIndex { precondition(searchIndex != nil, "Search index must finish before filtering") }
        timing.mark("awaitIndexes")
        let watchedListed = Set(inputs.watchedIDs.map { dedup.byChannelID[$0]?.presentedChannel.id ?? $0 })
        let tagMembers = (inputs.filter.tagIDs.isEmpty || tagIndex == nil) ? nil : LiveTVFavoriteFilterState.memberIDs(
            of: inputs.filter.tagIDs, index: tagIndex!, channels: channels,
            live: LiveTVLiveTagMembers(favouriteIDs: favoriteIDs, recentIDs: watchedListed))
        timing.mark("tagMembers")
        let filtered = filteredCatalog(
            channels: channels, searchIndex: searchIndex, filter: inputs.filter, hidden: hidden, favoriteIDs: favoriteIDs, tagMembers: tagMembers,
            categories: categories.categories, categoryIndices: categories.indices,
            previous: FilteredCatalog(channels: [], categories: []), refreshCategoryCounts: true,
            hasGuide: { _ in true }, logicalByChannelID: dedup.byChannelID
        )
        timing.mark("filtered")
        let rows = guideRows(
            visible: filtered.channels, recentIDs: inputs.recentIDs,
            favoriteOrder: inputs.favoriteOrder, favoriteIDs: favoriteIDs, logicalByChannelID: dedup.byChannelID
        )
        timing.mark("guideRows")
        timing.emit(stage: "build", count: inputs.supplied.count)
        return CatalogBuild(
            searchIndex: searchIndex, inputs: inputs, tagIndex: tagIndex, channels: channels,
            includesLibraryChannels: includesLibraryChannels,
            rawIndex: rawIndex, grouping: grouping, deduplication: dedup, deduplicationIsProvisional: isProvisional,
            index: index, organization: organization,
            categories: categories, filtered: filtered, rows: rows
        )
    }

    public func prepareFilterIndexesInBackground() {
        guard favoriteFilters.chipCountSnapshot() == nil,
              !channels.isEmpty,
              filterIndexTask == nil else { return }
        let snapshotChannels = channels
        let revision = lineupRevision
        let handle = LiveTVInFlightTagIndexBuild(channels: snapshotChannels)
        favoriteFilters.inFlightTagIndex = handle
        DispatchQueue.global(qos: .utility).async(execute: handle.workItem)
        let needsSearch = searchIndex == nil
        filterIndexTask = Task { [weak self] in
            let tags: LiveTVChannelTagIndex? = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let resumed = OSAllocatedUnfairLock(initialState: false)
                    handle.workItem.notify(queue: DispatchQueue.global(qos: .utility)) {
                        let first = resumed.withLock { done -> Bool in
                            if done { return false }
                            done = true
                            return true
                        }
                        if first { continuation.resume(returning: handle.result.withLock { $0 }) }
                    }
                }
            } onCancel: {
                handle.cancel()
            }
            guard !Task.isCancelled else { return }
            let search: SearchIndex?
            if needsSearch {
                let searchTask = Task.detached(priority: .utility) { SearchIndex(snapshotChannels) }
                search = await withTaskCancellationHandler { await searchTask.value } onCancel: { searchTask.cancel() }
            } else {
                search = nil
            }
            guard let self else { return }
            if !Task.isCancelled { self.filterIndexTask = nil }
            guard !Task.isCancelled, self.lineupRevision == revision else { return }
            if self.favoriteFilters.chipCountSnapshot() == nil, let tags {
                self.favoriteFilters.install(tagIndex: tags, channels: snapshotChannels, positionOf: self.channelPosition(for:))
                self.scheduleFilterCountPrewarm()
            } else if self.favoriteFilters.inFlightTagIndex === handle {
                self.favoriteFilters.inFlightTagIndex = nil
            }
            if self.searchIndex == nil, let search { self.searchIndex = search }
        }
    }

    private func install(_ build: CatalogBuild) {
        cancelFilterIndexBuild()
        precomputedIncludesLibraryChannels = build.includesLibraryChannels
        channels = build.channels
        logicalChannels = build.deduplication.logical
        logicalByChannelID = build.deduplication.byChannelID
        if build.deduplicationIsProvisional {
            scheduleDeduplication(of: build.grouping.rawNamed)
        } else if build.inputs.deduplicateChannels {
            lastDeduplication = build.grouping
        }
        rawChannelsByID = build.rawIndex
        searchIndex = build.searchIndex
        channelsByID = build.index
        if let tagIndex = build.tagIndex {
            favoriteFilters.install(tagIndex: tagIndex, channels: build.channels, positionOf: channelPosition(for:))
        }
        install(build.organization)
        install(build.categories)
        dropRemovedPlayback()
        if preferencesLoaded, savedBrowse != browsePreferences {
            _ = persistPreferences(currentPreferences)
        }
        filteredCatalog = build.filtered
        if searchGuide == nil { install(build.rows) } else { refreshGuideChannels() }
        if build.tagIndex == nil { prepareFilterIndexesInBackground() }
    }

    private nonisolated static func applyingNames(
        _ channels: [LiveTVChannel], overrides: [String: LiveTVChannelMetadataOverride]
    ) -> [LiveTVChannel] {
        guard !overrides.isEmpty else { return channels }
        return channels.map { channel in
            guard let value = overrides[channel.id], value.parseName == true else { return channel }
            return channel.applyingName(value.name)
        }
    }

    private nonisolated static func applying(
        _ overrides: [String: LiveTVChannelMetadataOverride], to grouping: DeduplicatedCatalog, supplied: [LiveTVChannel]
    ) -> DeduplicatedCatalog {
        guard !overrides.isEmpty else { return grouping }
        var edits = overrides
        for id in overrides.keys {
            guard let group = grouping.byChannelID[id], group.isCollapsed else { continue }
            edits[group.primary.id] = combinedEdit(of: group, overrides: overrides)
        }
        let edited = supplied.filter { edits[$0.id] != nil && !$0.isSectionMarker }
        guard !edited.isEmpty else { return grouping }
        let renamed = applyingNames(edited, overrides: edits)
        let candidates = eventTimeZones(in: renamed).candidates
        let zones = candidates.isEmpty ? [:] : eventTimeZones(in: supplied.filter { !$0.isSectionMarker }).zones
        let replacements = LiveTVCatalogIndex(
            namedRows(renamed[...], overrides: edits, eventZones: (candidates, zones), builtAt: Date()))
        var rows: [LiveTVChannel] = []
        rows.reserveCapacity(grouping.rawNamed.count + edited.count)
        var next = grouping.rawNamed.startIndex
        for channel in supplied {
            let isNamed = next < grouping.rawNamed.endIndex && grouping.rawNamed[next].id == channel.id
            if edits[channel.id] == nil {
                if isNamed { rows.append(grouping.rawNamed[next]) }
            } else if let replacement = replacements[channel.id] {
                rows.append(replacement)
            }
            if isNamed { next += 1 }
        }
        return DeduplicatedCatalog(
            rawNamed: rows, providerPriority: grouping.providerPriority, carryingOver: grouping.byChannelID, edits: edits)
    }

    private nonisolated static func combinedEdit(
        of group: LiveTVLogicalChannel, overrides: [String: LiveTVChannelMetadataOverride]
    ) -> LiveTVChannelMetadataOverride? {
        let saved = group.backingChannels.compactMap { overrides[$0.id] }
        guard !saved.isEmpty else { return nil }
        let name = saved.first { $0.name != nil }
        var edit = LiveTVChannelMetadataOverride(
            name: name?.name, category: saved.lazy.compactMap(\.category).first,
            language: saved.lazy.compactMap(\.language).first, country: saved.lazy.compactMap(\.country).first)
        edit.parseName = name?.parseName
        return edit
    }

    private nonisolated static func named(_ channels: [LiveTVChannel]) -> [LiveTVChannel] {
        let kept = channels.filter { !$0.isSectionMarker }
        #if DEBUG
        if kept.count != channels.count { PlozzLog.app.debug("Excluded \(channels.count - kept.count) section markers from the catalog") }
        #endif
        let channels = kept
        let eventZones = eventTimeZones(in: channels)
        let builtAt = Date()
        let workers = min(8, ProcessInfo.processInfo.activeProcessorCount, channels.count / 2_048)
        guard workers > 1 else {
            return namedRows(channels[...], overrides: [:], eventZones: eventZones, builtAt: builtAt)
        }
        let chunks = OSAllocatedUnfairLock(initialState: [[LiveTVChannel]](repeating: [], count: workers))
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            let start = channels.count * worker / workers
            let end = channels.count * (worker + 1) / workers
            let rows = namedRows(channels[start..<end], overrides: [:], eventZones: eventZones, builtAt: builtAt)
            chunks.withLock { $0[worker] = rows }
        }
        var result: [LiveTVChannel] = []
        result.reserveCapacity(channels.count)
        for chunk in chunks.withLock({ $0 }) { result.append(contentsOf: chunk) }
        return result
    }

    private nonisolated static func namedRows(
        _ channels: ArraySlice<LiveTVChannel>, overrides channelOverrides: [String: LiveTVChannelMetadataOverride],
        eventZones: (candidates: Set<String>, zones: [String?: TimeZone]), builtAt: Date
    ) -> [LiveTVChannel] {
        var loopGroups: [String: Bool] = [:]
        var splitter = IPTVChannelName.BatchSplitter()
        var classifier = LiveTVLineupClassifier()
        return channels.compactMap { channel -> LiveTVChannel? in
            let value = channelOverrides[channel.id]
            var name = channel.name
            var tags = channel.tags
            var language = channel.language
            var country = channel.country
            var eventSlot = channel.eventSlot
            var loopTitle = channel.loopTitle
            if channel.source == .iptv {
                eventSlot = eventZones.candidates.contains(channel.id)
                    ? LiveTVEventSlotClassifier.classify(
                        name: channel.name, groups: channel.categories,
                        timeZone: eventZones.zones[channel.playlistSourceID] ?? .current)
                    : nil
                loopTitle = eventSlot == nil ? LiveTVChannelKind.catalogLoopTitle(
                    name: channel.name, groups: channel.categories, loopGroups: &loopGroups) : nil
                let split = splitter.split(channel.name, groups: channel.categories)
                tags = split.tags
                name = split.name
                if language == nil { language = tags.lazy.compactMap(\.language).first }
                if country == nil { country = LiveTVLineupPlace.statedCountry(of: channel, tags: tags, classifier: &classifier) }
            }
            if let slot = eventSlot, LiveTVPlaceholder.isPlaceholder(
                slot, inEventGroup: channel.categories.contains(where: LiveTVEventSlotClassifier.isEventGroup), now: builtAt) { return nil }
            if value?.name == nil,
               channel.source == .iptv
                   ? LiveTVDiscontinuedChannel.isDiscontinuedNoticeText(name)
                   : LiveTVDiscontinuedChannel.isDiscontinuedChannelName(name) {
                return nil
            }
            if channel.source != .iptv || value?.parseName != true { name = value?.name ?? name }
            if value == nil, name == channel.name, tags == channel.tags,
               language == channel.language, country == channel.country, eventSlot == channel.eventSlot,
               loopTitle == channel.loopTitle { return channel }
            return LiveTVChannel(
                id: channel.id, number: channel.number, name: name,
                category: value?.category ?? channel.category, symbol: channel.symbol, accent: channel.accent,
                source: channel.source, tagline: channel.tagline, logoURL: channel.logoURL,
                streamURL: channel.streamURL, logoNeedsDarkBackground: channel.logoNeedsDarkBackground,
                guideID: channel.guideID, guideName: channel.guideName, httpHeaders: channel.httpHeaders,
                playlistSourceID: channel.playlistSourceID, language: value?.language ?? language,
                country: value?.country ?? country, groups: value?.category.map { [$0] } ?? channel.groups,
                plozzChannelMood: channel.plozzChannelMood, tags: tags, eventSlot: eventSlot, guideLogoURL: channel.guideLogoURL,
                loopTitle: loopTitle, replayAvailability: channel.replayAvailability, providerNumber: channel.providerNumber,
                isAdult: channel.isAdult
            )
        }
    }

    private nonisolated static func eventTimeZones(
        in channels: [LiveTVChannel]
    ) -> (candidates: Set<String>, zones: [String?: TimeZone]) {
        var groupIsEvent: [String: Bool] = [:]
        let isEventGroup: (String) -> Bool = { group in
            if let known = groupIsEvent[group] { return known }
            let value = LiveTVEventSlotClassifier.isEventGroup(group)
            groupIsEvent[group] = value
            return value
        }
        var candidates = Set<String>()
        var namesBySource: [String?: [String]] = [:]
        for channel in channels where channel.source == .iptv
            && LiveTVEventSlotClassifier.isCandidate(name: channel.name, groups: channel.categories, groupIsEvent: isEventGroup) {
            candidates.insert(channel.id)
            namesBySource[channel.playlistSourceID, default: []].append(channel.name)
        }
        var zones: [String?: TimeZone] = [:]
        for (source, names) in namesBySource {
            guard let inferred = LiveTVEventTimeZoneInference.infer(from: names) else {
                #if DEBUG
                PlozzLog.app.debug("Event stamps of source \(source ?? "-") read in the viewer's time zone (no zone agreed)")
                #endif
                continue
            }
            zones[source] = inferred.timeZone
            #if DEBUG
            PlozzLog.app.debug(
                "Event stamps of source \(source ?? "-") read in \(inferred.abbreviation) (\(inferred.matches) of \(inferred.samples) zone-named events agree)")
            #endif
        }
        return (candidates, zones)
    }

    func refreshVisibleChannels(refreshCategoryCounts: Bool = true) {
        guard !isBatchingFilterChanges else { return }
        if preferencesLoaded, savedBrowse != browsePreferences {
            _ = persistPreferences(currentPreferences)
        }
        if searchIndex == nil, !query.isEmpty || sort == .name { searchIndex = SearchIndex(channels) }
        filteredCatalog = Self.filteredCatalog(
            channels: channels, searchIndex: searchIndex, filter: browseFilter, hidden: effectiveHiddenChannelIDs, favoriteIDs: favoriteIDs,
            tagMembers: searchesMyChannels ? nil : favoriteFilters.selectedMembers(
                channels: channels, live: liveTagMembers, positionOf: channelPosition(for:)),
            categories: categories, categoryIndices: categoryChannelIndices, previous: filteredCatalog,
            refreshCategoryCounts: refreshCategoryCounts, hasGuide: { hasGuide(for: $0) }, logicalByChannelID: logicalByChannelID
        )
        refreshGuideChannels()
    }

    private nonisolated static func matchesSource(
        _ channel: LiveTVChannel, logical: LiveTVLogicalChannel?,
        kind: LiveTVSource?, configuredID: String?
    ) -> Bool {
        guard kind != nil || configuredID != nil else { return true }
        return (logical?.backingChannels ?? [channel]).contains {
            (kind == nil || $0.source == kind) && (configuredID == nil || $0.configuredSourceID == configuredID)
        }
    }

    private nonisolated static func filteredCatalog(
        channels: [LiveTVChannel], searchIndex: SearchIndex?, filter: BrowseFilter, hidden: Set<String>, favoriteIDs: Set<String>,
        tagMembers: Set<String>?, categories: [String], categoryIndices: [String: [Int]], previous: FilteredCatalog,
        refreshCategoryCounts: Bool, hasGuide: (LiveTVChannel) -> Bool,
        logicalByChannelID: [String: LiveTVLogicalChannel]
    ) -> FilteredCatalog {
        let first = filteredCatalogReading(
            channels: channels, searchIndex: searchIndex, filter: filter, hidden: hidden, favoriteIDs: favoriteIDs,
            tagMembers: tagMembers, categories: categories, categoryIndices: categoryIndices, previous: previous,
            refreshCategoryCounts: refreshCategoryCounts, hasGuide: hasGuide, logicalByChannelID: logicalByChannelID
        )
        guard first.channels.isEmpty, !filter.fallbackQueries.isEmpty else { return first }
        var examined = first.candidatesExamined
        for fallback in filter.fallbackQueries {
            var reading = filter
            reading.query = fallback
            reading.fallbackQueries = []
            var result = filteredCatalogReading(
                channels: channels, searchIndex: searchIndex, filter: reading, hidden: hidden, favoriteIDs: favoriteIDs,
                tagMembers: tagMembers, categories: categories, categoryIndices: categoryIndices, previous: first,
                refreshCategoryCounts: false, hasGuide: hasGuide, logicalByChannelID: logicalByChannelID
            )
            examined += result.candidatesExamined
            result.candidatesExamined = examined
            if !result.channels.isEmpty { return result }
        }
        return first
    }

    private nonisolated static func filteredCatalogReading(
        channels: [LiveTVChannel], searchIndex: SearchIndex?, filter: BrowseFilter, hidden: Set<String>, favoriteIDs: Set<String>,
        tagMembers: Set<String>?, categories: [String], categoryIndices: [String: [Int]], previous: FilteredCatalog,
        refreshCategoryCounts: Bool, hasGuide: (LiveTVChannel) -> Bool,
        logicalByChannelID: [String: LiveTVLogicalChannel]
    ) -> FilteredCatalog {
        let normalizedQuery = Self.normalized(filter.query)
        let queryBytes = Array(normalizedQuery.utf8)
        let categoryMatches = normalizedQuery.isEmpty ? [] : categories.filter {
            Self.normalized($0).contains(normalizedQuery)
        }
        let matchingCategoryNames = Set(categoryMatches)
        var visibleCategoryMatches = Set<String>()
        let eventsMode = filter.category == LiveTVEventSlotClassifier.filterName
            || filter.tagIDs.contains(LiveTVFilterTagCatalog.liveEventsID)
        let selectedCategory = eventsMode ? nil : filter.category.map(Self.normalized)
        let hiddenChannelIDs = hidden
        let language = filter.language.map(Self.normalized)
        let country = filter.country.map(Self.normalized)
        let source = filter.source
        let playlistSourceID = filter.playlistSourceID
        let favoritesOnly = filter.favoritesOnly
        let guideOnly = filter.guideOnly
        let sort = filter.sort

        func isEligible(_ channel: LiveTVChannel) -> Bool {
            (channel.eventSlot != nil) == eventsMode && isEligibleIgnoringEvents(channel)
        }
        func isEligibleIgnoringEvents(_ channel: LiveTVChannel) -> Bool {
            !hiddenChannelIDs.contains(channel.id)
                && (tagMembers == nil || tagMembers?.contains(channel.id) == true)
                && matchesSource(channel, logical: logicalByChannelID[channel.id], kind: source, configuredID: playlistSourceID)
                && (language == nil || channel.languages.contains(where: { Self.normalized($0) == language }))
                && (country == nil || channel.countries.contains(where: { Self.normalized($0) == country }))
                && (!favoritesOnly || favoriteIDs.contains(channel.id))
                && (!guideOnly || hasGuide(channel))
        }

        var counts = previous.categoryCounts
        var total = previous.totalCount
        var lineup = previous.lineupCount
        var activeEvents = previous.activeEventCount
        if refreshCategoryCounts {
            activeEvents = 0
            var normalizedCounts: [String: Int] = [:]
            var eligibleCategories = Set<String>()
            total = 0
            lineup = 0
            var normalizedNames: [String: String] = [:]
            func normalizedName(_ category: String) -> String {
                if let known = normalizedNames[category] { return known }
                let value = Self.normalized(category)
                normalizedNames[category] = value
                return value
            }
            var strictlyNumbered = sort == .channelNumber
            var previousNumber = Int.min
            for channel in channels where !hiddenChannelIDs.contains(channel.id) {
                if strictlyNumbered {
                    strictlyNumbered = channel.number > previousNumber
                    previousNumber = channel.number
                }
                if channel.eventSlot == nil { lineup += 1 }
                guard isEligibleIgnoringEvents(channel) else { continue }
                if let slot = channel.eventSlot {
                    if !slot.isIdle { activeEvents += 1 }
                    continue
                }
                total += 1
                let categories = channel.categories
                eligibleCategories.formUnion(categories)
                if categories.count == 1 {
                    normalizedCounts[normalizedName(categories[0]), default: 0] += 1
                } else {
                    for name in Set(categories.map(normalizedName)) {
                        normalizedCounts[name, default: 0] += 1
                    }
                }
            }
            counts = Dictionary(uniqueKeysWithValues: eligibleCategories.map {
                ($0, normalizedCounts[normalizedName($0), default: 0])
            })
            if strictlyNumbered, total == channels.count, !eventsMode, selectedCategory == nil, normalizedQuery.isEmpty {
                return FilteredCatalog(
                    channels: channels, categories: [], categoryCounts: counts, totalCount: total,
                    lineupCount: lineup, activeEventCount: activeEvents, candidatesExamined: channels.count)
            }
        }

        var foldedCategoryText: [String: String] = [:]
        let queryHasControlCharacters = queryBytes.contains { $0 < 0x20 }
        let candidates: [Int]
        if let selectedCategory {
            candidates = categoryIndices[selectedCategory] ?? []
        } else if let searchIndex, searchIndex.entries.count == channels.count, !normalizedQuery.isEmpty,
                  matchingCategoryNames.isEmpty, !queryHasControlCharacters {
            candidates = searchIndex.channelIndices(containing: queryBytes)
        } else {
            candidates = Array(channels.indices)
        }
        let indexEntries = searchIndex.flatMap { $0.entries.count == channels.count ? $0.entries : nil }
        let entries = normalizedQuery.isEmpty || !matchingCategoryNames.isEmpty ? nil : indexEntries
        var visibleChannels = candidates.compactMap {
            index -> (index: Int, rank: Int, number: Int, id: String, name: String)? in
            var indexedRank: Int?
            if let entries {
                guard let rank = Self.searchRank(entries[index], queryBytes: queryBytes, query: normalizedQuery) else { return nil }
                indexedRank = rank
            }
            let channel = channels[index]
            guard isEligible(channel) else { return nil }
            if !matchingCategoryNames.isEmpty {
                for category in channel.categories where matchingCategoryNames.contains(category) {
                    visibleCategoryMatches.insert(category)
                }
            }

            let entry = indexEntries?[index]
            let name = sort == .name || !normalizedQuery.isEmpty ? (entry?.name ?? Self.normalized(channel.name)) : ""
            guard !normalizedQuery.isEmpty else { return (index, 0, channel.number, channel.id, name) }
            if let indexedRank { return (index, indexedRank, channel.number, channel.id, name) }
            let number = entry?.number ?? channel.displayNumber
            if number == normalizedQuery {
                return (index, 0, channel.number, channel.id, name)
            }
            let foldedCategories: String
            if let entry { foldedCategories = entry.categories } else {
                let categoryText = channel.categories.joined(separator: " ")
                if let known = foldedCategoryText[categoryText] { foldedCategories = known } else {
                    foldedCategories = Self.normalized(categoryText)
                    foldedCategoryText[categoryText] = foldedCategories
                }
            }
            let source = entry?.source ?? Self.normalized(channel.source.rawValue)
            if name.utf8.starts(with: queryBytes) || number.utf8.starts(with: queryBytes)
                || foldedCategories.utf8.starts(with: queryBytes) || source.utf8.starts(with: queryBytes) {
                return (index, 1, channel.number, channel.id, name)
            }
            if Self.contains(name, queryBytes) || Self.contains(number, queryBytes)
                || Self.contains(foldedCategories, queryBytes) || Self.contains(source, queryBytes) {
                return (index, 2, channel.number, channel.id, name)
            }
            return nil
        }
        .sorted { lhs, rhs in
            if lhs.rank != rhs.rank {
                return lhs.rank < rhs.rank
            }
            switch sort {
            case .channelNumber:
                if lhs.number != rhs.number {
                    return lhs.number < rhs.number
                }
            case .name:
                if lhs.name != rhs.name { return lhs.name < rhs.name }
            }
            return lhs.id < rhs.id
        }
        .map { channels[$0.index] }
        if eventsMode, normalizedQuery.isEmpty { visibleChannels = eventOrdered(visibleChannels) }
        return FilteredCatalog(
            channels: visibleChannels,
            categories: categoryMatches.filter { visibleCategoryMatches.contains($0) },
            categoryCounts: counts, totalCount: total, lineupCount: lineup,
            activeEventCount: activeEvents, candidatesExamined: candidates.count
        )
    }

    private nonisolated static func eventOrdered(_ channels: [LiveTVChannel]) -> [LiveTVChannel] {
        func group(_ channel: LiveTVChannel) -> Int {
            guard let slot = channel.eventSlot, !slot.isIdle else { return 2 }
            return slot.start == nil ? 1 : 0
        }
        return channels.sorted { lhs, rhs in
            let (left, right) = (group(lhs), group(rhs))
            if left != right { return left < right }
            if left == 0, let a = lhs.eventSlot?.start, let b = rhs.eventSlot?.start, a != b { return a < b }
            if lhs.number != rhs.number { return lhs.number < rhs.number }
            return lhs.id < rhs.id
        }
    }

    private struct CategoryResult: Sendable {
        let indices: [String: [Int]]
        let categories: [String]
        let languages: [String]
        let countries: [String]
    }

    private func refreshCategories() {
        install(Self.categoryResult(channels: channels, hidden: effectiveHiddenChannelIDs))
    }

    private func install(_ result: CategoryResult) {
        categoryChannelIndices = result.indices
        categories = result.categories
        languages = result.languages
        countries = result.countries
    }

    private nonisolated static func categoryResult(
        channels: [LiveTVChannel], hidden hiddenChannelIDs: Set<String>
    ) -> CategoryResult {
        var categoryValues = Set<String>()
        var languageValues = Set<String>()
        var countryValues = Set<String>()
        var categoryIndices: [String: [Int]] = [:]
        var normalizedCategories: [String: String] = [:]
        for (index, channel) in channels.enumerated() where !hiddenChannelIDs.contains(channel.id) {
            categoryValues.formUnion(channel.categories)
            var seenCategories = Set<String>()
            for category in channel.categories {
                let normalized = normalizedCategories[category] ?? Self.normalized(category)
                normalizedCategories[category] = normalized
                if seenCategories.insert(normalized).inserted {
                    categoryIndices[normalized, default: []].append(index)
                }
            }
            if let language = channel.language { languageValues.insert(language) }
            if let country = channel.country { countryValues.insert(country) }
        }
        return CategoryResult(
            indices: categoryIndices,
            categories: categoryValues.sorted { Self.normalized($0) < Self.normalized($1) },
            languages: Set(languageValues.flatMap(LiveTVChannel.metadataValues)).sorted(),
            countries: Set(countryValues.flatMap(LiveTVChannel.metadataValues)).sorted()
        )
    }

    private struct OrganizationResult: Sendable {
        let favorites: Set<String>
        let hidden: Set<String>
        let summaries: [LiveTVCategorySummary]
        let entries: [LiveTVHiddenChannelEntry]
        let countries: [String]
        let languages: [String]
    }

    private func refreshOrganization() {
        let rawHealth = scanHiddenChannelIDs.union(guideDiscontinuedChannelIDs)
        let combined = Self.everyCopyHiddenIDs(hiddenChannelIDs.union(rawHealth), logical: logicalByChannelID)
        let pureHealth = Self.everyCopyHiddenIDs(rawHealth, logical: logicalByChannelID)
        let manuallyHidden = combined.subtracting(pureHealth)
        install(Self.organizationResult(
            channels: channels, index: channelsByID, organization: organization,
            manuallyHidden: manuallyHidden, scanHidden: pureHealth,
            guideDiscontinued: [], hiddenChannels: hiddenChannels, logical: logicalByChannelID
        ))
    }

    private func install(_ result: OrganizationResult) {
        categoryFavoriteIDs = result.favorites
        organizationHiddenChannelIDs = result.hidden
        categorySummaries = result.summaries
        hiddenChannelEntries = result.entries
        organizationCountries = result.countries
        organizationLanguages = result.languages
    }

    private nonisolated static func organizationResult(
        channels: [LiveTVChannel], index channelsByID: LiveTVCatalogIndex<LiveTVChannel>,
        organization: LiveTVChannelOrganization, manuallyHidden: Set<String>, scanHidden scanHiddenChannelIDs: Set<String>,
        guideDiscontinued: Set<String>, hiddenChannels: [LiveTVHiddenChannel], logical: [String: LiveTVLogicalChannel]
    ) -> OrganizationResult {
        var summaries = organization.categories.mapValues { (rule: $0, total: 0, visible: 0) }
        var favorites = Set<String>()
        var hidden = Set<String>()
        var entries: [LiveTVHiddenChannelEntry] = []
        var countryValues = organization.region.countries
        var languageValues = organization.region.languages
        var categoryKeys: [String: [String: String]] = [:]
        var regions: [String: [String]] = [:]
        func values(_ raw: String?) -> [String] {
            guard let raw else { return [] }
            if let cached = regions[raw] { return cached }
            let parsed = LiveTVChannel.metadataValues(raw)
            regions[raw] = parsed
            return parsed
        }
        var countries = Set<String>()
        var languages = Set<String>()
        for channel in channels {
            let metadata = channel.organizationMetadata(values: values)
            let sourceKey = channel.configuredSourceID ?? ""
            let categoryIDs: [String] = metadata?.categories.map { name in
                if let id = categoryKeys[sourceKey]?[name] { return id }
                let id = LiveTVCategoryRule.identifier(sourceID: channel.configuredSourceID, name: name)
                categoryKeys[sourceKey, default: [:]][name] = id
                return id
            } ?? []
            let ruleReason = metadata.flatMap {
                organization.hiddenReason(channelID: channel.id, metadata: $0, categoryIDs: categoryIDs)
            }
            if ruleReason != nil { hidden.insert(channel.id) }
            let reason: LiveTVChannelHiddenReason? = manuallyHidden.contains(channel.id) ? .channel
                : scanHiddenChannelIDs.contains(channel.id) ? .scan : ruleReason
            if let reason { entries.append(.init(id: channel.id, name: channel.name, reason: reason)) }
            guard let metadata else { continue }
            if organization.isCategoryFavorite(channelID: channel.id, metadata: metadata, categoryIDs: categoryIDs) {
                favorites.insert(channel.id)
            }
            countries.formUnion(metadata.countries)
            languages.formUnion(metadata.languages)
            var seen = Set<String>()
            for (name, id) in zip(metadata.categories, categoryIDs) {
                guard seen.insert(id).inserted else { continue }
                if summaries[id] == nil {
                    summaries[id] = (.init(sourceID: metadata.sourceID, name: name), 0, 0)
                }
                summaries[id]?.total += 1
                if reason == nil && !guideDiscontinued.contains(channel.id) { summaries[id]?.visible += 1 }
            }
        }
        for channel in hiddenChannels where channelsByID[channel.id] == nil && logical[channel.id] == nil {
            entries.append(.init(id: channel.id, name: channel.name, reason: .channel))
        }
        countryValues.formUnion(countries.map(LiveTVRegionMetadata.country))
        languageValues.formUnion(languages.map(LiveTVRegionMetadata.language))
        return OrganizationResult(
            favorites: favorites, hidden: hidden,
            summaries: summaries.values.map { value in
                (key: (value.rule.sourceID ?? "", LiveTVRegionMetadata.normalized(value.rule.name), value.rule.id),
                 summary: LiveTVCategorySummary(
                    rule: value.rule, channelCount: value.total, visibleCount: value.visible))
            }.sorted { $0.key < $1.key }.map(\.summary),
            entries: entries.sorted { ($0.name, $0.id) < ($1.name, $1.id) },
            countries: countryValues.sorted(), languages: languageValues.sorted()
        )
    }

    private struct GuideRows: Sendable {
        let rows: [LiveTVGuideChannel]
        let ids: [LiveTVGuideRowID]
        let index: LiveTVCatalogIndex<LiveTVGuideChannel>
    }

    private func refreshGuideChannels() {
        if let searchGuide {
            install(Self.searchGuideRows(
                searchGuide, visible: visibleChannels, channels: channelsByID, hidden: effectiveHiddenChannelIDs,
                includesLoops: searchIncludesLoopChannels))
            return
        }
        install(Self.guideRows(
            visible: visibleChannels, recentIDs: showsRecentChannels ? recentChannelIDs : [],
            favoriteOrder: favoriteOrder, favoriteIDs: favoriteIDs, logicalByChannelID: logicalByChannelID
        ))
    }

    public var searchGuide: LiveTVSearchGuide? { searchGuideState.guide }
    private let searchGuideState = LiveTVSearchGuideState()

    @ObservationIgnored public var searchIncludesLoopChannels = true {
        didSet {
            guard searchIncludesLoopChannels != oldValue, searchGuide != nil else { return }
            refreshGuideChannels()
        }
    }

    public var searchGuideAiringCount: Int {
        guideChannels.reduce(0) { $0 + ($1.section == .airing ? 1 : 0) }
    }

    public func setSearchGuide(_ guide: LiveTVSearchGuide?) {
        guard guide != searchGuide else { return }
        searchGuideState.guide = guide
        refreshGuideChannels()
    }

    public func searchGuideChannelMatches(_ channelID: String) -> Bool {
        guard let searchGuide else { return false }
        return !searchGuide.programIDs(on: channelID).isEmpty
            || guideEntries[LiveTVGuideRowID(channelID: channelID, section: .channels)] != nil
    }

    public func searchGuideProgramIDs(on channelID: String) -> Set<String> {
        guard let searchGuide else { return [] }
        let ids = searchGuide.programIDs(on: channelID)
        if ids.isEmpty, channelsByID[channelID]?.loopTitle != nil,
           guideEntries[LiveTVGuideRowID(channelID: channelID, section: .airing)] != nil {
            return [LiveTVProgram.loopID(channelID: channelID)]
        }
        return ids
    }

    private nonisolated static func searchGuideRows(
        _ guide: LiveTVSearchGuide, visible: [LiveTVChannel],
        channels: LiveTVCatalogIndex<LiveTVChannel>, hidden: Set<String>, includesLoops: Bool = true
    ) -> GuideRows {
        func listed(_ id: String) -> LiveTVChannel? {
            guard !hidden.contains(id), let channel = channels[id] else { return nil }
            return includesLoops || channel.loopTitle == nil ? channel : nil
        }
        var airing = guide.ordered(byLineup: { channels.ordinals[$0] }).compactMap(listed)
        var airingIDs = Set(airing.map(\.id))
        if guide.includesNamedChannels {
            for id in guide.namedChannelIDs where !airingIDs.contains(id) {
                guard let channel = listed(id), channel.loopTitle != nil else { continue }
                airing.append(channel)
                airingIDs.insert(id)
            }
        }
        let named = guide.includesNamedChannels
            ? guide.namedChannelIDs.compactMap { id in airingIDs.contains(id) ? nil : listed(id) }
            : []
        var rows: [LiveTVGuideChannel] = []
        rows.reserveCapacity(airing.count + named.count)
        for (section, list) in [(LiveTVGuideSection.airing, airing), (.channels, named)] {
            for (index, channel) in list.enumerated() {
                rows.append(LiveTVGuideChannel(channel: channel, section: section, startsSection: index == 0))
            }
        }
        return GuideRows(rows: rows, ids: rows.map(\.id), index: LiveTVCatalogIndex(rows))
    }

    private func refreshRecentGuideRows() {
        guard showsRecentChannels, searchGuide == nil else { return }
        var seen = Set<String>()
        let newRecentChannels = recentChannelIDs.compactMap {
            let id = listedChannelID(for: $0)
            guard seen.insert(id).inserted else { return nil as LiveTVChannel? }
            return guideEntries[LiveTVGuideRowID(channelID: id, section: .channels)]?.channel
        }
        var oldRecentCount = 0
        while oldRecentCount < guideChannels.count, guideChannels[oldRecentCount].section == .recent {
            oldRecentCount += 1
        }
        guard oldRecentCount == newRecentChannels.count else {
            refreshGuideChannels()
            return
        }
        guard oldRecentCount > 0 else { return }
        var unchanged = true
        for index in 0..<oldRecentCount where guideChannels[index].channel.id != newRecentChannels[index].id {
            unchanged = false
            break
        }
        guard !unchanged else { return }
        let replacement = newRecentChannels.enumerated().map { index, channel in
            LiveTVGuideChannel(channel: channel, section: .recent, startsSection: index == 0)
        }
        var updatedIndex = guideEntries
        guard updatedIndex.replacePrefix(replacement) else {
            refreshGuideChannels()
            return
        }
        var updatedIDs = orderedGuideRowIDs
        for index in replacement.indices {
            updatedIDs[index] = replacement[index].id
        }
        orderedGuideRowIDs = updatedIDs
        guideEntries = updatedIndex
        guideChannels = updatedIndex.entries
    }

    private func install(_ result: GuideRows) {
        orderedGuideRowIDs = result.ids
        guideEntries = result.index
        guideChannels = result.rows
    }

    private nonisolated static func orderedSections(
        visible visibleChannels: [LiveTVChannel], recentIDs: [String],
        favoriteOrder: [String], favoriteIDs: Set<String>, logicalByChannelID: [String: LiveTVLogicalChannel]
    ) -> (recent: [LiveTVChannel], favorites: [LiveTVChannel]) {
        func listedIDs(_ ids: [String]) -> [String] {
            var seen = Set<String>()
            return ids.map { logicalByChannelID[$0]?.primary.id ?? $0 }.filter { seen.insert($0).inserted }
        }
        let recentIDs = listedIDs(recentIDs)
        let favoriteOrder = listedIDs(favoriteOrder)
        let retainedIDs = Set(recentIDs).union(favoriteOrder)
        let visibleByID = retainedIDs.isEmpty ? [:] : Dictionary(
            uniqueKeysWithValues: visibleChannels.lazy.filter { retainedIDs.contains($0.id) }.map { ($0.id, $0) }
        )
        let recent = recentIDs.compactMap { visibleByID[$0] }
        let orderedIDs = Set(favoriteOrder)
        var favorites = favoriteOrder.compactMap { visibleByID[$0] }
        if !favoriteIDs.isSubset(of: orderedIDs) {
            favorites += visibleChannels.filter { favoriteIDs.contains($0.id) && !orderedIDs.contains($0.id) }
        }
        return (recent, favorites)
    }

    private nonisolated static func guideRows(
        visible visibleChannels: [LiveTVChannel], recentIDs: [String],
        favoriteOrder: [String], favoriteIDs: Set<String>, logicalByChannelID: [String: LiveTVLogicalChannel]
    ) -> GuideRows {
        let (recent, favorites) = orderedSections(visible: visibleChannels, recentIDs: recentIDs,
                                                 favoriteOrder: favoriteOrder, favoriteIDs: favoriteIDs, logicalByChannelID: logicalByChannelID)
        let groups: [(LiveTVGuideSection, [LiveTVChannel])] = [
            (.recent, recent), (.favorites, favorites), (.channels, visibleChannels)
        ]
        var updated: [LiveTVGuideChannel] = []
        updated.reserveCapacity(recent.count + favorites.count + visibleChannels.count)
        for (section, channels) in groups {
            for (index, channel) in channels.enumerated() {
                updated.append(LiveTVGuideChannel(channel: channel, section: section, startsSection: index == 0))
            }
        }
        return GuideRows(rows: updated, ids: updated.map(\.id), index: LiveTVCatalogIndex(updated))
    }

    private func guideDonorChannelID(for channelID: String, from start: Date, to end: Date) -> String? {
        let unhealthy = scanHiddenChannelIDs.union(guideDiscontinuedChannelIDs)
        return listingChannelIDs(for: channelID).first { id in
            !unhealthy.contains(id) && importedPrograms[id]?.contains(where: { $0.start < end && $0.end > start }) == true
        }
    }

    private func hasGuide(for channel: LiveTVChannel) -> Bool {
        if channel.loopTitle != nil { return true }
        if usesPublicStreams {
            if knownGuideChannelIDs.contains(channel.id) || guideState.pendingChannelIDs.contains(channel.id)
                || importedPrograms[channel.id]?.isEmpty == false {
                return true
            }
            if let logical = logicalByChannelID[channel.id], logical.isCollapsed {
                return logical.backingChannels.contains {
                    knownGuideChannelIDs.contains($0.id) || guideState.pendingChannelIDs.contains($0.id)
                        || importedPrograms[$0.id]?.isEmpty == false
                }
            }
            return false
        }
        #if DEBUG
        switch scenario {
        case .noGuide, .failedGuide:
            return false
        case .fullGuide, .staleGuide:
            return true
        case .mixedGuide:
            let ordinal = channelsByID.ordinals[channel.id] ?? 0
            return channel.source == .plozz || ordinal.isMultiple(of: 3)
        }
        #else
        return false
        #endif
    }

    #if DEBUG
    private func programDuration(for channelID: String) -> TimeInterval {
        let ordinal = channelsByID.ordinals[channelID] ?? 1
        return ordinal.isMultiple(of: 4) ? 3_600 : 1_800
    }

    private func program(
        for channel: LiveTVChannel,
        start: Date,
        end: Date
    ) -> LiveTVProgram {
        let duration = end.timeIntervalSince(start)
        let slot = Int(start.timeIntervalSince1970 / duration)
        let ordinal = channelsByID.ordinals[channel.id] ?? 1
        let fixture = Self.programFixtures[Self.positiveModulo(slot + ordinal, Self.programFixtures.count)]
        let startSeconds = Int(start.timeIntervalSince1970)
        return LiveTVProgram(
            id: "\(channel.id)-\(startSeconds)-\(Int(duration))",
            channelID: channel.id,
            title: fixture.title,
            subtitle: fixture.subtitle,
            start: start,
            end: end
        )
    }

    private static func makeChannel(ordinal: Int) -> LiveTVChannel {
        let baseIndex = (ordinal - 1) % baseStations.count
        let variant = (ordinal - 1) / baseStations.count + 1
        let station = baseStations[baseIndex]
        let name = variant == 1 ? station.name : "\(station.name) \(variant)"
        let tagline = variant == 1
            ? station.tagline
            : "\(station.tagline) Catalog variant \(variant)."
        return LiveTVChannel(
            id: channelID(ordinal),
            number: ordinal,
            name: name,
            category: station.category,
            symbol: station.symbol,
            accent: (station.accent + variant - 1) % 6,
            source: station.source,
            tagline: tagline
        )
    }

    private static func channelID(_ ordinal: Int) -> String {
        String(format: "live-tv-%04d", ordinal)
    }
    #endif

    private nonisolated static func searchRank(_ entry: SearchIndex.Entry, queryBytes: [UInt8], query: String) -> Int? {
        if entry.number == query { return 0 }
        if entry.name.utf8.starts(with: queryBytes) || entry.number.utf8.starts(with: queryBytes)
            || entry.categories.utf8.starts(with: queryBytes) || entry.source.utf8.starts(with: queryBytes) { return 1 }
        if contains(entry.name, queryBytes) || contains(entry.number, queryBytes)
            || contains(entry.categories, queryBytes) || contains(entry.source, queryBytes) { return 2 }
        return nil
    }

    private nonisolated static func contains(_ text: String, _ query: [UInt8]) -> Bool {
        guard let first = query.first else { return true }
        var text = text
        return text.withUTF8 { bytes in
            guard bytes.count >= query.count else { return false }
            let last = bytes.count - query.count
            var position = 0
            while position <= last {
                if bytes[position] == first {
                    var matched = 1
                    while matched < query.count, bytes[position + matched] == query[matched] { matched += 1 }
                    if matched == query.count { return true }
                }
                position += 1
            }
            return false
        }
    }

    nonisolated static func normalized(_ value: String) -> String {
        if value.utf8.allSatisfy({ $0 < 0x80 }) { return value.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
        return value
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    #if DEBUG
    private static func positiveModulo(_ value: Int, _ modulus: Int) -> Int {
        let remainder = value % modulus
        return remainder >= 0 ? remainder : remainder + modulus
    }

    private struct StationFixture {
        let name: String
        let category: String
        let symbol: String
        let accent: Int
        let source: LiveTVSource
        let tagline: String
    }

    private static let baseStations: [StationFixture] = [
        .init(name: "World Desk", category: "News", symbol: "globe", accent: 0, source: .iptv, tagline: "Headlines from a fictional global newsroom."),
        .init(name: "Cinema Club", category: "Movies", symbol: "film", accent: 1, source: .jellyfin, tagline: "Made-up movies and friendly introductions."),
        .init(name: "Comedy Hour", category: "Comedy", symbol: "theatermasks", accent: 2, source: .plex, tagline: "Sketches, stand-up, and improvised mishaps."),
        .init(name: "Wild Earth", category: "Nature", symbol: "leaf", accent: 3, source: .emby, tagline: "Quiet journeys through imaginary habitats."),
        .init(name: "Arena Central", category: "Sports", symbol: "sportscourt", accent: 4, source: .plozz, tagline: "Fixture matches, recaps, and studio analysis."),
        .init(name: "Café Society", category: "Culture", symbol: "paintpalette", accent: 5, source: .iptv, tagline: "Artists and ideas meet over a fictional cup."),
        .init(name: "Storybook", category: "Kids", symbol: "book.closed", accent: 0, source: .jellyfin, tagline: "Gentle animated tales for young viewers."),
        .init(name: "Neighborhood Live", category: "Community", symbol: "person.3", accent: 1, source: .plex, tagline: "Local events from an entirely invented town."),
        .init(name: "Science Window", category: "Science", symbol: "atom", accent: 2, source: .emby, tagline: "Simple experiments and curious questions."),
        .init(name: "Retro Rewind", category: "Classics", symbol: "clock.arrow.circlepath", accent: 3, source: .plozz, tagline: "Freshly fictional favorites from decades past."),
        .init(name: "Kitchen Table", category: "Food", symbol: "fork.knife", accent: 4, source: .iptv, tagline: "Comfort cooking with pantry-sized challenges."),
        .init(name: "Road Atlas", category: "Travel", symbol: "map", accent: 5, source: .jellyfin, tagline: "Scenic routes through places that never existed."),
        .init(name: "Night Signals", category: "Music", symbol: "music.note", accent: 0, source: .plex, tagline: "Late sets from original imaginary performers."),
        .init(name: "Market Brief", category: "Business", symbol: "chart.line.uptrend.xyaxis", accent: 1, source: .emby, tagline: "Demo markets, explainers, and fictional figures."),
        .init(name: "Weather Watch", category: "Weather", symbol: "cloud.sun", accent: 2, source: .plozz, tagline: "Forecasts for the prototype coast."),
        .init(name: "Open Stage", category: "Culture", symbol: "music.mic", accent: 3, source: .iptv, tagline: "New plays and performances from a demo venue."),
        .init(name: "Game Day Extra", category: "Sports", symbol: "trophy", accent: 4, source: .jellyfin, tagline: "More fictional fixtures and postgame conversation."),
        .init(name: "Documentary Room", category: "Documentary", symbol: "doc.text.image", accent: 5, source: .plex, tagline: "Original short documentaries about imagined subjects."),
        .init(name: "Morning Mix", category: "Lifestyle", symbol: "sun.max", accent: 0, source: .emby, tagline: "A bright fixture blend of guests and ideas."),
        .init(name: "Pixel Play", category: "Gaming", symbol: "gamecontroller", accent: 1, source: .plozz, tagline: "Invented tournaments and relaxed game talk."),
        .init(name: "History Vault", category: "History", symbol: "building.columns", accent: 2, source: .iptv, tagline: "Stories recovered from a fictional archive."),
        .init(name: "Makers Workshop", category: "Education", symbol: "hammer", accent: 3, source: .jellyfin, tagline: "Small builds demonstrated one careful step at a time."),
        .init(name: "Cozy Mysteries", category: "Drama", symbol: "sparkles.tv", accent: 4, source: .plex, tagline: "Low-stakes cases in a made-up village."),
        .init(name: "Late Night Shorts", category: "Comedy", symbol: "rectangle.stack", accent: 5, source: .emby, tagline: "Compact comedies made for this fixture."),
        .init(name: "Ocean View", category: "Nature", symbol: "water.waves", accent: 0, source: .plozz, tagline: "Calm expeditions across imaginary seas."),
        .init(name: "Festival Screen", category: "Movies", symbol: "ticket", accent: 1, source: .iptv, tagline: "Original festival selections and filmmaker chats."),
        .init(name: "Junior Lab", category: "Kids", symbol: "testtube.2", accent: 2, source: .jellyfin, tagline: "Safe science puzzles for curious young minds."),
        .init(name: "City Council", category: "Civic", symbol: "building.2", accent: 3, source: .plex, tagline: "Proceedings from a purely fictional municipality."),
        .init(name: "Quiet Channel", category: "Uncategorized", symbol: "questionmark.square", accent: 4, source: .emby, tagline: "A useful home for uncategorized demo programming."),
        .init(name: "Plozz Preview", category: "Entertainment", symbol: "play.tv", accent: 5, source: .plozz, tagline: "Prototype highlights from across the fixture lineup.")
    ]

    private static let programFixtures: [(title: String, subtitle: String)] = [
        ("First Edition", "A concise start to the next block."),
        ("Open Window", "Stories gathered from around the demo schedule."),
        ("The Long Route", "A thoughtful trip with an unexpected turn."),
        ("Studio Session", "Original guests share work and process."),
        ("Field Notes", "Small observations from a fictional expedition."),
        ("Half-Time Table", "Friendly analysis without real-world results."),
        ("Picture House", "A short feature from the prototype archive."),
        ("Bright Ideas", "Curious questions meet practical demonstrations."),
        ("Local Color", "People and places from an invented community."),
        ("Night Shift", "A calm late block of stories and conversation."),
        ("Second Look", "Another angle on the day's fixture topics."),
        ("Next Stop", "A compact journey to a newly imagined destination.")
    ]
    #endif
}

public struct LiveTVCatalogActivation: Sendable {
    public let isActive: Bool
    public let hasBeenActive: Bool
    public let preloadsCatalog: Bool
    public let isAuthorized: Bool
    private let storageAvailable: Bool

    public init(isActive: Bool, hasBeenActive: Bool, preloadsCatalog: Bool, isAuthorized: Bool, storageAvailable: Bool = true) {
        self.isActive = isActive
        self.hasBeenActive = hasBeenActive
        self.preloadsCatalog = preloadsCatalog
        self.isAuthorized = isAuthorized
        self.storageAvailable = storageAvailable
    }

    public var loadsCatalog: Bool { storageAvailable && (isActive || (preloadsCatalog && !hasBeenActive)) }

    public func taskID(reloadRequest: Int) -> Int {
        loadsCatalog && isAuthorized ? reloadRequest : -1
    }

    public static func mountsDestination(isActive: Bool, hasAppeared: Bool) -> Bool {
        isActive || hasAppeared
    }

    public static func shouldPreload(preloads: Bool, hasAppeared: Bool) -> Bool {
        preloads && !hasAppeared
    }
}

public enum LiveTVConnectionWarmupPolicy {
    public static func shouldWarm(
        activation: LiveTVCatalogActivation,
        allowsPlayback: Bool,
        isBackground: Bool,
        hasLoadedSources: Bool,
        hasAppliedSources: Bool = true,
        sourceApplicationFailed: Bool
    ) -> Bool {
        activation.loadsCatalog && activation.isAuthorized
            && allowsPlayback && !isBackground
            && hasLoadedSources && hasAppliedSources && !sourceApplicationFailed
    }
}
