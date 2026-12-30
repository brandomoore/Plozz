import Foundation

public enum AudioLanguagePolicy {
    public static func tag(_ raw: String?) -> String? {
        guard let raw = raw?.trimmedNonEmpty else { return nil }
        var parts = raw.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" })
            .prefix { $0.count > 1 }.map(String.init)
        guard let first = parts.first, let base = LanguageMatch.normalized(first) else { return nil }
        parts[0] = base
        if base == "zh", parts.count > 1, ["cmn", "yue"].contains(parts[1]) { parts.removeFirst() }
        return parts.enumerated().map { index, part in
            guard index > 0 else { return part }
            if part.count == 2 { return part.uppercased() }
            if part.count == 4 { return part.capitalized }
            return part
        }.joined(separator: "-")
    }

    public static func trackLanguage(_ track: MediaTrack) -> String? {
        guard let actual = tag(track.language) else { return nil }
        guard actual == "fr" else { return actual }
        let versions = Set(TrackLabeling.versionTags(in: track.sourceTitle ?? "")
            + TrackLabeling.versionTags(in: track.displayTitle))
        if versions == ["VFQ"] { return "fr-CA" }
        if versions == ["VFF"] { return "fr-FR" }
        return actual
    }

    static func rank(_ track: MediaTrack, for preference: String) -> Int? {
        guard let candidate = trackLanguage(track), let wanted = tag(preference) else { return nil }
        let parts = candidate.split(separator: "-"), requested = wanted.split(separator: "-")
        if wanted == "zh", parts.first == "cmn" || parts.first == "yue" { return 1 }
        guard parts.first == requested.first else { return nil }
        guard requested.count > 1 else { return 0 }
        if candidate == wanted || (requested.count == 2 && parts.dropFirst().contains(requested[1])) { return 0 }
        return candidate.contains("-") ? 2 : 1
    }

    public static func matchingTrack(_ preference: String, in tracks: [MediaTrack]) -> MediaTrack? {
        let ranked = tracks.compactMap { track -> (MediaTrack, Int)? in
            rank(track, for: preference).map { (track, $0) }
        }
        return ranked.min { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
            let lhsSpecial = lhs.0.isCommentary || lhs.0.isVisualImpaired
            let rhsSpecial = rhs.0.isCommentary || rhs.0.isVisualImpaired
            if lhsSpecial != rhsSpecial { return !lhsSpecial }
            return lhs.0.isDefault && !rhs.0.isDefault
        }?.0
    }

    public static func regionalTrack(_ languages: [String], in tracks: [MediaTrack]) -> MediaTrack? {
        for language in languages {
            let ranks = Set(tracks.compactMap { rank($0, for: language) })
            guard !ranks.isEmpty else { continue }
            let spoken = tag(language)
            guard ranks.count > 1 || spoken == "cmn" || spoken == "yue"
                    || (spoken == "zh" && ranks == [1]) else { return nil }
            return matchingTrack(language, in: tracks)
        }
        return nil
    }

    public static func counterpart(_ index: Int, in rows: [MediaTrack], other: [MediaTrack]) -> Int? {
        func codec(_ value: String?) -> String? {
            let token = value?.lowercased()
            return token == "dca" ? "dts" : token
        }
        func match(_ row: MediaTrack, in list: [MediaTrack]) -> Int? {
            let compatible = list.indices.filter {
                let candidate = list[$0]
                if let lhs = trackLanguage(row), let rhs = trackLanguage(candidate),
                   lhs.contains("-"), rhs.contains("-"), lhs != rhs { return false }
                if let title = row.sourceTitle, let otherTitle = candidate.sourceTitle,
                   title.caseInsensitiveCompare(otherTitle) != .orderedSame { return false }
                return (row.language == nil || candidate.language == nil || LanguageMatch.matches(row.language, candidate.language))
                    && (row.codec == nil || candidate.codec == nil || codec(row.codec) == codec(candidate.codec))
                    && (row.channels == nil || candidate.channels == nil || row.channels == candidate.channels)
            }
            let names = Set([row.sourceTitle, row.displayTitle].compactMap { $0?.lowercased() }.filter { !$0.isEmpty })
            let named = compatible.filter { i in
                [list[i].sourceTitle, list[i].displayTitle].contains { $0.map { names.contains($0.lowercased()) } == true }
            }
            if named.count == 1 { return named[0] }
            guard compatible.count == 1, let i = compatible.first else { return nil }
            let candidate = list[i]
            guard LanguageMatch.matches(row.language, candidate.language)
                    || (row.codec != nil && candidate.codec != nil)
                    || (row.channels != nil && candidate.channels != nil) else { return nil }
            return i
        }
        guard rows.indices.contains(index), let i = match(rows[index], in: other),
              match(other[i], in: rows) == index else { return nil }
        return i
    }

    public static func preferredAudioLanguages(
        remembered: String?,
        preference: AudioLanguagePreference,
        originalLanguage: String?,
        deviceLanguage: String?
    ) -> [String] {
        if let remembered = remembered?.trimmedNonEmpty {
            return [remembered]
        }
        switch preference {
        case .original:
            if let original = originalLanguage?.trimmedNonEmpty {
                return [original]
            }
            return []
        case .language(let code):
            if let explicit = code.trimmedNonEmpty {
                return [explicit]
            }
            return []
        case .device:
            if let device = deviceLanguage?.trimmedNonEmpty {
                return [device]
            }
            return []
        }
    }

    /// When no language matches, FFmpeg can choose a different stream from the provider’s
    /// default, especially on files without language tags.
    public static func fallbackTrackID(
        preferredLanguages: [String],
        tracks: [MediaTrack]
    ) -> Int? {
        let preferred = preferredLanguages.compactMap(tag)
        guard !preferred.isEmpty, !tracks.isEmpty else { return nil }
        let hasLanguageMatch = tracks.contains { track in
            preferred.contains { rank(track, for: $0) != nil }
        }
        guard !hasLanguageMatch else { return nil }
        return tracks.first(where: \.isDefault)?.id
    }
}

private extension String {
    var trimmedNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
