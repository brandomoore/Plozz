import CoreModels
import CryptoKit
import CoreNetworking
import Foundation

enum IPTVMapping {
    private static let episodeExpression = try! NSRegularExpression(
        pattern: #"(?i)^(.+?)[ ._-]+S(\d{1,3})[ ._-]*E(\d{1,4})(?:\b|[ ._-])"#
    )

    static func listEntry(
        _ value: IPTVObject, library: String, categories: [String: String] = [:],
        archiveTimeZone: String? = nil, outputFormats: Set<String> = []
    ) throws -> IPTVRecord {
        let kind: MediaItemKind = library == "series" ? .series : library == "movies" ? .movie : .video
        guard let nativeID = value.text(kind == .series ? "series_id" : "stream_id"),
              nativeID.allSatisfy(\.isNumber) else {
            throw IPTVError.malformed
        }
        let name = value.text("name") ?? nativeID
        let prefix = kind == .series ? "series" : kind == .movie ? "movie" : "live"
        var record = IPTVRecord(
            item: MediaItem(
                id: prefix + ":" + nativeID, title: name, kind: kind,
                tags: Array(Set((value.array("category_ids").compactMap(\.text)
                    + (value.text("category_id").map { [$0] } ?? [])).compactMap { categories[$0] })).sorted(),
                posterURL: artwork(value.text("stream_icon") ?? value.text("cover")),
                libraryID: library,
                librarySortValues: LibrarySortValues(dateAdded: (value.number("added") ?? value.number("last_modified"))
                    .map { Date(timeIntervalSince1970: $0) })
            ),
            streamID: nativeID, container: value.text("container_extension"),
            guideID: value.text("epg_channel_id"), isLive: library == "live"
        )
        if kind != .video {
            record.listingName = name
            let parsed = IPTVTitleParser.parse(name)
            if !parsed.codes.isEmpty || parsed.year != nil || parsed.country != nil {
                record.item.title = parsed.title
                record.item.productionYear = parsed.year
                record.item.edition = parsed.label ?? parsed.country
            }
            if parsed.qualityClaims.contains(where: { $0 == "4K" || $0 == "UHD" }) {
                record.item.mediaInfo = MediaSourceMetadata(
                    container: record.container?.lowercased(), declaredResolution: "4K"
                )
            }
        }
        if record.isLive, nativeID.utf8.count <= 32, nativeID.utf8.allSatisfy({ (48...57).contains($0) }),
           value.integer("tv_archive") == 1, let days = archiveDays(value["tv_archive_duration"]),
           let archiveTimeZone, let availability = LiveTVReplayAvailability(retentionDays: days, xtreamTimeZoneID: archiveTimeZone),
           outputFormats.isEmpty || !outputFormats.isDisjoint(with: ["ts", "m3u8"]) {
            record.replay = .xtream(availability, hls: outputFormats.contains("m3u8") && !outputFormats.contains("ts"))
        }
        if library == "live" {
            if value.integer("is_adult") == 1 { record.item.officialRating = "18+" }
        } else {
            record = enrich(record, with: value)
        }
        record.listingStamp = listingFormat + ["name", "added", "last_modified", "tmdb", "tmdb_id", "container_extension"]
            .map { value.text($0) ?? "" }.joined(separator: "|")
        if kind != .video { stampPresentation(&record) }
        return record
    }

    static func keepingWordPrefix(_ entry: IPTVRecord) -> IPTVRecord {
        guard let name = entry.listingName else { return entry }
        let parsed = IPTVTitleParser.parse(name, wordPrefixIsCode: false)
        var result = entry
        result.item.title = parsed.title
        result.item.edition = parsed.country
        stampPresentation(&result)
        return result
    }

    private static func stampPresentation(_ record: inout IPTVRecord) {
        let item = record.item
        let text = ([item.title, item.edition ?? ""] + item.tags).joined(separator: "\u{1F}")
        record.listingStamp = listingIdentity(record.listingStamp ?? "") + "\u{1E}"
            + digest(item.posterURL?.absoluteString ?? "").prefix(16) + ":" + digest(text).prefix(16)
    }

    static func listingIdentity(_ stamp: String) -> String {
        stamp.lastIndex(of: "\u{1E}").map { String(stamp[..<$0]) } ?? stamp
    }

    static func refreshed(_ stored: IPTVRecord, from entry: IPTVRecord) -> IPTVRecord {
        func poster(_ stamp: String?) -> Substring? {
            stamp.flatMap { text in text.lastIndex(of: "\u{1E}").map { text[$0...].prefix(17) } }
        }
        var result = stored
        result.item.title = entry.item.title
        result.item.edition = entry.item.edition
        result.item.tags = entry.item.tags
        if let previous = poster(stored.listingStamp), previous != poster(entry.listingStamp), let url = entry.item.posterURL {
            result.item.posterURL = url
        }
        result.listingStamp = entry.listingStamp
        return result
    }

    static let listingFormat = "listing-3\u{1F}"

    static func listsChangeDate(_ stamp: String?) -> Bool {
        guard let fields = stamp?.split(separator: "|", omittingEmptySubsequences: false), fields.count >= 6 else { return false }
        let date = fields[fields.count - 4]
        return !date.isEmpty && date != "0"
    }

    static func isLowGradeCopy(_ value: IPTVObject) -> Bool {
        if value.text("container_extension")?.lowercased() == "avi" { return true }
        guard let name = value.text("name"), name.range(of: "cam", options: .caseInsensitive) != nil else { return false }
        return IPTVTitleParser.parse(name).qualityClaims.contains("CAM")
    }

    private static func archiveDays(_ field: IPTVValue?) -> Int? {
        switch field {
        case .text(let text): Int(text)
        case .number(let number): Int(exactly: number)
        default: nil
        }
    }

    static func enrich(_ record: IPTVRecord, with value: IPTVObject) -> IPTVRecord {
        var result = record
        result.item.overview = value.text("plot") ?? value.text("description") ?? record.item.overview
        if value.integer("is_adult") == 1 { result.item.officialRating = "18+" }
        result.item.posterURL = artwork(value.text("movie_image") ?? value.text("cover")) ?? record.item.posterURL
        result.item.backdropURL = value.array("backdrop_path").first?.text.flatMap(artwork)
            ?? artwork(value.text("backdrop_path")) ?? record.item.backdropURL
        if let genres = value.text("genre") {
            result.item.genres = genres.components(separatedBy: CharacterSet(charactersIn: ",/"))
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        if let tmdb = value.text("tmdb_id") ?? value.text("tmdb"), Int(tmdb).map({ $0 > 0 }) == true {
            result.item.providerIDs["tmdb"] = tmdb
        }
        if let imdb = value.text("imdb_id"), imdb.hasPrefix("tt") { result.item.providerIDs["imdb"] = imdb }
        if let duration = value.number("duration_secs"), duration > 0 { result.item.runtime = duration }
        else if let text = value.text("duration") {
            let parts = text.split(separator: ":").compactMap { Double($0) }
            if parts.count == 3 { result.item.runtime = parts[0] * 3_600 + parts[1] * 60 + parts[2] }
        }
        let date = value.text("releasedate") ?? value.text("releaseDate") ?? value.text("release_date")
        result.item.productionYear = date.flatMap { Int($0.prefix(4)) } ?? value.integer("year") ?? record.item.productionYear
        if let cast = value.text("cast") {
            result.item.people = cast.split(separator: ",").prefix(100).map {
                let name = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return MediaPerson(id: "iptv-person:" + digest(name), name: name)
            }
        }
        if [.movie, .episode, .video].contains(record.item.kind),
           var facts = streamFacts(value, container: record.container) {
            if facts.video == nil { facts.declaredResolution = record.item.mediaInfo?.declaredResolution }
            result.item.mediaInfo = facts
        }
        return result
    }

    static func streamFacts(_ value: IPTVObject, container: String?) -> MediaSourceMetadata? {
        var video = value.object("video")
        if isPicture(video) { video = [:] }
        let audio = value.object("audio")
        func positive(_ number: Int?) -> Int? { number.flatMap { $0 > 0 ? $0 : nil } }
        let fileBitrate = positive(value.integer("bitrate")).flatMap { kbps -> Int? in
            let (bits, overflow) = kbps.multipliedReportingOverflow(by: 1_000)
            return overflow ? nil : bits
        }
        guard !video.isEmpty || !audio.isEmpty || fileBitrate != nil else { return nil }
        var facts = MediaSourceMetadata(container: container?.lowercased(), bitrate: fileBitrate)
        if !video.isEmpty {
            let codec = video.text("codec_name")?.lowercased()
            let dolbyVision = video.array("side_data_list").map(\.object).first { $0.integer("dv_profile") != nil }
            facts.video = MediaSourceMetadata.VideoStream(
                codec: codec,
                codecTag: video.text("codec_tag_string").flatMap { tag in
                    tag.count == 4 && tag.allSatisfy { $0.isLetter || $0.isNumber } ? tag.lowercased() : nil
                },
                profile: videoProfile(video.text("profile"), codec: codec),
                isInterlaced: video.text("field_order").flatMap { order in
                    order == "progressive" ? false : ["tt", "bb", "tb", "bt"].contains(order) ? true : nil
                },
                width: positive(video.integer("width")),
                height: positive(video.integer("height")),
                bitDepth: bitDepth(video),
                bitrate: positive(video.integer("bit_rate")) ?? positive(video.object("tags").integer("BPS")) ?? fileBitrate,
                frameRate: frameRate(video.text("avg_frame_rate")) ?? frameRate(video.text("r_frame_rate")),
                videoRangeType: dolbyVision.map { side in
                    switch side.integer("dv_bl_signal_compatibility_id") {
                    case 1, 6: "DOVIWithHDR10"
                    case 2: "DOVIWithSDR"
                    case 4: "DOVIWithHLG"
                    default: "DOVI"
                    }
                },
                colorTransfer: video.text("color_transfer")?.lowercased(),
                dolbyVisionProfile: dolbyVision?.integer("dv_profile")
            )
        }
        if !audio.isEmpty {
            let profile = audio.text("profile").flatMap { $0.allSatisfy(\.isNumber) ? nil : $0 }
            facts.audio = MediaSourceMetadata.AudioStream(
                codec: audio.text("codec_name")?.lowercased(),
                profile: profile,
                channels: positive(audio.integer("channels")),
                channelLayout: audio.text("channel_layout"),
                sampleRate: positive(audio.integer("sample_rate")),
                bitrate: positive(audio.integer("bit_rate")) ?? positive(audio.object("tags").integer("BPS")),
                language: language(audio.object("tags"))
            )
            facts.audioLanguages = facts.audio?.language.map { [$0] }
        }
        return facts
    }

    private static func language(_ tags: IPTVObject) -> String? {
        guard let code = (tags.text("language") ?? tags.text("LANGUAGE"))?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !code.isEmpty, code != "und" else { return nil }
        return code
    }

    static func isPicture(_ stream: IPTVObject) -> Bool {
        if stream.object("disposition").integer("attached_pic") == 1 { return true }
        guard let codec = stream.text("codec_name")?.lowercased() else { return false }
        return ["png", "mjpeg", "jpeg", "bmp", "gif", "webp", "tiff"].contains(codec)
    }

    private static func videoProfile(_ raw: String?, codec: String?) -> String? {
        guard let raw else { return nil }
        guard let id = Int(raw) else { return raw }
        switch (codec, id) {
        case ("hevc", 1): return "Main"
        case ("hevc", 2): return "Main 10"
        case ("hevc", 4): return "Rext"
        case ("h264", 66): return "Baseline"
        case ("h264", 77): return "Main"
        case ("h264", 100): return "High"
        case ("h264", 110): return "High 10"
        default: return nil
        }
    }

    private static func bitDepth(_ video: IPTVObject) -> Int? {
        if let bits = video.integer("bits_per_raw_sample"), bits > 0 { return bits }
        guard let format = video.text("pix_fmt")?.lowercased() else { return nil }
        let trimmed = format.hasSuffix("le") || format.hasSuffix("be") ? String(format.dropLast(2)) : format
        let digits = trimmed.reversed().prefix { $0.isNumber }
        if let bits = Int(String(digits.reversed())), trimmed.dropLast(digits.count).hasSuffix("p"), bits > 8 {
            return bits
        }
        return trimmed.hasSuffix("p") ? 8 : nil
    }

    private static func frameRate(_ text: String?) -> Double? {
        guard let parts = text?.split(separator: "/"), parts.count == 2,
              let numerator = Double(parts[0]), let denominator = Double(parts[1]),
              numerator > 0, denominator > 0 else { return nil }
        return numerator / denominator
    }

    static func season(_ series: IPTVRecord, number: Int) -> IPTVRecord {
        let nativeID = series.streamID ?? series.item.id
        return IPTVRecord(
            item: MediaItem(
                id: "season:\(nativeID):\(number)",
                title: String(localized: "Season \(number)"), // l10n:content - serialized provider metadata title; resolved when writing the catalogue snapshot.
                kind: .season,
                parentTitle: series.item.title, seasonNumber: number, seriesID: series.item.id,
                posterURL: series.item.posterURL, seriesPosterURL: series.item.posterURL,
                libraryID: "series"
            ), parentID: series.item.id
        )
    }

    static func episode(_ value: IPTVObject, series: IPTVRecord, season: IPTVRecord) throws -> IPTVRecord {
        guard let nativeID = value.text("id"), nativeID.allSatisfy(\.isNumber),
              let seriesID = series.streamID else { throw IPTVError.malformed }
        let number = value.integer("episode_num")
        let title = value.text("title").map(IPTVTitleParser.episodeTitle) ?? number.map(String.init) ?? nativeID
        let result = IPTVRecord(
            item: MediaItem(
                id: "episode:\(seriesID):\(nativeID)", title: title, kind: .episode,
                parentTitle: series.item.title, seasonNumber: season.item.seasonNumber, episodeNumber: number,
                seriesID: series.item.id, seasonID: season.item.id,
                seriesPosterURL: series.item.posterURL, backdropURL: series.item.backdropURL,
                fallbackArtworkURL: series.item.backdropURL, libraryID: "series"
            ), parentID: season.item.id, streamID: nativeID, container: value.text("container_extension")
        )
        var record = enrich(result, with: value.object("info"))
        if record.item.mediaInfo?.video == nil, let claim = series.item.mediaInfo?.declaredResolution {
            var info = record.item.mediaInfo ?? MediaSourceMetadata(container: record.container?.lowercased())
            info.declaredResolution = claim
            record.item.mediaInfo = info
        }
        return record
    }

    static func playlistEntry(_ entry: M3UPlaylistParser.CatalogEntry) -> [IPTVRecord] {
        let channel = entry.channel
        guard let url = channel.streamURL else { return [] }
        let attributes = entry.attributes
        let contentType = (attributes["tvg-type"] ?? attributes["type"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let path = url.path.lowercased()
        let episode = episodeIdentity(channel.name, attributes: attributes)
        let explicitlyLive = contentType == "live"
        let isSeries = !explicitlyLive && (
            contentType == "series" || contentType == "episode" || path.contains("/series/") || episode != nil
        )
        let isMovie = !explicitlyLive && (
            contentType == "movie" || contentType == "vod" || path.contains("/movie/") || (entry.duration ?? 0) > 0
        )
        // Keep catalogue IDs tied to tvg-id so adding guide aliases does not change
        // existing channel identities.
        let identityGuideID = attributes["tvg-id"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let identity = entry.hasExplicitName
            ? digest([identityGuideID, channel.name, channel.groups.joined(separator: ";"),
                      url.lastPathComponent].joined(separator: "\u{1F}"))
            : digest(channel.id)
        if isSeries, let episode {
            let seriesID = "series:" + digest(episode.title + "\u{1F}" + channel.groups.joined(separator: ";"))
            let series = IPTVRecord(item: MediaItem(
                id: seriesID, title: episode.title, kind: .series, posterURL: artwork(channel.logoURL?.absoluteString),
                libraryID: "series"
            ))
            let season = season(series, number: episode.season)
            let item = MediaItem(
                id: "episode:" + identity, title: channel.name, kind: .episode,
                parentTitle: episode.title, seasonNumber: episode.season, episodeNumber: episode.number,
                seriesID: seriesID, seasonID: season.item.id, runtime: entry.duration,
                seriesPosterURL: series.item.posterURL, libraryID: "series"
            )
            return [series, season, IPTVRecord(item: item, parentID: season.item.id, streamURL: url,
                                              headers: channel.httpHeaders)]
        }
        let live = !isMovie && !isSeries
        let item = MediaItem(
            id: (live ? "live:" : "movie:") + identity, title: channel.name, kind: live ? .video : .movie,
            tags: channel.groups, runtime: entry.duration, posterURL: artwork(channel.logoURL?.absoluteString),
            libraryID: live ? "live" : "movies"
        )
        return [IPTVRecord(item: item, streamURL: url, headers: channel.httpHeaders,
                           guideID: channel.guideID, guideName: channel.guideName, guideCountry: channel.country,
                           guideLanguage: channel.language,
                           channelNumber: channel.number, isLive: live,
                           replay: live ? channel.replayTemplate.map(IPTVReplaySource.playlist) : nil)]
    }

    static func playlistEndpointFingerprint(_ url: URL, secrets: Set<String>) -> String {
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let rotatingNames: Set<String> = ["exp", "expire", "expires", "expiry", "hdnts", "hdnea", "hdntl"]
        func stable(_ value: String) -> String {
            secrets.contains(value) && !value.isEmpty ? "<credential>" : value
        }
        var endpoint = URLComponents()
        endpoint.host = parts?.host?.lowercased()
        endpoint.port = parts?.port
        endpoint.path = url.path.components(separatedBy: "/").map(stable).joined(separator: "/")
        let query = parts?.queryItems?.filter {
            !SensitiveQueryPolicy.isSensitive($0.name) && !rotatingNames.contains($0.name.lowercased())
        }.map { URLQueryItem(name: $0.name, value: $0.value.map(stable)) }
            .sorted { ($0.name, $0.value ?? "") < ($1.name, $1.value ?? "") }
        endpoint.queryItems = query?.isEmpty == true ? nil : query
        return digest(endpoint.string ?? "")
    }

    private static func mayContainEpisodeMarker(_ name: String) -> Bool {
        let utf8 = name.utf8
        var index = utf8.startIndex
        while index < utf8.endIndex {
            let byte = utf8[index]
            if byte == 0x53 || byte == 0x73 {
                let next = utf8.index(after: index)
                if next < utf8.endIndex {
                    let nextByte = utf8[next]
                    if nextByte >= 0x30 && nextByte <= 0x39 { return true }
                }
            }
            index = utf8.index(after: index)
        }
        return false
    }

    private static func episodeIdentity(_ name: String, attributes: [String: String])
        -> (title: String, season: Int, number: Int)? {
        if let title = attributes["series-name"], let season = attributes["season-number"].flatMap(Int.init),
           let number = attributes["episode-number"].flatMap(Int.init) { return (title, season, number) }
        guard mayContainEpisodeMarker(name),
              let match = episodeExpression.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
              let titleRange = Range(match.range(at: 1), in: name),
              let seasonRange = Range(match.range(at: 2), in: name),
              let episodeRange = Range(match.range(at: 3), in: name),
              let season = Int(name[seasonRange]), let number = Int(name[episodeRange]) else { return nil }
        return (String(name[titleRange]), season, number)
    }

    static func programme(_ value: IPTVObject, channelID: String, from: Date, to: Date) -> ServerLiveTVProgramme? {
        guard let start = value.number("start_timestamp"),
              let end = value.number("stop_timestamp") ?? value.number("end_timestamp"),
              end > start, start < to.timeIntervalSince1970, end > from.timeIntervalSince1970 else { return nil }
        func decoded(_ text: String?) -> String? {
            guard let text else { return nil }
            return Data(base64Encoded: text).flatMap { String(data: $0, encoding: .utf8) } ?? text
        }
        guard let title = decoded(value.text("title")), !title.isEmpty else { return nil }
        return ServerLiveTVProgramme(
            id: value.text("id") ?? "\(channelID):\(start)", channelID: channelID,
            title: title, overview: decoded(value.text("description")),
            startDate: Date(timeIntervalSince1970: start), endDate: Date(timeIntervalSince1970: end)
        )
    }

    static func artwork(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), LiveTVPlaylistSource.isSupportedURL(url) else { return nil }
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              !(parts.queryItems ?? []).contains(where: { SensitiveQueryPolicy.isSensitive($0.name) }),
              !url.path.lowercased().contains("/live/"),
              !url.path.lowercased().contains("/timeshift/"),
              !url.path.lowercased().contains("/movie/"),
              !url.path.lowercased().contains("/series/") else { return nil }
        return url
    }

    static func digest(_ text: String) -> String {
        DigestHex.encode(SHA256.hash(data: Data(text.utf8)))
    }
}
