import CoreNetworking
import CoreModels
import AetherEngine
import Foundation
import os

/// Opaque IPTV addresses describe a resource, not its container. Inspect a small
/// prefix before choosing AVPlayer's HLS bypass or the engine's demuxer.
package final class PlozzigenLiveSourceProbe: Sendable {
    package enum Format: Equatable, Sendable {
        case hls, transportStream, other

        package static func inferred(from url: URL?) -> Self {
            switch url?.pathExtension.lowercased() {
            case "m3u8": .hls
            case "ts", "m2ts", "mts": .transportStream
            default: .other
            }
        }

        package func liveOptions(
            headers: [String: String], buffer: LivePlaybackBuffer, losslessAudio: Bool,
            localRewind: Bool = false, ingestHLS: Bool = false, receiverNeedsRelay: Bool = false,
            allowsFastJoin: Bool = true
        ) -> LoadOptions {
            let fastRelayJoin = receiverNeedsRelay && buffer == .automatic && allowsFastJoin
            var options = LoadOptions(
                httpHeaders: headers,
                audioBridgeMode: losslessAudio ? .lossless : .surroundCompat,
                isLive: true,
                dvrWindowSeconds: localRewind ? LiveChannelRewindPolicy.maximumLocalSeconds : nil,
                liveJoinProfile: self == .transportStream || ingestHLS || fastRelayJoin ? .fastZap : .standard,
                liveEdgeCushionSeconds: buffer.seconds,
                nativeRemoteHLS: self == .hls && !receiverNeedsRelay && !ingestHLS,
                nativeRemoteHLSIngestFallback: true
            )
            options.progressiveSegmentDelivery = false
            options.foldsDolbyVisionFEL = false
            options.readsContainerAttachmentsAtOpen = true
            options.dolbyVisionHandling = .profile7MELOnly
            options.liveFastJoin = allowsFastJoin && buffer == .automatic
            return options
        }
    }

    package enum PlaylistRoute: Equatable, Sendable {
        case native, local, variant(URL, advertisesVideo: Bool)
    }

    package struct Inspection: Sendable {
        package let format: Format
        package let localHLS: Bool
        package let advertisesVideo: Bool

        package init(format: Format, localHLS: Bool = false, advertisesVideo: Bool = false) {
            self.format = format
            self.localHLS = localHLS
            self.advertisesVideo = advertisesVideo
        }
    }

    private let session: URLSession
    package typealias RequestBytes = @Sendable (URLSession, URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse)
    private typealias RequestTask = Task<(URLSession.AsyncBytes, URLResponse), Error>
    private struct Lifecycle {
        var closed = false
        var starting: [UUID: RequestTask] = [:]
    }
    private let lifecycle = OSAllocatedUnfairLock(initialState: Lifecycle())
    private let requestBytes: RequestBytes
    package static let maximumBytes = 1_024

    package init(configuration: URLSessionConfiguration = .ephemeral, requestBytes: RequestBytes? = nil) {
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 15
        session = OfflineNetworkSession.make(configuration: configuration)
        self.requestBytes = requestBytes ?? { session, request in
            try await session.bytes(for: request, delegate: Redirects())
        }
    }

    deinit { session.invalidateAndCancel() }
    package func cancel() {
        let shutdown = lifecycle.withLock { state -> (tasks: [RequestTask], invalidate: Bool) in
            guard !state.closed else { return ([], false) }
            state.closed = true
            return (Array(state.starting.values), state.starting.isEmpty)
        }
        for task in shutdown.tasks { task.cancel() }
        if shutdown.invalidate { session.invalidateAndCancel() }
    }

    private func bytes(for request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        let id = UUID()
        // Like IPTVHTTP, hold admission across asynchronous native task creation.
        // Creating a task after URLSession invalidation raises an Obj-C exception.
        let task = try lifecycle.withLock { state in
            guard !state.closed else { throw CancellationError() }
            let task = RequestTask { [session, requestBytes] in
                try Task.checkCancellation()
                let result = try await requestBytes(session, request)
                if Task.isCancelled {
                    result.0.task.cancel()
                    throw CancellationError()
                }
                return result
            }
            state.starting[id] = task
            return task
        }
        defer {
            let invalidate = lifecycle.withLock { state in
                state.starting.removeValue(forKey: id)
                return state.closed && state.starting.isEmpty
            }
            if invalidate { session.invalidateAndCancel() }
        }
        let result = try await task.value
        if Task.isCancelled || lifecycle.withLock({ $0.closed }) {
            result.0.task.cancel()
            throw CancellationError()
        }
        return result
    }

    package static func isRequired(for url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
            && Format.inferred(from: url) == .other
    }

    package func format(url: URL, headers: [String: String]) async throws -> Format {
        try await inspect(url: url, headers: headers, forLocalRewind: false).format
    }

    /// A short file can fit inside the decoder's entire opening range. A small
    /// request distinguishes a real range from a server sending the whole file.
    package func requiresSequentialArchive(url: URL, headers: [String: String]) async throws -> Bool {
        guard LiveTVPlaylistSource.isSupportedURL(url), url.pathExtension.lowercased() != "m3u8" else { return false }
        try IPTVCredential.validate(headers: headers)
        var request = URLRequest(url: url, timeoutInterval: 4)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let range = "bytes=0-\(Self.maximumBytes - 1)"
        request.setValue(range, forHTTPHeaderField: "Range")
        return try await withTaskCancellationHandler {
            let (bytes, response) = try await bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw AppError.invalidResponse }
            // Some origins reject bounded ranges but can play with the decoder's normal open.
            if [400, 405, 416].contains(http.statusCode) { return false }
            try Self.validate(http)
            guard http.statusCode == 200,
                  bytes.task.currentRequest?.value(forHTTPHeaderField: "Range") == range,
                  http.expectedContentLength > Self.maximumBytes || http.expectedContentLength < 0 else { return false }
            var prefix = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                prefix.append(byte)
                if prefix.count == 8, prefix.suffix(4) == Data("ftyp".utf8) { return true }
                if prefix.count == Self.maximumBytes { break }
            }
            return Self.recognizedFormat(prefix) == .transportStream
        } onCancel: { cancel() }
    }

    package func inspect(url: URL, headers: [String: String], forLocalRewind: Bool,
                 cachedRoute: PlaylistRoute? = nil) async throws -> Inspection {
        let format: Format
        let route: PlaylistRoute
        try Task.checkCancellation()
        let cached: PlaylistRoute?
        if let cachedRoute { cached = cachedRoute }
        else if headers.isEmpty { cached = await Self.relayPlaylistRoute(url, forLocalRewind: forLocalRewind) }
        else { cached = nil }
        if let cached {
            format = .hls
            route = cached
        } else {
            (format, route) = try await inspectResource(url, headers: headers, readPlaylist: forLocalRewind, root: true)
        }
        guard case let .variant(variant, advertisesVideo) = route else {
            return Inspection(format: format, localHLS: route == .local)
        }
        // Inspect only the rendition Aether's ingest selects. A failed optional classification
        // must not prevent the native player from negotiating the master itself.
        let sameOrigin = IPTVCredential.sameOrigin(url, variant)
        let childHeaders = sameOrigin ? headers : [:]
        let relayRendition = sameOrigin && headers.isEmpty
            && PlaybackDeliveryFailure.state(for: url) != nil
        let child = try? await inspectResource(variant, headers: childHeaders, readPlaylist: true, root: false,
                                               relayRendition: relayRendition)
        try Task.checkCancellation()
        return Inspection(format: format, localHLS: child?.1 == .local, advertisesVideo: advertisesVideo)
    }

    @concurrent package static func relayPlaylistRoute(_ url: URL, forLocalRewind: Bool) async -> PlaylistRoute? {
        guard let root = PlaybackDeliveryFailure.state(for: url)?.recentLivePlaylist else { return nil }
        guard forLocalRewind, !root.nativeOnly, let text = String(data: root.data, encoding: .utf8)
        else { return .native }
        return playlistRoute(text, base: url)
    }

    private func inspectResource(
        _ url: URL, headers: [String: String], readPlaylist: Bool, root: Bool, relayRendition: Bool = false
    ) async throws -> (Format, PlaylistRoute) {
        try Task.checkCancellation()
        guard LiveTVPlaylistSource.isSupportedURL(url) else { throw AppError.invalidResponse }
        try IPTVCredential.validate(headers: headers)
        var request = URLRequest(url: url)
        if readPlaylist && (!root || url.pathExtension.lowercased() == "m3u8") {
            request.timeoutInterval = 4
        }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if root || relayRendition, url.host == "127.0.0.1" {
            // Signals the local IPTVPlaybackProxy to hand off this already-open upstream
            // connection (or rewritten manifest) to the immediately following engine load
            // instead of tearing down and reconnecting a second upstream stream.
            request.setValue("1", forHTTPHeaderField: "X-Plozz-Format-Probe")
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        // A live origin may legitimately ignore Range. No seek support is needed
        // to identify a prefix, and an endless response must never be downloaded.
        return try await withTaskCancellationHandler {
            let (bytes, response) = try await bytes(for: request)
            defer { bytes.task.cancel() }
            guard let response = response as? HTTPURLResponse else { throw AppError.invalidResponse }
            try Self.validate(response)
            // A cold probe can reach the relay before preconnect finishes. The relay publishes
            // the rewritten playlist before sending headers, so don't iterate its body again.
            if root, headers.isEmpty, response.statusCode == 200, response.url == url,
               response.mimeType == "application/vnd.apple.mpegurl",
               let cached = await Self.relayPlaylistRoute(url, forLocalRewind: readPlaylist) {
                try Task.checkCancellation()
                return (.hls, cached)
            }
            var prefix = Data()
            prefix.reserveCapacity(Self.maximumBytes)
            return try await withTaskCancellationHandler {
                var hls = false
                for try await byte in bytes {
                    try Task.checkCancellation()
                    prefix.append(byte)
                    // A playlist signature ends at a newline; a TS signature ends at its third sync byte.
                    if !hls, byte == 10 || byte == 13 || byte == 0x47, let format = Self.recognizedFormat(prefix) {
                        guard readPlaylist, format == .hls else { return (format, .native) }
                        hls = true
                    }
                    if hls {
                        if prefix.count > PlaybackDeliveryFailure.maximumLivePlaylistProbeBytes { return (.hls, .native) }
                    } else if prefix.count == 2 * 204 + 1 {
                        // All supported packet strides and the 256-byte playlist prefix are now ruled out.
                        // Hand off to the demuxer without waiting for another network chunk.
                        break
                    }
                }
                if hls {
                    guard let text = String(data: prefix, encoding: .utf8) else { return (.hls, .native) }
                    return (.hls, Self.playlistRoute(text, base: response.url ?? url))
                }
                guard !prefix.isEmpty else { throw AppError.invalidResponse }
                // Unknown non-playlist data belongs to the real container probe,
                // not a guess that an extensionless address must be HLS.
                return (.other, .native)
            } onCancel: {
                bytes.task.cancel()
            }
        } onCancel: {
            cancel()
        }
    }

    /// Preserve a provider that already covers the requested history; the UI scrubber's
    /// minimum is independent. Unknown carriage and protected media stay with AVPlayer.
    package static func playlistRoute(_ text: String, base: URL) -> PlaylistRoute {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.first?.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")) == "#EXTM3U",
              !lines.contains(where: {
                  $0.hasPrefix("#EXT-X-MAP:") || $0.hasPrefix("#EXT-X-ENDLIST")
                      || $0.hasPrefix("#EXT-X-PLAYLIST-TYPE:") || $0.hasPrefix("#EXT-X-SESSION-KEY:")
                      || $0.hasPrefix("#EXT-X-PART:")
              }) else { return .native }
        var bestVariant: (bandwidth: Int, url: URL)?
        var advertisesVideo = false
        var duration: TimeInterval = 0
        var segments = 0
        var target: TimeInterval?
        var holdback: TimeInterval = 0
        var pendingDuration: TimeInterval?
        var bandwidth: Int?
        for line in lines {
            if line.hasPrefix("#EXT-X-MEDIA:"), attribute("TYPE", in: line) == "AUDIO",
               attribute("URI", in: line) != nil {
                // The companion playlist can require native delivery even when video is TS.
                return .native
            } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
                guard let value = attribute("BANDWIDTH", in: line).flatMap(Int.init)
                else { return .native }
                bandwidth = value
                let codecs = attribute("CODECS", in: line) ?? ""
                advertisesVideo = advertisesVideo || ["RESOLUTION", "VIDEO", "FRAME-RATE"].contains {
                    attribute($0, in: line) != nil
                } || codecs.lowercased().split(separator: ",").contains { codec in
                    ["avc1", "avc3", "hvc1", "hev1", "dvh1", "dvhe", "dvav", "dva1", "av01", "vp09", "mp4v"]
                        .contains(String(codec.trimmingCharacters(in: .whitespaces).prefix(4)))
                }
            } else if line.hasPrefix("#EXT-X-TARGETDURATION:") {
                target = Double(line.dropFirst("#EXT-X-TARGETDURATION:".count))
            } else if line.hasPrefix("#EXT-X-SERVER-CONTROL:"),
                      let raw = attribute("HOLD-BACK", in: line) {
                guard let value = Double(raw), value.isFinite, value >= 0 else { return .native }
                holdback = value
            } else if line.hasPrefix("#EXTINF:") {
                pendingDuration = line.dropFirst(8).split(separator: ",").first.flatMap { Double($0) }
            } else if line.hasPrefix("#EXT-X-KEY:") {
                guard attribute("METHOD", in: line) == "NONE" else { return .native }
            } else if !line.hasPrefix("#") {
                guard let url = URL(string: line, relativeTo: base)?.absoluteURL,
                      LiveTVPlaylistSource.isSupportedURL(url),
                      !(base.scheme?.lowercased() == "https" && url.scheme?.lowercased() == "http")
                else { return .native }
                if let value = bandwidth {
                    if value > (bestVariant?.bandwidth ?? -1) { bestVariant = (value, url) }
                    bandwidth = nil
                } else {
                    guard let seconds = pendingDuration, seconds.isFinite, seconds > 0,
                          ["ts", "mts", "m2ts"].contains(url.pathExtension.lowercased()) else { return .native }
                    duration += seconds
                    segments += 1
                    pendingDuration = nil
                }
            }
        }
        guard pendingDuration == nil, bandwidth == nil else { return .native }
        if let bestVariant { return segments == 0 ? .variant(bestVariant.url, advertisesVideo: advertisesVideo) : .native }
        guard segments > 0, let target, target.isFinite, target > 0 else { return .native }
        let rewindableHistory = duration - max(3 * target, holdback)
        return rewindableHistory < LiveChannelRewindPolicy.maximumLocalSeconds ? .local : .native
    }

    /// A tag attribute, quoted or not (`URI="…"`, `METHOD=AES-128`).
    package static func attribute(_ name: String, in line: String) -> String? {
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

    package static func recognizedFormat(_ prefix: Data) -> Format? {
        let text = String(decoding: prefix.prefix(256), as: UTF8.self)
            .drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
        if text.utf8.starts(with: "#EXTM3U".utf8),
           let lineBreak = text.utf8.dropFirst(7).first, lineBreak == 10 || lineBreak == 13 {
            return .hls
        }
        let bytes = [UInt8](prefix)
        for (stride, offset) in [(188, 0), (192, 4), (204, 0)] {
            if bytes.count > offset + stride * 2,
               bytes[offset] == 0x47, bytes[offset + stride] == 0x47,
               bytes[offset + stride * 2] == 0x47 {
                return .transportStream
            }
        }
        return nil
    }

    private static func validate(_ response: HTTPURLResponse) throws {
        switch response.statusCode {
        case 200...299: return
        case 401, 403: throw AppError.unauthorized
        case 404, 410: throw AppError.notFound
        case 451: throw AppError.accessRestricted
        case 429, 503, 509:
            let delay = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw AppError.rateLimited(retryAfter: delay.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil })
        default: throw AppError.invalidResponse
        }
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(PlozzigenLiveSourceProbe.redirect(
                request, previous: response.url, original: task.originalRequest?.url
            ))
        }
    }

    package static func redirect(_ request: URLRequest, previous: URL?, original: URL?) -> URLRequest? {
        guard let next = request.url, let previous, let original,
              LiveTVPlaylistSource.isSupportedURL(next) else { return nil }
        if IPTVCredential.sameOrigin(previous, next), IPTVCredential.sameOrigin(original, next) {
            return request
        }
        // Match IPTV delivery: follow provider-issued destinations, but never
        // forward the original account's headers to a different origin.
        var clean = URLRequest(url: next)
        clean.timeoutInterval = request.timeoutInterval
        clean.httpMethod = "GET"
        clean.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if request.value(forHTTPHeaderField: "Range") == "bytes=0-\(maximumBytes - 1)" {
            clean.setValue("bytes=0-\(maximumBytes - 1)", forHTTPHeaderField: "Range")
        }
        return clean
    }
}
