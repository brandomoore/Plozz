import Foundation

public struct LibraryMatchScope: Equatable, Sendable {
    public static let unrestricted = Self(accountIDs: nil, disabledKeys: [])

    private let accountIDs: Set<String>?
    private let disabledKeys: Set<String>

    public init(accountIDs: Set<String>?, disabledKeys: Set<String>) {
        self.accountIDs = accountIDs
        self.disabledKeys = disabledKeys
    }

    public func disabledLibraryIDs(for accountID: String) -> [String] {
        let prefix = "\(accountID):"
        return disabledKeys.compactMap {
            $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : nil
        }.sorted()
    }

    public func includesAccount(_ accountID: String) -> Bool {
        accountIDs?.contains(accountID) != false
    }

    public func allows(accountID: String?, libraryID: String?) -> Bool {
        guard let accountID else { return self == .unrestricted }
        guard includesAccount(accountID) else { return false }
        if let libraryID { return !disabledKeys.contains("\(accountID):\(libraryID)") }
        // If the account has a disabled library, a copy with no library ID may belong to
        // it.
        return !disabledKeys.contains { $0.hasPrefix("\(accountID):") }
    }

    public func allowsPlaybackTarget(_ target: MediaItem, for item: MediaItem) -> Bool {
        guard let owner = item.sourceAccountID, target.sourceAccountID == owner else { return false }
        let parentID: String?
        if target.id == item.id && target.kind == item.kind { parentID = item.id }
        else if target.kind == .episode && item.kind == .series { parentID = target.seriesID }
        else if target.kind == .episode && item.kind == .season { parentID = target.seasonID }
        else { return false }
        if let parentID, parentID != item.id { return false }
        return allows(accountID: owner, libraryID: target.libraryID ?? (parentID == item.id ? item.libraryID : nil))
    }

    public func linkedChild(_ child: MediaItem, of parent: MediaItem) -> MediaItem? {
        guard let owner = parent.sourceAccountID, child.sourceAccountID.map({ $0 == owner }) != false,
              child.locallyValidatedPlayableSource, child.scheduledAirDate == nil else { return nil }
        let parentID: String?
        switch (parent.kind, child.kind) {
        case (.series, .season), (.series, .episode):
            parentID = child.seriesID
        case (.season, .episode):
            if let show = parent.seriesID, let other = child.seriesID, show != other { return nil }
            if let season = parent.seasonNumber, let other = child.seasonNumber, season != other { return nil }
            parentID = child.seasonID
        default: return nil
        }
        if let parentID, parentID != parent.id { return nil }
        if let library = parent.libraryID, let other = child.libraryID, library != other { return nil }
        let library = child.libraryID ?? (parentID == parent.id ? parent.libraryID : nil)
        guard allows(accountID: owner, libraryID: library) else { return nil }
        var result = child.taggingSource(owner)
        result.libraryID = library
        if parent.kind == .season {
            result.seriesID = parent.seriesID ?? child.seriesID
            result.seasonID = parent.id
            result.seasonNumber = parent.seasonNumber ?? child.seasonNumber
        } else {
            result.seriesID = parent.id
        }
        return result
    }

    public func scopedIndex(
        _ lookup: @escaping @Sendable (MediaItem) -> [MediaSourceRef]
    ) -> @Sendable (MediaItem) -> [MediaSourceRef] {
        if self == .unrestricted { return lookup }
        return { item in lookup(item).filter { allows(accountID: $0.accountID, libraryID: $0.libraryID) } }
    }
}

public struct HomeLibraryVisibility: Codable, Equatable, Sendable {
    public var rowCustomization: HomeRowCustomization?
    public var collectionSections: [CollectionSection]
    public var shufflesRowsDaily = false
    private static let defaultPinnedRows: Set<HomeRowID> = [
        .global(.continueWatching), .global(.watchlist), .global(.upcoming)
    ]
    private var pinnedRows = Self.defaultPinnedRows
    private var loadedRowDay: HomeRowDay?
    public var dismissedEmptyHomeRows: Set<HomeRowID>
    public private(set) var homeRowNames: [String: String] = [:]
    private var homeRowAppearances: [String: HomeRowAppearance] = [:]
    private var upcomingFilters: [String: Set<UpcomingHomeCategory>] = [:]

    public var upcomingCopies: [HomeRowChoice] {
        upcomingFilters.keys.compactMap(UUID.init(uuidString:)).sorted { $0.uuidString < $1.uuidString }
            .map(HomeRowChoice.upcomingCopy)
    }

    public func upcomingCategories(for id: HomeRowID) -> Set<UpcomingHomeCategory> {
        if case let .upcomingCopy(uuid) = id { return upcomingFilters[uuid.uuidString] ?? UpcomingHomeCategory.all }
        return upcomingFilters[HomeGlobalRow.upcoming.rawValue] ?? UpcomingHomeCategory.all
    }

    public mutating func setUpcomingCategories(_ categories: Set<UpcomingHomeCategory>, for id: HomeRowID) {
        if case let .upcomingCopy(uuid) = id {
            upcomingFilters[uuid.uuidString] = categories
        } else if id == .global(.upcoming) {
            upcomingFilters[HomeGlobalRow.upcoming.rawValue] = categories == UpcomingHomeCategory.all ? nil : categories
        }
    }

    public func homeRowAppearance(for id: HomeRowID) -> HomeRowAppearance {
        homeRowAppearances[id.presentationID] ?? .init()
    }

    public mutating func setHomeRowAppearance(_ appearance: HomeRowAppearance, for id: HomeRowID) {
        guard id != .global(.continueWatching) else { return }
        if case .section = id { return }
        homeRowAppearances[id.presentationID] = appearance.style == nil ? nil : appearance
    }

    public func homeRowName(for id: HomeRowID) -> String? {
        homeRowNames[id.presentationID]
    }

    public mutating func setHomeRowName(_ name: String, for id: HomeRowID) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        homeRowNames[id.presentationID] = trimmed.isEmpty ? nil : trimmed
    }

    public var intent: Self {
        var copy = self
        copy.rowCustomization?.resolvedDefaults = nil
        copy.loadedRowDay = nil
        return copy
    }

    public func isRowPinned(_ id: HomeRowID) -> Bool {
        pinnedRows.contains(id)
    }

    mutating func setRowPinned(_ id: HomeRowID, pinned: Bool) {
        if pinned { pinnedRows.insert(id) } else { pinnedRows.remove(id) }
    }

    package var presentationDay: HomeRowDay { loadedRowDay ?? HomeRowDay() }

    package var needsRowDayRefresh: Bool {
        loadedRowDay.map { $0 != HomeRowDay() } ?? false
    }

    package mutating func prepareRowDay(_ day: @autoclosure () -> HomeRowDay) {
        loadedRowDay = shufflesRowsDaily || collectionSections.contains(where: \.rotatesDaily) ? day() : nil
    }

    package func forHomePresentation(accounts: [ResolvedAccount], day: HomeRowDay? = nil) -> Self {
        var copy = self
        if let day { copy.loadedRowDay = day }
        if collectionSections.contains(where: \.rotatesDaily) {
            copy.collectionSections = collectionSections.map { $0.presented(accounts: accounts, visibility: copy) }
        }
        return copy
    }

    package func presentedRowOrder(_ enabled: [HomeRowID]) -> [HomeRowID] {
        guard shufflesRowsDaily else { return enabled }
        let slots = enabled.indices.filter { !isRowPinned(enabled[$0]) }
        let movable = presentationDay.shuffled(slots.map { enabled[$0] })
        var result = enabled
        for (index, id) in zip(slots, movable) { result[index] = id }
        return result
    }

    public var usesIndividualHomeRows: Bool {
        rowCustomization != nil || !mergeLibrariesOnHome
    }

    public var separatesNextUp: Bool {
        guard !mergesNextUpRows else { return false }
        return (rowCustomization?.defaults == .matchServer
            && rowCustomization?.resolvedDefaults?.mode != .combined
            && rowCustomization?.availableServerRows.first {
                $0.section.kind == .continueWatching
            }?.section.includesNextUp != true)
            || rowCustomization?.defaults == .provider
            || rowCustomization?.shown.contains { $0.libraryKind == .nextUp } == true
    }

    public var mergeNextUpIntoContinueWatching: Bool
    public var hideWatchedRecentlyAdded: Bool

    public var mergesNextUpRows: Bool {
        mergeNextUpIntoContinueWatching && isGlobalRowEnabled(.continueWatching)
    }

    public func isMergedHomeRow(_ choice: HomeRowChoice) -> Bool {
        mergesNextUpRows
            && (choice.id.libraryKind == .nextUp || choice.serverRow?.section.kind == .nextUp)
    }

    public var mergeLibrariesOnHome: Bool

    public var disabledKeys: Set<String>

    public var explicitlyEnabledKeys: Set<String>

    public var disabledGlobalHomeRows: Set<String>

    public var enabledLibraryHomeRows: Set<String>

    /// An empty selection can mean the viewer turned every row off. Using emptiness to detect
    /// first setup would restore those rows on the next unmerge.
    public var hasSeededLibraryRows: Bool

    public var continueWatchingShowsSeriesArtwork: Bool
    public var continueWatchingLayout: ContinueWatchingCardLayout
    public var continueWatchingPlaybackDetails: ContinueWatchingPlaybackDetails
    public var continueWatchingAction: ContinueWatchingAction

    public var continueWatchingUsesSeriesArtwork: Bool {
        continueWatchingLayout == .portrait || continueWatchingShowsSeriesArtwork
    }

    public init(
        mergeLibrariesOnHome: Bool = true,
        disabledKeys: Set<String> = [],
        explicitlyEnabledKeys: Set<String> = [],
        disabledGlobalHomeRows: Set<String> = [],
        enabledLibraryHomeRows: Set<String> = [],
        hasSeededLibraryRows: Bool = false,
        continueWatchingShowsSeriesArtwork: Bool = true,
        continueWatchingLayout: ContinueWatchingCardLayout = .landscape,
        continueWatchingPlaybackDetails: ContinueWatchingPlaybackDetails = .default,
        continueWatchingAction: ContinueWatchingAction = .default,
        rowCustomization: HomeRowCustomization? = nil,
        mergeNextUpIntoContinueWatching: Bool = true,
        collectionSections: [CollectionSection] = [],
        hideWatchedRecentlyAdded: Bool = false,
        dismissedEmptyHomeRows: Set<HomeRowID> = []
    ) {
        self.mergeLibrariesOnHome = mergeLibrariesOnHome
        self.disabledKeys = disabledKeys
        self.explicitlyEnabledKeys = explicitlyEnabledKeys
        self.disabledGlobalHomeRows = disabledGlobalHomeRows
        self.enabledLibraryHomeRows = enabledLibraryHomeRows
        self.hasSeededLibraryRows = hasSeededLibraryRows
        self.continueWatchingShowsSeriesArtwork = continueWatchingShowsSeriesArtwork
        self.continueWatchingLayout = continueWatchingLayout
        self.continueWatchingPlaybackDetails = continueWatchingPlaybackDetails
        self.continueWatchingAction = continueWatchingAction
        self.rowCustomization = rowCustomization
        self.mergeNextUpIntoContinueWatching = mergeNextUpIntoContinueWatching
        self.collectionSections = collectionSections
        self.hideWatchedRecentlyAdded = hideWatchedRecentlyAdded
        self.dismissedEmptyHomeRows = dismissedEmptyHomeRows
    }

    public static let `default` = HomeLibraryVisibility(
        mergeLibrariesOnHome: false, rowCustomization: HomeRowCustomization(defaults: .matchServer)
    )

    // MARK: - Library availability predicates

    public func isEnabled(_ key: String) -> Bool {
        !disabledKeys.contains(key)
    }

    public func isVisibleOnHome(_ key: String) -> Bool {
        isEnabled(key)
    }

    public func isVisibleOnHome(_ key: String, library: MediaLibrary) -> Bool {
        isEnabled(key) && (library.kind != .collection || library.hasCollections != false
            || explicitlyEnabledKeys.contains(key))
    }

    public func isVisibleOnHome(_ library: AggregatedLibrary) -> Bool {
        isVisibleOnHome(library.key, library: library.library)
    }

    public func isVisible(_ key: String) -> Bool {
        isVisibleOnHome(key)
    }

    // MARK: - Library availability mutation

    public mutating func setEnabled(_ enabled: Bool, for key: String) {
        if enabled {
            disabledKeys.remove(key)
            explicitlyEnabledKeys.insert(key)
        } else {
            disabledKeys.insert(key)
            explicitlyEnabledKeys.remove(key)
        }
    }

    // MARK: - Global Home rows (opt-out)

    public func isGlobalRowEnabled(_ row: HomeGlobalRow) -> Bool {
        rowCustomization?.isVisible(
            .global(row), providerDefault: rowCustomization?.defaults == .legacy
                ? !disabledGlobalHomeRows.contains(row.rawValue) : row != .recentlyAdded
        )
            ?? !disabledGlobalHomeRows.contains(row.rawValue)
    }

    public mutating func setGlobalRowEnabled(_ enabled: Bool, for row: HomeGlobalRow) {
        rowCustomization?.setVisible(enabled, for: .global(row))
        if enabled {
            disabledGlobalHomeRows.remove(row.rawValue)
        } else {
            disabledGlobalHomeRows.insert(row.rawValue)
        }
    }

    // MARK: - Per-library Home rows (opt-in)

    public static func libraryRowKey(_ libraryKey: String, kind: LibraryHomeRowKind) -> String {
        "\(libraryKey):\(kind.rawValue)"
    }

    public func isLibraryRowEnabled(_ libraryKey: String, kind: LibraryHomeRowKind) -> Bool {
        enabledLibraryHomeRows.contains(Self.libraryRowKey(libraryKey, kind: kind))
    }

    public func isHomeRowVisible(_ choice: HomeRowChoice) -> Bool {
        guard !isMergedHomeRow(choice) else { return false }
        if let rowCustomization {
            return rowCustomization.isVisible(
                choice.id, providerDefault: rowCustomization.defaults == .legacy
                    ? (isLegacyRowVisible(choice.id) && choice.isLegacyDefault) : choice.isProviderDefault
            )
        }
        return isLegacyRowVisible(choice.id) && choice.isLegacyDefault
    }

    private func isLegacyRowVisible(_ id: HomeRowID) -> Bool {
        switch id {
        case let .global(row): return isGlobalRowEnabled(row)
        case .libraries: return true
        case .server, .liveTV, .section, .discovery, .upcomingCopy: return false
        case let .library(key, _):
            return !mergeLibrariesOnHome
                && id.libraryKind.map { isLibraryRowEnabled(key, kind: $0) } == true
        }
    }

    public func requestedRowKinds(for library: AggregatedLibrary) -> [LibraryHomeRowKind] {
        guard usesIndividualHomeRows, isEnabled(library.key) else { return [] }
        return LibraryHomeRowKind.available(for: library).filter { kind in
            if kind == .nextUp, mergesNextUpRows { return false }
            guard let rowCustomization else { return isLibraryRowEnabled(library.key, kind: kind) }
            if kind == .hubs {
                let explicit = rowCustomization.shown.contains {
                    $0.libraryKey == library.key && $0.libraryKind == .hubs && !rowCustomization.hidden.contains($0)
                }
                if explicit { return true }
                let known = rowCustomization.order.filter {
                    $0.libraryKey == library.key && $0.libraryKind == .hubs
                }
                if !known.isEmpty, known.allSatisfy(rowCustomization.hidden.contains) {
                    return false
                }
                let automatic = rowCustomization.defaults == .legacy
                    ? (!mergeLibrariesOnHome && isLibraryRowEnabled(library.key, kind: kind))
                    : rowCustomization.isVisible(
                        .library(library.key, kind: .hubs),
                        providerDefault: library.providerKind == .plex
                    )
                return automatic
            }
            return rowCustomization.isVisible(
                .library(library.key, kind: kind),
                providerDefault: rowCustomization.defaults == .legacy
                    ? (!mergeLibrariesOnHome && isLibraryRowEnabled(library.key, kind: kind)) : true
            )
        }
    }

    public func rowSections(choices: [HomeRowChoice]) -> OrderedVisibilityList.Sections<HomeRowID> {
        let available = choices.map(\.id)
        let hidden = Set(choices.filter { !isHomeRowVisible($0) }.map(\.id))
        if let rowCustomization {
            return rowCustomization.sections(available: available, hidden: hidden)
        }
        return OrderedVisibilityList.resolving(
            available: available, order: [], hidden: hidden
        )
    }

    public mutating func applyRows(
        _ sections: OrderedVisibilityList.Sections<HomeRowID>, choices: [HomeRowChoice]
    ) {
        var sections = sections
        var unmerged = self
        unmerged.mergeNextUpIntoContinueWatching = false
        let previous = unmerged.rowSections(choices: choices)
        let preserved = Set(choices.filter(isMergedHomeRow).map(\.id))
        if !preserved.isEmpty {
            func restoring(_ old: [HomeRowID], edits: [HomeRowID]) -> [HomeRowID] {
                var iterator = edits.filter { !preserved.contains($0) }.makeIterator()
                let result = old.compactMap { preserved.contains($0) ? $0 : iterator.next() }
                return result + Array(iterator)
            }
            sections.enabled = restoring(previous.enabled, edits: sections.enabled)
            sections.disabled = restoring(previous.disabled, edits: sections.disabled)
        }
        if rowCustomization == nil {
            rowCustomization = HomeRowCustomization(
                defaults: .legacy, order: previous.combined,
                hidden: Set(previous.disabled), shown: Set(previous.enabled)
            )
        }
        let resolvedChoices = choices.map {
            HomeRowChoice(
                id: $0.id, title: $0.title, localizedTitle: $0.localizedTitle,
                library: $0.library,
                isProviderDefault: rowCustomization?.defaults == .legacy
                    ? (isLegacyRowVisible($0.id) && $0.isLegacyDefault) : $0.isProviderDefault,
                serverRow: $0.serverRow, collectionSection: $0.collectionSection
            )
        }
        rowCustomization?.apply(sections, choices: resolvedChoices)
    }

    public mutating func setLibraryRowEnabled(_ enabled: Bool, libraryKey: String, kind: LibraryHomeRowKind) {
        let key = Self.libraryRowKey(libraryKey, kind: kind)
        if enabled {
            enabledLibraryHomeRows.insert(key)
        } else {
            enabledLibraryHomeRows.remove(key)
        }
    }

    @discardableResult
    public mutating func seedLibraryRowsIfNeeded(_ rows: [(libraryKey: String, kind: LibraryHomeRowKind)]) -> Bool {
        guard !hasSeededLibraryRows, !rows.isEmpty else { return false }
        for row in rows {
            enabledLibraryHomeRows.insert(Self.libraryRowKey(row.libraryKey, kind: row.kind))
        }
        hasSeededLibraryRows = true
        return true
    }

    // MARK: - Codable (backward compatible)

    private enum CodingKeys: String, CodingKey {
        case hasSeparateReleaseRows
        case mergeLibrariesOnHome
        case disabledKeys
        case explicitlyEnabledKeys
        case disabledGlobalHomeRows
        case enabledLibraryHomeRows
        case hasSeededLibraryRows
        case continueWatchingShowsSeriesArtwork
        case continueWatchingLayout
        case continueWatchingPlaybackDetails = "continueWatchingPortraitDetails"
        case continueWatchingAction
        case rowCustomization
        case collectionSections
        case shufflesRowsDaily
        case pinnedRows
        case mergeNextUpIntoContinueWatching
        case hideWatchedRecentlyAdded
        case dismissedEmptyHomeRows
        case homeRowNames
        case homeRowAppearances
        case upcomingFilters
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.mergeLibrariesOnHome = try container.decodeIfPresent(Bool.self, forKey: .mergeLibrariesOnHome) ?? true
        self.disabledKeys = try container.decodeIfPresent(Set<String>.self, forKey: .disabledKeys) ?? []
        self.explicitlyEnabledKeys = try container.decodeIfPresent(Set<String>.self, forKey: .explicitlyEnabledKeys) ?? []
        self.disabledGlobalHomeRows = try container.decodeIfPresent(Set<String>.self, forKey: .disabledGlobalHomeRows) ?? []
        self.enabledLibraryHomeRows = try container.decodeIfPresent(Set<String>.self, forKey: .enabledLibraryHomeRows) ?? []
        self.hasSeededLibraryRows = (try container.decodeIfPresent(Bool.self, forKey: .hasSeededLibraryRows) ?? false)
            || !self.enabledLibraryHomeRows.isEmpty
        self.continueWatchingShowsSeriesArtwork = try container.decodeIfPresent(
            Bool.self,
            forKey: .continueWatchingShowsSeriesArtwork
        ) ?? true
        self.continueWatchingLayout = try container.decodeIfPresent(
            ContinueWatchingCardLayout.self, forKey: .continueWatchingLayout
        ) ?? .landscape
        self.continueWatchingPlaybackDetails = try container.decodeIfPresent(
            ContinueWatchingPlaybackDetails.self, forKey: .continueWatchingPlaybackDetails
        ) ?? .default
        self.continueWatchingAction = try container.decodeIfPresent(
            ContinueWatchingAction.self, forKey: .continueWatchingAction
        ) ?? .default
        self.rowCustomization = try container.decodeIfPresent(HomeRowCustomization.self, forKey: .rowCustomization)
        if !container.contains(.hasSeparateReleaseRows) {
            if disabledGlobalHomeRows.contains(HomeGlobalRow.comingSoon.rawValue) {
                disabledGlobalHomeRows.insert(HomeGlobalRow.upcoming.rawValue)
            }
            if rowCustomization?.hidden.contains(.global(.comingSoon)) == true {
                rowCustomization?.hidden.insert(.global(.upcoming))
            }
            if let index = rowCustomization?.order.firstIndex(of: .global(.comingSoon)) {
                rowCustomization?.order.insert(.global(.upcoming), at: index + 1)
            }
        }
        self.collectionSections = try container.decodeIfPresent([CollectionSection].self, forKey: .collectionSections) ?? []
        shufflesRowsDaily = try container.decodeIfPresent(Bool.self, forKey: .shufflesRowsDaily) ?? false
        pinnedRows = try container.decodeIfPresent(Set<HomeRowID>.self, forKey: .pinnedRows) ?? Self.defaultPinnedRows
        self.mergeNextUpIntoContinueWatching = try container.decodeIfPresent(
            Bool.self, forKey: .mergeNextUpIntoContinueWatching
        ) ?? true
        self.hideWatchedRecentlyAdded = try container.decodeIfPresent(
            Bool.self, forKey: .hideWatchedRecentlyAdded
        ) ?? false
        self.dismissedEmptyHomeRows = try container.decodeIfPresent(
            Set<HomeRowID>.self, forKey: .dismissedEmptyHomeRows
        ) ?? []
        self.homeRowNames = (try container.decodeIfPresent(
            [String: String].self, forKey: .homeRowNames
        ) ?? [:]).compactMapValues {
            let name = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : name
        }
        homeRowAppearances = try container.decodeIfPresent([String: HomeRowAppearance].self, forKey: .homeRowAppearances) ?? [:]
        upcomingFilters = try container.decodeIfPresent([String: Set<UpcomingHomeCategory>].self, forKey: .upcomingFilters) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(true, forKey: .hasSeparateReleaseRows)
        try container.encode(mergeLibrariesOnHome, forKey: .mergeLibrariesOnHome)
        try container.encode(disabledKeys.sorted(), forKey: .disabledKeys)
        try container.encode(explicitlyEnabledKeys.sorted(), forKey: .explicitlyEnabledKeys)
        try container.encode(disabledGlobalHomeRows.sorted(), forKey: .disabledGlobalHomeRows)
        try container.encode(enabledLibraryHomeRows.sorted(), forKey: .enabledLibraryHomeRows)
        try container.encode(hasSeededLibraryRows, forKey: .hasSeededLibraryRows)
        try container.encode(continueWatchingShowsSeriesArtwork, forKey: .continueWatchingShowsSeriesArtwork)
        try container.encode(continueWatchingLayout, forKey: .continueWatchingLayout)
        try container.encode(continueWatchingPlaybackDetails, forKey: .continueWatchingPlaybackDetails)
        try container.encode(continueWatchingAction, forKey: .continueWatchingAction)
        try container.encodeIfPresent(rowCustomization, forKey: .rowCustomization)
        if !homeRowNames.isEmpty { try container.encode(homeRowNames, forKey: .homeRowNames) }
        if !homeRowAppearances.isEmpty { try container.encode(homeRowAppearances, forKey: .homeRowAppearances) }
        if !upcomingFilters.isEmpty {
            try container.encode(upcomingFilters.mapValues { $0.map(\.rawValue).sorted() }, forKey: .upcomingFilters)
        }
        if !collectionSections.isEmpty { try container.encode(collectionSections, forKey: .collectionSections) }
        if shufflesRowsDaily { try container.encode(true, forKey: .shufflesRowsDaily) }
        if shufflesRowsDaily || pinnedRows != Self.defaultPinnedRows {
            try container.encode(pinnedRows.sorted { $0.presentationID < $1.presentationID }, forKey: .pinnedRows)
        }
        try container.encode(mergeNextUpIntoContinueWatching, forKey: .mergeNextUpIntoContinueWatching)
        try container.encode(hideWatchedRecentlyAdded, forKey: .hideWatchedRecentlyAdded)
        if !dismissedEmptyHomeRows.isEmpty {
            try container.encode(
                dismissedEmptyHomeRows.sorted { $0.presentationID < $1.presentationID },
                forKey: .dismissedEmptyHomeRows
            )
        }
    }
}

public enum ContinueWatchingCardLayout: String, CaseIterable, Codable, Sendable {
    case landscape, portrait
}

public enum ContinueWatchingPlaybackDetails: String, CaseIterable, Codable, Sendable {
    case detailed, progressOnly

    public static let `default`: Self = .detailed
}

public enum ContinueWatchingAction: String, CaseIterable, Codable, Sendable {
    case play, openDetails

    public static let `default`: Self = .openDetails
}

public enum HomeGlobalRow: String, CaseIterable, Codable, Sendable {
    case continueWatching
    case comingSoon
    case upcoming
    case watchlist
    case recentlyAdded

    public static let selectable = allCases.filter { $0 != .comingSoon }

    public var title: LocalizedStringResource {
        switch self {
        case .comingSoon:
            return "Coming Soon"
        case .upcoming:
            return "Upcoming"
        case .continueWatching:
            return LocalizedStringResource(
                "homeRow.continueWatching",
                defaultValue: "Continue Watching",
                comment: "Home screen row name, e.g. in Settings > Customize Home."
            )
        case .watchlist:
            return LocalizedStringResource(
                "homeRow.watchlist",
                defaultValue: "Watchlist",
                comment: "Home screen row name, e.g. in Settings > Customize Home."
            )
        case .recentlyAdded:
            return LocalizedStringResource(
                "homeRow.recentlyAdded",
                defaultValue: "Recently Added",
                comment: "Home screen row name, e.g. in Settings > Customize Home."
            )
        }
    }
}

public enum LibraryHomeRowKind: String, CaseIterable, Sendable {
    case nextUp
    case recentlyAdded
    case hubs

    public static func available(for library: AggregatedLibrary) -> [Self] {
        guard !library.library.isMusic, !library.library.isServerCollectionDirectory,
              !library.isRetiredCollectionShortcut else { return [] }
        var kinds: [Self] = []
        if library.library.kind == .series,
           library.providerKind.usesMediaBrowserAPI || library.providerKind == .mediaShare {
            kinds.append(.nextUp)
        }
        kinds.append(.recentlyAdded)
        if library.providerKind == .plex
            || (library.providerKind.usesMediaBrowserAPI && library.library.kind == .movie) {
            kinds.append(.hubs)
        }
        return kinds
    }

    public var displayName: LocalizedStringResource {
        switch self {
        case .nextUp: return "Next Up"
        case .recentlyAdded:
            return LocalizedStringResource(
                "libraryRowKind.recentlyAdded",
                defaultValue: "Recently Added",
                comment: "Per-library Home row type in Settings > Customize Home."
            )
        case .hubs:
            return LocalizedStringResource(
                "libraryRowKind.hubs",
                defaultValue: "Recommended rows",
                comment: "Per-library Home row type in Settings > Customize Home."
            )
        }
    }
}
