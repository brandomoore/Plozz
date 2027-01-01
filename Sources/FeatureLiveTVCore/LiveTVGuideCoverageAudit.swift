import CryptoKit
import Foundation

public enum LiveTVGuideCoverageAudit {
    public struct Window: Codable, Equatable, Sendable {
        public let durationSeconds: Double
        public let coveredSeconds: Double
        public let gapSeconds: Double
        public let longestGapSeconds: Double
    }

    public struct Coverage: Codable, Equatable, Sendable {
        public let airingNow: Bool
        public let next24Hours: Window
        public let next7Days: Window
    }

    public enum AuditError: Error {
        case invalidInput
    }

    public enum MatchingPolicy: String, Codable, Sendable {
        case independent, sameAccount
    }

    public enum Failure: String, Codable, Sendable {
        case unavailable, authentication, rateLimited, malformed, resourceLimit
    }

    public enum Observation: Sendable {
        case captured(Data)
        case failed(Failure)
        case notCaptured
    }

    public struct Source: Sendable {
        public let id: String
        public let capturedAt: Date?
        public let observation: Observation
        public let matchingPolicy: MatchingPolicy
        public let provider: LiveTVGuideProvider?

        public init(
            id: String, capturedAt: Date?, observation: Observation,
            matchingPolicy: MatchingPolicy = .independent, provider: LiveTVGuideProvider? = nil
        ) {
            self.id = id
            self.capturedAt = capturedAt
            self.observation = observation
            self.matchingPolicy = matchingPolicy
            self.provider = provider
        }
    }

    public enum Outcome: String, Codable, Sendable {
        case listings, matchedNoListings, unmatched, failed, notCaptured
    }

    public struct SourceResult: Codable, Sendable {
        public let id: String
        public let capturedAt: Date?
        public let sha256: String?
        public let bytes: Int?
        public let matchingPolicy: MatchingPolicy
        public let provider: LiveTVGuideProvider?
        public let failure: Failure?
        public let parsed: Bool
        public let guideChannelCount: Int?
        public let sourceProgramCount: Int?
        public let feedStart: Date?
        public let feedEnd: Date?
    }

    public struct ChannelSourceResult: Codable, Sendable {
        public let sourceID: String
        public let outcome: Outcome
        public let candidateStationKeys: [String]
        public let matchMethod: String?
        public let programmeCount: Int
        public let coverage: Coverage
    }

    public struct ChannelResult: Codable, Sendable {
        public let ordinal: Int
        public let channelKey: String
        public let sources: [ChannelSourceResult]
        public let evidenceComplete: Bool
        public let hasCurrentListings: Bool
        public let preferredSourceID: String?
    }

    public struct Summary: Codable, Sendable {
        public let streams: Int
        public let withCurrentListings: Int
        public let with24HourListings: Int
        public let withFull24HourCoverage: Int
        public let with7DayListings: Int
        public let withFull7DayCoverage: Int
        public let incompleteEvidence: Int
        public let unresolvedMissingNow: Int
        public let matchedStationsBySource: [String: Int]
    }

    public struct Report: Codable, Sendable {
        public let schemaVersion: Int
        public let evaluatedAt: Date
        public let preferredLanguage: String?
        public let sources: [SourceResult]
        public let channels: [ChannelResult]
        public let summary: Summary

        public func json() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            encoder.dateEncodingStrategy = .iso8601
            return try encoder.encode(self)
        }

        public var markdown: String {
            var lines = [
                "# Offline guide coverage audit",
                "",
                "Evaluated at: \(ISO8601DateFormatter().string(from: evaluatedAt))",
                "",
                "| Metric | Streams |", "| --- | ---: |",
                "| Lineup | \(summary.streams) |",
                "| Airing now in at least one checked source | \(summary.withCurrentListings) |",
                "| Any listings in 24 hours | \(summary.with24HourListings) |",
                "| Full 24 hours in one source | \(summary.withFull24HourCoverage) |",
                "| Any listings in seven days | \(summary.with7DayListings) |",
                "| Full seven days in one source | \(summary.withFull7DayCoverage) |",
                "| Incomplete source evidence | \(summary.incompleteEvidence) |",
                "| Missing now, still requiring investigation | \(summary.unresolvedMissingNow) |",
                "",
                "Counts describe captured sources, not worldwide guide availability or verified schedule correctness.",
                "No channel names, raw IDs, stream/guide URLs or programme text are exported.",
                "Join ordinal to the parsed local lineup; keep that lineup private.",
                "",
                "## Missing current listings", "",
                "| Lineup ordinal | Evidence complete | Source outcomes |", "| --- | --- | --- |"
            ]
            for channel in channels where !channel.hasCurrentListings {
                let outcomes = channel.sources.map { "\($0.sourceID): \($0.outcome.rawValue)" }.joined(separator: "; ")
                lines.append("| \(channel.ordinal) | \(channel.evidenceComplete) | \(outcomes.isEmpty ? "No sources checked" : outcomes) |")
            }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    public static func evaluate(
        channels: [LiveTVChannel], sources: [Source], at now: Date,
        preferredLanguage: String? = "en"
    ) throws -> Report {
        guard !channels.isEmpty, channels.count <= LiveTVPlaylistParser.maximumEntries,
              Set(channels.map(\.id)).count == channels.count,
              sources.count <= 32, channels.count * max(1, sources.count) <= 1_000_000,
              Set(sources.map(\.id)).count == sources.count,
              sources.allSatisfy({ validSourceID($0.id) }),
              preferredLanguage == nil || validSourceID(preferredLanguage ?? "")
        else { throw AuditError.invalidInput }
        let empty = try coverage(programs: [], at: now)
        var reports: [SourceResult] = []
        var results = Array(repeating: [ChannelSourceResult](), count: channels.count)
        var stationsBySource: [String: Int] = [:]
        for source in sources {
            try Task.checkCancellation()
            guard source.capturedAt.map({ $0.timeIntervalSince1970.isFinite }) ?? true else {
                throw AuditError.invalidInput
            }
            var digest: String?, bytes: Int?, failure: Failure?
            var guide: LiveTVGuideImport?
            var programs: [LiveTVProgram] = []
            var matches: [String: LiveTVGuideMatch] = [:]
            var stationKeys: [String: [String]] = [:]
            switch source.observation {
            case .captured(let data):
                guard source.capturedAt != nil else { throw AuditError.invalidInput }
                digest = fingerprint(data)
                bytes = data.count
                do {
                    let parser = LiveTVXMLTVParser(provider: source.provider, preferredLanguage: preferredLanguage)
                    var retainedTextBytes = 0
                    let parsed = try parser.parseIndexed(
                        data: data, channels: channels, now: now, lookbackDays: 0, lookaheadDays: 7,
                        indexGuideStations: source.matchingPolicy == .sameAccount,
                        sink: { program in
                            guard source.matchingPolicy == .independent else { return }
                            retainedTextBytes += program.title.utf8.count + program.subtitle.utf8.count
                                + (program.details?.retainedTextBytes ?? 0)
                            guard programs.count < LiveTVXMLTVParser.maximumRetainedPrograms,
                                  retainedTextBytes <= LiveTVXMLTVParser.maximumRetainedTextBytes else {
                                throw LiveTVSourceImportError.guideTooLarge
                            }
                            programs.append(program)
                        }
                    )
                    guide = parsed
                    if source.matchingPolicy == .sameAccount {
                        let matching = LiveTVGuideMatcher(provider: source.provider).matching(
                            channels: channels, guideChannels: parsed.guideChannels, trustsGuideIDs: true
                        )
                        matches = matching.assignments
                        for (id, candidates) in matching.channelsByGuideID {
                            for channel in candidates {
                                stationKeys[channel.id, default: []].append(stationKey(source.id, id))
                            }
                        }
                        programs = try parser.accountPrograms(
                            data: data, channels: channels,
                            range: DateInterval(start: now, duration: 7 * 86_400), trustsGuideIDs: true
                        )
                    } else {
                        matches = parsed.matches
                        for (id, match) in matches {
                            stationKeys[id] = [stationKey(source.id, match.guideChannelID)]
                        }
                    }
                } catch let error as LiveTVSourceImportError {
                    if error == .cancelled { throw error }
                    guard error == .invalidGuide || error == .guideTooLarge else { throw error }
                    failure = error == .guideTooLarge ? .resourceLimit : .malformed
                    guide = nil
                    programs = []
                    matches = [:]
                    stationKeys = [:]
                }
            case .failed(let reason): failure = reason
            case .notCaptured: break
            }
            reports.append(SourceResult(
                id: source.id, capturedAt: source.capturedAt, sha256: digest, bytes: bytes,
                matchingPolicy: source.matchingPolicy, provider: source.provider,
                failure: failure, parsed: guide != nil, guideChannelCount: guide?.guideChannelCount,
                sourceProgramCount: guide?.sourceProgramCount, feedStart: guide?.coverageStart, feedEnd: guide?.coverageEnd
            ))
            let grouped = Dictionary(grouping: programs, by: \.channelID)
            stationsBySource[source.id] = Set(stationKeys.values.flatMap { $0 }).count
            for (index, channel) in channels.enumerated() {
                let rows = grouped[channel.id] ?? []
                let coverage = try rows.isEmpty ? empty : Self.coverage(programs: rows, at: now)
                let outcome: Outcome = failure != nil ? .failed : guide == nil ? .notCaptured
                    : matches[channel.id] == nil ? .unmatched
                    : coverage.next7Days.coveredSeconds == 0 ? .matchedNoListings : .listings
                results[index].append(ChannelSourceResult(
                    sourceID: source.id, outcome: outcome,
                    candidateStationKeys: (stationKeys[channel.id] ?? []).sorted(),
                    matchMethod: matches[channel.id].map { methodName($0.method) },
                    programmeCount: rows.count, coverage: coverage
                ))
            }
        }
        let rows = channels.enumerated().map { index, channel in
            let entries = results[index]
            return ChannelResult(
                ordinal: index + 1, channelKey: fingerprint(Data(channel.id.utf8)), sources: entries,
                evidenceComplete: !sources.isEmpty && entries.allSatisfy { $0.outcome != .failed && $0.outcome != .notCaptured },
                hasCurrentListings: entries.contains { $0.coverage.airingNow },
                preferredSourceID: entries.first { $0.outcome == .listings }?.sourceID
            )
        }
        func count(_ predicate: (ChannelSourceResult) -> Bool) -> Int {
            rows.filter { $0.sources.contains(where: predicate) }.count
        }
        return Report(
            schemaVersion: 1, evaluatedAt: now, preferredLanguage: preferredLanguage, sources: reports, channels: rows,
            summary: Summary(
                streams: rows.count, withCurrentListings: count { $0.coverage.airingNow },
                with24HourListings: count { $0.coverage.next24Hours.coveredSeconds > 0 },
                withFull24HourCoverage: count { $0.coverage.next24Hours.gapSeconds == 0 },
                with7DayListings: count { $0.coverage.next7Days.coveredSeconds > 0 },
                withFull7DayCoverage: count { $0.coverage.next7Days.gapSeconds == 0 },
                incompleteEvidence: rows.filter { !$0.evidenceComplete }.count,
                unresolvedMissingNow: rows.filter { !$0.hasCurrentListings }.count,
                matchedStationsBySource: stationsBySource
            )
        )
    }

    public static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func stationKey(_ source: String, _ station: String) -> String {
        fingerprint(Data((source + "\u{0}" + station).utf8))
    }

    private static func validSourceID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 64 && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func methodName(_ method: LiveTVGuideMatchMethod) -> String {
        switch method {
        case .idCase: "idCase"
        case .foreignFeed: "foreignFeed"
        case .iptvOrg: "iptvOrg"
        case .displayName: "displayName"
        case .providerName: "providerName"
        case .verifiedAlias: "verifiedAlias"
        case .nativeID: "nativeID"
        case .exactID: "exactID"
        case .userConfirmed: "userConfirmed"
        }
    }

    public static func coverage(programs: [LiveTVProgram], at now: Date) throws -> Coverage {
        guard now.timeIntervalSince1970.isFinite,
              now.addingTimeInterval(7 * 86_400).timeIntervalSince1970.isFinite,
              programs.allSatisfy({
                  $0.start.timeIntervalSince1970.isFinite && $0.end.timeIntervalSince1970.isFinite
                      && $0.start < $0.end
              }) else { throw AuditError.invalidInput }
        let intervals = programs.map { ($0.start, $0.end) }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        return Coverage(
            airingNow: intervals.contains { $0.0 <= now && now < $0.1 },
            next24Hours: window(intervals, from: now, duration: 86_400),
            next7Days: window(intervals, from: now, duration: 7 * 86_400)
        )
    }

    private static func window(_ intervals: [(Date, Date)], from start: Date, duration: Double) -> Window {
        let end = start.addingTimeInterval(duration)
        var cursor = start
        var covered = 0.0
        var longestGap = 0.0
        for (lower, upper) in intervals {
            let left = max(start, lower), right = min(end, upper)
            guard left < right else { continue }
            if left > cursor { longestGap = max(longestGap, left.timeIntervalSince(cursor)) }
            let uncoveredStart = max(cursor, left)
            if right > uncoveredStart { covered += right.timeIntervalSince(uncoveredStart) }
            cursor = max(cursor, right)
        }
        longestGap = max(longestGap, end.timeIntervalSince(cursor))
        return Window(
            durationSeconds: duration, coveredSeconds: covered,
            gapSeconds: duration - covered, longestGapSeconds: longestGap
        )
    }
}
