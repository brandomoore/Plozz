import Foundation

/// Queue-local identities distinguish repeated insertions of even the same playlist entry.
/// Editing the order never asks a transport to seek, resolve or replace the current song.
package struct MusicQueueOrder: Sendable {
    package private(set) var tracks: [MusicTrack]
    package private(set) var occurrences: [Int]
    private var original: [Int]?
    private var nextID: Int

    package var isShuffled: Bool { original != nil }

    package init(_ tracks: [MusicTrack] = [], shuffled: Bool = false) {
        self.tracks = tracks
        occurrences = Array(tracks.indices)
        nextID = tracks.count
        if shuffled {
            original = occurrences
            reshuffle()
        }
    }

    package mutating func insert(_ additions: [MusicTrack], after index: Int, playNext: Bool) {
        guard tracks.indices.contains(index), !additions.isEmpty else { return }
        let ids = nextID..<(nextID + additions.count)
        nextID = ids.upperBound
        if let position = original?.firstIndex(of: occurrences[index]) {
            let destination = playNext ? position + 1 : tracks.count
            original?.insert(contentsOf: ids, at: destination)
        }
        let destination = playNext ? index + 1 : tracks.count
        occurrences.insert(contentsOf: ids, at: destination)
        tracks.insert(contentsOf: additions, at: destination)
    }

    package mutating func moveUpNext(after index: Int, fromOffset: Int, toOffset: Int) -> Bool {
        guard tracks.indices.contains(index) else { return false }
        let start = index + 1
        let offsets = 0..<(tracks.count - start)
        guard offsets.contains(fromOffset), offsets.contains(toOffset), fromOffset != toOffset else { return false }
        let track = tracks.remove(at: start + fromOffset)
        let id = occurrences.remove(at: start + fromOffset)
        tracks.insert(track, at: start + toOffset)
        occurrences.insert(id, at: start + toOffset)
        return true
    }

    package mutating func clearHistory(before index: Int) {
        guard tracks.indices.contains(index), index > 0 else { return }
        remove(0..<index)
    }

    package mutating func clearUpNext(after index: Int) {
        guard tracks.indices.contains(index), index + 1 < tracks.count else { return }
        remove((index + 1)..<tracks.count)
    }

    private mutating func remove(_ range: Range<Int>) {
        if original != nil {
            let removed = Set(occurrences[range])
            original?.removeAll { removed.contains($0) }
        }
        occurrences.removeSubrange(range)
        tracks.removeSubrange(range)
    }

    /// Returns the new index of the exact occurrence the caller is playing.
    package mutating func toggleShuffle(keeping index: Int) -> Int {
        guard tracks.indices.contains(index) else { return index }
        if let original {
            let current = occurrences[index]
            let byID = Dictionary(uniqueKeysWithValues: zip(occurrences, tracks))
            guard let position = original.firstIndex(of: current) else { preconditionFailure("Missing queue occurrence") }
            tracks = original.map { id in
                guard let track = byID[id] else { preconditionFailure("Missing queue track") }
                return track
            }
            occurrences = original
            self.original = nil
            return position
        }
        original = occurrences
        var order = Array(tracks.indices)
        order.remove(at: index)
        order.shuffle()
        order.insert(index, at: 0)
        apply(order)
        return 0
    }

    package mutating func reshuffle(avoiding previous: Int? = nil) {
        guard isShuffled, tracks.count > 1 else { return }
        var order = tracks.indices.shuffled()
        if let previous, tracks.indices.contains(previous) {
            let song = tracks[previous]
            // Avoid a repeated song across passes when possible, even if the
            // queue contains several occurrences of the same provider item.
            if let next = order.firstIndex(where: {
                tracks[$0].id != song.id || tracks[$0].sourceAccountID != song.sourceAccountID
            }) {
                order.swapAt(0, next)
            } else if order[0] == previous {
                order.swapAt(0, 1)
            }
        }
        apply(order)
    }

    private mutating func apply(_ order: [Int]) {
        tracks = order.map { tracks[$0] }
        occurrences = order.map { occurrences[$0] }
    }
}
