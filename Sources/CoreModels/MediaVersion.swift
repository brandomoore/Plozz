import Foundation

public enum MediaFileSizeFormatter {
    public static func string(fromByteCount bytes: Int64?) -> String? {
        string(fromByteCount: bytes, locale: .autoupdatingCurrent)
    }

    static func string(fromByteCount bytes: Int64?, locale: Locale) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        let gigabyte = 1_000_000_000.0
        let megabyte = 1_000_000.0
        let usesGigabytes = Double(bytes) >= gigabyte
        let value = Double(bytes) / (usesGigabytes ? gigabyte : megabyte)
        let formatted = value.formatted(
            .number.precision(.fractionLength(0...1))
                .locale(locale)
        )
        return "\(formatted) \(usesGigabytes ? "GB" : "MB")"
    }
}

public struct MediaVersion: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String?
    /// Keep only the basename with its extension. Never store or display the server's full file
    /// path.
    public var fileName: String?
    public var edition: String?
    public var width: Int?
    public var height: Int?
    public var bitrate: Int?
    package var hasProvisionalBitrate: Bool?
    public var sizeBytes: Int64?
    /// Runtime in seconds for this file, not necessarily the title's default cut.
    public var duration: TimeInterval?
    public var isDefault: Bool

    public var videoCodec: String?
    /// Match the raw HDRRange token, including case.
    public var videoRange: String?
    public var audioCodec: String?
    public var audioChannels: Int?
    public var audioProfile: String?
    public var container: String?
    public var externalLink: ExternalMediaLink?
    public var discMenuAvailability: DiscMenuAvailability?

    public var isExternalSource: Bool {
        container?.lowercased() == "strmlnk"
    }

    /// A combined picker can include another item on the same account. Repoint playback to the
    /// backing item before resolving its file.
    public var sourceItemID: String?
    public var sourceAccountID: String?

    /// Send the provider's original file ID, never the account-qualified picker ID.
    public var providerMediaSourceID: String?

    /// Preserve metadata for versions synthesized from whole items. Flattening loses combined
    /// HDR formats and channel-layout details.
    public var sourceMetadata: MediaSourceMetadata?

    public init(
        id: String,
        name: String? = nil,
        fileName: String? = nil,
        edition: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        bitrate: Int? = nil,
        sizeBytes: Int64? = nil,
        duration: TimeInterval? = nil,
        isDefault: Bool = false,
        videoCodec: String? = nil,
        videoRange: String? = nil,
        audioCodec: String? = nil,
        audioChannels: Int? = nil,
        audioProfile: String? = nil,
        container: String? = nil,
        sourceItemID: String? = nil,
        sourceAccountID: String? = nil,
        providerMediaSourceID: String? = nil,
        sourceMetadata: MediaSourceMetadata? = nil,
        externalLink: ExternalMediaLink? = nil
    ) {
        self.id = id
        self.name = name
        self.fileName = fileName
        self.edition = edition
        self.width = width
        self.height = height
        self.bitrate = bitrate
        self.sizeBytes = sizeBytes
        self.duration = duration
        self.isDefault = isDefault
        self.videoCodec = videoCodec
        self.videoRange = videoRange
        self.audioCodec = audioCodec
        self.audioChannels = audioChannels
        self.audioProfile = audioProfile
        self.container = container
        self.sourceItemID = sourceItemID
        self.sourceAccountID = sourceAccountID
        self.providerMediaSourceID = providerMediaSourceID
        self.sourceMetadata = sourceMetadata
        self.externalLink = externalLink
    }

    public var playbackMediaSourceID: String? {
        if id.hasPrefix("synth:") { return nil }
        return providerMediaSourceID ?? id
    }

    /// Plex media IDs are unique only within a server. Qualify intrinsic and synthetic choices
    /// by their physical owner.
    public func qualified(
        accountID: String,
        itemID: String,
        edition: String? = nil
    ) -> MediaVersion {
        var copy = self
        let account = sourceAccountID ?? accountID
        let item = sourceItemID ?? itemID
        copy.sourceAccountID = account
        copy.sourceItemID = item
        if copy.edition?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            copy.edition = edition
        }
        let owner = [account, item].map { Data($0.utf8).base64EncodedString() }
            .joined(separator: ":")
        if let mediaID = playbackMediaSourceID {
            copy.providerMediaSourceID = mediaID
            copy.id = "media:\(owner):\(Data(mediaID.utf8).base64EncodedString())"
        } else {
            copy.id = "synth:\(owner)"
        }
        return copy
    }

    public static func synthesized(from item: MediaItem) -> MediaVersion {
        let video = item.mediaInfo?.video
        let audio = item.mediaInfo?.audio
        return MediaVersion(
            id: "synth:\(item.id)",
            name: nil,
            fileName: item.mediaInfo?.fileName,
            edition: item.edition,
            width: video?.width,
            height: video?.height,
            bitrate: video?.bitrate ?? item.mediaInfo?.bitrate,
            sizeBytes: item.mediaInfo?.fileSizeBytes,
            duration: item.runtime,
            isDefault: false,
            videoCodec: video?.codec,
            videoRange: video?.videoRangeType ?? video?.videoRange,
            audioCodec: audio?.codec,
            audioChannels: audio?.channels,
            audioProfile: audio?.profile,
            container: item.mediaInfo?.container,
            sourceItemID: item.id,
            sourceAccountID: item.sourceAccountID,
            sourceMetadata: item.mediaInfo
        )
    }

    /// Cropped widescreen files can be 1920×804. Use width as well as height to recognize
    /// 1080p.
    public var resolutionLabel: String? {  // l10n:content — technical resolution label, never translated
        sourceMetadata?.resolutionBadge?.label ?? flattenedSourceMetadata.resolutionBadge?.label
    }

    public var isHDR: Bool {
        (sourceMetadata ?? flattenedSourceMetadata).dynamicRangeBadges.contains {
            $0.style == .hdr || $0.style == .dolby
        }
    }

    public var hdrLabel: String? {  // l10n:content — brand/format name (Dolby Vision, HDR10, HLG), never translated
        let range = (sourceMetadata ?? flattenedSourceMetadata).dynamicRangeBadges
        return range.first { $0.style == .dolby || $0.style == .hdr }?.label
    }

    private var normalizedVideoRange: String {
        (videoRange ?? "").uppercased()
            .replacingOccurrences(of: "+", with: "PLUS")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
    }

    public var audioLabel: String? {  // l10n:content — brand/format name (Atmos, channel layout), never translated
        if let sourceMetadata, let headline = sourceMetadata.audioBadges.first(where: {
            $0.label == "Dolby Atmos" || $0.label == "DTS:X"
        }) ?? sourceMetadata.audioBadges.first {
            return headline.label
        }
        if let profile = audioProfile, profile.lowercased().contains("atmos") { return "Atmos" }
        if let channels = audioChannels, (6...8).contains(channels) {
            return PlaybackDiagnostics.channelDescription(layout: nil, channels: channels)
        }
        if let channels = audioChannels, (2...5).contains(channels) { return "Stereo" }
        return audioCodec.map { $0.uppercased() }
    }

    public var sizeLabel: String? {  // l10n:content — formatted byte count, not copy
        MediaFileSizeFormatter.string(fromByteCount: sizeBytes)
    }

    public var bitrateLabel: String? {  // l10n:content — hand-built bitrate format, not copy (see report re: .formatted)
        guard let bitrate, bitrate > 0 else { return nil }
        let megabits = Double(bitrate) / 1_000_000
        let value = megabits.formatted(.number.precision(.fractionLength(0...1)))
        return "\(value) Mbps"
    }

    public var durationLabel: String? {  // l10n:content — formatted duration, not copy
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        return duration.runtimeBadgeText
    }

    public var editionLabel: String? {  // l10n:content — provider/filename-derived edition (Extended, Director's Cut, …)
        if let edition {
            let trimmed = edition.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return EditionParser.edition(from: MediaSourceDisplayName.name(from: name))
            ?? EditionParser.edition(from: MediaSourceDisplayName.fileName(from: fileName))
    }

    public var sourceQualityLabel: String? {  // l10n:content — parsed source/edition token (Remux, BluRay, WEB-DL, …), brand/format-like, never translated
        EditionParser.sourceQuality(from: MediaSourceDisplayName.name(from: name))
    }

    /// Nil asks the caller for a localized fallback. Returning a generic English label here
    /// would present it as provider content.
    public var displayLabel: String? {  // l10n:content — joined technical facts, or the provider's source name; nil means "no facts known", so the caller supplies the (copy) "Version" fallback itself
        if isExternalSource { return externalLink?.service.name ?? fileName }
        var parts: [String] = []
        if let editionLabel { parts.append(editionLabel) }
        if let resolutionLabel { parts.append(resolutionLabel) }
        if let hdrLabel { parts.append(hdrLabel) }
        if let sourceQualityLabel { parts.append(sourceQualityLabel) }
        if let sizeLabel { parts.append(sizeLabel) }
        if !parts.isEmpty { return parts.joined(separator: " · ") }
        return MediaSourceDisplayName.name(from: name)
    }

    public var menuTitle: String? {  // l10n:content — edition/resolution fact, or the provider's source name; nil means "no facts known", so the caller supplies the (copy) "Version" fallback itself
        if isExternalSource { return displayLabel }
        if let editionLabel { return editionLabel }
        if let resolutionLabel { return resolutionLabel }
        return MediaSourceDisplayName.name(from: name)
    }

    public var menuFacts: [String] {  // l10n:content — list of technical facts, never translated
        var facts: [String] = []
        if menuTitle != resolutionLabel, let resolutionLabel { facts.append(resolutionLabel) }
        if let hdrLabel { facts.append(hdrLabel) }
        if let sourceQualityLabel { facts.append(sourceQualityLabel) }
        if let audioLabel { facts.append(audioLabel) }
        if let bitrateLabel { facts.append(bitrateLabel) }
        if let sizeLabel { facts.append(sizeLabel) }
        if let durationLabel { facts.append(durationLabel) }
        return facts
    }

    public struct PickerPresentation: Equatable, Sendable {
        public let title: String? // l10n:content — provider edition/name and technical facts
        public let supplementalFacts: [String]
        public let releaseName: String? // l10n:content — provider release name or file basename
        public let serverDescription: String?
        public let formatBadges: [MediaBadge]
        public let audioLanguages: [String]
        public let supplementalFactsWithoutBadges: [String]

        public var badges: [MediaBadge] {
            formatBadges + audioLanguages.map { MediaBadge($0, style: .audio) }
        }

        public func prioritizedAudioLanguages(
            preferredLanguage: String?, locale: Locale = .current
        ) -> [String] {
            guard let code = LanguageMatch.normalized(preferredLanguage),
                  let name = TrackLabeling.languageName(forCode: code, in: locale),
                  audioLanguages.contains(name) else { return audioLanguages }
            return [name] + audioLanguages.filter { $0 != name }
        }

        public var titleWithoutBadges: String? {
            guard let title else { return nil }
            let facts = title.components(separatedBy: " · ").filter { !badgeLabels.contains($0) }
            return facts.isEmpty ? nil : facts.joined(separator: " · ")
        }

        public var summaryWithoutBadges: String? {
            let facts = [titleWithoutBadges].compactMap { $0 } + supplementalFactsWithoutBadges
            return facts.isEmpty ? nil : facts.joined(separator: " · ")
        }

        private var badgeLabels: Set<String> {
            Set(badges.flatMap { [$0.label, $0.accessibilityText] })
        }

        public init(_ version: MediaVersion, locale: Locale = .current) {
            serverDescription = version.isExternalSource ? nil : MediaSourceDisplayName.serverDescription(from: version.name)
            if version.isExternalSource {
                title = version.displayLabel
                supplementalFacts = []
                releaseName = version.externalLink == nil ? nil : version.fileName
                formatBadges = []
                audioLanguages = []
                supplementalFactsWithoutBadges = []
                return
            }
            let fileName = MediaSourceDisplayName.fileName(from: version.fileName)
                ?? MediaSourceDisplayName.fileName(from: version.sourceMetadata?.fileName)
            title = version.displayLabel
            let titleFacts = Set((title ?? "").components(separatedBy: " · "))
            let video = version.sourceMetadata?.video
            let codec = PlaybackDiagnostics.friendlyCodecName(video?.codec ?? version.videoCodec)
            var formats = version.technicalBadges
            for fact in version.audioFormatLabel?.components(separatedBy: " + ") ?? [] {
                guard !formats.contains(where: {
                    $0.label == fact || $0.accessibilityText == fact || $0.detail == fact
                }) else { continue }
                if let index = formats.firstIndex(where: { fact.hasPrefix($0.label + " ") }) {
                    formats[index].detail = String(fact.dropFirst(formats[index].label.count + 1))
                } else {
                    let style: MediaBadge.Style = fact.hasPrefix("Dolby ") ? .dolby
                        : fact.hasPrefix("DTS") ? .dts : .audio
                    var badge = MediaBadge(fact, style: style)
                    if let channels = version.audioChannelLabel, fact.hasSuffix(" " + channels) {
                        badge.label = String(fact.dropLast(channels.count + 1))
                        badge.detail = channels
                    }
                    formats.removeAll { $0.style == .audio && fact.hasSuffix(" " + $0.label) }
                    formats.append(badge)
                }
            }
            if let codec, !formats.contains(where: { $0.label == codec }) {
                let audioStart = formats.firstIndex(where: \.isAudio) ?? formats.endIndex
                formats.insert(MediaBadge(codec), at: audioStart)
            }
            let languages = version.audioLanguageNames(in: locale)
            formatBadges = formats
            audioLanguages = languages
            let rangeFacts = version.sourceMetadata?.dynamicRangeBadges.map(\.label) ?? []
            supplementalFacts = (rangeFacts + [
                version.sourceQualityLabel ?? EditionParser.sourceQuality(from: fileName),
                codec,
                PlaybackDiagnostics.colorDescription(bitDepth: video?.bitDepth, transfer: nil, rangeType: nil),
                languages.isEmpty ? nil : languages.joined(separator: ", "),
                version.audioFormatLabel,
                version.bitrateLabel,
                version.durationLabel
            ].compactMap { $0 }).filter { !titleFacts.contains($0) }
            let representedFacts = Set(formats.flatMap {
                [$0.label, $0.accessibilityText] + [$0.detail].compactMap { $0 }
            } + languages)
            supplementalFactsWithoutBadges = supplementalFacts
                .filter { $0 != languages.joined(separator: ", ") }
                .flatMap { $0.components(separatedBy: " + ") }
                .filter { !representedFacts.contains($0) }
            let release = fileName ?? MediaSourceDisplayName.name(from: version.name)
            releaseName = release == title ? nil : release
        }
    }

    public func audioLanguageNames(in locale: Locale = .current) -> [String] {
        let codes = (sourceMetadata?.audioLanguages ?? [])
            + [sourceMetadata?.audio?.language].compactMap { $0 }
        var seen = Set<String>()
        return codes.compactMap { code -> String? in
            guard let language = LanguageMatch.normalized(code.trimmingCharacters(in: .whitespacesAndNewlines)),
                  language != "und", language != "zxx" else { return nil }
            return TrackLabeling.languageName(forCode: language, in: locale)
        }
            .filter { seen.insert($0).inserted }
    }

    public var audioFormatLabel: String? { // l10n:content — audio codec/profile and channel-layout facts
        let audio = sourceMetadata?.audio
        let codec = audio?.codec ?? audioCodec
        let profile = audio?.profile ?? audioProfile
        let format = PlaybackDiagnostics.friendlyAudioName(codec: codec, profile: profile)
        let channels = audioChannelLabel
        if format == "Dolby Atmos" || format == "DTS:X" {
            let name = PlaybackDiagnostics.friendlyCodecName(codec)
            let base = PlaybackDiagnostics.dtsCarrier(name: name, profile: profile) ?? name
            return [base == format ? nil : base, format, channels].compactMap { $0 }.joined(separator: " + ")
        }
        let parts = [format, channels].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private var audioChannelLabel: String? {
        let audio = sourceMetadata?.audio
        let layout = PlaybackDiagnostics.channelDescription(layout: audio?.channelLayout, channels: nil)
        return layout ?? TrackLabeling.audioFormatHint(
            codec: nil, channels: audio?.channels ?? audioChannels, isAtmos: false
        )
    }

    public var qualityScore: Int {
        var score = 0
        score += (height ?? 0)
        if isHDR { score += 4000 }
        if let bitrate { score += bitrate / 1_000_000 }
        if isDefault { score += 1 }
        return score
    }
}

// MARK: - Device compatibility prediction

/// This native-profile estimate is only a sorting hint. Provider remuxing and local decoding can
/// change the outcome, so never show it as a playback verdict.
public enum VersionPlaybackCompatibility: String, Sendable, Equatable {
    case directPlay
    case transcode
    case unknown
}

public extension MediaVersion {
    func compatibility(with capabilities: MediaCapabilities) -> VersionPlaybackCompatibility {
        guard let videoCodec, let codec = DirectPlayVideoCodec(rawValue: videoCodec.lowercased()) else {
            return .unknown
        }
        guard capabilities.allowedDirectPlayVideoCodecs.contains(codec) else { return .transcode }

        if let token = videoRange, let range = HDRRange(rawValue: token) {
            if !capabilities.allowedHDRRanges.contains(range) { return .transcode }
        } else if normalizedVideoRange.hasPrefix("DOVI"),
                  !capabilities.allowedHDRRanges.contains(.dolbyVision) {
            return .transcode
        } else if normalizedVideoRange == "HDR10PLUS",
                  !capabilities.allowedHDRRanges.contains(.hdr10) {
            return .transcode
        }

        if let audioCodec {
            let token = audioCodec.lowercased()
            if let passthrough = PassthroughAudioCodec(rawValue: token),
               !capabilities.allowedPassthroughAudioCodecs.contains(passthrough) {
                return .transcode
            }
        }
        return .directPlay
    }
}

public extension Array where Element == MediaVersion {
    func recommendedSelection(
        for capabilities: MediaCapabilities,
        engine: PlaybackEngineKind = .plozzigen,
        preferProviderOrderOnTie: Bool = false
    ) -> MediaVersion? {
        guard !isEmpty else { return nil }
        let playable = filter { !$0.isExternalSource }
        if playable.count != count {
            return playable.isEmpty ? first : playable.recommendedSelection(
                for: capabilities, engine: engine, preferProviderOrderOnTie: preferProviderOrderOnTie
            )
        }
        let assessed = map { (version: $0, assessment: $0.selectionAssessment(for: capabilities, engine: engine)) }
        func ranksBefore(
            _ lhs: (version: MediaVersion, assessment: VersionSelectionAssessment),
            _ rhs: (version: MediaVersion, assessment: VersionSelectionAssessment)
        ) -> Bool {
            if lhs.assessment.qualityScore != rhs.assessment.qualityScore {
                return lhs.assessment.qualityScore < rhs.assessment.qualityScore
            }
            return !preferProviderOrderOnTie && lhs.version.id > rhs.version.id
        }
        if let best = assessed.filter({ $0.assessment.hasSupportedInput }).max(by: ranksBefore) {
            return best.version
        }
        let defaults = filter(\.isDefault)
        if defaults.count > 1 {
            // Grouped editions can have multiple server defaults. Break selection ties
            // without reordering the provider's inventory.
            return defaults.sortedForPicker().first
        }
        if let serverDefault = defaults.first { return serverDefault }
        return assessed.max(by: ranksBefore)?.version
    }

    func sortedForPicker() -> [MediaVersion] {
        sorted { lhs, rhs in
            if lhs.isExternalSource != rhs.isExternalSource { return !lhs.isExternalSource }
            let lhsSize = lhs.sizeBytes.flatMap { $0 > 0 ? $0 : nil }
            let rhsSize = rhs.sizeBytes.flatMap { $0 > 0 ? $0 : nil }
            if lhsSize != rhsSize {
                if let lhsSize, let rhsSize { return lhsSize > rhsSize }
                return lhsSize != nil
            }
            if lhs.qualityScore != rhs.qualityScore { return lhs.qualityScore > rhs.qualityScore }
            if (lhs.height ?? 0) != (rhs.height ?? 0) { return (lhs.height ?? 0) > (rhs.height ?? 0) }
            let lhsKey = lhs.sourceItemID ?? lhs.id
            let rhsKey = rhs.sourceItemID ?? rhs.id
            if lhsKey != rhsKey { return lhsKey < rhsKey }
            return lhs.id < rhs.id
        }
    }
}
