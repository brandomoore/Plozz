import CoreModels
import Foundation
import os

public struct LiveTVLiveTagMembers: Equatable, Sendable {
    public var favouriteIDs: Set<String>
    public var recentIDs: Set<String>

    public init(favouriteIDs: Set<String> = [], recentIDs: Set<String> = []) {
        self.favouriteIDs = favouriteIDs
        self.recentIDs = recentIDs
    }

    func contains(_ channelID: String, tag: String) -> Bool {
        if tag == LiveTVFilterTagCatalog.favouriteChannelsID { return favouriteIDs.contains(channelID) }
        if tag == LiveTVFilterTagCatalog.recentlyWatchedID { return recentIDs.contains(channelID) }
        return false
    }
}

public struct LiveTVChannelTagIndex: Sendable {
    public static let empty = LiveTVChannelTagIndex(channelCount: 0, postings: [:])

    public let channelCount: Int
    let postings: [String: [Int32]]

    public var storedTagIDs: Set<String> { Set(postings.filter { !$0.value.isEmpty }.keys) }

    public func count(ofStoredTag id: String) -> Int { postings[id]?.count ?? 0 }

    public func has(_ id: String, at position: Int) -> Bool {
        guard let list = postings[id], position >= 0, position <= Int(Int32.max) else { return false }
        return Self.contains(list, Int32(position))
    }

    public func positions(
        matching tagIDs: [String], channels: [LiveTVChannel], live: LiveTVLiveTagMembers
    ) -> [Int] {
        guard !tagIDs.isEmpty else { return [] }
        let excluded = tagIDs.compactMap(LiveTVFilterTagCatalog.excludedTagID(for:)).compactMap { postings[$0] }
        let included = tagIDs.filter { LiveTVFilterTagCatalog.excludedTagID(for: $0) == nil }
        var candidates = included.isEmpty
            ? Array(0..<min(channelCount, channels.count))
            : includedPositions(matching: included, channels: channels, live: live)
        if !excluded.isEmpty {
            candidates.removeAll { position in excluded.contains { Self.contains($0, Int32(position)) } }
        }
        return candidates
    }

    private func includedPositions(
        matching tagIDs: [String], channels: [LiveTVChannel], live: LiveTVLiveTagMembers
    ) -> [Int] {
        var storedLists: [[Int32]] = []
        var liveGroups: [[String]] = []
        for group in LiveTVFilterTagCatalog.groups(of: tagIDs) {
            if group.contains(where: LiveTVFilterTagCatalog.liveTagIDs.contains) {
                liveGroups.append(group)
                continue
            }
            let union = group.reduce([Int32]()) { Self.union($0, postings[$1] ?? []) }
            if union.isEmpty { return [] }
            storedLists.append(union)
        }
        var candidates: [Int]
        if storedLists.isEmpty {
            candidates = Array(0..<min(channelCount, channels.count))
        } else {
            storedLists.sort { $0.count < $1.count }
            candidates = storedLists[0].compactMap { position in
                storedLists.dropFirst().allSatisfy { Self.contains($0, position) } ? Int(position) : nil
            }
        }
        guard !liveGroups.isEmpty else { return candidates }
        candidates.removeAll { position in
            guard position < channels.count else { return true }
            return !liveGroups.allSatisfy { group in
                group.contains { id in
                    LiveTVFilterTagCatalog.liveTagIDs.contains(id)
                        ? live.contains(channels[position].id, tag: id) : has(id, at: position)
                }
            }
        }
        return candidates
    }

    public func addingGuideGenres(_ genres: [Int: [String]]) -> LiveTVChannelTagIndex {
        guard !genres.isEmpty else { return self }
        var merged = postings
        var additions: [String: [Int32]] = [:]
        for (position, ids) in genres where position >= 0 && position < channelCount {
            for id in ids { additions[id, default: []].append(Int32(position)) }
        }
        for (id, extra) in additions {
            merged[id] = Self.union(merged[id] ?? [], extra.sorted())
        }
        return LiveTVChannelTagIndex(channelCount: channelCount, postings: merged)
    }

    private static func contains(_ list: [Int32], _ value: Int32) -> Bool {
        var low = 0, high = list.count
        while low < high {
            let middle = (low + high) / 2
            if list[middle] < value { low = middle + 1 } else { high = middle }
        }
        return low < list.count && list[low] == value
    }

    private static func union(_ a: [Int32], _ b: [Int32]) -> [Int32] {
        var result: [Int32] = []
        result.reserveCapacity(a.count + b.count)
        var i = 0, j = 0
        while i < a.count || j < b.count {
            let next: Int32
            if j == b.count || (i < a.count && a[i] < b[j]) { next = a[i]; i += 1 } else if i == a.count || b[j] < a[i] { next = b[j]; j += 1 } else { next = a[i]; i += 1; j += 1 }
            if result.last != next { result.append(next) }
        }
        return result
    }

    init(channelCount: Int, postings: [String: [Int32]]) {
        self.channelCount = channelCount
        self.postings = postings
    }
}

extension LiveTVChannelTagIndex {
    public static func build(
        channels: [LiveTVChannel],
        measuredResolution: (LiveTVChannel) -> LiveChannelResolutionLabel? = { $0.measuredResolution() }
    ) -> LiveTVChannelTagIndex {
        LiveTVChannelTagIndex(
            channelCount: channels.count,
            postings: buildPostings(channels: channels[...], measuredResolution: measuredResolution))
    }

    static func buildInParallel(channels: [LiveTVChannel]) -> LiveTVChannelTagIndex {
        let workers = min(8, ProcessInfo.processInfo.activeProcessorCount, channels.count / 2_048)
        guard workers > 1 else { return build(channels: channels) }
        let chunks = OSAllocatedUnfairLock(initialState: [[String: [Int32]]](repeating: [:], count: workers))
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            let start = channels.count * worker / workers
            let end = channels.count * (worker + 1) / workers
            let postings = buildPostings(channels: channels[start..<end], measuredResolution: { $0.measuredResolution() })
            chunks.withLock { $0[worker] = postings }
        }
        var merged: [String: [Int32]] = [:]
        for chunk in chunks.withLock({ $0 }) {
            for (id, positions) in chunk { merged[id, default: []].append(contentsOf: positions) }
        }
        return LiveTVChannelTagIndex(channelCount: channels.count, postings: merged)
    }

    private static func buildPostings(
        channels: ArraySlice<LiveTVChannel>,
        measuredResolution: (LiveTVChannel) -> LiveChannelResolutionLabel?
    ) -> [String: [Int32]] {
        var tagger = LiveTVChannelTagging()
        var lists = [[Int32]](repeating: [], count: LiveTVChannelTagging.vocabulary.count)
        var slots: [Int] = []
        for position in channels.indices {
            slots.removeAll(keepingCapacity: true)
            tagger.storedSlots(for: channels[position], measured: measuredResolution, into: &slots)
            for slot in slots { lists[slot].append(Int32(position)) }
        }
        var postings: [String: [Int32]] = [:]
        for (slot, list) in lists.enumerated() where !list.isEmpty { postings[LiveTVChannelTagging.vocabulary[slot]] = list }
        return postings
    }

    public static func storedTagIDs(
        of channel: LiveTVChannel, measured: LiveChannelResolutionLabel? = nil
    ) -> [String] {
        var tagger = LiveTVChannelTagging()
        var slots: [Int] = []
        tagger.storedSlots(for: channel, measured: { _ in measured }, into: &slots)
        return slots.map { LiveTVChannelTagging.vocabulary[$0] }.sorted()
    }
}
