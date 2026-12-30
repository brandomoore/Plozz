import CoreModels
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct LRCLIBLyricsProvider: Sendable {
    private static let base = "https://lrclib.net/api"

    static let rateLimiter = RateLimiter(requestsPerSecond: 2.0, burst: 8)

    static let durationMatchTolerance: TimeInterval = 2.5

    static let durationVersionCeiling: TimeInterval = 6

    public init() {}

    public func lyrics(
        title: String,  // l10n:content — track title used as an LRCLIB lookup key
        artist: String,
        album: String?,
        duration: TimeInterval?,
        allowTitleOnlyFallback: Bool = true
    ) async -> Lyrics? {
        await lyricsWithStatus(
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            allowTitleOnlyFallback: allowTitleOnlyFallback
        ).lyrics
    }

    /// An unreachable lyrics service is not evidence that a song has no lyrics. Do not cache an
    /// offline miss.
    public func lyricsWithStatus(
        title: String,  // l10n:content — track title used as an LRCLIB lookup key
        artist: String,
        album: String?,
        duration: TimeInterval?,
        allowTitleOnlyFallback: Bool = true
    ) async -> (lyrics: Lyrics?, reachable: Bool) {
        let trimmedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedArtist.isEmpty else { return (nil, false) }
        let candidates = titleCandidates(from: title)
        guard !candidates.isEmpty else { return (nil, false) }

        struct Probe { let record: LRCLIBRecord?; let reachable: Bool }

        let knownDuration: TimeInterval? = (duration ?? 0) > 0 ? duration : nil

        let artistQualified: (lyrics: Lyrics?, reachable: Bool) = await withTaskGroup(of: Probe.self) { group in
            for candidate in candidates {
                group.addTask {
                    let result = await self.exactMatch(
                        title: candidate, artist: trimmedArtist, duration: duration
                    )
                    return Probe(record: result.record, reachable: result.reachable)
                }
                group.addTask {
                    let result = await self.search(
                        title: candidate, artist: trimmedArtist, duration: duration
                    )
                    return Probe(record: result.record, reachable: result.reachable)
                }
            }
            var plainFallback: Lyrics?
            var syncedRecords: [LRCLIBRecord] = []
            var anyReachable = false
            for await probe in group {
                if probe.reachable { anyReachable = true }
                guard let record = probe.record, let lyrics = record.lyrics() else { continue }
                if lyrics.isSynced {
                    guard let knownDuration else {
                        group.cancelAll()
                        return (lyrics, true)
                    }
                    if let recordDuration = record.duration,
                       abs(recordDuration - knownDuration) <= Self.durationMatchTolerance {
                        group.cancelAll()
                        return (lyrics, true)
                    }
                    syncedRecords.append(record)
                } else if plainFallback == nil {
                    plainFallback = lyrics
                }
            }
            let nearEnough: [LRCLIBRecord]
            if let knownDuration {
                nearEnough = syncedRecords.filter {
                    Self.versionDurationAcceptable(recordDuration: $0.duration, trackDuration: knownDuration)
                }
            } else {
                nearEnough = syncedRecords
            }
            if let best = bestMatch(in: nearEnough, duration: knownDuration),
               let lyrics = best.lyrics() {
                return (lyrics, true)
            }
            return (plainFallback, anyReachable)
        }

        if let lyrics = artistQualified.lyrics, lyrics.isSynced {
            return (lyrics, true)
        }

        var bestPlain = artistQualified.lyrics
        var reachable = artistQualified.reachable
        if allowTitleOnlyFallback, artistQualified.lyrics == nil, let duration, duration > 0 {
            for candidate in candidates {
                let result = await searchByTitleOnly(title: candidate, duration: duration)
                if result.reachable { reachable = true }
                guard let lyrics = result.record?.lyrics() else { continue }
                if lyrics.isSynced {
                    return (lyrics, true)
                }
                if bestPlain == nil { bestPlain = lyrics }
            }
        }
        return (bestPlain, reachable)
    }

    private func titleCandidates(from rawTitle: String) -> [String] {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var candidates = [trimmed]
        let cleaned = Self.cleanedTitle(trimmed)
        if !cleaned.isEmpty, cleaned.caseInsensitiveCompare(trimmed) != .orderedSame {
            candidates.append(cleaned)
        }
        return candidates
    }

    /// Without a word boundary, the artist-credit pattern can match the end of words such as
    /// “Soft” or “Defeat” and truncate the song title.
    static func cleanedTitle(_ title: String) -> String {  // l10n:content — track title used as an LRCLIB lookup key
        var result = title
        result = result.replacingOccurrences(of: "\\([^)]*\\)", with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: "\\[[^\\]]*\\]", with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: "(?i)\\s*[-–—]?\\s*\\bfeat\\.?\\s.*$", with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: "(?i)\\s*[-–—]?\\s*\\bft\\.?\\s.*$", with: "", options: .regularExpression)
        result = result.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// LRCLIB requires every supplied field to match. Omit the album because a compilation or
    /// reissue may list the same recording under a different album.
    private func exactMatch(
        title: String,  // l10n:content — track title used as an LRCLIB lookup key
        artist: String,
        duration: TimeInterval?
    ) async -> (record: LRCLIBRecord?, reachable: Bool) {
        var items = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        if let duration, duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        guard let url = makeURL(path: "/get", queryItems: items) else { return (nil, false) }
        await Self.rateLimiter.acquire()
        let result = await MetadataHTTP.getWithStatus(LRCLIBRecord.self, url: url)
        return (result.value, result.reachable)
    }

    private func search(title: String, artist: String, duration: TimeInterval?) async -> (record: LRCLIBRecord?, reachable: Bool) {  // l10n:content — track title used as an LRCLIB lookup key
        let items = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        guard let url = makeURL(path: "/search", queryItems: items) else { return (nil, false) }
        await Self.rateLimiter.acquire()
        let result = await MetadataHTTP.getWithStatus([LRCLIBRecord].self, url: url)
        guard let results = result.value, !results.isEmpty else {
            return (nil, result.reachable)
        }
        return (bestMatch(in: results, duration: duration), result.reachable)
    }

    private func searchByTitleOnly(title: String, duration: TimeInterval) async -> (record: LRCLIBRecord?, reachable: Bool) {  // l10n:content — track title used as an LRCLIB lookup key
        let items = [URLQueryItem(name: "track_name", value: title)]
        guard let url = makeURL(path: "/search", queryItems: items) else { return (nil, false) }
        await Self.rateLimiter.acquire()
        let result = await MetadataHTTP.getWithStatus([LRCLIBRecord].self, url: url)
        guard let records = result.value, !records.isEmpty else { return (nil, result.reachable) }
        let tolerance: TimeInterval = 3
        let inWindow = records.filter { record in
            guard let recordDuration = record.duration else { return false }
            return abs(recordDuration - duration) <= tolerance
        }
        return (bestMatch(in: inWindow, duration: duration), result.reachable)
    }

    static func versionDurationAcceptable(
        recordDuration: TimeInterval?,
        trackDuration: TimeInterval,
        ceiling: TimeInterval = durationVersionCeiling
    ) -> Bool {
        guard let recordDuration else { return false }
        return abs(recordDuration - trackDuration) <= ceiling
    }

    private func bestMatch(in records: [LRCLIBRecord], duration: TimeInterval?) -> LRCLIBRecord? {
        let usable = records.filter { $0.lyrics() != nil }
        guard !usable.isEmpty else { return nil }
        let synced = usable.filter { $0.hasSyncedLyrics }
        let pool = synced.isEmpty ? usable : synced
        guard let duration, duration > 0 else { return pool.first }
        return pool.min { lhs, rhs in
            abs((lhs.duration ?? .greatestFiniteMagnitude) - duration)
                < abs((rhs.duration ?? .greatestFiniteMagnitude) - duration)
        }
    }

    private func makeURL(path: String, queryItems: [URLQueryItem]) -> URL? {
        var components = URLComponents(string: Self.base + path)
        components?.queryItems = queryItems
        return components?.url
    }
}

private struct LRCLIBRecord: Decodable {
    let duration: TimeInterval?
    let instrumental: Bool?
    let plainLyrics: String?
    let syncedLyrics: String?

    var hasSyncedLyrics: Bool {
        guard let synced = syncedLyrics, let parsed = Lyrics(lrc: synced) else { return false }
        return parsed.isSynced && !parsed.isEmpty
    }

    func lyrics() -> Lyrics? {
        if instrumental == true { return nil }
        if let synced = syncedLyrics, let parsed = Lyrics(lrc: synced), !parsed.isEmpty {
            return parsed.taggingSource(.lrclib)
        }
        if let plain = plainLyrics {
            let parsed = Lyrics(plainText: plain)
            if !parsed.isEmpty { return parsed.taggingSource(.lrclib) }
        }
        return nil
    }
}
