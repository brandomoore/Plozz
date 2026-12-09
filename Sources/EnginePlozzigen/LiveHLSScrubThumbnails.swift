#if canImport(UIKit)
import CoreGraphics
import CoreModels
import CoreNetworking
import Foundation
@preconcurrency import AetherEngine

/// Scrub previews for a live HLS channel on the native route, where AVPlayer
/// fetches the segments and Aether holds none (`liveScrubThumbnail` answers nil
/// there). Each preview reads only the head of the segment under the scrub
/// position, where a live segment's keyframe sits, and decodes one small frame
/// from it: about the cost of VOD's on-device fallback, but across the internet.
///
/// Preview I/O is capped independently of the origin's support for Range.
@MainActor
final class LiveHLSScrubThumbnails {
    struct Segment: Equatable {
        let url: URL
        let duration: TimeInterval
        /// EXT-X-MEDIA-SEQUENCE number, the default AES-128 IV.
        var sequence: Int = 0
        var key: Key?
        /// EXT-X-MAP: the init segment an fMP4 media segment needs to decode.
        var mapURL: URL? = nil
    }

    /// An EXT-X-KEY in force for a segment.
    struct Key: Equatable {
        let method: String
        let url: URL?
        let iv: Data?
        let keyFormat: String?
    }

    struct Playlist: Equatable {
        var segments: [Segment]
    }

    private let playlistURL: URL
    private let headers: [String: String]
    /// The media playlist AVPlayer is actually fetching (its access log's URI).
    /// Preferred over `playlistURL`: a provider can bind the URL it handed out
    /// to the player's session, and this is the variant really playing.
    private let playingMediaPlaylist: @MainActor () -> URL?
    private let session: URLSession
    private let now: () -> Date
    private var mediaPlaylistURL: URL?
    private var playlist: Playlist?
    private var playlistFetchedAt: Date?
    /// Init segments by URL: each variant (and discontinuity period) has its
    /// own, and AVPlayer moves between variants as bandwidth changes. One kept
    /// across a switch paired the new variant's segments with the old init
    /// (green frames).
    private var initSegments: [URL: Data] = [:]
    private var initSegmentOrder: [URL] = []
    private var cache: [URL: CGImage] = [:]
    private var cacheOrder: [URL] = []

    static let cacheLimit = 32
    static let initSegmentCacheLimit = 32
    static let keyCacheLimit = 64
    /// Multi-hour live DVR playlists with signed per-segment query strings can
    /// exceed 1 MB; match `IPTVPlaybackProxy`'s 8 MB manifest bound.
    static let maximumPlaylistBytes = 8 * 1_024 * 1_024
    /// A live playlist moves on by a segment every few seconds.
    static let playlistLifetime: TimeInterval = 4

    init(
        playlistURL: URL, headers: [String: String],
        configuration: URLSessionConfiguration = .ephemeral,
        now: @escaping () -> Date = Date.init,
        playingMediaPlaylist: @escaping @MainActor () -> URL? = { nil }
    ) {
        self.playlistURL = playlistURL
        self.headers = headers
        self.now = now
        self.playingMediaPlaylist = playingMediaPlaylist
        // AVPlayer's own cookie store: a provider that sets a session cookie
        // when the player connects expects it back on every request.
        configuration.httpCookieStorage = .shared
        configuration.httpShouldSetCookies = true
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        configuration.httpMaximumConnectionsPerHost = 2
        session = OfflineNetworkSession.make(configuration: configuration)
    }

    deinit { session.invalidateAndCancel() }

    /// A frame near `offset` seconds after the start of AVPlayer's seekable
    /// range, which begins with the oldest segment of the playlist it holds.
    func thumbnail(secondsIntoWindow offset: TimeInterval, maxWidth: Int) async -> CGImage? {
        guard !Task.isCancelled, offset.isFinite else { return nil }
        guard let playlist = await currentPlaylist(), !Task.isCancelled else {
            Self.trace("no media playlist")
            return nil
        }
        guard let segment = Self.segment(at: offset, in: playlist.segments) else {
            Self.trace("no segment at \(offset)s of \(playlist.segments.count)")
            return nil
        }
        if let cached = cache[segment.url] { return cached }
        let fragmented = segment.mapURL != nil
        if let key = segment.key, !Self.canDecrypt(key, fragmented: fragmented) {
            Self.noteUnsupported("\(key.method) \(key.keyFormat ?? "identity")")
            return nil
        }
        // Small first: a keyframe usually fits, and the provider's throughput is
        // the whole wait. A head too short to decode is read again, longer.
        for (attempt, limit) in Self.headLimits.enumerated() {
            guard !Task.isCancelled else { return nil }
            guard var data = await head(of: segment.url, bytes: limit) else {
                Self.trace("segment head unavailable")
                return nil
            }
            let bytes = data.count
            let lastAttempt = attempt == Self.headLimits.count - 1 || bytes < limit
            var fileExtension = fragmented ? "mp4" : "ts"
            var decryptedTransportHead = Data()
            var initSegment: Data?
            if let mapURL = segment.mapURL {
                if initSegments[mapURL] == nil, let fetched = await whole(mapURL) {
                    rememberInitSegment(fetched, for: mapURL)
                }
                initSegment = initSegments[mapURL]
            }
            if let key = segment.key {
                guard let keyData = await keyBytes(for: key) else {
                    Self.trace("\(key.method) key unavailable")
                    return nil
                }
                let iv = key.iv ?? Self.sequenceIV(segment.sequence)
                switch key.method {
                case "AES-128":
                    guard let decrypted = HLSSampleDecryption.cbcDecrypt(data, key: keyData, iv: iv) else { return nil }
                    data = decrypted
                case _ where !fragmented:
                    // SAMPLE-AES in MPEG-TS: the decrypted H.264 stream itself.
                    // Packet structure is clear, so completeness reads the TS.
                    decryptedTransportHead = data
                    guard let stream = HLSSampleDecryption.decryptTransportStreamH264(data, key: keyData, iv: iv) else {
                        Self.noteUnsupported("SAMPLE-AES TS without H.264 video")
                        return nil
                    }
                    data = stream
                    fileExtension = "h264"
                default:
                    guard let initSegment,
                          let track = HLSSampleDecryption.videoTrackEncryption(initSegment: initSegment) else {
                        Self.noteUnsupported("fMP4 encryption without a readable tenc")
                        return nil
                    }
                    data = HLSSampleDecryption.decryptFragmentedMP4(
                        data, track: track, key: keyData, playlistIV: key.iv
                    )
                }
            }
            // A keyframe cut short decodes as a picture going green where its
            // bytes ran out: read further rather than show that.
            if !HLSSampleDecryption.leadingFrameIsComplete(
                fileExtension == "h264" ? decryptedTransportHead : data, fragmented: fragmented) {
                guard !lastAttempt else {
                    Self.trace("leading frame incomplete in \(bytes) bytes")
                    return nil
                }
                continue
            }
            if fragmented {
                guard let initSegment else { return nil }
                data = initSegment + data
            }
            guard !Task.isCancelled else { return nil }
            let image = await Self.decodeFirstFrame(data, fileExtension: fileExtension, maxWidth: maxWidth)
            if let image, !Task.isCancelled {
                remember(image, for: segment.url)
                return image
            }
            guard !lastAttempt else {
                Self.trace("\(fileExtension) head of \(data.count) bytes did not decode")
                return nil
            }
        }
        return nil
    }

    nonisolated static func trace(_ message: String) {
        PlozzLog.playback.debug("Scrub preview: \(message)")
    }

    /// 256 KB holds a typical 1080p keyframe; high-bitrate sport needs more.
    static let headLimits = [256 * 1_024, 768 * 1_024, 2 * 1_024 * 1_024]

    private var keys: [URL: Data] = [:]
    private var keyOrder: [URL] = []

    /// Every scheme a plain key URL can open; DRM key formats (FairPlay's
    /// `com.apple.streamingkeydelivery`, Widevine, PlayReady) cannot be.
    nonisolated static func canDecrypt(_ key: Key, fragmented: Bool) -> Bool {
        guard key.url != nil, key.keyFormat.map({ $0 == "identity" }) ?? true else { return false }
        switch key.method {
        case "AES-128": return true
        case "SAMPLE-AES": return true
        case "SAMPLE-AES-CTR": return fragmented
        default: return false
        }
    }

    /// The 16-byte key, fetched once per URI (with the channel's headers), or
    /// read from a `data:` URI inline.
    private func keyBytes(for key: Key) async -> Data? {
        guard let keyURL = key.url else { return nil }
        if let cached = keys[keyURL] { return cached }
        let fetched: Data?
        if keyURL.scheme == "data" {
            fetched = keyURL.absoluteString.split(separator: ",", maxSplits: 1).last
                .flatMap { Data(base64Encoded: String($0)) }
        } else {
            fetched = await fetch(request(keyURL), maximumBytes: 16)
        }
        guard let fetched, fetched.count == 16 else {
            return nil
        }
        rememberKey(fetched, for: keyURL)
        return fetched
    }

    private func rememberKey(_ data: Data, for url: URL) {
        keys[url] = data
        keyOrder.removeAll { $0 == url }
        keyOrder.append(url)
        while keyOrder.count > Self.keyCacheLimit {
            keys.removeValue(forKey: keyOrder.removeFirst())
        }
    }

    private func rememberInitSegment(_ data: Data, for url: URL) {
        initSegments[url] = data
        initSegmentOrder.removeAll { $0 == url }
        initSegmentOrder.append(url)
        while initSegmentOrder.count > Self.initSegmentCacheLimit {
            initSegments.removeValue(forKey: initSegmentOrder.removeFirst())
        }
    }

    /// One quiet line per kind of stream previews can't open (DRM, layouts).
    private static var notedUnsupported: Set<String> = []
    private static func noteUnsupported(_ kind: String) {
        guard notedUnsupported.insert(kind).inserted else { return }
        PlozzLog.playback.debug("Scrub previews unavailable: \(kind)")
    }

    // MARK: Playlist

    /// The variant previews come from, chosen once from the master playlist;
    /// nil when there is none to read, and previews follow AVPlayer instead.
    private var thumbnailVariant: URL?
    private var masterChecked = false
    private var playlistRequest = 0

    private func currentPlaylist() async -> Playlist? {
        playlistRequest &+= 1
        let requestID = playlistRequest
        if !masterChecked {
            let manifest = await readManifest(at: playlistURL, checkingMaster: true)
            guard !Task.isCancelled, requestID == playlistRequest else { return nil }
            masterChecked = true
            switch manifest {
            case .variant(let url): thumbnailVariant = url
            case .media(let base, let parsed?) where !parsed.segments.isEmpty:
                thumbnailVariant = base
                mediaPlaylistURL = base
                return store(parsed)
            default: break
            }
        }
        // A provider that refuses the master (session-bound URLs) still lets
        // previews follow the media playlist AVPlayer is fetching.
        guard let target = thumbnailVariant ?? playingMediaPlaylist() else { return nil }
        if let loaded = await loadMediaPlaylist(from: target, requestID: requestID) {
            return loaded
        }
        guard !Task.isCancelled, requestID == playlistRequest else { return nil }
        // A variant read from the master that its origin refuses or cannot be
        // parsed: fall back immediately to the media playlist AVPlayer plays.
        if target == thumbnailVariant, let active = playingMediaPlaylist(), active != target {
            thumbnailVariant = nil
            return await loadMediaPlaylist(from: active, requestID: requestID)
        }
        return (thumbnailVariant ?? playingMediaPlaylist()) == target ? playlist : nil
    }

    private func loadMediaPlaylist(from target: URL, requestID: Int) async -> Playlist? {
        if target != mediaPlaylistURL {
            // A new variant: the cached playlist and its segments belong to the
            // one just left.
            mediaPlaylistURL = target
            playlist = nil
            playlistFetchedAt = nil
        }
        if let playlist, let playlistFetchedAt,
           now().timeIntervalSince(playlistFetchedAt) < Self.playlistLifetime {
            return playlist
        }
        let manifest = await readManifest(at: target, checkingMaster: false)
        guard !Task.isCancelled, requestID == playlistRequest,
              (thumbnailVariant ?? playingMediaPlaylist()) == target,
              case .media(_, let parsed) = manifest else { return nil }
        return store(parsed)
    }

    /// The variant to draw previews from: the smallest video rendition at least
    /// `preferredWidth` wide (decoded at that width, it needs no upscaling),
    /// else the widest below it; without resolutions, the lowest-bandwidth video
    /// rendition. Audio-only entries never qualify. nil for a media playlist.
    nonisolated static func thumbnailVariant(in text: String, base: URL, preferredWidth: Int = 640) -> URL? {
        struct Variant { let url: URL; let width: Int?; let bandwidth: Int }
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var variants: [Variant] = []
        for (index, line) in lines.enumerated() where line.hasPrefix("#EXT-X-STREAM-INF") {
            guard let uri = lines[(index + 1)...].first(where: { !$0.isEmpty && !$0.hasPrefix("#") }),
                  let url = URL(string: uri, relativeTo: base)?.absoluteURL else { continue }
            if let codecs = attribute("CODECS", in: line)?.lowercased() {
                let video = ["avc1", "avc3", "hvc1", "hev1", "dvh1", "dvhe", "av01", "vp09", "mp4v"]
                guard video.contains(where: { codecs.contains($0) }) else { continue }
            }
            let width = attribute("RESOLUTION", in: line)?.lowercased().split(separator: "x").first.flatMap { Int($0) }
            let bandwidth = attribute("BANDWIDTH", in: line).flatMap(Int.init) ?? .max
            variants.append(Variant(url: url, width: width, bandwidth: bandwidth))
        }
        guard !variants.isEmpty else { return nil }
        let sized = variants.filter { $0.width != nil }
        if let atLeast = sized.filter({ $0.width! >= preferredWidth }).min(by: { ($0.width!, $0.bandwidth) < ($1.width!, $1.bandwidth) }) {
            return atLeast.url
        }
        if let widest = sized.max(by: { ($0.width!, -$0.bandwidth) < ($1.width!, -$1.bandwidth) }) {
            return widest.url
        }
        return variants.min { $0.bandwidth < $1.bandwidth }?.url
    }

    private func store(_ parsed: Playlist?) -> Playlist? {
        playlist = parsed.flatMap { $0.segments.isEmpty ? nil : $0 }
        playlistFetchedAt = playlist == nil ? nil : now()
        return playlist
    }

    nonisolated static func parseMediaPlaylist(_ text: String, base: URL) -> Playlist? {
        guard text.contains("#EXTM3U") else { return nil }
        var segments: [Segment] = []
        var mapURL: URL?
        var pendingDuration: TimeInterval?
        var sequence = 0
        // RFC 8216 §4.3.2.4: multiple EXT-X-KEY tags with distinct KEYFORMATs
        // apply concurrently to the following segments. Keep each format so a
        // trailing FairPlay/Widevine tag does not clobber an identity key.
        var activeKeys: [String: Key] = [:]
        var activeKeyOrder: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            guard !Task.isCancelled else { return nil }
            let line = raw.trimmingCharacters(in: .whitespaces)
            // A URL alone cannot identify one byte-range segment. Until range
            // offsets are modelled, omit previews rather than cache the wrong frame.
            if line.hasPrefix("#EXT-X-BYTERANGE:") { return nil }
            if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                sequence = Int(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)) ?? 0
            } else if line.hasPrefix("#EXT-X-KEY:") {
                let method = attribute("METHOD", in: line) ?? "NONE"
                if method == "NONE" {
                    activeKeys.removeAll()
                    activeKeyOrder.removeAll()
                } else {
                    let parsed = Key(
                        method: method,
                        url: attribute("URI", in: line).flatMap { URL(string: $0, relativeTo: base)?.absoluteURL },
                        iv: attribute("IV", in: line).flatMap(hexData),
                        keyFormat: attribute("KEYFORMAT", in: line)
                    )
                    let format = parsed.keyFormat ?? "identity"
                    if activeKeys[format] == nil { activeKeyOrder.append(format) }
                    activeKeys[format] = parsed
                }
            } else if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst("#EXTINF:".count).split(separator: ",").first.map(String.init)
                pendingDuration = value.flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            } else if line.hasPrefix("#EXT-X-MAP:"), let uri = attribute("URI", in: line) {
                guard attribute("BYTERANGE", in: line) == nil,
                      let next = URL(string: uri, relativeTo: base)?.absoluteURL else { return nil }
                mapURL = next
            } else if !line.isEmpty, !line.hasPrefix("#"), let duration = pendingDuration {
                if let url = URL(string: line, relativeTo: base)?.absoluteURL {
                    let segmentKey = activeKeys["identity"]
                        ?? activeKeyOrder.first.flatMap { activeKeys[$0] }
                    segments.append(Segment(
                        url: url, duration: duration, sequence: sequence, key: segmentKey, mapURL: mapURL
                    ))
                }
                guard sequence < Int.max else { return nil }
                sequence += 1
                pendingDuration = nil
            }
        }
        return Playlist(segments: segments)
    }

    /// A tag attribute, quoted or not (`URI="…"`, `METHOD=AES-128`).
    nonisolated static func attribute(_ name: String, in line: String) -> String? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        var rest = line[line.index(after: colon)...]
        while !rest.isEmpty {
            guard let equals = rest.firstIndex(of: "=") else { return nil }
            let key = rest[..<equals].trimmingCharacters(in: .whitespaces)
            rest = rest[rest.index(after: equals)...]
            let value: Substring
            if rest.first == "\"" {
                rest = rest.dropFirst()
                let end = rest.firstIndex(of: "\"") ?? rest.endIndex
                value = rest[..<end]
                rest = end < rest.endIndex ? rest[rest.index(after: end)...] : rest[end...]
                if rest.first == "," { rest = rest.dropFirst() }
            } else {
                let end = rest.firstIndex(of: ",") ?? rest.endIndex
                value = rest[..<end]
                rest = end < rest.endIndex ? rest[rest.index(after: end)...] : rest[end...]
            }
            if key == name { return String(value) }
        }
        return nil
    }

    nonisolated static func hexData(_ text: String) -> Data? {
        var hex = text.lowercased()
        if hex.hasPrefix("0x") { hex.removeFirst(2) }
        guard hex.count % 2 == 0 else { return nil }
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    /// The default IV: the media sequence number as a 128-bit big-endian value.
    nonisolated static func sequenceIV(_ sequence: Int) -> Data {
        var iv = Data(count: 16)
        var value = UInt64(max(0, sequence)).bigEndian
        withUnsafeBytes(of: &value) { iv.replaceSubrange(8..<16, with: $0) }
        return iv
    }

    /// The segment covering `offset` seconds from the playlist's start; past the
    /// end clamps to the newest segment.
    nonisolated static func segment(at offset: TimeInterval, in segments: [Segment]) -> Segment? {
        var elapsed: TimeInterval = 0
        for segment in segments {
            elapsed += segment.duration
            if offset < elapsed { return segment }
        }
        return segments.last
    }

    // MARK: Network

    /// IPTV servers commonly answer only media players: identify as AVPlayer
    /// does unless the channel declared its own User-Agent.
    static let playerUserAgent: String = {
        // AVPlayer's own form: AppleCoreMedia/1.0.0.<build> (<device>; U; CPU OS <v> like Mac OS X; <locale>).
        var size = 0
        sysctlbyname("kern.osversion", nil, &size, nil, 0)
        var build = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("kern.osversion", &build, &size, nil, 0)
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let os = "\(version.majorVersion)_\(version.minorVersion)" + (version.patchVersion > 0 ? "_\(version.patchVersion)" : "")
        #if os(tvOS)
        let device = "Apple TV"
        #else
        let device = "iPhone"
        #endif
        let locale = Locale.current.identifier.lowercased()
        return "AppleCoreMedia/1.0.0.\(String(cString: build)) (\(device); U; CPU OS \(os) like Mac OS X; \(locale))"
    }()

    /// Headers that say which client is asking rather than who it is. AVPlayer
    /// sends them on every request, and providers check them on their CDN and
    /// key hosts too: without them an encrypted channel's keys come back 403.
    nonisolated static let clientIdentityHeaders: Set<String> = ["user-agent", "referer", "origin"]

    nonisolated static func isClientIdentityHeader(_ name: String) -> Bool {
        clientIdentityHeaders.contains(name.lowercased())
    }

    func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        // Playlist-provided CDN/key URLs do not authorize forwarding the
        // channel's credentials to another origin, only its client identity.
        let sameOrigin = HDR10PlusHTTPRangeSource.sameOrigin(playlistURL, url)
        for (name, value) in headers where sameOrigin || Self.isClientIdentityHeader(name) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(Self.playerUserAgent, forHTTPHeaderField: "User-Agent")
        }
        return request
    }

    private enum Manifest {
        case variant(URL)
        case media(URL, Playlist?)
    }

    private func readManifest(at url: URL, checkingMaster: Bool) async -> Manifest? {
        guard let served = await Self.fetchServed(request(url), session: session, maximumBytes: Self.maximumPlaylistBytes)
        else { return nil }
        return await Self.parseManifest(served.data, base: served.url, checkingMaster: checkingMaster)
    }

    @concurrent private static func parseManifest(_ data: Data, base: URL, checkingMaster: Bool) async -> Manifest {
        guard !Task.isCancelled, let text = String(data: data, encoding: .utf8) else { return .media(base, nil) }
        if checkingMaster, text.contains("#EXT-X-STREAM-INF:"), let variant = thumbnailVariant(in: text, base: base) {
            return .variant(variant)
        }
        return .media(base, parseMediaPlaylist(text, base: base))
    }

    private func whole(_ url: URL) async -> Data? {
        await fetch(request(url), maximumBytes: 2 * 1_024 * 1_024)
    }

    private func fetch(_ request: URLRequest, maximumBytes: Int, allowsPrefix: Bool = false) async -> Data? {
        await Self.fetch(request, session: session, maximumBytes: maximumBytes, allowsPrefix: allowsPrefix)
    }

    nonisolated static func fetch(
        _ request: URLRequest, session: URLSession, maximumBytes: Int, allowsPrefix: Bool = false
    ) async -> Data? {
        await fetchServed(request, session: session, maximumBytes: maximumBytes, allowsPrefix: allowsPrefix)?.data
    }

    /// The body, and the URL that served it after any redirects.
    /// Streams chunk-by-chunk through a per-task delegate so multi-megabyte DVR
    /// playlists do not spend seconds iterating byte-by-byte through AsyncBytes.
    nonisolated static func fetchServed(
        _ request: URLRequest, session: URLSession, maximumBytes: Int, allowsPrefix: Bool = false
    ) async -> (data: Data, url: URL)? {
        guard let url = request.url, HDR10PlusHTTPRangeSource.sameOrigin(url, url), maximumBytes > 0,
              !Task.isCancelled else { return nil }
        let task = session.dataTask(with: request)
        let delegate = LiveHLSScrubDataDelegate(url: url, maximumBytes: maximumBytes, allowsPrefix: allowsPrefix)
        task.delegate = delegate
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                delegate.start(task: task, continuation: continuation)
            }
        } onCancel: {
            delegate.cancel(task: task)
        }
    }

    /// The first `bytes` of a segment by range request. An origin that ignores
    /// the range is cancelled once the bounded prefix has arrived.
    private func head(of url: URL, bytes: Int) async -> Data? {
        var request = request(url)
        request.setValue("bytes=0-\(bytes - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        guard let data = await fetch(request, maximumBytes: bytes, allowsPrefix: true), !data.isEmpty else { return nil }
        return data
    }

    // MARK: Decode

    nonisolated static func decodeFirstFrame(_ data: Data, fileExtension: String, maxWidth: Int) async -> CGImage? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("live-scrub-\(UUID().uuidString).\(fileExtension)")
        guard (try? data.write(to: url)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: url) }
        let extractor = FrameExtractor(url: url)
        // A segment's head starts on its keyframe; asking for time zero lands on
        // the first decodable frame whatever the stream's own timestamps.
        let image = await extractor.thumbnail(at: 0, maxWidth: maxWidth)
        await extractor.shutdown()
        return image
    }

    private func remember(_ image: CGImage, for url: URL) {
        cache[url] = image
        cacheOrder.removeAll { $0 == url }
        cacheOrder.append(url)
        while cacheOrder.count > Self.cacheLimit {
            cache.removeValue(forKey: cacheOrder.removeFirst())
        }
    }
}

class LiveHLSScrubRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(Self.redirect(task.originalRequest, from: response.url, to: request.url))
    }

    /// Providers commonly hand a channel's playlist, segments or keys to a CDN
    /// by redirect, as AVPlayer follows them. A redirect within the origin keeps
    /// every header; one to another origin keeps the client identity and the
    /// byte range but drops credentials, and never downgrades to plain HTTP.
    static func redirect(_ original: URLRequest?, from responseURL: URL?, to destination: URL?) -> URLRequest? {
        guard let original, let origin = original.url, let responseURL, let destination,
              HDR10PlusHTTPRangeSource.sameOrigin(responseURL, responseURL),
              HDR10PlusHTTPRangeSource.sameOrigin(destination, destination),
              !((origin.scheme?.lowercased() == "https" || responseURL.scheme?.lowercased() == "https")
                && destination.scheme?.lowercased() == "http")
        else { return nil }
        var redirected = original
        redirected.url = destination
        if !HDR10PlusHTTPRangeSource.sameOrigin(origin, destination) {
            let kept: Set<String> = ["range", "accept-encoding"]
            for name in (original.allHTTPHeaderFields ?? [:]).keys
            where !kept.contains(name.lowercased()) && !LiveHLSScrubThumbnails.isClientIdentityHeader(name) {
                redirected.setValue(nil, forHTTPHeaderField: name)
            }
        }
        return redirected
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}

private final class LiveHLSScrubDataDelegate: LiveHLSScrubRedirects, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let maximumBytes: Int
    private let allowsPrefix: Bool
    private var servedURL: URL
    private var data = Data()
    private var finished = false
    private var continuation: CheckedContinuation<(data: Data, url: URL)?, Never>?

    init(url: URL, maximumBytes: Int, allowsPrefix: Bool) {
        self.servedURL = url
        self.maximumBytes = maximumBytes
        self.allowsPrefix = allowsPrefix
    }

    func start(task: URLSessionDataTask, continuation: CheckedContinuation<(data: Data, url: URL)?, Never>) {
        lock.lock()
        if finished {
            lock.unlock()
            continuation.resume(returning: nil)
            return
        }
        self.continuation = continuation
        lock.unlock()
        task.resume()
    }

    func cancel(task: URLSessionDataTask) {
        finish(nil)
        task.cancel()
    }

    private func finish(_ result: (data: Data, url: URL)?) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: result)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              allowsPrefix || response.expectedContentLength <= maximumBytes else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            LiveHLSScrubThumbnails.trace(
                "\(servedURL.host ?? "?") answered HTTP \(status), \(response.expectedContentLength) bytes"
            )
            completionHandler(.cancel)
            finish(nil)
            return
        }
        if http.statusCode == 206 {
            // A prefix must start at zero, not an unrelated cached range.
            guard http.value(forHTTPHeaderField: "Content-Range")?.lowercased().hasPrefix("bytes 0-") == true else {
                completionHandler(.cancel)
                finish(nil)
                return
            }
        }
        lock.lock()
        if let url = response.url { servedURL = url }
        data.reserveCapacity(min(maximumBytes, 256 * 1_024))
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        if allowsPrefix {
            let remaining = maximumBytes - data.count
            if chunk.count >= remaining {
                data.append(chunk.prefix(remaining))
                let result = (data: data, url: servedURL)
                lock.unlock()
                finish(result)
                dataTask.cancel()
                return
            }
            data.append(chunk)
            lock.unlock()
        } else {
            if data.count + chunk.count > maximumBytes {
                lock.unlock()
                finish(nil)
                dataTask.cancel()
                return
            }
            data.append(chunk)
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            if (error as? URLError)?.code != .cancelled {
                LiveHLSScrubThumbnails.trace("\(servedURL.host ?? "?") failed: \((error as? URLError)?.code.rawValue ?? 0)")
            }
            finish(nil)
            return
        }
        lock.lock()
        let result = (data: data, url: servedURL)
        lock.unlock()
        finish(result)
    }
}
#endif
