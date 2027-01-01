import Foundation

public enum GenreDisplayFormatter {
    public static func displayName(for genre: String) -> String {  // l10n:content — provider genre passthrough; only normalizes one synonym's casing into a fixed label (see report)
        let trimmed = genre.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = trimmed.lowercased().unicodeScalars
            .filter(CharacterSet.alphanumerics.contains)
            .map(String.init)
            .joined()
        switch key {
        case "sciencefiction", "scifi", "scifiction":
            return "Sci-Fi"
        case "sciencefictionfantasy", "sciencefictionandfantasy",
             "scififantasy", "scifiandfantasy",
             "scifictionfantasy", "scifictionandfantasy":
            return "Sci-Fi & Fantasy"
        default:
            return trimmed
        }
    }

    public static func displayNames(for genres: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = genres.compactMap { genre -> String? in
            let displayName = displayName(for: genre)
            guard !displayName.isEmpty,
                  seen.insert(displayName.lowercased()).inserted else {
                return nil
            }
            return displayName
        }
        let compoundKey = "sci-fi & fantasy"
        if result.contains(where: { $0.lowercased() == compoundKey }) {
            result.removeAll {
                let key = $0.lowercased()
                return key == "sci-fi" || key == "fantasy"
            }
        }
        return result
    }
}

public struct MediaBadge: Hashable, Sendable, Identifiable {
    public enum Style: String, Sendable, Hashable {
        case rating
        case spec
        case prominent
        case hdr
        case sdr
        case dolby
        case dts
        case audio
    }

    public var label: String  // l10n:content — technical spec/brand name (e.g. "4K", "Dolby Vision"), never translated
    public var style: Style
    public var detail: String?  // l10n:content — technical spec (e.g. channel layout), never translated

    public var id: String { "\(style.rawValue):\(label):\(detail ?? "")" }

    public var isAudio: Bool {
        switch style {
        case .audio, .dts: true
        case .dolby: label != "Dolby Vision"
        default: false
        }
    }

    public init(_ label: String, style: Style = .spec, detail: String? = nil) {  // l10n:content — technical spec/brand name, never translated
        self.label = label
        self.style = style
        self.detail = detail
    }

    public static func channelTag(_ label: String, isLanguage: Bool = false) -> MediaBadge {  // l10n:content — provider tag, never translated
        if isLanguage { return MediaBadge(label, style: .audio) }
        return MediaBadge(label, style: channelResolutionTags.contains(label.uppercased()) ? .prominent : .spec)
    }

    private static let channelResolutionTags: Set<String> = [
        "8K", "4K", "UHD", "2160P", "1440P", "FHD", "1080P", "1080I", "HD", "720P", "SD", "576P", "576I", "480P", "480I",
    ]

    public var accessibilityText: String {  // l10n:content — composed from brand/spec labels, never translated
        guard let detail, !detail.isEmpty else { return label }
        return "\(label) \(detail)"
    }

    public var dolbyFormatWord: String {  // l10n:content — brand/format name, never translated
        guard style == .dolby else { return label }
        let prefix = "Dolby "
        if label.hasPrefix(prefix) {
            return String(label.dropFirst(prefix.count))
        }
        return label
    }
}

// MARK: - Technical badges from stream metadata

public extension MediaSourceMetadata {
    var resolutionBadge: MediaBadge? {
        guard let video, let lines = PlaybackDiagnostics.effectiveResolutionLines(
            width: video.width,
            height: video.height
        ) else {
            return declaredResolution.map { MediaBadge($0, style: .prominent) }
        }
        let label: String  // l10n:content — technical spec (resolution tier), never translated
        switch lines {
        case 4320...: label = "8K"
        case 2000...: label = "4K"
        case 1400..<2000: label = "1440p"
        case 1000..<1400: label = "1080p"
        case 700..<1000: label = "720p"
        default: label = "SD"
        }
        return MediaBadge(label, style: .prominent)
    }

    var dynamicRangeBadges: [MediaBadge] {
        guard let video else { return [] }
        func normalized(_ token: String?) -> String {
            (token ?? "").uppercased()
                .replacingOccurrences(of: "+", with: "PLUS")
                .filter { $0.isLetter || $0.isNumber }
        }
        let rangeType = normalized(video.videoRangeType)
        let range = normalized(video.videoRange)
        let transfer = video.colorTransfer?.lowercased()

        if rangeType.hasPrefix("DOVI") || rangeType.hasPrefix("DOLBYVISION")
            || range.hasPrefix("DOVI") || range.hasPrefix("DOLBYVISION")
            || (video.dolbyVisionProfile ?? 0) > 0 {
            var badges = [MediaBadge("Dolby Vision", style: .dolby)]
            let compatibility = rangeType.isEmpty ? range : rangeType
            if compatibility.contains("HDR10PLUS") {
                badges.append(MediaBadge("HDR10+", style: .hdr))
            } else if compatibility.contains("HDR10") {
                badges.append(MediaBadge("HDR10", style: .hdr))
            } else if compatibility.contains("HLG") {
                badges.append(MediaBadge("HLG", style: .hdr))
            }
            return badges
        }
        if rangeType == "HDR10PLUS" || range == "HDR10PLUS"
            || (rangeType == "HDR10" && transfer == "smpte2094-40") {
            return [MediaBadge("HDR10+", style: .hdr)]
        }
        if rangeType.hasPrefix("HDR10") {
            return [MediaBadge("HDR10", style: .hdr)]
        }
        if rangeType == "HLG" || rangeType == "HYPERLOGGAMMA" {
            return [MediaBadge("HLG", style: .hdr)]
        }
        if rangeType == "SDR" { return [MediaBadge("SDR", style: .sdr)] }
        if let hint = SourceDynamicRange.classify(
            videoRangeType: rangeType.isEmpty ? range : rangeType,
            videoRange: video.videoRange,
            colorTransfer: transfer
        ) {
            switch hint {
            case .hdr10Plus: return [MediaBadge("HDR10+", style: .hdr)]
            case .hdr10: break
            case .hlg: return [MediaBadge("HLG", style: .hdr)]
            case .sdr: return [MediaBadge("SDR", style: .sdr)]
            case .dolbyVision: return [MediaBadge("Dolby Vision", style: .dolby)]
            }
            if range == "HDR10" || transfer == "smpte2084" {
                return [MediaBadge("HDR10", style: .hdr)]
            }
        }
        if rangeType.hasPrefix("HDR") || range == "HDR" {
            return [MediaBadge("HDR", style: .hdr)]
        }
        // Plex can omit HDR hints from episode listings even for Dolby Vision files, so a
        // missing range does not imply SDR.
        return []
    }

    var videoCodecBadge: MediaBadge? {
        guard let video,
              let name = PlaybackDiagnostics.friendlyCodecName(video.codec),
              !name.isEmpty,
              name != "Dolby Vision" else {
            return nil
        }
        return MediaBadge(name, style: .spec)
    }

    var audioBadges: [MediaBadge] {
        guard let audio else { return [] }
        return Self.audioBadges(
            codec: audio.codec, profile: audio.profile,
            channels: audio.channels, channelLayout: audio.channelLayout
        )
    }

    static func audioProfile(_ profile: String?, displayTitles: [String?]) -> String? { // l10n:content - normalized audio-format tokens, not translatable prose.
        let hints = displayTitles.compactMap { $0?.lowercased() }.joined(separator: " ")
        var parts = [profile].compactMap { $0 }.filter { !$0.isEmpty }
        let formats: [(String, Bool)] = [
            ("Atmos", hints.contains("atmos")),
            ("JOC", hints.split(whereSeparator: { !$0.isLetter }).contains("joc")),
            ("DTS:X", ["dts:x", "dts-x", "dtsx", "dts x"].contains { hints.contains($0) })
        ]
        for (label, present) in formats where present {
            if !parts.contains(where: { $0.localizedCaseInsensitiveContains(label) }) {
                parts.append(label)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    static func audioBadges(
        codec: String?, profile: String?, channels: Int?, channelLayout: String? = nil
    ) -> [MediaBadge] {
        let profile = (profile ?? "").lowercased()
        let codec = PlaybackDiagnostics.friendlyCodecName(codec)
        let layout = surroundLabel(channelLayout: channelLayout, channels: channels)
        var format: MediaBadge?
        if codec == "Dolby TrueHD" {
            format = MediaBadge("Dolby TrueHD", style: .dolby)
        } else if let carrier = PlaybackDiagnostics.dtsCarrier(name: codec, profile: profile) {
            format = MediaBadge(carrier, style: .dts)
        } else if codec == "Dolby Digital+" {
            format = MediaBadge("Dolby Digital+", style: .dolby)
        } else if codec == "Dolby Digital" {
            format = MediaBadge("Dolby Digital", style: .dolby)
        }
        var result: [MediaBadge] = []
        if var format {
            format.detail = layout
            result.append(format)
        }
        if profile.contains("atmos")
            || (codec == "Dolby Digital+" && profile.split(whereSeparator: { !$0.isLetter }).contains("joc")) {
            result.append(MediaBadge("Dolby Atmos", style: .dolby, detail: format == nil ? layout : nil))
        } else if profile.contains("dts:x") || profile.contains("dtsx") || profile.contains("dts x")
            || profile.contains("dts-x") {
            result.append(MediaBadge("DTS:X", style: .dts, detail: format == nil ? layout : nil))
        }
        if result.isEmpty, let layout { result.append(MediaBadge(layout, style: .audio)) }
        return result
    }

    var technicalBadges: [MediaBadge] {
        Self.orderedTechnicalBadges(
            resolution: resolutionBadge,
            range: dynamicRangeBadges,
            audio: audioBadges
        )
    }

    static func orderedTechnicalBadges(
        resolution: MediaBadge?,
        range: [MediaBadge],
        audio: [MediaBadge]
    ) -> [MediaBadge] {
        var badges: [MediaBadge] = []
        if let resolution { badges.append(resolution) }
        if var vision = range.first, vision.label == "Dolby Vision",
           range.count == 2, range[1].style == .hdr {
            vision.detail = range[1].label
            badges.append(vision)
        } else {
            badges.append(contentsOf: range)
        }
        badges.append(contentsOf: audio)
        return badges
    }
    private static func surroundLabel(channelLayout: String?, channels: Int?) -> String? {
        if let layout = PlaybackDiagnostics.channelDescription(layout: channelLayout, channels: nil) {
            if ["5.1", "6.1", "7.1"].contains(layout) { return layout }
            if layout == "Stereo" || layout == "Mono" || layout.contains(".") { return nil }
        }
        guard let channels, (6...8).contains(channels) else { return nil }
        return PlaybackDiagnostics.channelDescription(layout: nil, channels: channels)
    }
}

// MARK: - Per-version badges

public extension MediaVersion {
    var technicalBadges: [MediaBadge] {
        (sourceMetadata ?? flattenedSourceMetadata).technicalBadges
    }
}

// MARK: - Item-level badges & metadata line

public extension MediaItem {
    var ratingBadge: MediaBadge? {
        guard let officialRating = officialRating?.trimmingCharacters(in: .whitespacesAndNewlines),
              !officialRating.isEmpty else { return nil }
        return MediaBadge(officialRating, style: .rating)
    }

    var technicalBadges: [MediaBadge] {
        switch kind {
        case .movie, .episode, .video:
            return mediaInfo?.technicalBadges ?? []
        default:
            return []
        }
    }

    var upcomingReleaseText: LocalizedStringResource? {
        guard let date = scheduledAirDate else { return nil }
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: Date()),
            to: calendar.startOfDay(for: date)
        ).day ?? 0
        switch days {
        case ..<0: return nil
        case 0:
            if scheduledAirDateHasTime, showsScheduledReleaseTime {
                return "Releases today at \(date, format: .dateTime.hour().minute())"
            }
            return "Releases today"
        case 1:
            if scheduledAirDateHasTime, showsScheduledReleaseTime {
                return "Releases tomorrow at \(date, format: .dateTime.hour().minute())"
            }
            return "Releases tomorrow"
        case 2...6:
            if scheduledAirDateHasTime, showsScheduledReleaseTime {
                return "Releases \(date, format: .dateTime.weekday(.wide)) at \(date, format: .dateTime.hour().minute())"
            }
            return "Releases \(date, format: .dateTime.weekday(.wide))"
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: Date())
            if scheduledAirDateHasTime, showsScheduledReleaseTime {
                if sameYear {
                    return "Releases \(date, format: .dateTime.month(.abbreviated).day().hour().minute())"
                }
                return "Releases \(date, format: .dateTime.month(.abbreviated).day().year().hour().minute())"
            }
            if sameYear {
                return "Releases \(date, format: .dateTime.month(.abbreviated).day())"
            }
            return "Releases \(date, format: .dateTime.month(.abbreviated).day().year())"
        }
    }

    var cardRuntimeText: String? {  // l10n:content — formatted duration, not copy
        guard cardRuntimeEligible, let runtime = resolvedRuntime, runtime > 0 else { return nil }
        if let remaining = remainingRuntimeLabel(for: runtime) {
            return remaining
        }
        return runtime.runtimeBadgeText
    }

    private var resolvedRuntime: TimeInterval? {
        if let runtime, runtime > 0 { return runtime }
        if let versionDuration = selectedVersion?.duration ?? versions.first?.duration,
           versionDuration > 0 {
            return versionDuration
        }
        guard let resume = resumePosition, resume > 0,
              let fraction = playedPercentage, fraction >= 0.01, fraction < 1
        else { return nil }
        return resume / fraction
    }

    var cardRuntimeIsRemaining: Bool {
        guard cardRuntimeEligible, let runtime = resolvedRuntime, runtime > 0 else { return false }
        return remainingRuntimeLabel(for: runtime) != nil
    }

    var hasVisiblePlaybackProgress: Bool {
        switch kind {
        case .movie, .episode, .video:
            let minimum = ContinueWatchingPolicy.minimumResumePosition(duration: runtime)
            if let position = resumePosition, position.isFinite, position > 0 {
                return position >= minimum
            }
            guard let percentage = playedPercentage, percentage.isFinite, percentage > 0 else {
                return false
            }
            guard let runtime, runtime.isFinite, runtime > 0 else { return true }
            return percentage >= minimum / runtime
        default:
            return (resumePosition ?? 0) > 0 || (playedPercentage ?? 0) > 0
        }
    }

    var resumeProgressFraction: Double? { opensExternalSource ? nil : cardProgressFraction }

    var resumeRemainingText: String? {  // l10n:content — formatted duration, not copy
        guard !opensExternalSource else { return nil }
        guard let runtime = resolvedRuntime, runtime > 0 else { return nil }
        return remainingRuntimeLabel(for: runtime)
    }

    func metadataComponents(maxGenres: Int = 3) -> [String] {  // l10n:content — production year + formatted duration + provider genre text, not copy
        var parts: [String] = []
        if let productionYear { parts.append(String(productionYear)) }
        if let runtimeText = runtime?.runtimeBadgeText { parts.append(runtimeText) }
        parts.append(
            contentsOf: GenreDisplayFormatter.displayNames(
                for: Array(genres.prefix(maxGenres))
            )
        )
        return parts
    }

    private var cardRuntimeEligible: Bool {
        switch kind {
        case .movie, .series, .season, .episode:
            return true
        default:
            return false
        }
    }

    /// A watched title can have a valid resume point for a rewatch while its percentage still
    /// describes the previous viewing.
    private var cardProgressFraction: Double? {
        guard hasVisiblePlaybackProgress else { return nil }
        if let runtime, runtime > 0, let resume = resumePosition, resume > 0 {
            let fraction = resume / runtime
            if fraction < 1 { return fraction }
        }
        guard !isPlayed else { return nil }
        if let percentage = playedPercentage, percentage > 0, percentage < 1 {
            return percentage
        }
        return nil
    }

    private func remainingRuntimeLabel(for runtime: TimeInterval) -> String? {  // l10n:content — formatted duration, not copy
        guard let progress = cardProgressFraction, progress > 0, progress < 1 else {
            return nil
        }
        // Computing remaining time from a fraction can round 1,800 seconds just above 30
        // minutes and make the label round up to 31.
        let elapsed: TimeInterval
        if self.runtime == runtime, let resumePosition, resumePosition > 0, resumePosition < runtime {
            elapsed = resumePosition
        } else {
            elapsed = runtime * progress
        }
        let remainingSeconds = runtime - elapsed
        guard remainingSeconds > 0 else { return nil }
        let roundedUpMinutes = max(1, Int(ceil(remainingSeconds / 60)))
        let roundedRemaining = TimeInterval(roundedUpMinutes * 60)
        return roundedRemaining.runtimeBadgeText
    }
}

// MARK: - Representative badges for a collection (series ← episodes)

public extension Sequence where Element == MediaItem {
    var representativeTechnicalBadges: [MediaBadge] {
        MediaSourceMetadata.representativeTechnicalBadges(from: compactMap(\.mediaInfo))
    }
}

public extension MediaSourceMetadata {
    static func representativeTechnicalBadges(from sources: [MediaSourceMetadata]) -> [MediaBadge] {
        guard !sources.isEmpty else { return [] }
        var resolution: MediaBadge?

        if let r = sources
            .compactMap(\.resolutionBadge)
            .max(by: { resolutionRank($0.label) < resolutionRank($1.label) }) {
            resolution = r
        }

        let rangeArrays = sources.map(\.dynamicRangeBadges).filter { !$0.isEmpty }
        var rangeBadges: [MediaBadge] = []
        if let best = rangeArrays.max(by: { topRank(of: $0) < topRank(of: $1) }) {
            rangeBadges = best
        }

        let audio = sources.map(\.audioBadges).max { lhs, rhs in
            let leftFormat = lhs.map { audioFormatRank($0.label) }.max() ?? 0
            let rightFormat = rhs.map { audioFormatRank($0.label) }.max() ?? 0
            if leftFormat != rightFormat { return leftFormat < rightFormat }
            let leftChannels = lhs.map { channelRank($0.detail ?? $0.label) }.max() ?? 0
            let rightChannels = rhs.map { channelRank($0.detail ?? $0.label) }.max() ?? 0
            return leftChannels < rightChannels
        } ?? []
        return orderedTechnicalBadges(
            resolution: resolution,
            range: rangeBadges,
            audio: audio
        )
    }

    private static func topRank(of badges: [MediaBadge]) -> (Int, Int) {
        (badges.map { dynamicRangeRank($0.label) }.max() ?? 0,
         badges.dropFirst().map { dynamicRangeRank($0.label) }.max() ?? 0)
    }

    private static func resolutionRank(_ label: String) -> Int {  // l10n:content — technical spec label, never translated
        switch label {
        case "8K": return 6
        case "4K": return 5
        case "1440p": return 4
        case "1080p": return 3
        case "720p": return 2
        case "SD": return 1
        default: return 0
        }
    }

    private static func dynamicRangeRank(_ label: String) -> Int {  // l10n:content — brand/format name, never translated
        switch label {
        case "Dolby Vision": return 5
        case "HDR10+": return 4
        case "HDR10": return 3
        case "HLG": return 2
        case "HDR": return 1
        default: return 0
        }
    }

    private static func audioFormatRank(_ label: String) -> Int {  // l10n:content — brand/format name, never translated
        switch label {
        case "Dolby Atmos": return 7
        case "DTS:X": return 6
        case "Dolby TrueHD": return 5
        case "DTS-HD", "DTS-HD MA": return 4
        case "Dolby Digital+": return 3
        case "Dolby Digital": return 2
        case "DTS": return 1
        default: return 0
        }
    }

    private static func channelRank(_ label: String) -> Int {  // l10n:content — technical spec label, never translated
        switch label {
        case "7.1": return 3
        case "6.1": return 2
        case "5.1": return 1
        default: return 0
        }
    }

}

public extension TimeInterval {
    var runtimeBadgeText: String? {  // l10n:content — hand-built duration format, not copy (see report re: Duration.formatted)
        guard self > 0 else { return nil }
        let totalMinutes = Int((self / 60).rounded())
        guard totalMinutes > 0 else { return nil }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        switch (hours, minutes) {
        case (0, let m): return "\(m)m"
        case (let h, 0): return "\(h)h"
        case (let h, let m): return "\(h)h \(m)m"
        }
    }
}
