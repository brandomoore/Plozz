import Foundation

// MARK: - Human-friendly track labels + menu ordering

/// Provider-agnostic, pure (Foundation-only) helpers that turn raw `MediaTrack`
/// facts (language code, codec, forced/default flags, a possibly-generic
/// `displayTitle`) into a clean menu label, and order a list of tracks so the
/// viewer's preferred languages come first.
///
/// Kept in `CoreModels` and AVFoundation/SwiftUI-free so it's unit-testable and
/// usable from both the in-player menu and any provider. The player adds an
/// opportunistic *content-based* language guess (e.g. `NLLanguageRecognizer`
/// over parsed cues) on top, passed in via `detectedLanguage`.
public enum TrackLabeling {

    /// A localized, Title-cased language **name** for an ISO-639 code
    /// (`"en"`/`"eng"` → `"English"`). `nil` for nil/empty/unresolvable codes.
    /// - Parameter locale: the language to name the track IN. Defaults to the
    ///   device's, but the caller should pass the app's effective locale — a
    ///   viewer who set Plozz to Spanish expects "Japonés", not "Japanese".
    ///   `Locale.current` is the SYSTEM language and does not follow an in-app
    ///   override, which is why this is a parameter rather than a lookup.
    public static func languageName(forCode code: String?, in locale: Locale = .current) -> String? {
        guard let normalized = LanguageMatch.normalized(code), !normalized.isEmpty else { return nil }
        guard let name = locale.localizedString(forLanguageCode: normalized),
              !name.isEmpty,
              // Locale echoes the code back for unknown languages; reject that so
              // we fall through to the provider title instead of showing "Qaa".
              name.lowercased() != normalized.lowercased() else { return nil }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    private static let mandarin = LocalizedStringResource(
        "Mandarin", comment: "Spoken Chinese language in playback language and track menus; not a writing system."
    )

    public static func trackLanguageName(forCode code: String?, in locale: Locale) -> String? {
        if AudioLanguagePolicy.tag(code) == "cmn" {
            var name = mandarin
            name.locale = locale
            return String(localized: name) // l10n:content - Track labels join localized names and source metadata in the current menu locale.
        }
        guard let code, let base = LanguageMatch.normalized(code),
              let baseName = languageName(forCode: code, in: locale) else { return nil }
        // Locale extensions (calendar, numbering system, private use) are not
        // track-language distinctions. Keep explicitly supplied language subtags.
        let parts = code.replacingOccurrences(of: "_", with: "-").split(separator: "-")
            .prefix { $0.count > 1 }
        let suffix: [String] = parts.dropFirst().map { String($0) }
        let tag = ([base] + suffix).joined(separator: "-")
        let canonical = Locale.canonicalLanguageIdentifier(from: tag)
        guard let name = locale.localizedString(forIdentifier: tag)
                ?? locale.localizedString(forIdentifier: canonical),
              !name.isEmpty, name.caseInsensitiveCompare(tag) != .orderedSame else { return baseName }
        let display = name.prefix(1).uppercased() + name.dropFirst()
        // Some system locale tables collapse a specific language (cmn) into a
        // macrolanguage (zh). Retain the supplied tag rather than lose that fact.
        if display == baseName,
           tag != base || LanguageMatch.normalized(canonical) != base {
            return "\(display) (\(tag))"
        }
        return display
    }

    /// A short uppercase format hint for an image/subtitle codec token, or `nil`
    /// when nothing useful can be said. Text codecs return `nil` (the language is
    /// the useful fact); image codecs surface their family so a bitmap track
    /// reads as "Spanish (PGS)" rather than a bare "Track 8". Menu collision
    /// resolution can opt into text formats to distinguish SRT from ASS, etc.
    public static func subtitleFormatHint(
        codec: String?, isImageBased: Bool, includesTextFormats: Bool = false
    ) -> String? {
        let token = (codec ?? "").lowercased()
        if token.contains("pgs") { return "PGS" }
        if token.contains("vob") { return "VobSub" }
        if token.contains("dvd") { return "DVD" }
        if token.contains("dvb") { return "DVB" }
        // Unknown image codec: still signal it's a bitmap so the viewer knows
        // why there's no language and that it can't be restyled.
        if isImageBased { return "Image" }
        if includesTextFormats {
            switch token {
            case "srt", "subrip": return "SRT"
            case "ass": return "ASS"
            case "ssa": return "SSA"
            case "webvtt", "vtt": return "WebVTT"
            case "mov_text", "tx3g": return "TX3G"
            case "ttml", "dfxp": return "TTML"
            case "sami", "smi": return "SAMI"
            default: break
            }
        }
        return nil
    }

    /// Whether a provider/demuxer title looks *generic* — i.e. carries no real
    /// information beyond an index/codec ("Track 8", "Subtitle 3 (pgssub)",
    /// "subrip"). Such titles are dropped in favour of a resolved language name
    /// or a clean "Track N".
    public static func isGenericTitle(_ title: String?) -> Bool {  // l10n:content — `title` is a provider/demuxer track title
        guard let raw = title?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return true }
        var token = raw.lowercased()
        // Strip a trailing "(codec)" annotation, e.g. "track 8 (pgssub)".
        if let paren = token.firstIndex(of: "(") {
            token = String(token[..<paren]).trimmingCharacters(in: .whitespaces)
        }
        // Drop leading "track"/"subtitle"/"stream"/"sub"/"audio" + number/codec.
        for prefix in ["track", "subtitle", "stream", "audio", "sub"] where token.hasPrefix(prefix) {
            let rest = token.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty || rest.allSatisfy({ $0.isNumber }) { return true }
        }
        if token.isEmpty || token.allSatisfy({ $0.isNumber }) { return true }
        // A bare codec token on its own carries no language/intent.
        let codecTokens: Set<String> = [
            "subrip", "srt", "ass", "ssa", "webvtt", "vtt", "mov_text", "text", "ttml",
            "subviewer", "sami", "smi", "pgssub", "hdmv_pgs_subtitle", "dvd_subtitle",
            "dvdsub", "vobsub", "dvb_subtitle", "und", "unknown"
        ]
        return codecTokens.contains(token)
    }

    /// Hearing-impaired / SDH heuristic from a provider title (we have no flag).
    public static func isHearingImpaired(_ title: String?) -> Bool {  // l10n:content — `title` is a provider track title
        let token = (title ?? "").lowercased()
        let words = token.split { !$0.isLetter && !$0.isNumber }
        let phrase = words.joined(separator: " ")
        return words.contains("sdh") || words.contains("cc") || words.contains("hoh")
            || phrase.contains("hearing impaired") || phrase.contains("hard of hearing")
    }

    /// A short, human audio **format** hint from codec + channel layout, e.g.
    /// "DTS 7.1", "Dolby TrueHD Atmos", or "AAC Stereo". Lets an
    /// untagged track read as "Track 1 (DTS 7.1)" instead of a bare "Track 1".
    /// Returns `nil` only when neither codec nor channel count is known.
    public static func audioFormatHint(
        codec: String?, channels: Int?, isAtmos: Bool, profile: String? = nil, isDTSX: Bool = false
    ) -> String? {  // l10n:content — composed source-format names, never translated
        let source = audioSourceFormat(codec: codec, profile: profile, isAtmos: isAtmos, isDTSX: isDTSX)
        let codecName = source.name
        if source.objectBased { return codecName }
        let layout = channelLayoutName(channels)
        switch (codecName, layout) {
        case let (codec?, layout?): return "\(codec) \(layout)"
        case let (codec?, nil): return codec
        case let (nil, layout?): return layout
        case (nil, nil): return nil
        }
    }

    private static func audioSourceFormat(
        codec: String?, profile: String?, isAtmos: Bool, isDTSX: Bool
    ) -> (name: String?, objectBased: Bool) { // l10n:content - encoded source-format names, not output capabilities.
        let name = audioCodecName(codec)
        let profile = (profile ?? "").lowercased()
        let words = profile.split { !$0.isLetter && !$0.isNumber }
        if name == "Dolby TrueHD" || name == "Dolby Digital+" || name == nil {
            let atmos = isAtmos || words.contains("atmos")
                || (name == "Dolby Digital+" && words.contains("joc"))
            if atmos { return (name.map { "\($0) Atmos" } ?? "Dolby Atmos", true) }
        }
        if let name, ["DTS", "DTS-HD", "DTS-HD MA"].contains(name) {
            let dtsx = isDTSX || ["dts:x", "dts-x", "dts x", "dtsx"].contains { profile.contains($0) }
            let master = name == "DTS-HD MA" || words.contains("ma") || profile.contains("master audio")
            let highResolution = words.contains("hra") || profile.contains("high resolution")
            let base = master ? "DTS-HD MA" : highResolution ? "DTS-HD HRA"
                : words.contains("hd") ? "DTS-HD" : name
            if dtsx {
                let spatial = words.contains("imax") ? "DTS:X IMAX" : "DTS:X"
                return (base == "DTS" ? spatial : "\(base) + \(spatial)", true)
            }
            return (base, false)
        }
        return (name, false)
    }

    /// Recognizable display name for a libavcodec/container audio codec token.
    private static func audioCodecName(_ codec: String?) -> String? {  // l10n:content — codec brand names ("Dolby Digital", "DTS", ...), never translated
        guard let token = codec?.lowercased(), !token.isEmpty else { return nil }
        switch token {
        case "ac3", "ac-3": return "Dolby Digital"
        case "eac3", "e-ac-3", "ec3", "ec-3": return "Dolby Digital+"
        case "truehd", "mlp": return "Dolby TrueHD"
        case "dts", "dca": return "DTS"
        case "dts-hd", "dtshd": return "DTS-HD"
        case "dca-ma", "dts-hd ma": return "DTS-HD MA"
        case "aac", "aac_latm": return "AAC"
        case "flac": return "FLAC"
        case "alac": return "ALAC"
        case "opus": return "Opus"
        case "vorbis": return "Vorbis"
        case "mp3", "mp2", "mp1": return token.uppercased()
        case "wmav2", "wmapro", "wmav1": return "WMA"
        default:
            if token.hasPrefix("pcm") { return "PCM" }
            return token.uppercased()
        }
    }

    /// Friendly channel-layout label for a channel count (`2` → "Stereo",
    /// `6` → "5.1"). `nil`, `0`, or a count with no named convention (9+
    /// channels — no consumer file has ever actually hit this) yields no label;
    /// callers that need to say something for that rare case use
    /// `TrackLabel.Qualifier.channelCount` instead of hand-abbreviating "N ch"
    /// here, since that would be a hand-built, unlocalized number format.
    private static func channelLayoutName(_ channels: Int?) -> String? {  // l10n:content — technical channel-layout token (e.g. "5.1"), never translated
        guard let channels, channels > 0 else { return nil }
        switch channels {
        case 1: return "Mono"
        case 2: return "Stereo"
        case 3: return "2.1"
        case 4: return "4.0"
        case 5: return "5.0"
        case 6: return "5.1"
        case 7: return "6.1"
        case 8: return "7.1"
        default: return nil
        }
    }

    /// Builds the subtitle menu label for a track. Prefers a resolved language
    /// name (provider language first, else a content-detected guess), then a
    /// meaningful provider title, else "Track N". Retains explicit regional
    /// language details and source-authored version tags alongside Forced, SDH,
    /// image-format hints, and "auto" for content-detected languages.
    ///
    /// Returns a structured ``TrackLabel`` rather than an assembled `String` —
    /// the base can be resolved *content* (a language name or a provider title)
    /// while the qualifiers are our *own words* ("Forced"/"SDH"/"Commentary"/
    /// "auto") or brand/format content ("PGS"). CoreModels can't import SwiftUI,
    /// so the caller (`FeaturePlayback/TrackMenuBuilder`, which can) composes the
    /// final `Text`, choosing `Text(verbatim:)` for content pieces and a real
    /// localized `Text` for the copy pieces — never joining them into one string
    /// first, which would hide the copy from the catalog forever.
    public static func subtitleLabel(
        displayTitle: String,
        sourceTitle: String? = nil,
        language: String?,
        codec: String?,
        isForced: Bool,
        isImageBased: Bool,
        isHearingImpaired: Bool = false,
        isCommentary: Bool = false,
        detectedLanguage: String? = nil,
        trackID: Int,
        locale: Locale = .current
    ) -> TrackLabel {
        let providerName = trackLanguageName(forCode: language, in: locale)
        let detectedName = providerName == nil ? trackLanguageName(forCode: detectedLanguage, in: locale) : nil
        let base: TrackLabel.Base
        if let providerName {
            base = .content(providerName)
        } else if let detectedName {
            base = .content(detectedName)
        } else if !isGenericTitle(displayTitle) {
            base = .content(displayTitle)
        } else {
            base = .trackNumber(trackID)
        }

        var qualifiers = versionQualifiers(in: displayTitle, excluding: base)
        if isForced { qualifiers.append(.forced) }
        // Prefer the reliable container flag; fall back to the title-text heuristic.
        if isHearingImpaired || Self.isHearingImpaired(displayTitle) { qualifiers.append(.hearingImpaired) }
        if isCommentary { qualifiers.append(.commentary) }
        if let hint = subtitleFormatHint(codec: codec, isImageBased: isImageBased) {
            qualifiers.append(.format(hint))
        }
        if providerName == nil, detectedName != nil { qualifiers.append(.autoDetected) }

        // A server may tag a stream just "fr" but name it "French (France) SDH".
        // Use the region as detail, and let the existing localized flag say SDH once.
        if let providerName, let title = sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           let open = title.firstIndex(of: "("), let close = title[open...].firstIndex(of: ")") {
            let languagePrefix = title[..<open].trimmingCharacters(in: .whitespaces)
            let english = Locale(identifier: "en")
            let names = [languageName(forCode: language, in: locale), languageName(forCode: language, in: english)]
            let detail = title[title.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            let tail = title[title.index(after: close)...].trimmingCharacters(in: CharacterSet(charactersIn: " ()")).lowercased()
            if names.compactMap({ $0 }).contains(where: { $0.caseInsensitiveCompare(languagePrefix) == .orderedSame }),
               !detail.isEmpty, !detail.contains("("), !["sdh", "forced", "cc"].contains(detail.lowercased()),
               qualifiers.allSatisfy({ if case .version = $0 { false } else { true } }),
               tail.isEmpty || (tail == "forced" && isForced) || (tail == "sdh" && qualifiers.contains(.hearingImpaired)) {
                let regionalTitle = String(title[...close])
                if providerName == languageName(forCode: language, in: locale) {
                    if languagePrefix.caseInsensitiveCompare(providerName) == .orderedSame {
                        return TrackLabel(base: .content(regionalTitle), qualifiers: qualifiers)
                    }
                    // Preserve an authored descriptor in its original language.
                    return TrackLabel(base: base, qualifiers: [.title(regionalTitle)] + qualifiers)
                }
            }
        }
        return retainingSourceTitle(
            sourceTitle, in: TrackLabel(base: base, qualifiers: qualifiers),
            language: language ?? detectedLanguage, locale: locale
        )
    }

    static func versionTags(in title: String) -> [String] { // l10n:content - provider/container track title.
        let known: Set<String> = ["VFQ", "VFF", "VFI", "VFB", "VQ", "VOF", "VOQ"]
        return title.uppercased().split { !$0.isLetter && !$0.isNumber }
            .map(String.init).reduce(into: []) { versions, word in
                if known.contains(word), !versions.contains(word) { versions.append(word) }
            }
    }

    private static func versionQualifiers(
        in title: String, excluding base: TrackLabel.Base // l10n:content - source-authored track version tags.
    ) -> [TrackLabel.Qualifier] {
        let retained: [String]
        if case .content(let value) = base { retained = versionTags(in: value) } else { retained = [] }
        return versionTags(in: title).filter { !retained.contains($0) }.map(TrackLabel.Qualifier.version)
    }

    /// Retain explicit container-version tags when a server or engine supplies
    /// a less descriptive title. Existing title tags win over conflicting hints.
    public static func trackDisplayTitle(_ title: String, sourceTitles: [String?]) -> String { // l10n:content - source-authored track version tags.
        guard versionTags(in: title).isEmpty else { return title }
        for source in sourceTitles.compactMap({ $0 }) {
            let versions = versionTags(in: source)
            if !versions.isEmpty {
                return ([title] + versions).filter { !$0.isEmpty }.joined(separator: " ")
            }
        }
        return title
    }

    /// Builds the audio menu label. Leads with the resolved **language** (like
    /// Plex's "Japanese (OPUS 5.1)") because provider audio titles are often a
    /// release/encoder tag that omits the language entirely ("[HR] 5.1 Channels
    /// (Doc_Ramen)") — returning such a title wholesale would hide the language.
    /// A provider title that already *names* the language is kept, with missing
    /// format details appended; otherwise the
    /// language leads and is annotated with the audio format ("DTS 7.1") and a
    /// Commentary marker. Falls back to a meaningful title, then "Track N", only
    /// when no language resolves.
    ///
    /// Returns a structured ``TrackLabel`` for the same reason as
    /// `subtitleLabel` — see that method's doc comment.
    public static func audioLabel(
        displayTitle: String,
        sourceTitle: String? = nil,
        language: String?,
        codec: String? = nil,
        profile: String? = nil,
        channels: Int? = nil,
        isAtmos: Bool = false,
        isDTSX: Bool = false,
        isCommentary: Bool = false,
        isVisualImpaired: Bool = false,
        trackID: Int,
        locale: Locale = .current
    ) -> TrackLabel {
        let languageNm = trackLanguageName(forCode: language, in: locale)
        let baseLanguageNm = languageName(forCode: language, in: locale)
        let title = displayTitle.replacingOccurrences(
            of: #"\s*\(default\)\s*$"#, with: "", options: [.regularExpression, .caseInsensitive]
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let source = audioSourceFormat(codec: codec, profile: profile, isAtmos: isAtmos, isDTSX: isDTSX)
        let format = audioFormatHint(
            codec: codec, channels: channels, isAtmos: isAtmos, profile: profile, isDTSX: isDTSX
        )
        // Compare compact container names against the actual stream, not a guess
        // based on the name. Keep unknown additions and contradictory layouts.
        let compactName = sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? title
        let compactTokens = compactName.uppercased().split(whereSeparator: \.isWhitespace)
        let hasBTM = compactTokens.first == "BTM"
        let description = compactTokens.dropFirst(hasBTM ? 1 : 0).joined(separator: " ")
        let ddp = channels.flatMap(channelLayoutName).map { "DDP" + $0 }
        let matchesDDP = audioCodecName(codec) == "Dolby Digital+" && ddp.map {
            description == $0 || (source.objectBased && description == $0 + " ATMOS")
        } == true
        // Some servers concatenate the authored name, language and format with " - ".
        // Only discard that generated display title when every segment is accounted for.
        let knownSegments = [compactName, language, baseLanguageNm, languageName(forCode: language, in: Locale(identifier: "en")),
                             format, "Dolby Digital Plus", "Dolby Digital+", "Default",
                             source.objectBased ? "Dolby Digital Plus + Dolby Atmos" : nil]
            .compactMap { $0?.lowercased() }
        let compactDisplay = matchesDDP && title.components(separatedBy: " - ").allSatisfy {
            knownSegments.contains($0.lowercased())
        }
        let generatedFormatTitle = isAudioFormatTitle(
            title, languageName: baseLanguageNm, codec: codec, channels: channels, format: format,
            profile: source.name != audioCodecName(codec) ? profile : nil
        )

        let base: TrackLabel.Base
        var formatIsBase = false
        if let languageNm,
           !generatedFormatTitle, !compactDisplay, !isGenericTitle(title),
           let range = title.range(of: baseLanguageNm ?? languageNm, options: .caseInsensitive) {
            if title.range(of: languageNm, options: .caseInsensitive) == nil {
                var detailedTitle = title
                detailedTitle.replaceSubrange(range, with: languageNm)
                base = .content(detailedTitle)
            } else {
                base = .content(title)
            }
        } else if let languageNm {
            base = .content(languageNm)
        } else if generatedFormatTitle || compactDisplay, let format {
            base = .content(format)
            formatIsBase = true
        } else if !isGenericTitle(title) {
            base = .content(title)
        } else {
            base = .trackNumber(trackID)
        }

        var qualifiers = versionQualifiers(in: title, excluding: base)
        let baseTitle: String
        if case .content(let value) = base { baseTitle = value } else { baseTitle = "" }
        if let format, !formatIsBase,
           !audioTitleContainsFormat(baseTitle, codec: codec, channels: channels, source: source) {
            qualifiers.append(.format(format))
        }
        // `audioFormatHint`/`channelLayoutName` say nothing for a channel count
        // with no named convention (9+ channels — vanishingly rare, no known
        // file has ever hit this) rather than hand-abbreviating "N ch", which
        // would be an unlocalized number format. Surface it as its own
        // count-bearing qualifier instead, resolved into a real resource by the
        // caller, so the fact isn't silently dropped for the rare file that does.
        if !source.objectBased, channelLayoutName(channels) == nil, let channels, channels > 0 {
            qualifiers.append(.channelCount(channels))
        }
        if isCommentary, !baseTitle.localizedCaseInsensitiveContains("commentary") {
            qualifiers.append(.commentary)
        }
        if isVisualImpaired, !baseTitle.localizedCaseInsensitiveContains("audio description") {
            qualifiers.append(.audioDescription)
        }

        return retainingSourceTitle(
            matchesDDP ? nil : sourceTitle, in: TrackLabel(base: base, qualifiers: qualifiers),
            language: language, locale: locale
        )
    }

    fileprivate static func meaningfulSourceTitle(_ sourceTitle: String?) -> String? { // l10n:content - container title.
        guard let title = sourceTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        if !isGenericTitle(title) { return title }
        // The generic display-title detector strips parentheses as codec hints.
        // An explicitly authored name may instead put its distinction there.
        if let start = title.firstIndex(of: "(") {
            let detail = String(title[title.index(after: start)...])
                .trimmingCharacters(in: CharacterSet(charactersIn: "()").union(.whitespacesAndNewlines))
            if !isGenericTitle(detail) { return title }
        }
        return nil
    }

    /// Generated language and format labels are weaker mix identifiers than an authored dub name.
    static func isDistinctiveAudioTitle(
        _ title: String, language: String?, codec: String?, channels: Int?, // l10n:content - provider or container track title.
        profile: String? = nil, isAtmos: Bool = false, isDTSX: Bool = false
    ) -> Bool {
        let name = languageName(forCode: language, in: Locale(identifier: "en"))
        let format = audioFormatHint(codec: codec, channels: channels, isAtmos: isAtmos, profile: profile, isDTSX: isDTSX)
        return ![name, language, channelLayoutName(channels), "Commentary", "Audio Description", "Default"]
            .contains { $0?.caseInsensitiveCompare(title) == .orderedSame }
            && !isAudioFormatTitle(title, languageName: name, codec: codec, channels: channels, format: format, profile: profile)
    }

    private static func retainingSourceTitle(
        _ sourceTitle: String?, in label: TrackLabel, language: String?, locale: Locale
    ) -> TrackLabel { // l10n:content - original container track names, never translated.
        guard let title = meaningfulSourceTitle(sourceTitle) else { return label }
        guard case .content(let base) = label.base else {
            return TrackLabel(base: .content(title), qualifiers: label.qualifiers)
        }
        func words(_ value: String) -> [String] {
            value.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        // Language/version/format-only names are already represented. Compare
        // English server labels as well as the app locale without translating names.
        var represented = [
            base, language ?? "",
            languageName(forCode: language, in: locale) ?? "",
            languageName(forCode: language, in: Locale(identifier: "en")) ?? "",
            trackLanguageName(forCode: language, in: Locale(identifier: "en")) ?? ""
        ]
        represented += versionTags(in: base)
        for qualifier in label.qualifiers {
            switch qualifier {
            case .format(let value), .title(let value):
                represented.append(value)
            case .version(let value):
                represented.append(value)
            case .forced: represented.append("Forced")
            case .hearingImpaired: represented += ["SDH", "CC", "HOH", "Hearing Impaired"]
            case .commentary: represented.append("Commentary")
            case .audioDescription: represented += ["Audio Description", "AD"]
            case .autoDetected, .channelCount: break
            }
        }
        let titleWords = words(title)
        var remainder = titleWords.joined(separator: " ")
        if !remainder.isEmpty, (" " + words(base).joined(separator: " ") + " ").contains(" " + remainder + " ") {
            return label
        }
        let phrases = Set(represented.map { words($0).joined(separator: " ") }).sorted { $0.count > $1.count }
        for phrase in phrases where !phrase.isEmpty {
            let pattern = #"(?<!\S)"# + NSRegularExpression.escapedPattern(for: phrase) + #"(?!\S)"#
            remainder = remainder.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        guard titleWords.isEmpty || !remainder.trimmingCharacters(in: .whitespaces).isEmpty else { return label }
        return TrackLabel(base: label.base, qualifiers: [.title(title)] + label.qualifiers)
    }

    private static func audioTitleContainsFormat(
        _ title: String, codec: String?, channels: Int?, // l10n:content - provider track title and format facts.
        source: (name: String?, objectBased: Bool)
    ) -> Bool {
        func contains(_ token: String) -> Bool {
            guard !token.isEmpty else { return false }
            let pattern = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: token)
                + #"(?![\p{L}\p{N}])"#
            let normalizedTitle = title.replacingOccurrences(
                of: " + Dolby Atmos", with: " Atmos", options: .caseInsensitive
            )
            return normalizedTitle.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        if source.objectBased { return source.name.map(contains) ?? false }
        if let name = source.name, name != audioCodecName(codec), !contains(name) { return false }
        let codecs = [codec, audioCodecName(codec)].compactMap { $0 }.filter { !$0.isEmpty }
        var layouts = [channelLayoutName(channels)].compactMap { $0 }
        if channels == 1 { layouts.append("1.0") }
        if channels == 2 { layouts.append("2.0") }
        return (codecs.isEmpty || codecs.contains(where: contains))
            && (layouts.isEmpty || layouts.contains(where: contains))
    }

    /// Match only titles completely described by known format facts; never
    /// erase commentary, edition, or custom names because they contain a codec.
    private static func isAudioFormatTitle(
        _ title: String, languageName: String?, codec: String?, channels: Int?, format: String?, // l10n:content - provider track title and format facts.
        profile: String?
    ) -> Bool {
        guard let format else { return false }
        func normalized(_ text: String) -> String {
            text.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "+" }
        }
        var candidates = [format]
        if let profile, !profile.isEmpty { candidates.append(profile) }
        if let codec, !codec.isEmpty {
            let names = [codec, audioCodecName(codec)].compactMap { $0 }
            var layouts = [""]
            if let layout = channelLayoutName(channels) { layouts.append(layout) }
            if channels == 1 { layouts.append("1.0") }
            if channels == 2 { layouts.append("2.0") }
            candidates += names.flatMap { name in layouts.map { name + " " + $0 } }
            if format.contains("Atmos") { candidates.append("Dolby Atmos") }
        }
        if let languageName { candidates += candidates.map { languageName + " " + $0 } }
        let normalizedTitle = normalized(title)
        return !normalizedTitle.isEmpty && candidates.contains { normalized($0) == normalizedTitle }
    }
}

/// A structured, unformatted track menu label: a base name plus an ordered list
/// of qualifiers meant to be shown in parentheses after it.
///
/// Kept in `CoreModels` (Foundation-only) so `TrackLabeling` can stay
/// unit-testable without SwiftUI, but the label is never assembled into one
/// `String` here — `base`, `.title`, `.format`, and `.version` are resolved *content*
/// (a language name, a provider title, a codec or version token) while the other
/// qualifiers are Plozz's *own words* ("Forced", "SDH", "Commentary", "auto").
/// Joining those into a single `String` up front would permanently hide the
/// copy from the localization catalog. The caller (`TrackMenuBuilder`, in
/// `FeaturePlayback`, which can import SwiftUI) composes the final `Text`,
/// using `Text(verbatim:)` for content and a real localized `Text` for copy.
public struct TrackLabel: Equatable, Sendable {
    /// The lead segment of the label.
    public enum Base: Equatable, Sendable {
        /// A resolved language name, or a provider/demuxer title that already
        /// reads as a complete, meaningful label — content, rendered verbatim.
        case content(String)
        /// No usable language or title; Plozz's own numbered fallback wording,
        /// e.g. "Track 4" — copy, count-bearing (needs plural variations).
        case trackNumber(Int)
    }

    /// A qualifier appended in parentheses after the base, in a fixed,
    /// caller-defined order, joined with ", ".
    public enum Qualifier: Equatable, Sendable {
        /// Original container track name — content.
        case title(String)
        /// "Forced" — copy.
        case forced
        /// "SDH" — copy (Plozz's own wording for a hearing-impaired track; not
        /// a code/token from the file).
        case hearingImpaired
        /// "Commentary" — copy.
        case commentary
        /// "Audio Description" — copy for an explicitly flagged audio track.
        case audioDescription
        /// "auto" — copy, appended when the language came only from on-device
        /// content detection rather than a provider/container tag.
        case autoDetected
        /// A pre-composed brand/format hint — a codec name, a standard
        /// channel-layout token ("Stereo", "5.1", "7.1"), a subtitle image
        /// format ("PGS", "VobSub", "Image"), or "Dolby Atmos" — content, never
        /// translated, rendered verbatim.
        case format(String)
        /// Explicit source-authored audio/subtitle version tag (e.g. VFQ), not a codec
        /// or an inferred regional language.
        case version(String)
        /// Fallback wording for an audio track whose channel count has no named
        /// layout convention (9+ channels; no known file has ever hit this) —
        /// copy, count-bearing (needs plural variations).
        case channelCount(Int)
    }

    public var base: Base
    public var qualifiers: [Qualifier]

    public init(base: Base, qualifiers: [Qualifier] = []) {
        self.base = base
        self.qualifiers = qualifiers
    }
}

// MARK: - Enriching demuxer tracks with provider metadata

public extension MediaTrack {
    /// Flags and explicit track titles both describe accessibility; a missing
    /// server flag must not discard a container's SDH label.
    var isSDHSubtitle: Bool {
        kind == .subtitle && (isHearingImpaired || TrackLabeling.isHearingImpaired(displayTitle))
    }

    /// Returns a copy of this demuxer/engine track enriched with metadata from a
    /// matching provider track (the media server's probe of the *same* file).
    ///
    /// The advanced engine demuxes tracks straight from the container, so an
    /// untagged file yields bare names ("Track 8") and a `nil` language. The
    /// provider (Plex/Jellyfin) frequently probes the same streams with richer
    /// tags. We trust the engine wherever it already has a value and only *fill
    /// gaps* from the provider — never overwriting real engine data — so an
    /// already-labelled track keeps its title, with missing explicit version
    /// tags appended when the languages agree. Callers match the provider track
    /// by stream `id`; when the two id spaces don't line up there is simply no
    /// match (`provider == nil`) and nothing changes.
    func enriched(withProvider provider: MediaTrack?) -> MediaTrack {
        guard let provider else { return self }
        var merged = self
        if merged.language == nil { merged.language = provider.language }
        if merged.codec == nil { merged.codec = provider.codec }
        if merged.profile == nil { merged.profile = provider.profile }
        if merged.channels == nil { merged.channels = provider.channels }
        if !merged.isForced { merged.isForced = provider.isForced }
        if !merged.isAtmos { merged.isAtmos = provider.isAtmos }
        if !merged.isDTSX { merged.isDTSX = provider.isDTSX }
        if !merged.isHearingImpaired { merged.isHearingImpaired = provider.isHearingImpaired }
        if !merged.isCommentary { merged.isCommentary = provider.isCommentary }
        if !merged.isVisualImpaired,
           id == provider.id, kind == .audio, provider.kind == .audio,
           language == nil || provider.language == nil || LanguageMatch.matches(language, provider.language) {
            merged.isVisualImpaired = provider.isVisualImpaired
        }
        if TrackLabeling.meaningfulSourceTitle(merged.sourceTitle) == nil,
           kind == provider.kind,
           id == provider.id,
           language == nil || provider.language == nil || LanguageMatch.matches(language, provider.language) {
            merged.sourceTitle = provider.sourceTitle
        }
        // Only adopt the provider's title to replace a *generic* engine title,
        // and only when the provider's own title actually says something.
        if TrackLabeling.isGenericTitle(merged.displayTitle),
           !TrackLabeling.isGenericTitle(provider.displayTitle) {
            merged.displayTitle = provider.displayTitle
        } else if kind == provider.kind,
                  language == nil || provider.language == nil || LanguageMatch.matches(language, provider.language) {
            merged.displayTitle = TrackLabeling.trackDisplayTitle(
                merged.displayTitle, sourceTitles: [provider.displayTitle]
            )
        }
        return merged
    }
}

// MARK: - Preferred-language menu ordering

public extension Array where Element == MediaTrack {
    /// Returns the tracks reordered so any whose language matches the viewer's
    /// `preferredLanguages` (in priority order) sort to the top, preserving the
    /// original relative order within each rank (stable). Tracks with no
    /// preferred-language match keep their provider order after the preferred
    /// ones. Pass the resolved preferred language first, then fallbacks (e.g. the
    /// device language).
    func sortedByPreferredLanguage(_ preferredLanguages: [String?]) -> [MediaTrack] {
        let prefs = preferredLanguages.compactMap { $0 }
        guard !prefs.isEmpty else { return self }

        func rank(_ track: MediaTrack) -> Int {
            for (index, preference) in prefs.enumerated() {
                if track.kind == .audio {
                    if let rank = AudioLanguagePolicy.rank(track, for: preference) { return index * 3 + rank }
                } else if LanguageMatch.matches(track.language, preference) { return index * 3 }
            }
            return prefs.count * 3
        }

        return enumerated()
            .sorted { lhs, rhs in
                let lr = rank(lhs.element), rr = rank(rhs.element)
                if lr != rr { return lr < rr }
                return lhs.offset < rhs.offset   // stable within a rank
            }
            .map(\.element)
    }
}
