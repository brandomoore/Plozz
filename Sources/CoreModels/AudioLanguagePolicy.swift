import Foundation

/// Pure, testable resolution of which audio **language(s)** to request when a
/// title loads. The result is an ordered list handed to the engine's initial
/// audio-track resolver (AetherEngine `LoadOptions.preferredAudioLanguages`,
/// which picks the first matching demuxed track with **no reload**). Keeping the
/// decision here — strings in, strings out — means the renderer/engine never
/// learn about profiles, series memory, or content types.
///
/// Precedence (highest first):
/// 1. **Remembered per-series** language (the viewer switched audio on some
///    episode and per-series memory is on).
/// 2. The profile's resolved **`AudioLanguagePreference`** for this content type
///    (design: per-content-type audio). `.original` → the item's original
///    language (e.g. anime → `ja`), `.device` → the viewer's device language
///    (dub-friendly), `.language(code)` → an explicit language.
///
/// An **empty** result means "express no preference" — the engine then plays the
/// container's default track, which is itself the best available proxy for the
/// original-language audio. So `.original` with an *unknown* original language
/// still leans original by deferring to the container default rather than forcing
/// the device language.
public enum AudioLanguagePolicy {
    /// Keep the supplied region or script. ISO aliases differ across providers;
    /// an explicit Cantonese or Mandarin tag is not interchangeable with `zh`.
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

    /// Leave ordinary language ties to the engine's mix/quality policy. Supply
    /// an index only when source metadata distinguishes competing variants.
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

    /// Only join independent inventories when metadata identifies one row in both directions.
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
            // Original language unknown: defer to the container default (≈ original)
            // by expressing no preference, rather than pushing the device language.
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

    /// Explicit provider track to use when language matching is impossible.
    ///
    /// AetherEngine resolves a requested language from container tags and falls
    /// back to FFmpeg's best/default stream when none match. Some real files have
    /// no language tags on any audio stream; The Fast and the Furious had seven
    /// such tracks, so requesting `en` could not distinguish them and FFmpeg
    /// picked track 6 even though Plex marked track 1 as default/original.
    ///
    /// Keep language matching authoritative whenever at least one track matches.
    /// Only when the resolved preference matches nothing do we supply the
    /// provider's default stream id as the deterministic original-language proxy.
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
    /// The trimmed string, or nil when it is empty/whitespace-only.
    var trimmedNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
