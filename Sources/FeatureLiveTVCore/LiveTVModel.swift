import CoreModels
import Foundation
import Observation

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
    public let name: String
    public let category: String
    public let symbol: String
    public let accent: Int
    public let source: LiveTVSource
    public let tagline: String
    public let logoURL: URL?
    public internal(set) var guideLogoURL: URL?
    public internal(set) var customLogoURL: URL?
    public var preferredLogoURL: URL? { customLogoURL ?? logoURL ?? guideLogoURL }
    public let streamURL: URL?
    public let logoNeedsDarkBackground: Bool
    public let guideID: String?
    public let guideName: String?
    public let httpHeaders: [String: String]
    public let playlistSourceID: String?
    public let language: String?
    public let country: String?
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
    public var languages: [String] { Self.metadataValues(language) }
    public var countries: [String] { Self.metadataValues(country) }
    public var categories: [String] { groups?.isEmpty == false ? (groups ?? []) : [category] }
    public var configuredSourceID: String? { playlistSourceID }
    public var organizationMetadata: LiveTVChannelOrganizationMetadata? {
        guard source == .iptv else { return nil }
        return .init(sourceID: configuredSourceID, categories: categories, countries: countries, languages: languages)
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
        replayAvailability: LiveTVReplayAvailability? = nil,
        providerNumber: String? = nil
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
    }

    fileprivate static func metadataValues(_ value: String?) -> [String] {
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

    static func guideOrder(_ lhs: LiveTVProgram, _ rhs: LiveTVProgram) -> Bool {
        lhs.start == rhs.start ? lhs.id < rhs.id : lhs.start < rhs.start
    }

    public func progress(at date: Date) -> Double {
        let duration = end.timeIntervalSince(start)
        guard duration > 0 else { return date < start ? 0 : 1 }
        return min(max(date.timeIntervalSince(start) / duration, 0), 1)
    }
}

extension LiveTVChannel {
    public func playerItem(program: LiveChannelProgramInfo?) -> LiveChannelOnNowItem {
        LiveChannelOnNowItem(
            channelID: id, channelName: name, number: number, logoURL: preferredLogoURL,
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
    var cleanChannelNames = LiveTVViewSettings().cleanChannelNames
    var recentChannelIDs: [String] = []
    var favoriteIDs: Set<String> = []
    var favoriteMultiviews: [LiveTVMultiviewFavorite] = []
    var favoriteOrder: [String] = []
    var favoriteChannels: [LiveTVHiddenChannel] = []
    var channelOverrides: [String: LiveTVChannelMetadataOverride] = [:]
    var hiddenChannels: [LiveTVHiddenChannel] = []
    var issue: LiveTVPreferencesIssue?
}

@MainActor
@Observable
private final class LiveTVGuideState {
    var programs: [String: [LiveTVProgram]] = [:]
    var knownChannelIDs: Set<String> = []
    var pendingChannelIDs: Set<String> = []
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
private final class LiveTVLineupRevisionState {
    var channelsRevision = 0
    var guideChannelsRevision = 0
    var includesLibraryChannels = false
}

@MainActor
@Observable
public final class LiveTVModel {
    public var favoriteMultiviews: [LiveTVMultiviewFavorite] { preferences.favoriteMultiviews }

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

    public var showsRecentChannels = true {
        didSet {
            guard showsRecentChannels != oldValue else { return }
            refreshGuideChannels()
        }
    }

    public var sort: LiveTVSort = .channelNumber {
        didSet {
            guard sort != oldValue else { return }
            refreshVisibleChannels(refreshCategoryCounts: false)
        }
    }

    public var cleanChannelNames: Bool {
        get { preferences.cleanChannelNames }
        set {
            guard preferences.cleanChannelNames != newValue else { return }
            preferences.cleanChannelNames = newValue
            rebuildCatalog()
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
    }
    private var filteredCatalog = FilteredCatalog(channels: [], categories: [])
    public var visibleChannels: [LiveTVChannel] { filteredCatalog.channels }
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
        _ = guideChannels
        return guideEntries[row]
    }

    public func guideRowIndex(near row: LiveTVGuideRowID?) -> Int? {
        _ = guideChannels
        guard let row else { return nil }
        if let ordinal = guideEntries.ordinals[row] { return ordinal - 1 }
        for section in [LiveTVGuideSection.recent, .favorites, .channels] {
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
    public private(set) var channels: [LiveTVChannel] = [] {
        didSet {
            lineupRevisions.channelsRevision &+= 1
            lineupRevisions.includesLibraryChannels = channels.contains { $0.source == .plozz }
        }
    }
    public var channelsRevision: Int { lineupRevisions.channelsRevision }
    public var includesLibraryChannels: Bool { lineupRevisions.includesLibraryChannels }
    public private(set) var catalogRevision = 0
    public private(set) var favoriteIDs: Set<String> {
        get { organizationState.effectiveFavoriteIDs }
        set {
            preferences.favoriteIDs = newValue
            organizationState.effectiveFavoriteIDs = newValue.union(categoryFavoriteIDs)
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
        get { organizationState.hiddenChannels }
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
            organizationState.effectiveFavoriteIDs = preferences.favoriteIDs.union(newValue)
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
        return favoriteOrder.filter { channelsByID[$0] == nil }.map { id in
            saved[id] ?? LiveTVHiddenChannel(id: id, name: "Unavailable channel")
        }
    }
    public var programmeSearchChannelIDs: Set<String> {
        let hidden = effectiveHiddenChannelIDs
        let category = category.map(Self.normalized)
        let language = language.map(Self.normalized)
        let country = country.map(Self.normalized)
        return Set(channels.filter {
            !hidden.contains($0.id)
                && (category == nil || $0.categories.contains { Self.normalized($0) == category })
                && (source == nil || $0.source == source)
                && (playlistSourceID == nil || $0.playlistSourceID == playlistSourceID)
                && (language == nil || $0.languages.contains { Self.normalized($0) == language })
                && (country == nil || $0.countries.contains { Self.normalized($0) == country })
                && (!favoritesOnly || favoriteIDs.contains($0.id))
                && (!guideOnly || hasGuide(for: $0))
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
    public var effectiveHiddenChannelIDs: Set<String> {
        hiddenChannelIDs.union(scanHiddenChannelIDs).union(organizationHiddenChannelIDs)
    }

    public func setScanHiddenChannelIDs(_ ids: Set<String>) {
        guard scanHiddenChannelIDs != ids else { return }
        scanHiddenChannelIDs = ids
        catalogRevision &+= 1
        refreshOrganization()
        refreshCategories()
        refreshVisibleChannels()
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
        let work = Task.detached(priority: .userInitiated) { [channels, favoriteIDs, favoriteOrder, recentChannelIDs] in
            try Task.checkCancellation()
            let candidates = list == .hidden ? channels.filter { hidden.contains($0.id) } : channels
            let matches = Self.filteredCatalog(
                channels: candidates, filter: filter, hidden: list == .hidden ? [] : hidden,
                favoriteIDs: favoriteIDs, categories: [], categoryIndices: [:],
                previous: .init(channels: [], categories: []), refreshCategoryCounts: false, hasGuide: { _ in false }
            ).channels
            try Task.checkCancellation()
            switch list {
            case .all, .hidden: return matches.map(\.id)
            case .favorites, .recent:
                let ordered = Self.orderedSections(visible: matches, recentIDs: recentChannelIDs,
                                                   favoriteOrder: favoriteOrder, favoriteIDs: favoriteIDs)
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
    @ObservationIgnored private var isBatchingFilterChanges = false
    @ObservationIgnored private var suppliedChannels: [LiveTVChannel]?
    @ObservationIgnored private var preparedBuild: CatalogBuild?
    @ObservationIgnored private(set) var preparedInstallCount = 0
    @ObservationIgnored private let preferencesStore: (any LiveTVPreferencesStoring)?
    @ObservationIgnored private var preferencesLoaded = false
    @ObservationIgnored private var pendingPreferences: LiveTVPreferences?
    @ObservationIgnored private var savedBrowse = LiveTVBrowsePreferences()
    private let guideState = LiveTVGuideState()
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
        preferencesStore: (any LiveTVPreferencesStoring)? = nil
    ) {
        self.now = now
        self.scenario = scenario
        self.isLargeCatalog = isLargeCatalog
        self.preferencesStore = preferencesStore
        #if DEBUG
        suppliedChannels = channels
        favoriteIDs = channels == nil && preferencesStore == nil ? Set((1...5).map(Self.channelID)) : []
        #else
        suppliedChannels = channels ?? []
        #endif
        if preferencesStore != nil { loadPreferences() }
        rebuildCatalog()
    }

    public func replaceChannels(_ channels: [LiveTVChannel]) throws {
        guard Set(channels.map(\.id)).count == channels.count else {
            throw LiveTVDataError.duplicateChannelID
        }
        suppliedChannels = channels
        let ids = Set(channels.map(\.id))
        importedPrograms = importedPrograms.filter { ids.contains($0.key) }
        rebuildCatalog()
    }

    public func replacePrograms(_ programs: [LiveTVProgram]) throws {
        guard Set(programs.map(\.id)).count == programs.count,
              programs.allSatisfy({
                  channelsByID[$0.channelID] != nil
                      && $0.start.timeIntervalSince1970.isFinite
                      && $0.end.timeIntervalSince1970.isFinite
                      && $0.start < $0.end
              }) else {
            throw LiveTVDataError.invalidProgram
        }

        let updatedPrograms = Self.programsByChannel(programs)
        guard importedPrograms != updatedPrograms else { return }
        importedPrograms = updatedPrograms
        catalogRevision &+= 1
        if guideOnly { refreshVisibleChannels() }
    }

    private static func programsByChannel(_ programs: [LiveTVProgram]) -> [String: [LiveTVProgram]] {
        Dictionary(grouping: programs, by: \.channelID).mapValues { $0.sorted(by: LiveTVProgram.guideOrder) }
    }

    func publishCatalog(
        channels: [LiveTVChannel], validatedPrograms programs: [LiveTVProgram], changedChannelIDs: Set<String>? = nil,
        knownGuideChannelIDs known: Set<String>, pendingGuideChannelIDs pending: Set<String>
    ) {
        var updatedPrograms = importedPrograms
        if let changedChannelIDs, suppliedChannels == channels {
            let changed = Self.programsByChannel(programs.filter { changedChannelIDs.contains($0.channelID) })
            for id in changedChannelIDs { updatedPrograms[id] = changed[id] }
        } else {
            updatedPrograms = Self.programsByChannel(programs)
        }
        let programsChanged = importedPrograms != updatedPrograms
        let guideChanged = knownGuideChannelIDs != known || guideState.pendingChannelIDs != pending
        if programsChanged { importedPrograms = updatedPrograms }
        if guideChanged {
            knownGuideChannelIDs = known
            guideState.pendingChannelIDs = pending
        }
        if suppliedChannels != channels {
            suppliedChannels = channels
            rebuildCatalog()
        } else if programsChanged || guideChanged {
            catalogRevision &+= 1
            if guideOnly { refreshVisibleChannels() }
        }
    }

    public func setKnownGuideChannels(_ ids: Set<String>, pending: Set<String> = []) {
        guard knownGuideChannelIDs != ids || guideState.pendingChannelIDs != pending else { return }
        knownGuideChannelIDs = ids
        guideState.pendingChannelIDs = pending
        catalogRevision &+= 1
        if guideOnly { refreshVisibleChannels() }
    }

    public func replaceCatalog(channels: [LiveTVChannel], programs: [LiveTVProgram]) throws {
        if suppliedChannels == channels {
            try replacePrograms(programs)
            return
        }
        let ids = Set(channels.map(\.id))
        guard ids.count == channels.count else { throw LiveTVDataError.duplicateChannelID }
        guard Set(programs.map(\.id)).count == programs.count, programs.allSatisfy({
            ids.contains($0.channelID) && $0.start.timeIntervalSince1970.isFinite
                && $0.end.timeIntervalSince1970.isFinite && $0.start < $0.end
        }) else { throw LiveTVDataError.invalidProgram }
        suppliedChannels = channels
        importedPrograms = Self.programsByChannel(programs)
        rebuildCatalog()
    }

    public func synchronizeClock(to date: Date = Date()) {
        now = date
    }

    func cachedNativePrograms(
        matching matcher: LiveTVProgramSearchMatcher, range: DateInterval, limit: Int,
        allowedChannelIDs: Set<String>
    ) -> [LiveTVProgram] {
        var result = LiveTVProgramSearchResults(limit: limit)
        for id in allowedChannelIDs {
            guard let channel = channelsByID[id], channel.source != .iptv else { continue }
            for program in importedPrograms[id] ?? [] where
                program.start < range.end && program.end > range.start && matcher.matches(program.title) {
                result.insert(program)
            }
        }
        return result.sorted
    }

    public func channel(id: String) -> LiveTVChannel? {
        channelsByID[id]
    }

    public func guideRow(for channelID: String, preferring section: LiveTVGuideSection? = nil) -> LiveTVGuideRowID? {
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
        if favoriteIDs.contains(id) {
            favorites.remove(id)
            organization.excludedFavoriteIDs.insert(id)
        } else {
            favorites.insert(id)
            organization.excludedFavoriteIDs.remove(id)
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
        if favoritesOnly {
            refreshVisibleChannels()
        } else {
            refreshGuideChannels()
        }
    }

    @discardableResult
    public func recordWatched(_ id: String) -> Bool {
        guard id == playingChannelID, channelsByID[id] != nil else { return false }
        guard recentChannelIDs.first != id else { return true }
        let recent = [id] + recentChannelIDs.filter { $0 != id }.prefix(2)
        guard persistPreferences(LiveTVPreferences(
            favoriteIDs: preferences.favoriteIDs,
            recentChannelIDs: recent,
            hiddenChannels: hiddenChannels, favoriteOrder: favoriteOrder, favoriteChannels: favoriteChannels,
            channelOverrides: channelOverrides, browse: browsePreferences, favoriteMultiviews: favoriteMultiviews,
            organization: organization
        )) else { return false }
        refreshRecentGuideRows()
        return true
    }

    @discardableResult
    public func hideChannel(_ channel: LiveTVChannel) -> Bool {
        let current = currentPreferences
        guard !current.hiddenChannelIDs.contains(channel.id) else { return true }
        guard persistPreferences(current.hidingChannel(id: channel.id, name: savedName(for: channel))) else {
            return false
        }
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
        guard !scanHiddenChannelIDs.contains(id) else { return false }
        var updated = currentPreferences.restoringChannel(id: id)
        if channelsByID[id]?.source == .iptv {
            updated.organization.shownChannelIDs.insert(id)
        }
        guard persistPreferences(updated) else { return false }
        refreshOrganization()
        refreshCategories()
        refreshVisibleChannels()
        catalogRevision &+= 1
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
        if let category, !categories.contains(category) { self.category = nil }
        refreshVisibleChannels()
        catalogRevision &+= 1
        return true
    }

    @discardableResult
    public func migrateChannelIDs(_ migration: [String: String]) -> Bool {
        let migrated = currentPreferences.migratingChannelIDs(migration)
        guard migrated != currentPreferences else { return true }
        guard persistPreferences(migrated) else { return false }
        refreshOrganization()
        refreshCategories()
        refreshVisibleChannels()
        return true
    }

    @discardableResult
    public func setChannelLogo(_ url: URL?, for channel: LiveTVChannel) -> Bool {
        guard self.channel(id: channel.id) == channel, channel.source != .plozz, preferencesIssue == nil else { return false }
        var value = channelOverrides[channel.id] ?? .init()
        value.logoURL = url
        return setMetadataOverride(value == .init() ? nil : value, channelID: channel.id)
    }

    @discardableResult
    public func setMetadataOverride(_ value: LiveTVChannelMetadataOverride?, channelID: String) -> Bool {
        if let value {
            guard value.logoURL.map(LiveTVChannelMetadataOverride.acceptsLogo) ?? true else { return false }
            guard [value.name, value.category, value.language, value.country].compactMap({ $0 }).allSatisfy({
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 512
            }) else { return false }
        }
        var updated = channelOverrides
        updated[channelID] = value
        guard persistPreferences(LiveTVPreferences(
            favoriteIDs: preferences.favoriteIDs, recentChannelIDs: recentChannelIDs, hiddenChannels: hiddenChannels,
            favoriteOrder: favoriteOrder, favoriteChannels: favoriteChannels, channelOverrides: updated,
            browse: browsePreferences, favoriteMultiviews: favoriteMultiviews, organization: organization
        )) else { return false }
        rebuildCatalog()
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
            isBatchingFilterChanges = true
            category = preferences.browse.category
            language = preferences.browse.language
            country = preferences.browse.country
            source = preferences.browse.sourceType.flatMap(LiveTVSource.init(rawValue:))
            playlistSourceID = preferences.browse.configuredSourceID
            sort = LiveTVSort(rawValue: preferences.browse.sort) ?? .channelNumber
            favoritesOnly = preferences.browse.favoritesOnly
            guideOnly = preferences.browse.guideOnly
            savedBrowse = preferences.browse
            isBatchingFilterChanges = false
            preferencesLoaded = true
            preferencesIssue = nil
        } catch {
            preferencesIssue = .loadFailed
        }
    }

    private func persistPreferences(_ preferences: LiveTVPreferences, retrying: Bool = false) -> Bool {
        if let preferencesStore {
            guard preferencesLoaded else {
                preferencesIssue = .loadFailed
                return false
            }
            if !retrying { pendingPreferences = preferences }
            do {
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
            organization: organization
        )
    }

    private var browsePreferences: LiveTVBrowsePreferences {
        .init(
            category: category, language: language, country: country, sourceType: source?.rawValue,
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
        guard hours > 0,
              let channel = channelsByID[channelID],
              hasGuide(for: channel)
        else { return [] }

        let boundedHours = min(hours, 7 * 24)
        let requestedEnd = date.addingTimeInterval(TimeInterval(boundedHours) * 3_600)
        if usesPublicStreams {
            return (importedPrograms[channelID] ?? []).filter {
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
        if isPaused, playingChannelID != nil {
            behindLiveSeconds += interval
        }
    }
    #endif

    public func tune(_ id: String) {
        guard channelsByID[id] != nil else {
            tuneFailed = true
            return
        }
        if playingChannelID == id {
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
        playingChannelID = id
        isPaused = false
        behindLiveSeconds = 0
        tuneFailed = false
    }

    public func stop() {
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

    private func rebuildCatalog() {
        catalogRevision &+= 1
        let prepared = preparedBuild
        preparedBuild = nil
        if let prepared, let suppliedChannels,
           prepared.inputs == catalogInputs(supplied: suppliedChannels) {
            install(prepared)
            preparedInstallCount += 1
            return
        }
        #if DEBUG
        if let suppliedChannels {
            if isLargeCatalog, !suppliedChannels.isEmpty {
                channels = (0..<5_000).map { index in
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
                        replayAvailability: channel.replayAvailability
                    )
                }
            } else {
                channels = suppliedChannels
            }
        } else {
            let count = isLargeCatalog ? 5_000 : Self.baseStations.count
            channels = (1...count).map(Self.makeChannel)
        }
        #else
        channels = suppliedChannels ?? []
        #endif
        channels = Self.named(channels, cleaning: cleanChannelNames, overrides: channelOverrides)
        channelsByID = LiveTVCatalogIndex(channels)
        refreshOrganization()
        refreshCategories()
        dropRemovedPlayback()
        refreshVisibleChannels()
    }

    private func dropRemovedPlayback() {
        if let playingChannelID, channelsByID[playingChannelID] == nil {
            stop()
        } else if let previousChannelID, channelsByID[previousChannelID] == nil {
            self.previousChannelID = nil
        }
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
    }

    private struct CatalogInputs: Equatable, Sendable {
        var supplied: [LiveTVChannel]
        var cleanNames: Bool
        var overrides: [String: LiveTVChannelMetadataOverride]
        var organization: LiveTVChannelOrganization
        var hiddenChannels: [LiveTVHiddenChannel]
        var scanHidden: Set<String>
        var explicitFavorites: Set<String>
        var filter: BrowseFilter
        var recentIDs: [String]
        var favoriteOrder: [String]
    }

    private struct CatalogBuild: Sendable {
        let inputs: CatalogInputs
        let channels: [LiveTVChannel]
        let index: LiveTVCatalogIndex<LiveTVChannel>
        let organization: OrganizationResult
        let categories: CategoryResult
        let filtered: FilteredCatalog
        let rows: GuideRows
    }

    private var browseFilter: BrowseFilter {
        BrowseFilter(
            query: query, category: category, source: source, language: language, country: country,
            playlistSourceID: playlistSourceID, favoritesOnly: favoritesOnly, guideOnly: guideOnly, sort: sort
        )
    }

    private func catalogInputs(supplied: [LiveTVChannel]) -> CatalogInputs? {
        guard !guideOnly, !isBatchingFilterChanges, !isLargeCatalog else { return nil }
        return CatalogInputs(
            supplied: supplied, cleanNames: cleanChannelNames, overrides: channelOverrides,
            organization: organization, hiddenChannels: hiddenChannels, scanHidden: scanHiddenChannelIDs,
            explicitFavorites: preferences.favoriteIDs, filter: browseFilter,
            recentIDs: showsRecentChannels ? recentChannelIDs : [], favoriteOrder: favoriteOrder
        )
    }

    public func prepareCatalog(channels: [LiveTVChannel]) async {
        guard suppliedChannels != channels, let inputs = catalogInputs(supplied: channels) else { return }
        let build = await Task.detached(priority: .userInitiated) { Self.build(inputs) }.value
        guard !Task.isCancelled else { return }
        preparedBuild = build
    }

    private nonisolated static func build(_ inputs: CatalogInputs) -> CatalogBuild {
        let channels = named(inputs.supplied, cleaning: inputs.cleanNames, overrides: inputs.overrides)
        let index = LiveTVCatalogIndex(channels)
        let manuallyHidden = Set(inputs.hiddenChannels.map(\.id))
        let organization = organizationResult(
            channels: channels, index: index, organization: inputs.organization,
            manuallyHidden: manuallyHidden, scanHidden: inputs.scanHidden, hiddenChannels: inputs.hiddenChannels
        )
        let hidden = manuallyHidden.union(inputs.scanHidden).union(organization.hidden)
        let categories = categoryResult(channels: channels, hidden: hidden)
        let favoriteIDs = inputs.explicitFavorites.union(organization.favorites)
        let filtered = filteredCatalog(
            channels: channels, filter: inputs.filter, hidden: hidden, favoriteIDs: favoriteIDs,
            categories: categories.categories, categoryIndices: categories.indices,
            previous: FilteredCatalog(channels: [], categories: []), refreshCategoryCounts: true,
            hasGuide: { _ in true }
        )
        let rows = guideRows(
            visible: filtered.channels, recentIDs: inputs.recentIDs,
            favoriteOrder: inputs.favoriteOrder, favoriteIDs: favoriteIDs
        )
        return CatalogBuild(
            inputs: inputs, channels: channels, index: index, organization: organization,
            categories: categories, filtered: filtered, rows: rows
        )
    }

    private func install(_ build: CatalogBuild) {
        channels = build.channels
        channelsByID = build.index
        install(build.organization)
        install(build.categories)
        dropRemovedPlayback()
        if preferencesLoaded, savedBrowse != browsePreferences {
            _ = persistPreferences(currentPreferences)
        }
        filteredCatalog = build.filtered
        install(build.rows)
    }

    private nonisolated static func named(
        _ channels: [LiveTVChannel], cleaning cleanChannelNames: Bool,
        overrides channelOverrides: [String: LiveTVChannelMetadataOverride]
    ) -> [LiveTVChannel] {
        guard cleanChannelNames || !channelOverrides.isEmpty else { return channels }
        return channels.map { channel in
            let value = channelOverrides[channel.id]
            let name = value?.name ?? (cleanChannelNames && channel.source == .iptv
                ? IPTVChannelName.cleaned(channel.name) : channel.name)
            guard value != nil || name != channel.name else { return channel }
            var named = LiveTVChannel(
                id: channel.id, number: channel.number, name: name,
                category: value?.category ?? channel.category, symbol: channel.symbol, accent: channel.accent,
                source: channel.source, tagline: channel.tagline, logoURL: channel.logoURL,
                streamURL: channel.streamURL, logoNeedsDarkBackground: channel.logoNeedsDarkBackground,
                guideID: channel.guideID, guideName: channel.guideName, httpHeaders: channel.httpHeaders,
                playlistSourceID: channel.playlistSourceID, language: value?.language ?? channel.language,
                country: value?.country ?? channel.country, groups: value?.category.map { [$0] } ?? channel.groups,
                plozzChannelMood: channel.plozzChannelMood, replayAvailability: channel.replayAvailability,
                providerNumber: channel.providerNumber
            )
            named.guideLogoURL = channel.guideLogoURL
            if let url = value?.logoURL, LiveTVChannelMetadataOverride.acceptsLogo(url) { named.customLogoURL = url }
            return named
        }
    }

    private func refreshVisibleChannels(refreshCategoryCounts: Bool = true) {
        guard !isBatchingFilterChanges else { return }
        if preferencesLoaded, savedBrowse != browsePreferences {
            _ = persistPreferences(currentPreferences)
        }
        filteredCatalog = Self.filteredCatalog(
            channels: channels, filter: browseFilter, hidden: effectiveHiddenChannelIDs, favoriteIDs: favoriteIDs,
            categories: categories, categoryIndices: categoryChannelIndices, previous: filteredCatalog,
            refreshCategoryCounts: refreshCategoryCounts, hasGuide: { hasGuide(for: $0) }
        )
        refreshGuideChannels()
    }

    private nonisolated static func filteredCatalog(
        channels: [LiveTVChannel], filter: BrowseFilter, hidden: Set<String>, favoriteIDs: Set<String>,
        categories: [String], categoryIndices: [String: [Int]], previous: FilteredCatalog,
        refreshCategoryCounts: Bool, hasGuide: (LiveTVChannel) -> Bool
    ) -> FilteredCatalog {
        let normalizedQuery = Self.normalized(filter.query)
        let categoryMatches = normalizedQuery.isEmpty ? [] : categories.filter {
            Self.normalized($0).contains(normalizedQuery)
        }
        let matchingCategoryNames = Set(categoryMatches)
        var visibleCategoryMatches = Set<String>()
        let selectedCategory = filter.category.map(Self.normalized)
        let hiddenChannelIDs = hidden
        let language = filter.language.map(Self.normalized)
        let country = filter.country.map(Self.normalized)
        let source = filter.source
        let playlistSourceID = filter.playlistSourceID
        let favoritesOnly = filter.favoritesOnly
        let guideOnly = filter.guideOnly
        let sort = filter.sort

        var normalizedNames: [String: String] = [:]
        func normalizedName(_ name: String) -> String {
            if let known = normalizedNames[name] { return known }
            let value = Self.normalized(name)
            normalizedNames[name] = value
            return value
        }

        func isEligible(_ channel: LiveTVChannel) -> Bool {
            !hiddenChannelIDs.contains(channel.id)
                && (source == nil || channel.source == source)
                && (language == nil || channel.languages.contains(where: { Self.normalized($0) == language }))
                && (country == nil || channel.countries.contains(where: { Self.normalized($0) == country }))
                && (playlistSourceID == nil || channel.playlistSourceID == playlistSourceID)
                && (!favoritesOnly || favoriteIDs.contains(channel.id))
                && (!guideOnly || hasGuide(channel))
        }

        var counts = previous.categoryCounts
        var total = previous.totalCount
        if refreshCategoryCounts {
            var normalizedCounts: [String: Int] = [:]
            var eligibleCategories = Set<String>()
            total = 0
            for channel in channels where isEligible(channel) {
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
        }

        let candidates = selectedCategory.map { categoryIndices[$0] ?? [] } ?? Array(channels.indices)
        let visibleChannels = candidates.compactMap {
            index -> (index: Int, rank: Int, number: Int, id: String, name: String)? in
            let channel = channels[index]
            guard isEligible(channel) else { return nil }
            if !matchingCategoryNames.isEmpty {
                for category in channel.categories where matchingCategoryNames.contains(category) {
                    visibleCategoryMatches.insert(category)
                }
            }

            let name = sort == .name || !normalizedQuery.isEmpty ? Self.normalized(channel.name) : ""
            guard !normalizedQuery.isEmpty else { return (index, 0, channel.number, channel.id, name) }
            let number = channel.displayNumber
            if number == normalizedQuery {
                return (index, 0, channel.number, channel.id, name)
            }
            let fields = [
                name,
                number,
                normalizedName(channel.categories.joined(separator: " ")),
                normalizedName(channel.source.rawValue)
            ]
            if fields.contains(where: { $0.hasPrefix(normalizedQuery) }) {
                return (index, 1, channel.number, channel.id, name)
            }
            if fields.contains(where: { Self.contains(normalizedQuery, in: $0) }) {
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
        return FilteredCatalog(
            channels: visibleChannels,
            categories: categoryMatches.filter { visibleCategoryMatches.contains($0) },
            categoryCounts: counts, totalCount: total
        )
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
        install(Self.organizationResult(
            channels: channels, index: channelsByID, organization: organization,
            manuallyHidden: hiddenChannelIDs, scanHidden: scanHiddenChannelIDs, hiddenChannels: hiddenChannels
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
        hiddenChannels: [LiveTVHiddenChannel]
    ) -> OrganizationResult {
        var summaries = organization.categories.mapValues { (rule: $0, total: 0, visible: 0) }
        var favorites = Set<String>()
        var hidden = Set<String>()
        var entries: [LiveTVHiddenChannelEntry] = []
        var countryNames = Set<String>()
        var languageNames = Set<String>()
        var categoryKeys: [String: [String: String]] = [:]
        for channel in channels {
            let metadata = channel.organizationMetadata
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
            countryNames.formUnion(metadata.countries)
            languageNames.formUnion(metadata.languages)
            var seen = Set<String>()
            for (name, id) in zip(metadata.categories, categoryIDs) {
                guard seen.insert(id).inserted else { continue }
                if summaries[id] == nil {
                    summaries[id] = (.init(sourceID: metadata.sourceID, name: name), 0, 0)
                }
                summaries[id]?.total += 1
                if reason == nil { summaries[id]?.visible += 1 }
            }
        }
        for channel in hiddenChannels where channelsByID[channel.id] == nil {
            entries.append(.init(id: channel.id, name: channel.name, reason: .channel))
        }
        return OrganizationResult(
            favorites: favorites, hidden: hidden,
            summaries: summaries.values.map { value in
                (key: (value.rule.sourceID ?? "", LiveTVRegionMetadata.normalized(value.rule.name), value.rule.id),
                 summary: LiveTVCategorySummary(
                    rule: value.rule, channelCount: value.total, visibleCount: value.visible))
            }.sorted { $0.key < $1.key }.map(\.summary),
            entries: entries.sorted { ($0.name, $0.id) < ($1.name, $1.id) },
            countries: organization.region.countries.union(countryNames.map(LiveTVRegionMetadata.country)).sorted(),
            languages: organization.region.languages.union(languageNames.map(LiveTVRegionMetadata.language)).sorted()
        )
    }

    private struct GuideRows: Sendable {
        let rows: [LiveTVGuideChannel]
        let ids: [LiveTVGuideRowID]
        let index: LiveTVCatalogIndex<LiveTVGuideChannel>
    }

    private func refreshGuideChannels() {
        install(Self.guideRows(
            visible: visibleChannels, recentIDs: showsRecentChannels ? recentChannelIDs : [],
            favoriteOrder: favoriteOrder, favoriteIDs: favoriteIDs
        ))
    }

    private func refreshRecentGuideRows() {
        guard showsRecentChannels else { return }
        let newRecentChannels = recentChannelIDs.compactMap {
            guideEntries[LiveTVGuideRowID(channelID: $0, section: .channels)]?.channel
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
        guard guideEntries.replacePrefix(replacement) else {
            refreshGuideChannels()
            return
        }
        for index in replacement.indices {
            orderedGuideRowIDs[index] = replacement[index].id
        }
        guideChannels = guideEntries.entries
    }

    private func install(_ result: GuideRows) {
        orderedGuideRowIDs = result.ids
        guideEntries = result.index
        guideChannels = result.rows
    }

    private nonisolated static func orderedSections(
        visible visibleChannels: [LiveTVChannel], recentIDs: [String],
        favoriteOrder: [String], favoriteIDs: Set<String>
    ) -> (recent: [LiveTVChannel], favorites: [LiveTVChannel]) {
        let retainedIDs = Set(recentIDs).union(favoriteOrder)
        let visibleByID = retainedIDs.isEmpty ? [:] : Dictionary(
            uniqueKeysWithValues: visibleChannels.lazy.filter { retainedIDs.contains($0.id) }.map { ($0.id, $0) }
        )
        let recent = recentIDs.compactMap { visibleByID[$0] }
        let orderedIDs = Set(favoriteOrder)
        let favorites = favoriteOrder.compactMap { visibleByID[$0] }
            + visibleChannels.filter { favoriteIDs.contains($0.id) && !orderedIDs.contains($0.id) }
        return (recent, favorites)
    }

    private nonisolated static func guideRows(
        visible visibleChannels: [LiveTVChannel], recentIDs: [String],
        favoriteOrder: [String], favoriteIDs: Set<String>
    ) -> GuideRows {
        let (recent, favorites) = orderedSections(visible: visibleChannels, recentIDs: recentIDs,
                                                 favoriteOrder: favoriteOrder, favoriteIDs: favoriteIDs)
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

    private func hasGuide(for channel: LiveTVChannel) -> Bool {
        if usesPublicStreams {
            // Hiding channels with pending listings prevents demand loading from ever
            // discovering their programmes.
            return knownGuideChannelIDs.contains(channel.id) || guideState.pendingChannelIDs.contains(channel.id)
                || importedPrograms[channel.id]?.isEmpty == false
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

    private nonisolated static func isASCII(_ value: String) -> Bool { value.utf8.allSatisfy { $0 < 0x80 } }

    nonisolated static func contains(_ query: String, in text: String) -> Bool {
        guard isASCII(query), isASCII(text) else { return text.contains(query) }
        var query = query
        var text = text
        return text.withUTF8 { text in
            query.withUTF8 { memmem(text.baseAddress, text.count, $0.baseAddress, $0.count) != nil }
        }
    }

    nonisolated static func normalized(_ value: String) -> String {
        if isASCII(value) {
            return value.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        }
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
