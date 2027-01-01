#if canImport(AVFoundation)
import Foundation

struct LiveVideoStallEvidence {
    static let requiredPlayedSeconds: TimeInterval = 6
    static let requiredPlayedSecondsJoiningMidStream: TimeInterval = 16

    private var baseline: TimeInterval?

    mutating func reset() { baseline = nil }

    mutating func observe(_ snapshot: LiveChannelEngineSnapshot, hasVideoTrack: Bool) -> Bool {
        guard snapshot.phase == .playing, !snapshot.firstFrameReady, hasVideoTrack,
              snapshot.position.isFinite else {
            baseline = nil
            return false
        }
        guard let start = baseline, snapshot.position >= start else {
            baseline = snapshot.position
            return false
        }
        let required = snapshot.route == .software ? Self.requiredPlayedSecondsJoiningMidStream : Self.requiredPlayedSeconds
        return snapshot.position - start >= required
    }
}
#endif
