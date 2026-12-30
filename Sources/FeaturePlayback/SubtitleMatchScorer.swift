import Foundation
import CoreModels

/// Provider stream IDs and FFmpeg stream indices belong to different namespaces, so equal numbers
/// do not identify the same subtitle.
enum SubtitleMatchScorer {
    static func bestMatch(
        for provider: MediaTrack,
        in engineTracks: [MediaTrack]
    ) -> MediaTrack? {
        let candidates: [MediaTrack]
        if provider.language != nil {
            candidates = engineTracks.filter { LanguageMatch.matches($0.language, provider.language) }
        } else {
            candidates = engineTracks
        }
        guard !candidates.isEmpty else { return nil }
        func score(_ track: MediaTrack) -> Int {
            var s = 0
            if track.isForced == provider.isForced { s += 2 }
            if track.isSDHSubtitle == provider.isSDHSubtitle { s += 1 }
            if track.isBitmapSubtitle == provider.isBitmapSubtitle { s += 1 }
            return s
        }
        guard let best = candidates.max(by: { score($0) < score($1) }) else { return nil }
        let topScore = score(best)
        guard candidates.filter({ score($0) == topScore }).count == 1 else { return nil }
        return best
    }
}
