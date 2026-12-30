import Foundation

/// Reject markers covering most of the item or mistaking the opening for credits. Both Skip and Up
/// Next rely on these bounds.
public enum SegmentPlausibility {
    public static let maximumSpanShare = 0.5

    public static func isOpening(_ kind: MediaSegment.Kind) -> Bool {
        kind == .intro || kind == .recap
    }
}

public struct MediaSegment: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case intro
        case credits
        case recap
        case preview
        case commercial
        case unknown

        public static let skippable: [Kind] = [.intro, .credits, .recap, .preview, .commercial]

        public var isSkippable: Bool { self != .unknown }

        public var settingsTitle: LocalizedStringResource {
            switch self {
            case .intro:
                return LocalizedStringResource(
                    "skipMarkers.kind.intro", defaultValue: "Intros",
                    comment: "Settings > Playback > Skip intros, credits & more: row for opening titles."
                )
            case .credits:
                return LocalizedStringResource(
                    "skipMarkers.kind.credits", defaultValue: "Credits",
                    comment: "Settings > Playback > Skip intros, credits & more: row for closing credits."
                )
            case .recap:
                return LocalizedStringResource(
                    "skipMarkers.kind.recap", defaultValue: "Recaps",
                    comment: "Settings > Playback > Skip intros, credits & more: row for 'previously on' recaps."
                )
            case .preview:
                return LocalizedStringResource(
                    "skipMarkers.kind.preview", defaultValue: "Previews",
                    comment: "Settings > Playback > Skip intros, credits & more: row for 'next time on' previews."
                )
            case .commercial:
                return LocalizedStringResource(
                    "skipMarkers.kind.commercial", defaultValue: "Commercials",
                    comment: "Settings > Playback > Skip intros, credits & more: row for ad breaks in TV recordings."
                )
            case .unknown:
                return LocalizedStringResource(
                    "skipMarkers.kind.unknown", defaultValue: "Other",
                    comment: "Settings > Playback > Skip intros, credits & more: unrecognised marker kind (not normally shown)."
                )
            }
        }

        public var settingsHint: LocalizedStringResource? {
            switch self {
            case .recap:
                return LocalizedStringResource(
                    "skipMarkers.kind.recap.hint", defaultValue: "“Previously on…”",
                    comment: "Explains the Recaps row in skip settings: the recap at the start of an episode."
                )
            case .preview:
                return LocalizedStringResource(
                    "skipMarkers.kind.preview.hint", defaultValue: "“Next time on…”",
                    comment: "Explains the Previews row in skip settings: the preview of the next episode."
                )
            case .commercial:
                return LocalizedStringResource(
                    "skipMarkers.kind.commercial.hint", defaultValue: "Ad breaks in TV recordings",
                    comment: "Explains the Commercials row in skip settings."
                )
            case .intro, .credits, .unknown:
                return nil
            }
        }

        public var skipActionLabel: LocalizedStringResource {
            switch self {
            case .intro: return "Skip Intro"
            case .credits: return "Skip Credits"
            case .recap: return "Skip Recap"
            case .preview: return "Skip Preview"
            case .commercial: return "Skip Commercial"
            case .unknown: return "Skip"
            }
        }

        public var autoSkippedLabel: LocalizedStringResource {
            switch self {
            case .intro: return "Intro Skipped"
            case .credits: return "Credits Skipped"
            case .recap: return "Recap Skipped"
            case .preview: return "Preview Skipped"
            case .commercial: return "Commercial Skipped"
            case .unknown: return "Skipped"
            }
        }
    }

    public var id: String
    public var kind: Kind
    /// Segment bounds are seconds from the start, inclusive at start and exclusive at end.
    /// Convert Plex milliseconds and Jellyfin 100-nanosecond ticks first.
    public var start: TimeInterval
    /// Skip seeks to this boundary, not to the earlier point where the button disappears.
    public var end: TimeInterval
    public var followingSceneStart: TimeInterval?

    public init(id: String = UUID().uuidString, kind: Kind, start: TimeInterval, end: TimeInterval) {
        self.id = id
        self.kind = kind
        self.start = start
        self.end = end
    }

    public var isSkippable: Bool { kind.isSkippable }

    public func contains(_ position: TimeInterval) -> Bool {
        position >= start - Self.margin && position < end - Self.margin
    }

    static let margin: TimeInterval = 0.25

    /// A seek within this many seconds of the start still offers manual Skip. Treat a deeper
    /// seek as an intentional jump into the segment.
    public static let seekGraceWindow: TimeInterval = 5

    public var window: TimeInterval { max(0, end - start) }

    public func remaining(at position: TimeInterval) -> TimeInterval {
        max(0, (end - Self.margin) - position)
    }

    public func remainingFraction(at position: TimeInterval) -> Double {
        guard window > 0 else { return 0 }
        return min(1, max(0, remaining(at: position) / window))
    }
}

public extension Array where Element == MediaSegment {
    func normalizedSkipMarkers(
        duration: TimeInterval? = nil,
        protecting postCredits: MediaSegment? = nil
    ) -> [MediaSegment] {
        let duration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let protected = postCredits.flatMap { segment -> MediaSegment? in
            guard segment.start.isFinite, segment.end.isFinite,
                  segment.start > 0, segment.end > segment.start else { return nil }
            return segment
        }
        // An opening pinned to the final frame is malformed and must not suppress every
        // subsequent marker.
        let openingEnd = self
            .filter { SegmentPlausibility.isOpening($0.kind) }
            .filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
            .filter { segment in
                guard let duration else { return true }
                return segment.end < duration - 0.5
            }
            .map(\.end)
            .max()
        var result: [MediaSegment] = []
        for var segment in self {
            guard segment.isSkippable, segment.start.isFinite, segment.end.isFinite,
                  segment.start >= 0, segment.end > segment.start else { continue }
            if let duration { segment.end = Swift.min(segment.end, duration) }
            guard segment.end > segment.start else { continue }
            if let duration, duration > 0 {
                guard segment.end - segment.start <= duration * SegmentPlausibility.maximumSpanShare else {
                    continue
                }
                if SegmentPlausibility.isOpening(segment.kind) {
                    guard segment.end < duration - 0.5 else { continue }
                } else if let openingEnd, segment.start <= openingEnd {
                    continue
                }
            }
            if segment.kind == .credits, let protected,
               protected.start < segment.end, protected.end > segment.start {
                if segment.start < protected.start {
                    var before = segment
                    before.end = protected.start
                    before.followingSceneStart = protected.start
                    result.append(before)
                }
                if protected.end < segment.end {
                    var after = segment
                    after.id += "-after-post-credits"
                    after.start = protected.end
                    result.append(after)
                }
            } else {
                if segment.kind == .credits, let protected, protected.start >= segment.end {
                    segment.followingSceneStart = protected.start
                }
                result.append(segment)
            }
        }
        let sorted = result.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.end != $1.end { return $0.end < $1.end }
            if $0.kind != $1.kind { return $0.kind.rawValue < $1.kind.rawValue }
            return $0.id < $1.id
        }
        // Chapter boundaries can split an intro. Merge touching pieces of the same kind,
        // but never skip a scene between credits.
        return sorted.reduce(into: []) { merged, segment in
            if let index = merged.indices.last, merged[index].kind == segment.kind {
                if merged[index].start == segment.start, merged[index].end == segment.end {
                    merged[index].followingSceneStart = merged[index].followingSceneStart ?? segment.followingSceneStart
                    return
                }
                if merged[index].followingSceneStart == nil, abs(segment.start - merged[index].end) <= 0.25 {
                    merged[index].end = Swift.max(merged[index].end, segment.end)
                    merged[index].followingSceneStart = segment.followingSceneStart
                    return
                }
            }
            merged.append(segment)
        }
    }

    func filling(from fallback: [MediaSegment]) -> [MediaSegment] {
        let present = Set(map(\.kind))
        return self + fallback.filter { !present.contains($0.kind) }
    }

    var coversIntroAndCredits: Bool {
        contains { $0.kind == .intro } && contains { $0.kind == .credits }
    }

    func activeSkippable(at position: TimeInterval) -> MediaSegment? {
        self.filter { $0.isSkippable && $0.contains(position) }
            .min { $0.start < $1.start }
    }
}
