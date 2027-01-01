import Foundation
import XCTest
@testable import FeatureLiveTVCore

final class LiveTVGuideCoverageAuditTests: XCTestCase {
    private typealias Audit = LiveTVGuideCoverageAudit
    private let now = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01 00:00 UTC

    func testUnionClipsOverlapsAndPreservesGaps() throws {
        let programs = [program(-1, 1), program(0, 2), program(0, 2), program(3, 4), program(23, 25)]
        let coverage = try Audit.coverage(programs: programs, at: now)
        XCTAssertTrue(coverage.airingNow)
        XCTAssertEqual(coverage.next24Hours.coveredSeconds, 4 * 3_600)
        XCTAssertEqual(coverage.next24Hours.gapSeconds, 20 * 3_600)
        XCTAssertEqual(coverage.next24Hours.longestGapSeconds, 19 * 3_600)
        XCTAssertEqual(coverage.next7Days.coveredSeconds, 5 * 3_600)
        XCTAssertEqual(coverage.next7Days.longestGapSeconds, 143 * 3_600)
    }

    func testHalfOpenBoundariesAndEmptyWindows() throws {
        XCTAssertFalse(try Audit.coverage(programs: [program(-1, 0), program(1, 2)], at: now).airingNow)
        XCTAssertTrue(try Audit.coverage(programs: [program(0, 1)], at: now).airingNow)
        let empty = try Audit.coverage(programs: [], at: now)
        XCTAssertEqual(empty.next24Hours.gapSeconds, 86_400)
        XCTAssertEqual(empty.next7Days.longestGapSeconds, 604_800)
        XCTAssertThrowsError(try Audit.coverage(programs: [program(1, 0)], at: now))
        XCTAssertThrowsError(try Audit.coverage(programs: [], at: Date(timeIntervalSince1970: .nan)))
    }

    func testCanadianVariantsShareOneStationWithoutInflatingStationCount() throws {
        let channels = [
            channel("sd", name: "Maple Toronto SD", guideID: "MapleToronto.ca"),
            channel("hd", name: "Maple Toronto HD", guideID: "MapleToronto.ca")
        ]
        let report = try Audit.evaluate(channels: channels, sources: [source("local", xml(
            stations: ["MapleToronto.ca"], programmes: listing("MapleToronto.ca", 0, 168)
        ))], at: now)
        XCTAssertEqual(report.summary.streams, 2)
        XCTAssertEqual(report.summary.withCurrentListings, 2)
        XCTAssertEqual(report.summary.withFull24HourCoverage, 2)
        XCTAssertEqual(report.summary.withFull7DayCoverage, 2)
        XCTAssertEqual(report.summary.matchedStationsBySource, ["local": 1])
        XCTAssertEqual(report.channels[0].sources[0].matchMethod, "exactID")
        XCTAssertEqual(report.channels[0].sources[0].candidateStationKeys, report.channels[1].sources[0].candidateStationKeys)
    }

    func testCanadianRegionalFrenchAndTimeShiftedFeedsDoNotBorrowNames() throws {
        let channels = [
            channel("toronto", name: "Maple News", guideID: "MapleToronto.ca"),
            channel("vancouver", name: "Maple News", guideID: "MapleVancouver.ca"),
            channel("french", name: "Nouvelles Érable", guideID: "ErableMontreal.ca", language: "fr"),
            channel("shifted", name: "Maple News +1", guideID: "MapleToronto.ca@+1")
        ]
        let document = """
        <tv>
        <channel id="MapleToronto.ca"><display-name>Maple News</display-name></channel>
        <channel id="ErableMontreal.ca"><display-name>Nouvelles Érable</display-name></channel>
        \(listing("MapleToronto.ca", 0, 1))
        \(listing("ErableMontreal.ca", 0, 1))
        </tv>
        """
        let report = try Audit.evaluate(channels: channels, sources: [source("local", document)], at: now)
        XCTAssertEqual(report.channels.map { $0.sources[0].outcome }, [.listings, .unmatched, .listings, .unmatched])
        XCTAssertEqual(report.summary.unresolvedMissingNow, 2)
        XCTAssertEqual(report.summary.matchedStationsBySource["local"], 2)
    }

    func testStaleAndFutureOnlyListingsAreNotCurrentCoverage() throws {
        let report = try Audit.evaluate(
            channels: [channel("old", guideID: "old"), channel("future", guideID: "future"), channel("empty", guideID: "empty")],
            sources: [source("local", xml(stations: ["old", "future", "empty"], programmes:
                listing("old", -48, -47) + listing("future", 30, 31)
            ))], at: now
        )
        XCTAssertEqual(report.channels.map { $0.sources[0].outcome }, [.matchedNoListings, .listings, .matchedNoListings])
        XCTAssertEqual(report.summary.withCurrentListings, 0)
        XCTAssertEqual(report.summary.with24HourListings, 0)
        XCTAssertEqual(report.summary.with7DayListings, 1)
        XCTAssertEqual(report.summary.unresolvedMissingNow, 3)
        XCTAssertEqual(report.summary.incompleteEvidence, 0, "Checked does not mean explained")
        XCTAssertEqual(report.sources[0].feedStart, now.addingTimeInterval(-48 * 3_600))
    }

    func testFailedUnrequestedAndMalformedSourcesStayVisibleAlongsideSuccess() throws {
        let report = try Audit.evaluate(channels: [channel("one", guideID: "one")], sources: [
            .init(id: "provider", capturedAt: now, observation: .failed(.authentication)),
            .init(id: "pending", capturedAt: nil, observation: .notCaptured),
            source("broken", "<tv>" + listing("one", 0, 1)),
            source("local", xml(stations: ["one"], programmes: listing("one", 0, 1)))
        ], at: now)
        XCTAssertEqual(report.channels[0].sources.map(\.outcome), [.failed, .notCaptured, .failed, .listings])
        XCTAssertEqual(report.sources.map(\.failure), [.authentication, nil, .malformed, nil])
        XCTAssertEqual(report.summary.withCurrentListings, 1)
        XCTAssertEqual(report.summary.incompleteEvidence, 1)
        XCTAssertEqual(report.channels[0].preferredSourceID, "local")
        XCTAssertEqual(report.channels[0].sources[2].programmeCount, 0, "Discard partial parse output")
    }

    func testNoSourcesIsUnknownNotEvidenceOfNoGuide() throws {
        let report = try Audit.evaluate(channels: [channel("one", guideID: "one")], sources: [], at: now)
        XCTAssertEqual(report.summary.incompleteEvidence, 1)
        XCTAssertEqual(report.summary.unresolvedMissingNow, 1)
        XCTAssertNil(report.channels[0].preferredSourceID)
        XCTAssertTrue(report.markdown.contains("No sources checked"))
    }

    func testSeparateSourcesNeverManufactureContinuousCoverage() throws {
        let report = try Audit.evaluate(channels: [channel("one", guideID: "one")], sources: [
            source("first", xml(stations: ["one"], programmes: listing("one", 0, 12))),
            source("second", xml(stations: ["one"], programmes: listing("one", 12, 24)))
        ], at: now)
        XCTAssertEqual(report.channels[0].preferredSourceID, "first")
        XCTAssertEqual(report.summary.with24HourListings, 1)
        XCTAssertEqual(report.summary.withFull24HourCoverage, 0)
        XCTAssertEqual(report.channels[0].sources.map { $0.coverage.next24Hours.coveredSeconds }, [43_200, 43_200])
    }

    func testSameAccountModeUsesProductionFoldedIDReader() throws {
        let data = Data(xml(stations: ["Station", "STATION"], programmes: listing("STATION", 0, 2)).utf8)
        let channels = [channel("english", name: "Different names", guideID: "Station"),
                        channel("french", name: "Noms différents", guideID: " station ", language: "fr")]
        let report = try Audit.evaluate(channels: channels, sources: [
            .init(id: "provider", capturedAt: now, observation: .captured(data), matchingPolicy: .sameAccount)
        ], at: now)
        let production = try LiveTVXMLTVParser(preferredLanguage: "en").accountPrograms(
            data: data, channels: channels, range: DateInterval(start: now, duration: 7 * 86_400), trustsGuideIDs: true
        )
        XCTAssertEqual(report.summary.withCurrentListings, 2)
        XCTAssertEqual(report.channels.map { $0.sources[0].programmeCount }.reduce(0, +), production.count)
        XCTAssertTrue(report.channels.allSatisfy { $0.sources[0].candidateStationKeys.count == 2 })
        XCTAssertEqual(report.channels[0].sources[0].coverage.next24Hours.coveredSeconds, 7_200)
    }

    func testReportIsDeterministicAndDoesNotExportPrivateFeedText() throws {
        let secret = "private-account-secret"
        let channels = [channel(secret, name: secret, guideID: "one")]
        let sources = [source("local", xml(stations: ["one"], programmes: listing("one", 0, 1, title: secret)))]
        let first = try Audit.evaluate(channels: channels, sources: sources, at: now)
        let second = try Audit.evaluate(channels: channels, sources: sources, at: now)
        XCTAssertEqual(try first.json(), try second.json())
        let text = String(decoding: try first.json(), as: UTF8.self) + first.markdown
        XCTAssertFalse(text.contains(secret))
        XCTAssertFalse(text.contains("https://"))
        XCTAssertFalse(text.contains("token="))
        XCTAssertEqual(first.sources[0].sha256?.count, 64)
        XCTAssertEqual(first.channels[0].channelKey.count, 64)
        XCTAssertEqual(first.channels[0].ordinal, 1)
    }

    func testInvalidIdentifiersAndDuplicateInputsFailClosed() throws {
        let one = channel("one", guideID: "one")
        XCTAssertThrowsError(try Audit.evaluate(channels: [one, one], sources: [], at: now))
        XCTAssertThrowsError(try Audit.evaluate(channels: [one], sources: [source("https://secret", "<tv/>")], at: now))
        XCTAssertThrowsError(try Audit.evaluate(channels: [one], sources: [source("same", "<tv/>"), source("same", "<tv/>")], at: now))
        XCTAssertThrowsError(try Audit.evaluate(channels: [one], sources: [
            .init(id: "missing-time", capturedAt: nil, observation: .captured(Data("<tv/>".utf8)))
        ], at: now))
    }

    func testCancellationDoesNotProduceAnEmptyReport() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try Audit.evaluate(
                channels: [channel("one", guideID: "one")], sources: [source("local", "<tv/>")], at: now
            )
        }
        do {
            _ = try await task.value
            XCTFail("Cancellation must propagate")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    private func channel(_ id: String, name: String = "Maple", guideID: String, language: String = "en") -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: 1, name: name, category: "Canada", symbol: "tv", accent: 0, source: .iptv,
            tagline: "", streamURL: URL(string: "https://stream.example.invalid/live?token=private-token"),
            guideID: guideID, language: language, country: "CA"
        )
    }

    private func program(_ start: Double, _ end: Double) -> LiveTVProgram {
        LiveTVProgram(
            id: "\(start)-\(end)", channelID: "one", title: "Synthetic programme", subtitle: "",
            start: now.addingTimeInterval(start * 3_600), end: now.addingTimeInterval(end * 3_600)
        )
    }

    private func source(_ id: String, _ xml: String) -> Audit.Source {
        .init(id: id, capturedAt: now, observation: .captured(Data(xml.utf8)))
    }

    private func xml(stations: [String], programmes: String) -> String {
        "<tv>" + stations.map { "<channel id=\"\($0)\"><display-name>\($0)</display-name></channel>" }.joined() + programmes + "</tv>"
    }

    private func listing(_ station: String, _ start: Double, _ end: Double, title: String = "Synthetic programme") -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "yyyyMMddHHmmss Z"
        let from = format.string(from: now.addingTimeInterval(start * 3_600))
        let to = format.string(from: now.addingTimeInterval(end * 3_600))
        return "<programme channel=\"\(station)\" start=\"\(from)\" stop=\"\(to)\"><title>\(title)</title></programme>"
    }
}
