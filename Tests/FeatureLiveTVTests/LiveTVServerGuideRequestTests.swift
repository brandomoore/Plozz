#if DEBUG && canImport(SwiftUI)
import FeatureLiveTVCore
import Foundation
import Observation
import SwiftUI
import XCTest
@testable import FeatureLiveTV

@MainActor
final class LiveTVServerGuideRequestTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testRepeatedDeepGuideNeighborhoodLookupStaysBounded() {
        let model = model(count: 100_000)
        let rows = model.guideRowIDs
        let start = ContinuousClock.now
        for index in 99_700..<99_900 {
            let channels = LiveTVServerGuideRequest.nearbyChannelIDs(
                rows: rows, anchorIndex: model.guideRowIndex(near: rows[index]), limit: 48
            )
            XCTAssertEqual(channels.count, 48)
            XCTAssertEqual(channels.first, "channel-\(index - 3)")
        }
        let elapsed = start.duration(to: .now)
        print("Live TV guide neighborhoods: rows=100000 lookups=200 elapsed=\(elapsed)")
        XCTAssertLessThan(elapsed, .milliseconds(100),
                          "Guide movement must not walk the entire lineup on every view update")
    }

    func testFirstMiddleAndLastViewportsStayBounded() throws {
        let rows = rows(count: 100)
        let references = references(for: rows)
        for (anchor, expected) in [(0, 0..<16), (50, 47..<63), (99, 84..<100)] {
            let request = try XCTUnwrap(request(rows: rows, anchorIndex: anchor, references: references))
            XCTAssertEqual(request.channels.map(\.id), expected.map { "channel-\($0)" })
            XCTAssertLessThanOrEqual(request.channels.count, LiveTVServerGuideRequest.rowLimit)
        }
    }

    /// The anchor is the top visible row; the request reaches every row of a full guide screen below it.
    func testARequestCoversAFullScreenBelowTheTopVisibleRow() throws {
        let rows = rows(count: 100)
        let request = try XCTUnwrap(request(rows: rows, anchorIndex: 40, references: references(for: rows)))
        let ids = Set(request.channels.map(\.id))
        for row in 40..<(40 + LiveTVServerGuideRequest.rowsOnScreen) {
            XCTAssertTrue(ids.contains("channel-\(row)"), "row \(row) is on screen and must be requested")
        }
    }

    /// Back can put the playing channel's row at the top, the middle or the bottom of the screen.
    func testBehindThePlayerARequestCoversAFullScreenEitherSideOfThePlayingRow() throws {
        let rows = rows(count: 100)
        let onScreen = LiveTVServerGuideRequest.rowsOnScreen
        let request = try XCTUnwrap(LiveTVServerGuideRequest(
            rows: rows, anchorIndex: 40, references: references(for: rows), enabledSourceIDs: ["source"],
            from: start, to: start.addingTimeInterval(21_600), rowsAbove: onScreen))
        let ids = Set(request.channels.map(\.id))
        #if os(tvOS)
        for row in (40 - onScreen)..<(40 + onScreen) {
            XCTAssertTrue(ids.contains("channel-\(row)"), "row \(row) can be on screen after Back")
        }
        #endif
        XCTAssertLessThanOrEqual(ids.count, 2 * onScreen + 1)
    }

    #if os(tvOS)
    func testTheGuideLoadsWhileVisibleAndKeepsItsRowsReadyBehindThePlayer() {
        typealias Phase = PrototypeGuideLoads.Phase
        XCTAssertEqual(Phase(isPresented: true, isBehindPlayer: false, isSceneActive: true), .visible)
        XCTAssertEqual(Phase(isPresented: false, isBehindPlayer: true, isSceneActive: true), .behindPlayer)
        XCTAssertEqual(Phase(isPresented: false, isBehindPlayer: false, isSceneActive: true), .idle)
        XCTAssertEqual(Phase(isPresented: true, isBehindPlayer: true, isSceneActive: false), .idle)
    }

    /// A guide opened straight into a full-screen channel showed only that channel's programme for seconds after Back,
    /// because nothing had been read behind the player. Saved rows are read there, and the provider is left alone.
    func testBehindThePlayerSavedRowsAreReadBeforeBackWithoutAskingTheProvider() async throws {
        let rows = rows(count: 100)
        let refs = references(for: rows)
        let viewport = PrototypeGuideViewport()
        let log = GuideLoadLog()
        let start = start
        let hour = GuideStart(start)
        let view = PrototypeGuideLoads(
            viewport: viewport,
            requests: { _ in
                .init(saved: LiveTVServerGuideRequest(
                    rows: rows, anchorIndex: 50, references: refs, enabledSourceIDs: ["source"],
                    from: hour.value, to: hour.value.addingTimeInterval(21_600), rowsAbove: 12
                ).map { .init(window: $0, preparationRevision: 0) }, server: nil, cached: nil, library: nil)
            },
            loadSaved: { if let id = $0?.channels.first?.id { log.saved.append(id) } },
            loadServer: { _, _, _ in log.started.append("asked"); return true },
            loadRest: { if $0 != nil { log.rest.append("asked") } },
            loadCached: { _ in }, loadLibrary: { _ in })
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
        window.frame = CGRect(x: 0, y: 0, width: 1_920, height: 1_080)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        try await wait { log.saved.last == "channel-38" }
        let before = log.saved.count
        hour.value = start.addingTimeInterval(1_800)
        try await wait { log.saved.count > before }
        XCTAssertEqual(log.started, [])
        XCTAssertEqual(log.rest, [])
    }
    #endif

    func testSmallCatalogDoesNotRequestOutsideItsRows() throws {
        let rows = rows(count: 3)
        let request = try XCTUnwrap(request(rows: rows, anchorIndex: 2, references: references(for: rows)))
        XCTAssertEqual(request.channels.map(\.id), rows.map(\.channelID))
    }

    func testOnlyServerChannelsInTheNeighborhoodAreRequested() throws {
        let rows = rows(count: 100)
        let references = references(for: [rows[0], rows[50], rows[99]])
        let request = try XCTUnwrap(request(rows: rows, anchorIndex: 50, references: references))
        XCTAssertEqual(request.channels.map(\.id), ["channel-50"])
        XCTAssertNil(self.request(rows: rows, anchorIndex: 20, references: references))
        XCTAssertNil(self.request(rows: [], references: references))
    }

    func testRepeatedFavoritesAndRecentRowsDoNotDuplicateRequests() throws {
        let rows = [
            LiveTVGuideRowID(channelID: "channel-0", section: .recent),
            LiveTVGuideRowID(channelID: "channel-0", section: .favorites),
            LiveTVGuideRowID(channelID: "channel-0"),
            LiveTVGuideRowID(channelID: "channel-1")
        ]
        let references = references(for: Array(rows.suffix(2)))
        let request = try XCTUnwrap(request(rows: rows, references: references))
        XCTAssertEqual(request.channels.map(\.id), ["channel-0", "channel-1"])
    }

    func testRemovedSectionAnchorKeepsItsChannelNeighborhood() throws {
        let model = model(count: 100)
        let rows = model.guideRowIDs
        let request = try XCTUnwrap(request(
            rows: rows,
            anchorIndex: model.guideRowIndex(near: .init(channelID: "channel-50", section: .favorites)),
            references: references(for: rows)
        ))
        XCTAssertEqual(request.channels.first?.id, "channel-47")
        XCTAssertTrue(request.channels.contains { $0.id == "channel-50" })
    }

    func testAuthorizationAndTimeWindowChangesInvalidateTaskIdentity() throws {
        let rows = rows(count: 1)
        let first = try XCTUnwrap(request(rows: rows, references: references(for: rows)))
        let refreshed = try XCTUnwrap(request(
            rows: rows, references: references(for: rows, authorizationID: "refreshed")
        ))
        let later = try XCTUnwrap(LiveTVServerGuideRequest(
            rows: rows, anchorIndex: nil, references: references(for: rows), enabledSourceIDs: ["source"],
            from: start.addingTimeInterval(86_400), to: start.addingTimeInterval(108_000)
        ))
        XCTAssertNotEqual(first, refreshed)
        XCTAssertNotEqual(first, later)
        XCTAssertEqual(first, request(rows: rows, references: references(for: rows)))
        XCTAssertEqual(first.to.timeIntervalSince(first.from), 21_600)
    }

    func testScrollingFinishesTheCurrentFetchThenLoadsOnlyTheLatestViewportWithoutTuning() throws {
        let rows = rows(count: 100)
        let refs = references(for: rows)
        let requests = try [0, 20, 50, 90].map { anchor in
            LiveTVServerGuideWork.Request(window: try XCTUnwrap(request(
                rows: rows, anchorIndex: anchor, references: refs)), preparationRevision: 0)
        }
        var work = LiveTVServerGuideWork()
        work.update(requests[0])
        work.update(requests[1]) // Movement during debounce does not start an obsolete fetch.
        XCTAssertFalse(work.begin(requests[0]))
        XCTAssertTrue(work.begin(requests[1]))
        work.update(requests[2])
        work.update(requests[3])
        XCTAssertEqual(work.scheduled, requests[1])
        work.finish(requests[1])
        XCTAssertEqual(work.scheduled, requests[3])
        XCTAssertTrue(work.begin(requests[3]))
        work.finish(requests[3])
        XCTAssertNil(work.scheduled)
    }

    #if os(tvOS)
    /// The mounted Apple TV guide loads, not only the scheduler: rows moved while a cold guide downloads must not cancel
    /// that download, saved rows still follow each move, and the newest rows load next (#563).
    func testMountedGuideKeepsAColdDownloadAliveWhileRowsMove() async throws {
        let rows = rows(count: 100)
        let refs = references(for: rows)
        let viewport = PrototypeGuideViewport()
        viewport.setRow(rows[0])
        let log = GuideLoadLog()
        let start = start
        let view = PrototypeGuideLoads(
            viewport: viewport,
            requests: { top in
                let window = LiveTVServerGuideRequest(
                    rows: rows, anchorIndex: top.flatMap { rows.firstIndex(of: $0) }, references: refs,
                    enabledSourceIDs: ["source"], from: start, to: start.addingTimeInterval(21_600)
                ).map { LiveTVServerGuideWork.Request(window: $0, preparationRevision: 0) }
                return .init(saved: window, server: window, cached: nil, library: nil)
            },
            loadSaved: { if let id = $0?.channels.first?.id { log.saved.append(id) } },
            loadServer: { request, begin, isLatest in
                // The guide's own debounce: SwiftUI restarts a new view's task once while it mounts.
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, begin(), let id = request.window.channels.first?.id else { return false }
                log.started.append(id)
                while log.holdsDownload, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
                if Task.isCancelled { log.cancelled.append(id); return false }
                return isLatest()
            },
            loadRest: { if let id = $0?.channels.first?.id { log.rest.append(id) } },
            loadCached: { _ in }, loadLibrary: { _ in })
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: .zero)
        window.frame = CGRect(x: 0, y: 0, width: 1_920, height: 1_080)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        try await wait { log.started == ["channel-0"] }
        for index in [20, 50] {
            viewport.setRow(rows[index])
            try await wait { log.saved.last == "channel-\(index - 3)" }
        }
        XCTAssertEqual(log.started, ["channel-0"])
        XCTAssertEqual(log.cancelled, [])
        XCTAssertEqual(log.rest, [])
        log.holdsDownload = false
        try await wait { log.rest == ["channel-47"] }
        XCTAssertEqual(log.started, ["channel-0", "channel-47"])
        XCTAssertEqual(log.cancelled, [])
    }

    private func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    #endif

    func testReloadedLineupRechecksUnchangedVisibleRowsAfterPendingFetchFinishes() throws {
        let rows = rows(count: 30)
        let refs = references(for: rows)
        func viewport(_ refreshes: [String: Date]) throws -> LiveTVServerGuideWork.Request {
            let window = try XCTUnwrap(LiveTVServerGuideRequest(
                rows: rows, anchorIndex: 20, references: refs, enabledSourceIDs: ["source"],
                from: start, to: start.addingTimeInterval(21_600), catalogRefreshes: refreshes
            ))
            return .init(window: window, preparationRevision: 0)
        }
        let first = try viewport([:])
        XCTAssertEqual(first, try viewport(["other": start]))
        var work = LiveTVServerGuideWork()
        work.update(first)
        XCTAssertTrue(work.begin(first))
        let refreshed = try viewport(["source": start])
        work.update(refreshed)
        XCTAssertEqual(work.scheduled, first)
        work.finish(first)
        XCTAssertEqual(work.scheduled, refreshed)
    }

    func testGuideDepartureAndAuthorizationChangesDoNotKeepObsoleteWorkAlive() throws {
        let rows = rows(count: 12)
        func scoped(_ authorization: String) throws -> LiveTVServerGuideWork.Request {
            .init(window: try XCTUnwrap(request(rows: rows, references: references(
                for: rows, authorizationID: authorization))), preparationRevision: 0)
        }
        let first = try scoped("first"), second = try scoped("second")
        var work = LiveTVServerGuideWork()
        work.update(first)
        XCTAssertTrue(work.begin(first))
        work.update(second)
        work.finish(first)
        XCTAssertEqual(work.scheduled, second)
        XCTAssertTrue(work.begin(second))
        work.update(nil)
        work.finish(second)
        XCTAssertNil(work.scheduled)
    }

    func testDisabledServerSourcesAreExcludedWithinTheWindow() throws {
        let rows = rows(count: 100)
        var references = references(for: rows)
        references["channel-1"] = LiveTVServerChannelReference(
            sourceID: "disabled", accountID: "account", authorizationID: "authorization", channelID: "channel-1"
        )
        let value = try XCTUnwrap(request(rows: rows, references: references))
        XCTAssertEqual(value.channels.map(\.id), ["channel-0"] + (2..<LiveTVServerGuideRequest.rowLimit).map { "channel-\($0)" })
        XCTAssertNil(LiveTVServerGuideRequest(
            rows: rows, anchorIndex: nil, references: references, enabledSourceIDs: [],
            from: start, to: start.addingTimeInterval(21_600)
        ))
    }

    func testInvalidAnchorIndicesFallBackToTheFirstWindow() {
        let rows = rows(count: 100)
        for index in [-1, 100, Int.max] {
            XCTAssertEqual(
                LiveTVServerGuideRequest.nearbyChannelIDs(rows: rows, anchorIndex: index, limit: 12),
                (0..<12).map { "channel-\($0)" }
            )
        }
    }

    private func model(count: Int) -> LiveTVModel {
        LiveTVModel(channels: (0..<count).map { index in
            LiveTVChannel(
                id: "channel-\(index)", number: index, name: "Channel \(index)", category: "News",
                symbol: "tv", accent: 0, source: .iptv, tagline: ""
            )
        })
    }

    private func rows(count: Int) -> [LiveTVGuideRowID] {
        (0..<count).map { LiveTVGuideRowID(channelID: "channel-\($0)") }
    }

    private func references(
        for rows: [LiveTVGuideRowID], authorizationID: String = "authorization"
    ) -> [String: LiveTVServerChannelReference] {
        Dictionary(uniqueKeysWithValues: rows.map { row in
            (row.channelID, LiveTVServerChannelReference(
                sourceID: "source", accountID: "account", authorizationID: authorizationID,
                channelID: row.channelID
            ))
        })
    }

    private func request(
        rows: [LiveTVGuideRowID], anchorIndex: Int? = nil,
        references: [String: LiveTVServerChannelReference]
    ) -> LiveTVServerGuideRequest? {
        LiveTVServerGuideRequest(
            rows: rows, anchorIndex: anchorIndex, references: references, enabledSourceIDs: ["source"],
            from: start, to: start.addingTimeInterval(21_600)
        )
    }

    /// After the screen's rows, the rest of the guide's server channels load nearest first, so rows are filled before they
    /// are scrolled to; channels of other sources and repeats are left out.
    func testTheRestOfTheGuideLoadsNearestFirst() {
        let rows = (0..<8).map { LiveTVGuideRowID(channelID: "c\($0)") } + [LiveTVGuideRowID(channelID: "c4", section: .favorites)]
        var references = [String: LiveTVServerChannelReference]()
        for index in 0..<8 where index != 6 {
            references["c\(index)"] = LiveTVServerChannelReference(
                sourceID: index == 7 ? "other" : "server", accountID: "a", authorizationID: "z", channelID: "n\(index)")
        }
        let rest = LiveTVServerGuideRequest.remainingChannelIDs(
            rows: rows, requested: ["c3", "c4"], references: references, enabledSourceIDs: ["server"])
        XCTAssertEqual(rest, ["c2", "c1", "c5", "c0"])
    }

    /// A large lineup is filled around the screen only: filling all of it would push the screen's own coverage out.
    func testALargeLineupIsFilledOnlyAroundTheScreen() {
        let rows = rows(count: 56_000)
        let requested = (30_000..<30_016).map { "channel-\($0)" }
        let rest = LiveTVServerGuideRequest.remainingChannelIDs(
            rows: rows, requested: requested, references: references(for: rows), enabledSourceIDs: ["source"])
        XCTAssertEqual(rest.count, LiveTVServerGuideRequest.prefetchChannelLimit)
        XCTAssertEqual(rest.first, "channel-29999")
        XCTAssertTrue(rest.contains("channel-30016"))
        XCTAssertTrue(Set(rest).isDisjoint(with: requested))
    }
}

#if os(tvOS)
@MainActor
private final class GuideLoadLog {
    var saved: [String] = []
    var started: [String] = []
    var cancelled: [String] = []
    var rest: [String] = []
    var holdsDownload = true
}

@MainActor
@Observable
private final class GuideStart {
    var value: Date
    init(_ value: Date) { self.value = value }
}
#endif
#endif
