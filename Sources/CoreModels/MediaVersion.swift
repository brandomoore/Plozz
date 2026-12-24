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

/// One selectable media source ("version") of a title — e.g. a 4K HDR Atmos
/// remux alongside a 1080p web-dl. Provider-agnostic: Jellyfin maps each
/// `MediaSources` entry onto one of these, Plex each `Media` entry.
///
/// A title with zero or one version shows no picker; two or more surface a
/// "Version" control on the detail hero so the user can choose which source
/// `Play` targets. The `id` is the provider's media-source id, threaded back
/// into `playbackInfo(for:mediaSourceID:)` so playback resolves the chosen file.
///
/// Beyond the label/size the brief requires, this also carries the handful of
/// technical facts (`videoCodec`, `videoRange`, `audioCodec`, `audioChannels`)
/// needed to (a) render a tasteful "4K · Dolby Vision · Atmos" diff per row and
/// (b) provide an engine-aware ordering hint. The actual delivery
/// mode is known only after provider resolution and is shown in Playback
/// Diagnostics, never guessed in the version menu.
public struct MediaVersion: Codable, Hashable, Identifiable, Sendable {
    /// Provider media-source id, or an account/item-qualified combined-picker id.
    /// ``playbackMediaSourceID`` is the id providers accept.
    public var id: String
    /// Raw provider-supplied source name (Jellyfin `MediaSources[].Name`), e.g.
    /// "Movie (2009) Bluray-2160p Atmos". `nil` when the server reports none.
    public var name: String?
    /// Basename of the backing file, including its extension, when the provider
    /// exposes a path. The full server path is never stored or presented.
    public var fileName: String?
    /// The edition / cut of the title when the provider states it *explicitly*
    /// (e.g. Plex's `editionTitle`: "Director's Cut", "Theatrical"). Takes
    /// precedence over anything parsed from `name`. `nil` when the provider
    /// reports no explicit edition, in which case `editionLabel` falls back to
    /// parsing `name`.
    public var edition: String?
    /// Pixel width of the video stream, when known.
    public var width: Int?
    /// Pixel height of the video stream, when known (drives `resolutionLabel`).
    public var height: Int?
    /// Overall declared bitrate in bits/sec, when known.
    public var bitrate: Int?
    /// File size in bytes, when known (drives the human-readable size in the label).
    public var sizeBytes: Int64?
    /// Runtime of this specific file in seconds, when known.
    public var duration: TimeInterval?
    /// The server's default/primary source — used as the selection fallback when
    /// no version has known supported input and as a tie-breaker.
    public var isDefault: Bool

    // Technical facts for the visual diff + device compatibility prediction.

    /// Lowercased video codec token, e.g. `hevc`, `h264`, `av1`.
    public var videoCodec: String?
    /// HDR range token matching `HDRRange.rawValue` (e.g. `HDR10`, `DOVI`, `SDR`).
    public var videoRange: String?
    /// Lowercased audio codec token, e.g. `eac3`, `dts`, `truehd`.
    public var audioCodec: String?
    /// Audio channel count, e.g. `6` (5.1), `8` (7.1).
    public var audioChannels: Int?
    /// Audio profile label, e.g. `Dolby Atmos`, `DTS-HD MA`.
    public var audioProfile: String?
    /// Original container, e.g. `mkv`, `mp4`.
    public var container: String?
    public var externalLink: ExternalMediaLink?
    public var discMenuAvailability: DiscMenuAvailability?

    public var isExternalSource: Bool {
        container?.lowercased() == "strmlnk"
    }

    /// When this version is backed by a **different** provider item than the one
    /// containing it (the same-account-duplicate case: two separate Jellyfin
    /// movie items for the same film), the backing item's id. Playback must
    /// repoint to this id before resolving the stream. Also stamped on intrinsic
    /// versions when building a combined picker; nil only while still unbound.
    public var sourceItemID: String?
    /// The account that owns ``sourceItemID``. Set whenever ``sourceItemID`` is.
    public var sourceAccountID: String?

    /// Original provider file id when `id` is qualified for a combined picker.
    /// Never send the account/item-qualified picker identity to a provider.
    public var providerMediaSourceID: String?

    /// The **real** per-file stream metadata this version was built from, when it
    /// was synthesised from a whole backing item (the same-account-duplicate
    /// case). Carried verbatim so this version's badges and quality are derived
    /// through the rich, authoritative `MediaSourceMetadata` path — the SAME one
    /// a single item's hero uses — rather than re-derived from the lossy
    /// flattened fields above. That flattening loses richer source combinations
    /// and per-channel-layout audio, so without this a
    /// 4K Dolby Vision / HDR10+ / Atmos file regressed to "720p · SDR" in the
    /// hero. `nil` for provider-intrinsic versions, whose flattened fields are
    /// already authoritative.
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

    /// Binds both intrinsic files and synthetic single-file choices to their
    /// physical owner. Numeric Plex media ids are only unique within a server.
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

    /// Synthesises a single ``MediaVersion`` describing `item`'s lone backing
    /// file, used when same-account duplicate items (two distinct provider items
    /// for the same movie) are grouped into one detail page: each duplicate
    /// contributes one synthesised version, the version picker lists them
    /// together, and the carried `sourceItemID`/`sourceAccountID` lets playback
    /// repoint to the chosen backing item.
    ///
    /// The synthesised version carries the backing item's **real**
    /// `MediaSourceMetadata` (`sourceMetadata`) so its badges and quality render
    /// through the authoritative rich path — identical to how the same file's
    /// hero reads when opened directly — rather than a lossy re-derivation. The
    /// flattened `width`/`height`/`videoCodec`/… fields are still populated for
    /// the lightweight `displayLabel`/`compatibility` consumers.
    public static func synthesized(from item: MediaItem) -> MediaVersion {
        let video = item.mediaInfo?.video
        let audio = item.mediaInfo?.audio
        return MediaVersion(
            // Prefix the id so it can never collide with a real Jellyfin
            // `MediaSources[].Id` (a uuid) — if a synthesized id ever leaked
            // through the play path as a `MediaSourceId`, Jellyfin would
            // ignore it; with the prefix that ambiguity is impossible. The
            // playable backing item is carried by `sourceItemID`.
            id: "synth:\(item.id)",
            name: nil,
            fileName: item.mediaInfo?.fileName,
            edition: item.edition,
            width: video?.width,
            height: video?.height,
            bitrate: video?.bitrate,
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

    /// A short resolution label derived from the video height, e.g. `4K`,
    /// `1080p`, `720p`. `nil` when the height is unknown. When real
    /// `sourceMetadata` is present its authoritative classifier wins (it reads
    /// effective lines from width too, so a letterboxed 1920×804 file reads
    /// 1080p rather than 720p).
    public var resolutionLabel: String? {  // l10n:content — technical resolution label, never translated
        sourceMetadata?.resolutionBadge?.label ?? flattenedSourceMetadata.resolutionBadge?.label
    }

    /// Whether this version carries any HDR (non-SDR) video range. Prefers the
    /// authoritative `sourceMetadata` range classification when present.
    public var isHDR: Bool {
        (sourceMetadata ?? flattenedSourceMetadata).dynamicRangeBadges.contains {
            $0.style == .hdr || $0.style == .dolby
        }
    }

    /// A compact HDR badge label, e.g. `Dolby Vision`, `HDR10`, `HDR10+`, `HLG`,
    /// or `nil` for SDR/unknown — used in the version diff row. Prefers the
    /// authoritative `sourceMetadata` classification (so HDR10+ is preserved).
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

    /// A compact audio label for text summaries, e.g. `Dolby Atmos`, `FLAC 7.1`, `5.1`.
    /// Prefers the authoritative `sourceMetadata` audio classification.
    public var audioLabel: String? {  // l10n:content — brand/format name (Atmos, channel layout), never translated
        if let sourceMetadata, let headline = sourceMetadata.audioBadges.first(where: {
            $0.label == "Dolby Atmos" || $0.label == "DTS:X"
        }) ?? sourceMetadata.audioBadges.first {
            // FLAC and PCM say how the track is stored, not what it carries, so keep the layout.
            guard headline.label == "FLAC" || headline.label == "PCM" else { return headline.label }
            let channels = sourceMetadata.audio?.channels ?? audioChannels
            let layout = headline.detail ?? (channels == 2 ? "Stereo" : nil)
            return [headline.label, layout].compactMap { $0 }.joined(separator: " ")
        }
        if let profile = audioProfile, profile.lowercased().contains("atmos") { return "Atmos" }
        switch audioChannels {
        case .some(let c) where c >= 8: return "7.1"
        case 7: return "6.1"
        case .some(let c) where c >= 6: return "5.1"
        case .some(let c) where c >= 2: return "Stereo"
        default:
            return audioCodec.map { $0.uppercased() }
        }
    }

    /// A human-readable file size, e.g. `12.4 GB`, or `nil` when unknown.
    public var sizeLabel: String? {  // l10n:content — formatted byte count, not copy
        MediaFileSizeFormatter.string(fromByteCount: sizeBytes)
    }

    /// A compact overall bitrate, e.g. `80 Mbps`.
    public var bitrateLabel: String? {  // l10n:content — hand-built bitrate format, not copy (see report re: .formatted)
        guard let bitrate, bitrate > 0 else { return nil }
        let megabits = Double(bitrate) / 1_000_000
        let value = megabits.formatted(.number.precision(.fractionLength(0...1)))
        return "\(value) Mbps"
    }

    /// Runtime of this file in the app's compact duration style.
    public var durationLabel: String? {  // l10n:content — formatted duration, not copy
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        return duration.runtimeBadgeText
    }

    /// The edition / cut to surface for this version: the provider's explicit
    /// `edition` when present, otherwise one parsed from the source `name` or filename
    /// (Extended, Theatrical, Director's Cut, …). `nil` when neither names a cut.
    /// This is the signal that distinguishes two otherwise-identical "4K · 12 GB"
    /// files, so the picker leads with it.
    public var editionLabel: String? {  // l10n:content — provider/filename-derived edition (Extended, Director's Cut, …)
        if let edition {
            let trimmed = edition.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return EditionParser.edition(from: MediaSourceDisplayName.name(from: name))
            ?? EditionParser.edition(from: MediaSourceDisplayName.fileName(from: fileName))
    }

    /// The source-quality token parsed from `name` (Remux, BluRay, WEB-DL, …), or
    /// `nil` when the name names no recognised source. Distinguishes a lossless
    /// Remux from a re-encoded WEB-DL that would otherwise read identically.
    public var sourceQualityLabel: String? {  // l10n:content — parsed source/edition token (Remux, BluRay, WEB-DL, …), brand/format-like, never translated
        EditionParser.sourceQuality(from: MediaSourceDisplayName.name(from: name))
    }

    /// The primary user-facing label for a picker row. Leads with the **edition**
    /// (the cut — the thing users actually choose between) when known, then the
    /// derived "4K · HDR · Remux · 12.4 GB" quality facts, so two files of the
    /// same resolution are never indistinguishable. Falls back to the provider's
    /// own source `name`. `nil` only when none of that is known — the caller is
    /// responsible for showing a generic "Version" fallback in that case, kept
    /// out of this `String` deliberately: that word is our own copy, not
    /// content, so it must be a real (translatable) resource at the call site,
    /// never baked in here where it would render as permanent English via
    /// `Text(String)`.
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

    /// First line of a rich version row. The edition/cut is the strongest
    /// differentiator; resolution is the fallback. `nil` has the same meaning
    /// as ``displayLabel``'s: no fact/name is known, so the caller shows its
    /// own "Version" fallback resource instead.
    public var menuTitle: String? {  // l10n:content — edition/resolution fact, or the provider's source name; nil means "no facts known", so the caller supplies the (copy) "Version" fallback itself
        if isExternalSource { return displayLabel }
        if let editionLabel { return editionLabel }
        if let resolutionLabel { return resolutionLabel }
        return MediaSourceDisplayName.name(from: name)
    }

    /// Technical facts that help distinguish files without claiming a playback
    /// outcome. Filename remains a separate tertiary line.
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

    /// Shared detail/player picker content. These are source facts, never a
    /// prediction of decoded output or a direct-play/transcode outcome.
    public struct PickerPresentation: Equatable, Sendable {
        public let title: String? // l10n:content — provider edition/name and technical facts
        public let supplementalFacts: [String]
        public let releaseName: String? // l10n:content — provider release name or file basename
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
            // The DTS core is part of a DTS-HD track, so its name is not a second format.
            let hasDTSHD = formats.contains { $0.label.hasPrefix("DTS-HD") }
            let repeatsCore = { (fact: String) in hasDTSHD && (fact == "DTS" || fact.hasPrefix("DTS ")) }
            for fact in version.audioFormatLabel?.components(separatedBy: " + ") ?? [] {
                guard !repeatsCore(fact), !formats.contains(where: {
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
                .filter { !representedFacts.contains($0) && !repeatsCore($0) }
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

    /// Keeps lossless/spatial format and codec information that compact badges omit.
    public var audioFormatLabel: String? { // l10n:content — audio codec/profile and channel-layout facts
        let audio = sourceMetadata?.audio
        let codec = audio?.codec ?? audioCodec
        let format = PlaybackDiagnostics.friendlyAudioName(codec: codec, profile: audio?.profile ?? audioProfile)
        let channels = audioChannelLabel
        if format == "Dolby Atmos" || format == "DTS:X" {
            let base = PlaybackDiagnostics.friendlyCodecName(codec)
            return [base == format ? nil : base, format, channels].compactMap { $0 }.joined(separator: " + ")
        }
        let parts = [format, channels].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private var audioChannelLabel: String? {
        let audio = sourceMetadata?.audio
        let layout = audio?.channelLayout?.trimmingCharacters(in: .whitespacesAndNewlines)
        return layout?.isEmpty == false ? layout : TrackLabeling.audioFormatHint(
            codec: nil, channels: audio?.channels ?? audioChannels, isAtmos: false
        )
    }

    /// Coarse source quality for display ordering and remembered-shape tiebreaks.
    /// Automatic selection separately accounts for usable HDR and engine input.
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

/// A conservative native-profile heuristic derived only from flattened
/// codec/range/audio facts and a `MediaCapabilities` snapshot.
///
/// This is NOT the resolved playback outcome: it cannot account for container or
/// subtitle constraints, a provider's final playback decision, server remuxing,
/// or Plozzigen's broader on-device decode path. It may be used as an internal
/// ordering hint, but must never be shown as "Direct Play" / "Transcode" in UI.
public enum VersionPlaybackCompatibility: String, Sendable, Equatable {
    /// The known flattened facts fit the native device profile.
    case directPlay
    /// At least one known fact does not fit the native device profile. The provider
    /// or Plozzigen may still play/remux/decode it without a server transcode.
    case transcode
    /// Not enough information to decide (e.g. the provider reported no codec).
    case unknown
}

public extension MediaVersion {
    /// Classifies the version against the native device profile. This is only an
    /// ordering hint; see ``VersionPlaybackCompatibility`` for why it cannot
    /// predict the resolved provider/Plozzigen playback mode.
    func compatibility(with capabilities: MediaCapabilities) -> VersionPlaybackCompatibility {
        // Without a video codec we can't reason about it.
        guard let videoCodec, let codec = DirectPlayVideoCodec(rawValue: videoCodec.lowercased()) else {
            return .unknown
        }
        guard capabilities.allowedDirectPlayVideoCodecs.contains(codec) else { return .transcode }

        // HDR range: an unsupported range (e.g. Dolby Vision Profile-5 on a
        // non-DoVi display) forces a tone-mapped transcode.
        if let token = videoRange, let range = HDRRange(rawValue: token) {
            if !capabilities.allowedHDRRanges.contains(range) { return .transcode }
        } else if normalizedVideoRange.hasPrefix("DOVI"),
                  !capabilities.allowedHDRRanges.contains(.dolbyVision) {
            return .transcode
        } else if normalizedVideoRange == "HDR10PLUS",
                  !capabilities.allowedHDRRanges.contains(.hdr10) {
            return .transcode
        }

        // Audio: lossy AAC/MP3/etc. are always decodable on-device; the codecs
        // that need passthrough (AC-3/E-AC-3 always; DTS only with passthrough)
        // are gated through the capability policy.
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
    /// The highest-scoring known engine input, then the server default or best
    /// remaining estimate. Neither codec support nor this score promises playback
    /// success, real-time software decoding, or a particular output format.
    func recommendedSelection(
        for capabilities: MediaCapabilities,
        engine: PlaybackEngineKind = .plozzigen
    ) -> MediaVersion? {
        guard !isEmpty else { return nil }
        let playable = filter { !$0.isExternalSource }
        if playable.count != count {
            return playable.isEmpty ? first : playable.recommendedSelection(for: capabilities, engine: engine)
        }
        let assessed = map { (version: $0, assessment: $0.selectionAssessment(for: capabilities, engine: engine)) }
        func ranksBefore(
            _ lhs: (version: MediaVersion, assessment: VersionSelectionAssessment),
            _ rhs: (version: MediaVersion, assessment: VersionSelectionAssessment)
        ) -> Bool {
            if lhs.assessment.qualityScore != rhs.assessment.qualityScore {
                return lhs.assessment.qualityScore < rhs.assessment.qualityScore
            }
            return lhs.version.id > rhs.version.id
        }
        if let best = assessed.filter({ $0.assessment.hasSupportedInput }).max(by: ranksBefore) {
            return best.version
        }
        let defaults = filter(\.isDefault)
        if defaults.count > 1 {
            // Grouped editions can each have a server default. Keep the existing size/quality
            // tiebreak for automatic selection without changing the order of the rows.
            return defaults.sortedForPicker().first
        }
        if let serverDefault = defaults.first { return serverDefault }
        return assessed.max(by: ranksBefore)?.version
    }

    /// Stable size/quality order when Plozz combines choices without a single server ranking.
    /// Not the display order for a provider's file inventory.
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
