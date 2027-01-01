import CoreModels
import Foundation

public struct LiveTVFilterTagChoice: Hashable, Sendable {
    public let tag: LiveTVFilterTag
    public let count: Int
}

public struct LiveTVFilterTagSection: Identifiable, Equatable, Sendable {
    public static let suggestedID = "suggested"
    public let id: String
    public let title: String
    public let tags: [LiveTVFilterTagChoice]
}

extension LiveTVModel {
    public var favoriteFilterList: [LiveTVFavoriteFilter] { favoriteFilters.filters }
    public var selectedFavoriteFilterID: String? { favoriteFilters.selectedFilterID }
    public var favoriteFilterHeadingTitle: String? { favoriteFilters.selectedName }

    public func favoriteFilterName(_ filter: LiveTVFavoriteFilter) -> String { favoriteFilters.name(of: filter) }

    public func checkFavoriteFilter(tagIDs: [String], name: String? = nil, editing: String? = nil) -> LiveTVFavoriteFilterState.SaveCheck {
        favoriteFilters.check(tagIDs, name: name, editing: editing)
    }

    public var favoriteFilterDefaultTagIDs: [String] { favoriteFilters.defaultTagIDs }
    public func canSaveFavoriteFilterDefault(_ tagIDs: [String]) -> Bool { favoriteFilters.canSaveDefault(tagIDs) }
    public func canRestoreFavoriteFilterDefault(_ tagIDs: [String]) -> Bool { favoriteFilters.canRestoreDefault(tagIDs) }
    @discardableResult
    public func saveFavoriteFilterDefault(tagIDs: [String]) -> Bool { favoriteFilters.saveDefault(tagIDs: tagIDs) }

    var liveTagMembers: LiveTVLiveTagMembers {
        LiveTVLiveTagMembers(favouriteIDs: favoriteIDs, recentIDs: Set(recentChannelIDs.map(listedChannelID(for:))))
    }

    @discardableResult
    public func selectFavoriteFilter(_ id: String?) -> Bool {
        guard favoriteFilters.select(id) else { return false }
        isBatchingFilterChanges = true
        category = nil
        isBatchingFilterChanges = false
        refreshVisibleChannels()
        return true
    }

    @discardableResult
    public func createFavoriteFilter(tagIDs: [String], name: String? = nil) -> LiveTVFavoriteFilter? {
        favoriteFilters.create(tagIDs: tagIDs, name: name)
    }

    @discardableResult
    public func updateFavoriteFilter(id: String, tagIDs: [String], name: String? = nil) -> Bool {
        guard favoriteFilters.update(id: id, tagIDs: tagIDs, name: name) else { return false }
        if id == favoriteFilters.selectedFilterID { refreshVisibleChannels() }
        return true
    }

    @discardableResult
    public func moveFavoriteFilter(id: String, _ direction: LiveTVFavoriteFilterState.Direction) -> Bool {
        favoriteFilters.move(id: id, direction)
    }

    @discardableResult
    public func deleteFavoriteFilter(id: String) -> Bool {
        let wasSelected = favoriteFilters.selectedFilterID == id
        guard favoriteFilters.delete(id: id) else { return false }
        if wasSelected { refreshVisibleChannels() }
        return true
    }

    private func countsToward(_ channel: LiveTVChannel, requiresEvents: Bool, hidden: Set<String>) -> Bool {
        (channel.eventSlot != nil) == requiresEvents && !hidden.contains(channel.id)
    }

    public func matchingChannelCount(tagIDs: [String]) -> Int {
        guard !tagIDs.isEmpty else { return 0 }
        let hidden = effectiveHiddenChannelIDs
        let live = liveTagMembers
        return favoriteFilters.filterCount(tagIDs: tagIDs, live: live, hidden: hidden, lineupRevision: lineupRevision) {
            let index = favoriteFilters.resolvedTagIndex(for: channels, positionOf: channelPosition(for:))
            let requiresEvents = tagIDs.contains(LiveTVFilterTagCatalog.liveEventsID)
            return index.positions(matching: tagIDs, channels: channels, live: live)
                .reduce(0) { $0 + (countsToward(channels[$1], requiresEvents: requiresEvents, hidden: hidden) ? 1 : 0) }
        }
    }

    func scheduleFilterCountPrewarm() {
        filterCountTask?.cancel()
        filterCountTask = Task { [weak self] in
            try? await LiveTVTimer.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled, !channels.isEmpty, let snapshot = favoriteFilters.chipCountSnapshot() else { return }
            let (channels, live, hidden, revision) = (channels, liveTagMembers, effectiveHiddenChannelIDs, lineupRevision)
            let counts = await Task.detached(priority: .utility) {
                LiveTVFavoriteFilterState.countTags(index: snapshot.index, channels: channels, live: live) { channel, tag in
                    (channel.eventSlot != nil) == (tag == LiveTVFilterTagCatalog.liveEventsID) && !hidden.contains(channel.id)
                }
            }.value
            guard !Task.isCancelled, revision == lineupRevision else { return }
            favoriteFilters.storeChipCounts(
                counts, indexRevision: snapshot.indexRevision, live: live, hidden: hidden, lineupRevision: revision)
        }
    }

    public func favoriteFilterCount(_ filter: LiveTVFavoriteFilter) -> Int { matchingChannelCount(tagIDs: filter.tagIDs) }

    public func matchingChannelIDs(tagIDs: [String], includeHidden: Bool = true) -> Set<String> {
        guard !tagIDs.isEmpty else { return [] }
        let index = favoriteFilters.resolvedTagIndex(for: channels, positionOf: channelPosition(for:))
        let hidden = includeHidden ? Set<String>() : effectiveHiddenChannelIDs
        let requiresEvents = tagIDs.contains(LiveTVFilterTagCatalog.liveEventsID)
        var ids = Set<String>()
        for pos in index.positions(matching: tagIDs, channels: channels, live: liveTagMembers) {
            let channel = channels[pos]
            guard (channel.eventSlot != nil) == requiresEvents, !hidden.contains(channel.id) else { continue }
            ids.formUnion(backingChannels(for: channel.id).map(\.id))
        }
        return ids
    }

    public func scanFilterOptions() -> [LiveTVScanFilterOption] {
        favoriteFilterList.compactMap { filter in
            let ids = matchingChannelIDs(tagIDs: filter.tagIDs, includeHidden: true)
            guard !ids.isEmpty else { return nil }
            return LiveTVScanFilterOption(id: filter.id, name: favoriteFilterName(filter), channelIDs: ids)
        }
    }

    public func filterTagSections(
        query: String = "", region: String? = Locale.current.region?.identifier, selectedTagIDs: [String] = []
    ) -> [LiveTVFilterTagSection] {
        let hiddenForCounts = effectiveHiddenChannelIDs
        let live = liveTagMembers
        let counts = favoriteFilters.chipCounts(
            channels: channels, live: live, hidden: hiddenForCounts, lineupRevision: lineupRevision,
            positionOf: channelPosition(for:)
        ) { [self] channel, tag in
            countsToward(channel, requiresEvents: tag == LiveTVFilterTagCatalog.liveEventsID, hidden: hiddenForCounts)
        }
        let selectedSet = Set(selectedTagIDs)
        let index = favoriteFilters.resolvedTagIndex(for: channels, positionOf: channelPosition(for:))
        let hasSelection = !selectedTagIDs.isEmpty

        var constrainedBySection: [LiveTVFilterTag.Section: [Int]?] = [:]
        func constrainedPositions(for section: LiveTVFilterTag.Section) -> [Int]? {
            guard hasSelection else { return nil }
            if let cached = constrainedBySection[section] { return cached }
            let others = selectedTagIDs.filter { LiveTVFilterTagCatalog.section(forMatching: $0) != section }
            guard !others.isEmpty else {
                constrainedBySection[section] = .some(nil)
                return nil
            }
            let requiresEvents = others.contains(LiveTVFilterTagCatalog.liveEventsID)
            let positions = index.positions(matching: others, channels: channels, live: live).filter {
                countsToward(channels[$0], requiresEvents: requiresEvents, hidden: hiddenForCounts)
            }
            constrainedBySection[section] = .some(positions)
            return positions
        }

        func constrainedCount(for tag: LiveTVFilterTag, in section: LiveTVFilterTag.Section) -> Int {
            if hasSelection, let opposite = LiveTVFilterTagCatalog.opposite(of: tag.id), selectedSet.contains(opposite) {
                let others = selectedTagIDs.filter {
                    $0 != opposite && LiveTVFilterTagCatalog.section(forMatching: $0) != section
                }
                return matchingChannelCount(tagIDs: others + [tag.id])
            }
            if let excluded = LiveTVFilterTagCatalog.excludedTagID(for: tag.id) {
                guard let candidates = constrainedPositions(for: section) else { return counts[tag.id] ?? 0 }
                return candidates.reduce(0) { $0 + (index.has(excluded, at: $1) ? 0 : 1) }
            }
            guard let candidates = constrainedPositions(for: section) else {
                return counts[tag.id] ?? 0
            }
            if tag.id == LiveTVFilterTagCatalog.liveEventsID {
                let others = selectedTagIDs.filter { LiveTVFilterTagCatalog.section(forMatching: $0) != section }
                return matchingChannelCount(tagIDs: others + [tag.id])
            }
            if LiveTVFilterTagCatalog.liveTagIDs.contains(tag.id) {
                return candidates.reduce(0) { $0 + (live.contains(channels[$1].id, tag: tag.id) ? 1 : 0) }
            }
            return candidates.reduce(0) { $0 + (index.has(tag.id, at: $1) ? 1 : 0) }
        }

        func offered(_ tag: LiveTVFilterTag, in section: LiveTVFilterTag.Section? = nil) -> LiveTVFilterTagChoice? {
            let effectiveSection = section ?? LiveTVFilterTagCatalog.section(forMatching: tag.id) ?? tag.section
            let count = constrainedCount(for: tag, in: effectiveSection)
            if count > 0 || selectedSet.contains(tag.id) {
                return LiveTVFilterTagChoice(tag: tag, count: count)
            }
            if !hasSelection, LiveTVFilterTagCatalog.liveTagIDs.contains(tag.id) {
                return LiveTVFilterTagChoice(tag: tag, count: 0)
            }
            return nil
        }

        let search = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func matches(_ choice: LiveTVFilterTagChoice) -> Bool { search.isEmpty || choice.tag.title.lowercased().contains(search) }

        var sections: [LiveTVFilterTagSection] = []
        if search.isEmpty {
            var suggested = LiveTVFilterTagCatalog.suggestedTitles.compactMap { title in
                LiveTVFilterTagCatalog.all.first { $0.title == title }.flatMap { offered($0) }
            }
            if let region, let home = LiveTVChannelTagging.countryTag(forRegion: region).flatMap({ offered($0) }) {
                suggested.removeAll { $0.tag == home.tag }
                suggested.insert(home, at: 0)
            }
            if !suggested.isEmpty { sections.append(.init(id: LiveTVFilterTagSection.suggestedID, title: "Suggested", tags: suggested)) }
        }
        for section in LiveTVFilterTag.Section.allCases {
            let tags: [LiveTVFilterTagChoice]
            if section == .region {
                let candidates = regionTags(selectedTagIDs: selectedTagIDs, counts: counts)
                tags = candidates.compactMap { offered($0, in: .region) }.filter(matches)
            } else {
                tags = LiveTVFilterTagCatalog.tags(in: section).compactMap { offered($0, in: section) }.filter(matches)
            }
            if !tags.isEmpty { sections.append(.init(id: section.rawValue, title: section.title, tags: tags)) }
        }
        return sections
    }

    private func regionTags(selectedTagIDs: [String], counts: [String: Int]) -> [LiveTVFilterTag] {
        let carried = LiveTVFilterTagCatalog.tags(in: .region).filter { (counts[$0.id] ?? 0) > 0 }
        let index = favoriteFilters.resolvedTagIndex(for: channels, positionOf: channelPosition(for:))
        let live = liveTagMembers
        return LiveTVRegionTagScope.offeredRegionTags(carriedRegionTags: carried, selectedTagIDs: selectedTagIDs) { country in
            Set(carried.filter { !index.positions(matching: [country, $0.id], channels: channels, live: live).isEmpty }.map(\.id))
        }
    }
}
