import CoreModels
import Foundation
import Observation
import os

final class LiveTVInFlightTagIndexBuild: @unchecked Sendable {
    let channelCount: Int
    let firstID: String?
    let lastID: String?
    let result = OSAllocatedUnfairLock<LiveTVChannelTagIndex?>(initialState: nil)
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    private(set) var workItem: DispatchWorkItem!

    init(channels: [LiveTVChannel]) {
        channelCount = channels.count
        firstID = channels.first?.id
        lastID = channels.last?.id
        let resultBox = result
        let cancelBox = cancelled
        workItem = DispatchWorkItem(qos: .utility) {
            guard !cancelBox.withLock({ $0 }) else { return }
            let built = LiveTVChannelTagIndex.buildInParallel(channels: channels)
            guard !cancelBox.withLock({ $0 }) else { return }
            resultBox.withLock { $0 = built }
        }
    }

    var isCancelled: Bool { cancelled.withLock { $0 } }

    func cancel() {
        cancelled.withLock { $0 = true }
        workItem.cancel()
    }

    func matches(_ channels: [LiveTVChannel]) -> Bool {
        channels.count == channelCount && channels.first?.id == firstID && channels.last?.id == lastID
    }
}

@MainActor
@Observable
public final class LiveTVFavoriteFilterState {
    public enum SaveCheck: Equatable, Sendable {
        case ok
        case noTags
        case duplicate
        case unchanged
    }

    public enum Direction: Sendable { case up, down }

    public private(set) var filters: [LiveTVFavoriteFilter] = []
    public private(set) var selectedFilterID: String?
    public private(set) var issue: LiveTVPreferencesIssue?
    public private(set) var defaultTagIDs: [String] = []
    public private(set) var tagIndexRevision = 0

    @ObservationIgnored private let store: (any LiveTVFavoriteFilterStoring)?
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private(set) var tagIndex: LiveTVChannelTagIndex?
    @ObservationIgnored private var baseTagIndex: LiveTVChannelTagIndex?
    @ObservationIgnored var inFlightTagIndex: LiveTVInFlightTagIndexBuild?
    @ObservationIgnored private var guideGenres: [String: [String]] = [:]
    @ObservationIgnored private(set) var mainActorCountPasses = 0
    @ObservationIgnored private var chipCounts: (key: ChipCountKey, counts: [String: Int])?
    @ObservationIgnored private var filterCounts: (key: ChipCountKey, counts: [[String]: Int])?

    private struct ChipCountKey: Equatable {
        let lineupRevision: Int
        let tagIndexRevision: Int
        let live: LiveTVLiveTagMembers
        let hidden: Set<String>
    }

    public convenience init(store: (any LiveTVFavoriteFilterStoring)? = nil) {
        #if DEBUG
        let seed = LiveTVFavoriteFilterTestSeed.isEnabled ? LiveTVFavoriteFilterTestSeed.filter : nil
        #else
        let seed: LiveTVFavoriteFilter? = nil
        #endif
        self.init(store: store, seed: seed)
    }

    init(store: (any LiveTVFavoriteFilterStoring)?, seed: LiveTVFavoriteFilter?) {
        self.store = store
        guard let store else { isLoaded = true; return }
        do {
            if let seed {
                filters = try store.load(seeding: seed)
            } else {
                filters = try store.load()
            }
            isLoaded = true
            if let saved = store.loadSelectedFilterID(), filters.contains(where: { $0.id == saved }) { selectedFilterID = saved }
            defaultTagIDs = Self.unique(try store.loadDefaultTagIDs())
        } catch {
            issue = .loadFailed
        }
    }

    public func canSaveDefault(_ tagIDs: [String]) -> Bool {
        let unique = Self.unique(tagIDs)
        return !unique.isEmpty && Set(unique) != Set(defaultTagIDs)
    }

    public func canRestoreDefault(_ tagIDs: [String]) -> Bool {
        !defaultTagIDs.isEmpty && Set(Self.unique(tagIDs)) != Set(defaultTagIDs)
    }

    @discardableResult
    public func saveDefault(tagIDs: [String]) -> Bool {
        guard canSaveDefault(tagIDs) else { return false }
        let unique = Self.unique(tagIDs)
        if let store {
            do { try store.saveDefaultTagIDs(unique) } catch { issue = .saveFailed; return false }
        }
        defaultTagIDs = unique
        return true
    }

    public var selectedFilter: LiveTVFavoriteFilter? { filters.first { $0.id == selectedFilterID } }
    public var selectedTagIDs: [String] { selectedFilter?.tagIDs ?? [] }
    public var selectedName: String? { selectedFilter.map(name(of:)) }

    public func name(of filter: LiveTVFavoriteFilter) -> String { filter.name ?? LiveTVFilterTagCatalog.name(for: filter.tagIDs) }

    public static func storedName(_ typed: String?, tagIDs: [String]) -> String? {
        let trimmed = typed?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty || trimmed == LiveTVFilterTagCatalog.name(for: tagIDs) ? nil : trimmed
    }

    func selectionUsesFavourites() -> Bool { selectedTagIDs.contains(LiveTVFilterTagCatalog.favouriteChannelsID) }
    func selectionUsesRecents() -> Bool { selectedTagIDs.contains(LiveTVFilterTagCatalog.recentlyWatchedID) }
    var selectionIncludesEvents: Bool { selectedTagIDs.contains(LiveTVFilterTagCatalog.liveEventsID) }

    public func check(_ tagIDs: [String], name: String? = nil, editing: String? = nil) -> SaveCheck {
        let unique = Self.unique(tagIDs)
        guard !unique.isEmpty else { return .noTags }
        if filters.contains(where: { $0.id != editing && $0.hasSameTags(as: unique) }) { return .duplicate }
        if let editing, let existing = filters.first(where: { $0.id == editing }), existing.hasSameTags(as: unique),
           existing.name == Self.storedName(name, tagIDs: unique) { return .unchanged }
        return .ok
    }

    @discardableResult
    public func create(tagIDs: [String], name: String? = nil) -> LiveTVFavoriteFilter? {
        let unique = Self.unique(tagIDs)
        guard check(unique) == .ok else { return nil }
        let filter = LiveTVFavoriteFilter(tagIDs: unique, name: Self.storedName(name, tagIDs: unique))
        return persist(filters + [filter]) ? filter : nil
    }

    @discardableResult
    public func update(id: String, tagIDs: [String], name: String? = nil) -> Bool {
        let unique = Self.unique(tagIDs)
        guard let index = filters.firstIndex(where: { $0.id == id }), check(unique, name: name, editing: id) == .ok else { return false }
        var updated = filters
        updated[index].tagIDs = unique
        updated[index].name = Self.storedName(name, tagIDs: unique)
        return persist(updated)
    }

    @discardableResult
    public func move(id: String, _ direction: Direction) -> Bool {
        guard let index = filters.firstIndex(where: { $0.id == id }) else { return false }
        let target = direction == .up ? index - 1 : index + 1
        guard filters.indices.contains(target) else { return false }
        var updated = filters
        updated.swapAt(index, target)
        return persist(updated)
    }

    @discardableResult
    public func delete(id: String) -> Bool {
        guard filters.contains(where: { $0.id == id }) else { return false }
        guard persist(filters.filter { $0.id != id }) else { return false }
        return true
    }

    @discardableResult
    func select(_ id: String?) -> Bool {
        let target = id.flatMap { id in filters.contains { $0.id == id } ? id : nil }
        guard target == id, selectedFilterID != target else { return false }
        selectedFilterID = target
        store?.saveSelectedFilterID(target)
        return true
    }

    private func persist(_ updated: [LiveTVFavoriteFilter]) -> Bool {
        guard isLoaded else { issue = .loadFailed; return false }
        if let store {
            do { try store.save(updated) } catch { issue = .saveFailed; return false }
        }
        filters = updated
        issue = nil
        if let selectedFilterID, !updated.contains(where: { $0.id == selectedFilterID }) {
            self.selectedFilterID = nil
            store?.saveSelectedFilterID(nil)
        }
        return true
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { LiveTVFilterTagCatalog.tag(id: $0) != nil && seen.insert($0).inserted }
    }

    func invalidateTagIndex() {
        inFlightTagIndex = nil
        tagIndex = nil
        baseTagIndex = nil
        chipCounts = nil
        filterCounts = nil
    }

    func install(tagIndex base: LiveTVChannelTagIndex, channels: [LiveTVChannel], positionOf: ((String) -> Int?)? = nil) {
        inFlightTagIndex = nil
        baseTagIndex = base
        let genres = positionOf.map { genresByPosition(positionOf: $0) } ?? genresByPosition(in: channels)
        tagIndex = base.addingGuideGenres(genres)
        chipCounts = nil
        filterCounts = nil
        tagIndexRevision &+= 1
    }

    func resolvedTagIndex(for channels: [LiveTVChannel], positionOf: ((String) -> Int?)? = nil) -> LiveTVChannelTagIndex {
        if let tagIndex { return tagIndex }
        if let inFlight = inFlightTagIndex, !inFlight.isCancelled, inFlight.matches(channels) {
            if let built = inFlight.result.withLock({ $0 }) {
                install(tagIndex: built, channels: channels, positionOf: positionOf)
                return tagIndex ?? .empty
            }
            inFlight.workItem.wait()
            if let built = inFlight.result.withLock({ $0 }) {
                install(tagIndex: built, channels: channels, positionOf: positionOf)
                return tagIndex ?? .empty
            }
        }
        install(tagIndex: LiveTVChannelTagIndex.buildInParallel(channels: channels), channels: channels, positionOf: positionOf)
        return tagIndex ?? .empty
    }

    func selectedMembers(
        channels: [LiveTVChannel], live: LiveTVLiveTagMembers, positionOf: ((String) -> Int?)? = nil
    ) -> Set<String>? {
        guard let selected = selectedFilter else { return nil }
        return Self.memberIDs(
            of: selected.tagIDs, index: resolvedTagIndex(for: channels, positionOf: positionOf), channels: channels, live: live
        )
    }

    nonisolated static func memberIDs(
        of tagIDs: [String], index: LiveTVChannelTagIndex, channels: [LiveTVChannel], live: LiveTVLiveTagMembers
    ) -> Set<String> {
        Set(index.positions(matching: tagIDs, channels: channels, live: live).map { channels[$0].id })
    }

    @discardableResult
    func setGuideGenres(_ genres: [String: [String]], channels: [LiveTVChannel]) -> Bool {
        guard genres != guideGenres else { return false }
        guideGenres = genres
        guard let baseTagIndex else { return true }
        tagIndex = baseTagIndex.addingGuideGenres(genresByPosition(in: channels))
        chipCounts = nil
        filterCounts = nil
        tagIndexRevision &+= 1
        return true
    }

    @discardableResult
    func mergeGuideGenres(_ genres: [String: [String]], channels: [LiveTVChannel]) -> Bool {
        setGuideGenres(guideGenres.merging(genres) { _, loaded in loaded }, channels: channels)
    }

    func mergeGuideGenres(_ genres: [String: [String]], positionOf: (String) -> Int?) -> Set<String> {
        guard !genres.isEmpty else { return [] }
        var changedTags = Set<String>()
        var addedByPosition: [Int: [String]] = [:]
        var needsRebuild = false
        let currentIndex = tagIndex
        for (channelID, nextGenres) in genres {
            let previous = guideGenres[channelID]
            guard previous != nextGenres else { continue }
            guideGenres[channelID] = nextGenres
            guard let baseTagIndex else {
                changedTags.formUnion(nextGenres)
                if let previous { changedTags.formUnion(previous) }
                continue
            }
            guard let position = positionOf(channelID), position >= 0, position < baseTagIndex.channelCount else { continue }
            let nextSet = Set(nextGenres)
            if let previous {
                for removed in previous where !nextSet.contains(removed) && !baseTagIndex.has(removed, at: position) {
                    changedTags.insert(removed)
                    needsRebuild = true
                }
            }
            for added in nextGenres where !(currentIndex?.has(added, at: position) ?? baseTagIndex.has(added, at: position)) {
                changedTags.insert(added)
                addedByPosition[position, default: []].append(added)
            }
        }
        guard !changedTags.isEmpty else { return [] }
        if let baseTagIndex {
            if needsRebuild {
                tagIndex = baseTagIndex.addingGuideGenres(genresByPosition(positionOf: positionOf))
            } else if !addedByPosition.isEmpty {
                tagIndex = (currentIndex ?? baseTagIndex).addingGuideGenres(addedByPosition)
            }
            chipCounts = nil
            filterCounts = nil
            tagIndexRevision &+= 1
        }
        return changedTags
    }

    private func genresByPosition(in channels: [LiveTVChannel]) -> [Int: [String]] {
        guard !guideGenres.isEmpty else { return [:] }
        var result: [Int: [String]] = [:]
        for (position, channel) in channels.enumerated() {
            if let genres = guideGenres[channel.id] { result[position] = genres }
        }
        return result
    }

    private func genresByPosition(positionOf: (String) -> Int?) -> [Int: [String]] {
        guard !guideGenres.isEmpty else { return [:] }
        var result: [Int: [String]] = [:]
        result.reserveCapacity(guideGenres.count)
        for (channelID, genres) in guideGenres {
            if let position = positionOf(channelID) { result[position] = genres }
        }
        return result
    }

    func chipCountSnapshot() -> (index: LiveTVChannelTagIndex, indexRevision: Int)? {
        tagIndex.map { ($0, tagIndexRevision) }
    }

    nonisolated static func countTags(
        index: LiveTVChannelTagIndex, channels: [LiveTVChannel], live: LiveTVLiveTagMembers,
        isEligible: (LiveTVChannel, _ tag: String) -> Bool
    ) -> [String: Int] {
        var counts: [String: Int] = [:]
        for tag in LiveTVFilterTagCatalog.all where counts[tag.id] == nil {
            counts[tag.id] = index.positions(matching: [tag.id], channels: channels, live: live)
                .reduce(0) { $0 + (isEligible(channels[$1], tag.id) ? 1 : 0) }
        }
        return counts
    }

    func filterCount(
        tagIDs: [String], live: LiveTVLiveTagMembers, hidden: Set<String>, lineupRevision: Int, count: () -> Int
    ) -> Int {
        let key = ChipCountKey(lineupRevision: lineupRevision, tagIndexRevision: tagIndexRevision, live: live, hidden: hidden)
        if let cached = filterCounts, cached.key == key, let value = cached.counts[tagIDs] { return value }
        let value = count()
        var counts = filterCounts?.key == key ? filterCounts?.counts ?? [:] : [:]
        counts[tagIDs] = value
        filterCounts = (key, counts)
        return value
    }

    func storeChipCounts(
        _ counts: [String: Int], indexRevision: Int, live: LiveTVLiveTagMembers, hidden: Set<String>, lineupRevision: Int
    ) {
        guard indexRevision == tagIndexRevision else { return }
        chipCounts = (
            ChipCountKey(lineupRevision: lineupRevision, tagIndexRevision: indexRevision, live: live, hidden: hidden),
            counts
        )
    }

    func chipCounts(
        channels: [LiveTVChannel], live: LiveTVLiveTagMembers, hidden: Set<String>, lineupRevision: Int,
        positionOf: ((String) -> Int?)? = nil,
        isEligible: (LiveTVChannel, _ tag: String) -> Bool
    ) -> [String: Int] {
        let key = ChipCountKey(lineupRevision: lineupRevision, tagIndexRevision: tagIndexRevision, live: live, hidden: hidden)
        if let cached = chipCounts, cached.key == key { return cached.counts }
        mainActorCountPasses += 1
        let index = resolvedTagIndex(for: channels, positionOf: positionOf)
        let resolvedKey = ChipCountKey(
            lineupRevision: lineupRevision, tagIndexRevision: tagIndexRevision, live: live, hidden: hidden
        )
        var counts: [String: Int] = [:]
        for tag in LiveTVFilterTagCatalog.all where counts[tag.id] == nil {
            counts[tag.id] = index.positions(matching: [tag.id], channels: channels, live: live)
                .reduce(0) { $0 + (isEligible(channels[$1], tag.id) ? 1 : 0) }
        }
        chipCounts = (resolvedKey, counts)
        return counts
    }
}
