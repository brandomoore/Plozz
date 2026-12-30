import Foundation

/// Provider file IDs differ across episodes, so a saved series choice must match file
/// characteristics rather than IDs.
public struct MediaVersionDescriptor: Codable, Hashable, Sendable {
    public var edition: String?
    public var height: Int?
    public var videoRange: String?
    public var sourceQuality: String?
    public var videoCodec: String?
    public var audioProfile: String?

    public init(
        edition: String? = nil,
        height: Int? = nil,
        videoRange: String? = nil,
        sourceQuality: String? = nil,
        videoCodec: String? = nil,
        audioProfile: String? = nil
    ) {
        self.edition = Self.normalized(edition)
        self.height = height
        self.videoRange = Self.normalized(videoRange)
        self.sourceQuality = Self.normalized(sourceQuality)
        self.videoCodec = Self.normalized(videoCodec)
        self.audioProfile = Self.normalized(audioProfile)
    }

    public init(version: MediaVersion) {
        self.init(
            edition: Self.normalized(version.editionLabel),
            height: version.height,
            videoRange: Self.normalized(version.videoRange),
            sourceQuality: Self.normalized(version.sourceQualityLabel),
            videoCodec: Self.normalized(version.videoCodec),
            audioProfile: Self.normalizedAudioProfile(version)
        )
    }

    public var isEmpty: Bool {
        edition == nil
            && height == nil
            && videoRange == nil
            && sourceQuality == nil
            && videoCodec == nil
            && audioProfile == nil
    }

    public func score(against version: MediaVersion) -> Int {
        evaluation(against: version).score
    }

    public func matchesForAutomaticSelection(_ version: MediaVersion) -> Bool {
        guard !isEmpty else { return false }
        let candidate = Self(version: version)
        return (edition == nil || edition == candidate.edition)
            && (height == nil || height == candidate.height)
            && (videoRange == nil || videoRange == candidate.videoRange)
            && (sourceQuality == nil || sourceQuality == candidate.sourceQuality)
            && (videoCodec == nil || videoCodec == candidate.videoCodec)
            && (audioProfile == nil || audioProfile == candidate.audioProfile)
    }

    fileprivate func evaluation(against version: MediaVersion) -> MatchEvaluation {
        var score = 0
        var technicalScore = 0
        var comparableWeight = 0
        var editionMatched = false
        var editionMismatched = false

        if let edition {
            let candidate = Self.normalized(version.editionLabel)
            if candidate == nil {
            } else if candidate == edition {
                score += 1000
                editionMatched = true
            } else {
                score -= 1000
                editionMismatched = true
            }
        }

        if let height, let candidateHeight = version.height, height > 0, candidateHeight > 0 {
            let ratio = Double(min(candidateHeight, height)) / Double(max(candidateHeight, height))
            let contribution = Int((400.0 * ratio).rounded())
            score += contribution
            technicalScore += contribution
            comparableWeight += 400
        }

        func compare(_ expected: String?, _ candidate: String?, weight: Int) {
            guard let expected, let candidate else { return }
            comparableWeight += weight
            if candidate == expected {
                score += weight
                technicalScore += weight
            } else {
                score -= weight
            }
        }

        compare(videoRange, Self.normalized(version.videoRange), weight: 200)
        compare(sourceQuality, Self.normalized(version.sourceQualityLabel), weight: 120)
        compare(videoCodec, Self.normalized(version.videoCodec), weight: 80)
        let candidateAudio = Self.normalizedAudioProfile(version)
        let legacyBadge = Self.normalized(version.audioProfile) == nil
            && ((audioProfile == "5.1" && candidateAudio == "6.1")
                || (audioProfile == "dts-hd" && candidateAudio == "dts-hd ma"))
        compare(audioProfile, legacyBadge ? audioProfile : candidateAudio, weight: 40)

        return MatchEvaluation(
            score: score,
            technicalScore: technicalScore,
            comparableWeight: comparableWeight,
            editionMatched: editionMatched,
            editionMismatched: editionMismatched
        )
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func normalizedAudioProfile(_ version: MediaVersion) -> String? {
        if let profile = normalized(version.audioProfile) {
            return profile.contains("atmos") ? "atmos" : profile
        }
        return normalized(version.audioLabel)
    }

    fileprivate struct MatchEvaluation {
        let score: Int
        let technicalScore: Int
        let comparableWeight: Int
        let editionMatched: Bool
        let editionMismatched: Bool

        var isAcceptable: Bool {
            if editionMismatched { return false }
            if editionMatched { return true }
            guard comparableWeight > 0 else { return false }
            return technicalScore * 2 >= comparableWeight
        }
    }
}

public extension Collection where Element == MediaVersion {
    func bestMatch(for descriptor: MediaVersionDescriptor) -> MediaVersion? {
        guard !descriptor.isEmpty, !isEmpty else { return nil }
        let scored = compactMap { version -> (version: MediaVersion, score: Int)? in
            let evaluation = descriptor.evaluation(against: version)
            guard evaluation.isAcceptable else { return nil }
            return (version, evaluation.score)
        }
        guard let best = scored.max(by: { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score < rhs.score }
            if lhs.version.qualityScore != rhs.version.qualityScore {
                return lhs.version.qualityScore < rhs.version.qualityScore
            }
            return lhs.version.id > rhs.version.id
        }) else { return nil }
        return best.version
    }
}
