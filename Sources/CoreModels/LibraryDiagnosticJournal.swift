import Foundation

public final class LibraryDiagnosticJournal: Sendable {
    public static let shared = LibraryDiagnosticJournal()
    @TaskLocal package static var refreshID: UUID?
    private let buffer = DiagnosticRecordBuffer<Facts>()
    private let history = DiagnosticRecordBuffer<Checkpoint>()
    private let continuing = DiagnosticRecordBuffer<Checkpoint>()
    private let upcoming = DiagnosticRecordBuffer<Checkpoint>()

    public init() {}

    package enum Service: String, Encodable, Sendable {
        case trakt, simkl, wetrakr, mdblist, publicmetadb, anilist, myanimelist, other
    }

    package struct Reason: Encodable, Sendable {
        private let code: String

        package init(_ error: Error) {
            switch error {
            case let error as AppError: code = HandoffDiagnostics.errorCode(error)
            case is CancellationError: code = "cancelled"
            case TrackerHistoryError.incompleteSnapshot: code = "incompleteSnapshot"
            case TrackerHistoryError.invalidObservation: code = "invalidObservation"
            case TrackerHistoryError.scopeChanged: code = "scopeChanged"
            case is DecodingError: code = "decoding"
            case let error as URLError: code = "url:\(error.errorCode)"
            default: code = "unknown"
            }
        }
    }

    package enum Milestone: Encodable, Sendable {
        case admission(enabled: Bool, authorized: Bool, foreground: Bool, services: [Service], retry: Bool, afterWrite: Bool)
        case reading(service: Service)
        case snapshot(service: Service, observations: Int, failure: Reason?)
        case installed(revision: UInt64, observations: Int, fresh: Int, retained: Int, failed: Bool)
        case traktRequests(activity: Int, watches: Int, playback: Int, summaries: Int, finished: Bool)
        case traktValidation(Validation)
        case watchRangeMismatch(expected: Int, known: Int, ranged: Int, missingKnown: Int)
        case watchVerification(movies: Int, episodes: Int, matchesOriginal: Bool, matchesRanges: Bool)
        case traktInvalidRecords(movieWatches: Int, episodeWatches: Int, moviePauses: Int, episodePauses: Int, unsupported: Int)
        case traktDisplayOnly(watches: Int, pauses: Int)
        case traktRead(mode: TraktRead, watchGroupsRead: Int, pauseGroupsRead: Int, bypassPartial: Bool)
        case matching(provider: ProviderKind, revision: UInt64, evidence: Int)
        case inventory(eligible: Int, excluded: Int, indexedLookups: Int, scans: Int, matchedShows: Int, cached: Int)
        case series(counts: SeriesCounts)
        case scanLimit(read: Int, total: Int)
        case matched(candidates: Int, visible: Int, returned: Int, failure: Reason?)
        case interrupted(reason: Reason)
        case home(revision: UInt64?, accounts: Int, continuing: Int, failed: Bool)
        case presentation(continuing: RowState, upcoming: RowState)
        case discovering(accounts: Int, saved: Int)
        case catalog(provider: ProviderKind, trackerRecords: Int?)
        case scanning(pages: Int, series: Int, watching: Int)
        case catalogRead(pages: Int, series: Int, watching: Int, reusedLibraries: Int, failure: Reason?)
        case scheduling(watching: Bool, titles: Int)
        case scheduleResult(watching: Bool, releases: Int, noDates: Int, cancelled: Int, failures: Int, firstError: Reason?)
        case refreshed(releases: Int, failedSources: Int, requestsFailed: Bool)
        case published(releases: Int, hidden: Int, stale: Bool, cached: Bool)
        case homeFilter(counts: ReleaseCounts)
        case superseded
        case cancelled
    }

    package enum TraktRead: String, Encodable, Sendable {
        case complete, cachedComplete, partial, cachedPartial, refreshedPauses, refreshedTitles
    }

    package struct SeriesCounts: Encodable, Sendable {
        var forUpcoming = false
        var trackedGroups = 0
        var episodesWithoutSeriesID = 0
        var indexedTitles = 0
        var verifiedIndexedTitles = 0
        var titlesWithoutIDs = 0
        var unrelatedTitles = 0
        var matched = 0
        var reusedHomeChecks = 0
        var reusedWindows = 0
        var resumes = 0
        var successors = 0
        var caughtUp = 0
        var missingEpisodes = 0
        var noMatchingProgress = 0
        var failed = 0
    }

    package struct ReleaseCounts: Encodable, Equatable, Sendable {
        package var dropped = 0
        var past = 0
        var hidden = 0
        var continuing = 0
        var alreadyPresent = 0
        var duplicate = 0
        var remaining = 0
    }

    package enum RowState: String, Encodable, Sendable {
        case absent, loading, empty, failed, populated
    }

    package struct Validation: Encodable, Sendable {
        private let source: String
        private let reason: String

        package init(_ source: StaticString, _ reason: StaticString) {
            self.source = source.description
            self.reason = reason.description
        }
    }

    private struct Checkpoint: Sendable {
        let source: String?
        let milestone: Milestone
        let refresh: UUID?
        let elapsedMilliseconds: Int?

        init(_ milestone: Milestone, account: String?, refresh: UUID?, since start: ContinuousClock.Instant?) {
            self.milestone = milestone
            self.refresh = refresh
            source = account.map(HandoffDiagnostics.correlationID)
            elapsedMilliseconds = start.map {
                let duration = $0.duration(to: .now).components
                return Int(duration.seconds * 1_000 + duration.attoseconds / 1_000_000_000_000_000)
            }
        }
    }

    package func recordHistory(_ milestone: Milestone, refresh: UUID? = refreshID, since start: ContinuousClock.Instant? = nil) {
        history.append(.init(milestone, account: nil, refresh: refresh, since: start))
    }

    package func recordContinuing(_ milestone: Milestone, account: String? = nil, refresh: UUID? = refreshID,
                                  since start: ContinuousClock.Instant? = nil) {
        continuing.append(.init(milestone, account: account, refresh: refresh, since: start))
    }

    package func recordUpcoming(_ milestone: Milestone, account: String? = nil, refresh: UUID? = refreshID,
                                since start: ContinuousClock.Instant? = nil) {
        upcoming.append(.init(milestone, account: account, refresh: refresh, since: start))
    }

    public func record(_ diagnostic: LibraryLoadDiagnostic) {
        guard !Task.isCancelled else { return }
        let failures = diagnostic.failures.filter { $0.error != .cancelled }
        guard !failures.isEmpty else { return }
        buffer.append(Facts(
            provider: diagnostic.provider, operation: diagnostic.operation,
            failures: failures.prefix(8).map(Failure.init),
            omittedFailures: max(0, failures.count - 8), homeContent: nil
        ))
    }

    public func recordHomeContent(
        source: HomeContentSource, provider: ProviderKind?, start: Int, limit: Int,
        snapshotAvailable: Bool, failure: LibraryLoadDiagnostic.Failure
    ) {
        guard !Task.isCancelled, failure.error != .cancelled else { return }
        buffer.append(Facts(
            provider: provider, operation: .customHomeRowPreview,
            failures: [Failure(failure)], omittedFailures: 0,
            homeContent: HomeContent(
                source: source, start: start, limit: limit, snapshotAvailable: snapshotAvailable
            )
        ))
    }

    private struct HomeContent: Encodable, Sendable {
        let feed: String
        let start: Int
        let limit: Int
        let snapshotAvailable: Bool

        init(source: HomeContentSource, start: Int, limit: Int, snapshotAvailable: Bool) {
            switch source.feed {
            case .collection: feed = "collection"
            case .playlist: feed = "playlist"
            case .library: feed = "library"
            case .recommendation: feed = "recommendation"
            case .server: feed = "server"
            case .mdbList, .publicMDBList: feed = "mdblist"
            case let .home(kind): feed = kind.rawValue
            }
            self.start = start
            self.limit = limit
            self.snapshotAvailable = snapshotAvailable
        }
    }

    private struct Facts: Encodable, Sendable {
        let provider: ProviderKind?
        let operation: LibraryLoadDiagnostic.Operation
        let failures: [Failure]
        let omittedFailures: Int
        let homeContent: HomeContent?
    }

    private struct Failure: Encodable, Sendable {
        let section: LibraryLoadDiagnostic.Section
        let reason: String
        let responses: [ResponseDecodingDiagnostic]
        let paging: [LibraryPagingDiagnostic]
        let transport: [ResponseTransportDiagnostic]
        let http: [ResponseStatusDiagnostic]

        init(_ failure: LibraryLoadDiagnostic.Failure) {
            section = failure.section
            reason = HandoffDiagnostics.errorCode(failure.error)
            responses = failure.responses
            paging = failure.paging
            transport = failure.transport
            http = failure.http
        }
    }

    public struct Export: Encodable, Sendable {
        private let schema = 2
        private let dropped: Int
        private let entries: [ExportEntry]
        private let trackerHistory: Timeline
        private let continueWatching: Timeline
        private let upcoming: Timeline

        fileprivate init(journal: LibraryDiagnosticJournal, scope: DiagnosticExportScope) {
            trackerHistory = Timeline(journal.history, scope: scope)
            continueWatching = Timeline(journal.continuing, scope: scope)
            upcoming = Timeline(journal.upcoming, scope: scope)
            let snapshot = journal.buffer.snapshot()
            dropped = snapshot.dropped
            entries = snapshot.entries.map {
                ExportEntry(ageMilliseconds: scope.ageMilliseconds(for: $0.timestamp),
                            record: scope.alias(for: $0.id.uuidString), facts: $0.value)
            }
        }
    }

    private struct Timeline: Encodable, Sendable {
        struct Entry: Encodable, Sendable {
            let ageMilliseconds: Int?
            let source: String?
            let refresh: String?
            let elapsedMilliseconds: Int?
            let milestone: Milestone
        }
        let dropped: Int
        let entries: [Entry]

        init(_ buffer: DiagnosticRecordBuffer<Checkpoint>, scope: DiagnosticExportScope) {
            let snapshot = buffer.snapshot()
            dropped = snapshot.dropped
            entries = snapshot.entries.map {
                Entry(ageMilliseconds: scope.ageMilliseconds(for: $0.timestamp),
                      source: $0.value.source.map { scope.alias(forDigest: $0) },
                      refresh: $0.value.refresh.map { scope.alias(for: $0.uuidString) },
                      elapsedMilliseconds: $0.value.elapsedMilliseconds, milestone: $0.value.milestone)
            }
        }
    }

    private struct ExportEntry: Encodable, Sendable {
        let ageMilliseconds: Int?
        let record: String
        let facts: Facts
    }

    public func export(scope: DiagnosticExportScope) -> Export {
        Export(journal: self, scope: scope)
    }
}
