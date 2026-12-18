import AppKit
import CoreModels
import CoreSecureStore
import FeatureAuthCore
import SharedRendering
import SwiftUI
import XCTest
@testable import AppShellMac
@testable import EnginePlozzigenMac

@MainActor
final class MacHeroPlaybackTests: XCTestCase {
    func testIncomingLinkWaitsForUnlockAndRejectsReplacedViewerAndWrongOwner() async throws {
        let listener = try LoopbackHTTPServer { request in
            if request.target.contains("/Items/local") || request.target.contains("Ids=local") {
                let movie = #"{"Id":"local","Name":"Daybreak","Type":"Movie"}"#
                return request.target.contains("Ids=local") ? .json(#"{"Items":[\#(movie)]}"#) : .json(movie)
            }
            return .json(#"{"Items":[]}"#)
        }
        let session = try await session(using: listener)
        let viewer = try XCTUnwrap(session.viewer)
        let root = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); session.closePlayer(); session.library?.deactivate() }
        let url = try XCTUnwrap(MediaDeepLink.itemURL(accountID: root.account.mediaLinkSourceID, itemID: "local"))
        let links = session.mediaLinks
        links.receive(url, in: session)
        XCTAssertNil(links.request)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        links.update(in: session)
        var opened: [MediaItem] = []
        await links.resolve(in: session) { opened.append($0) }
        XCTAssertEqual(opened.map(\.id), ["local"])
        XCTAssertEqual(opened.first?.sourceAccountID, root.account.id)
        XCTAssertNil(session.player)
        links.receive(try XCTUnwrap(MediaDeepLink.itemURL(accountID: "wrong", itemID: "local")), in: session)
        await links.resolve(in: session) { _ in XCTFail("A foreign source was selected") }
        XCTAssertNotNil(session.failure)
        session.failure = nil
        links.receive(url, in: session)
        session.select(profile: session.profileID)
        await links.resolve(in: session) { _ in XCTFail("The previous activation delivered a link") }
        XCTAssertFalse(links.active)
        try await session.setProfilePIN("4567")
        session.lockCurrentProfile()
        session.select(profile: session.profileID)
        let request = try XCTUnwrap(session.unlockRequest)
        links.receive(try XCTUnwrap(URL(string: url.absoluteString + "?play")), in: session)
        XCTAssertNil(links.request)
        try await session.unlock(request, pin: "4567")
        links.update(in: session)
        await links.resolve(in: session) { opened.append($0) }
        XCTAssertEqual(opened.map(\.id), ["local", "local"])
        XCTAssertTrue(session.busy)
        links.receive(url, in: session)
        links.cancel()
        XCTAssertFalse(links.active)
    }

    private func session(using listener: LoopbackHTTPServer) async throws -> MacSession {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            await listener.stop()
        }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: suite, name: "Cinema", baseURL: try await listener.start(), provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        session.viewer?.playback.settings.versionSelectionMode = .serverOrder
        return session
    }

    func testLabelUsesOnlyMatchingHistoryWithoutFetching() async throws {
        let listener = try LoopbackHTTPServer { _ in .init(status: 404) }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let account = library.account.id
        let series = MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: account).taggingLibrary("tv")
        let season = MediaItem(id: "two", title: "Season 2", kind: .season, seasonNumber: 2, seriesID: "show",
                               sourceAccountID: account).taggingLibrary("tv")
        let target = MediaItem(id: "next", title: "Next", kind: .episode, seasonNumber: 2, episodeNumber: 3,
                               seriesID: "show", seasonID: "two", resumePosition: 300, sourceAccountID: account)
        var container = target
        container.id = "show"
        var external = target
        external.versions = [MediaVersion(id: "link", container: "strmlnk")]
        var stale = target
        stale.isPlayed = true
        library.continuing = [target.taggingSource("other"), target.taggingLibrary("another"), external, container, stale]
        XCTAssertNil(MacHeroPlayback.knownTarget(for: series, session: session))
        XCTAssertNil(MacHeroPlayback.knownTarget(for: season, session: session))
        var differentSeason = target
        differentSeason.seasonID = "other"
        library.continuing.append(differentSeason)
        XCTAssertNil(MacHeroPlayback.knownTarget(for: season, session: session))
        library.continuing.append(target)
        let known = try XCTUnwrap(MacHeroPlayback.knownTarget(for: season, session: session))
        XCTAssertEqual(known.resumePosition, 300)
        XCTAssertEqual(known.libraryID, "tv")
        let requests = await listener.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testMountedCatalogHeroPlaysOnlyTheVerifiedLocalID() async throws {
        let movie = #"{"Id":"local","Name":"Daybreak","Type":"Movie","ProviderIds":{"Tmdb":"42"},"RunTimeTicks":62400000000,"UserData":{"PlaybackPositionTicks":4200000000}}"#
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path == "/Users/viewer/Items", request.target.contains("searchTerm=") || request.target.contains("Ids=local") {
                return .json(#"{"Items":[\#(movie)],"TotalRecordCount":1}"#)
            }
            if path == "/Users/viewer/Items/local" { return .json(movie) }
            if path == "/Items/local/PlaybackInfo" {
                return .json(#"{"MediaSources":[{"Id":"file","Container":"mp4","SupportsDirectPlay":true}]}"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        let seed = MediaItem(id: "catalog", title: "Daybreak", originalLanguage: "en", kind: .movie, providerIDs: ["Tmdb": "42"],
                             locallyValidatedPlayableSource: false, sourceAccountID: library.account.id)
        let size = CGSize(width: 760, height: 480)
        let window = offscreenWindow(size: size)
        let host = NSHostingView(rootView: ScrollView {
            MacHomeCarousel(titles: [seed], settings: .default, obscured: false, reduceMotion: true,
                            selectedID: .constant(seed.stablePresentationID))
        }.environment(session).environment(\.colorScheme, .dark).environment(\.appearsActive, true)
            .environment(\._accessibilityReduceTransparency, true).background(.black))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        defer { session.cancelPreparation(); session.closePlayer(); window.close(); library.deactivate() }
        let top = DesktopHomeHero.height(in: size.height) - 54
        let point = CGPoint(x: DesktopMediaRailLayout.pageInset + 95, y: host.isFlipped ? top : size.height - top)
        let deadline = ContinuousClock.now + .seconds(5)
        while true {
            await Task.yield()
            let image = try renderedShelf(host)
            let scale = CGFloat(image.pixelsWide) / size.width
            let visible = (0..<40).filter { offset in
                let x = Int((point.x + CGFloat(offset) - 20) * scale)
                return (image.colorAt(x: x, y: Int((top - 9) * scale))?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0) > 0.5
            }.count > 30
            if visible || ContinuousClock.now >= deadline {
                let shot = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                                         uniformTypeIdentifier: "public.png")
                shot.name = "Verified-Resume"
                shot.lifetime = .keepAlways
                add(shot)
                guard visible else { return XCTFail("The verified movie never gained Resume") }
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try click(window, at: host.convert(point, to: nil))
        while session.busy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let requests = await listener.requests
        XCTAssertTrue(requests.contains { $0.target.hasPrefix("/Items/local/PlaybackInfo") })
        XCTAssertFalse(requests.contains { $0.target.contains("/catalog") || $0.target.contains("Ids=catalog") })
        XCTAssertEqual(session.player?.volume, 0)
    }

    func testSeriesFindsProgressWhenSeasonSummariesOmitIt() async throws {
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path == "/Users/viewer/Items", request.target.contains("ParentId=show") {
                return .json("""
                {"Items":[{"Id":"one","Type":"Season","SeriesId":"show","Name":"One","IndexNumber":1},
                          {"Id":"two","Type":"Season","SeriesId":"show","Name":"Two","IndexNumber":2}]}
                """)
            }
            if path == "/Shows/show/Episodes", request.target.contains("SeasonId=one") {
                return .json("""
                {"Items":[{"Id":"wrong","Type":"Episode","SeriesId":"different","SeasonId":"one","IndexNumber":1,"Name":"Other"},
                          {"Id":"next","Type":"Episode","SeriesId":"show","SeasonId":"one","IndexNumber":3,"Name":"Next"},
                          {"Id":"seen","Type":"Episode","SeriesId":"show","SeasonId":"one","IndexNumber":2,"Name":"Seen",
                           "UserData":{"Played":true}}]}
                """)
            }
            if path == "/Shows/show/Episodes", request.target.contains("SeasonId=two") {
                return .json(#"{"Items":[{"Id":"resume","Type":"Episode","SeriesId":"show","SeasonId":"two","Name":"Resume","IndexNumber":2,"RunTimeTicks":24000000000,"UserData":{"PlaybackPositionTicks":6000000000}}]}"#)
            }
            if path == "/Users/viewer/Items", request.target.contains("Ids=resume") {
                return .json(#"{"Items":[{"Id":"resume","Type":"Episode","SeriesId":"show","SeasonId":"two","Name":"Resume"}]}"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); session.closePlayer(); library.deactivate() }
        let series = MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: library.account.id)
        let playback = MacHeroPlayback()
        await playback.play(series, session: session, quality: .original)
        XCTAssertFalse(playback.resolving)
        let deadline = ContinuousClock.now + .seconds(5)
        while session.busy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let requests = await listener.requests
        XCTAssertEqual(requests.filter { $0.target.hasPrefix("/Shows/show/Episodes") }.count, 2)
        XCTAssertTrue(requests.contains { $0.target.contains("Ids=resume") })
        XCTAssertFalse(requests.contains { $0.target.contains("Ids=show") || $0.target.contains("Ids=one") })
    }

    func testCompletedSeriesChoosesFinaleWithOneSeasonRead() async throws {
        try await checkCompletedSeries(detail: false, expected: "finale")
    }

    func testCompletedSeriesStillRestartsFromDetail() async throws {
        try await checkCompletedSeries(detail: true, expected: "pilot")
    }

    private func checkCompletedSeries(detail: Bool, expected: String) async throws {
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path == "/Users/viewer/Items", request.target.contains("ParentId=show") {
                return .json("""
                {"Items":[{"Id":"one","Type":"Season","SeriesId":"show","Name":"One","IndexNumber":1,"UserData":{"Played":true}},
                          {"Id":"two","Type":"Season","SeriesId":"show","Name":"Two","IndexNumber":2,"UserData":{"Played":true}}]}
                """)
            }
            if path == "/Shows/show/Episodes", request.target.contains("SeasonId=one") {
                return .json("""
                {"Items":[{"Id":"pilot","Type":"Episode","SeriesId":"show","SeasonId":"one","IndexNumber":1,
                           "Name":"Pilot","UserData":{"Played":true}},
                          {"Id":"later","Type":"Episode","SeriesId":"show","SeasonId":"one","IndexNumber":2,
                           "Name":"Later","UserData":{"Played":true}}]}
                """)
            }
            if path == "/Shows/show/Episodes", request.target.contains("SeasonId=two") {
                return .json("""
                {"Items":[{"Id":"finale","Type":"Episode","SeriesId":"show","SeasonId":"two","IndexNumber":2,
                           "Name":"Finale","UserData":{"Played":true}},
                          {"Id":"earlier","Type":"Episode","SeriesId":"show","SeasonId":"two","IndexNumber":1,
                           "Name":"Earlier","UserData":{"Played":true}}]}
                """)
            }
            if path == "/Users/viewer/Items", request.target.contains("Ids=\(expected)") {
                return .json("""
                {"Items":[{"Id":"\(expected)","Type":"Episode","SeriesId":"show","Name":"Episode"}]}
                """)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); session.closePlayer(); library.deactivate() }
        let series = MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: library.account.id)
        await MacHeroPlayback().play(series, session: session, quality: .original, detail: detail)
        let deadline = ContinuousClock.now + .seconds(5)
        while session.busy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let requests = await listener.requests
        XCTAssertEqual(requests.filter { $0.target.hasPrefix("/Shows/show/Episodes") }.count, 1)
        XCTAssertTrue(requests.contains { $0.target.contains("Ids=\(expected)") })
    }

    func testSeasonWithOnlyInvalidEpisodesReportsUnavailableInsteadOfPlayingContainer() async throws {
        let listener = try LoopbackHTTPServer { _ in
            .json("""
            {"Items":[{"Id":"one","Type":"Episode","SeriesId":"show","SeasonId":"one","Name":"Container"},
                      {"Id":"next","Type":"Episode","SeriesId":"show","SeasonId":"two","Name":"Different season"}]}
            """)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); library.deactivate() }
        let season = MediaItem(id: "one", title: "One", kind: .season, seriesID: "show", sourceAccountID: library.account.id)
        await MacHeroPlayback().play(season, session: session, quality: .original)
        XCTAssertNotNil(session.failure)
        XCTAssertFalse(session.busy)
        let requests = await listener.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(requests.first?.target.contains("SeasonId=one") == true)
    }

    func testRetiredSeasonRequestCannotPlayOrPublishFailure() async throws {
        let gate = AsyncStream.makeStream(of: Void.self)
        let listener = try LoopbackHTTPServer { request in
            if request.target.hasPrefix("/Shows/show/Episodes") {
                for await _ in gate.stream { break }
            }
            return .json(#"{"Items":[{"Id":"next","Type":"Episode","SeriesId":"show","SeasonId":"one","Name":"Next"}]}"#)
        }
        let session = try await session(using: listener)
        let library = try XCTUnwrap(session.library)
        let season = MediaItem(id: "one", title: "One", kind: .season, seriesID: "show", sourceAccountID: library.account.id)
        let playback = MacHeroPlayback()
        let pending = Task { await playback.play(season, session: session, quality: .original) }
        defer { gate.continuation.finish(); pending.cancel(); session.cancelPreparation(); library.deactivate() }
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await listener.requests.contains { $0.target.contains("SeasonId=one") }) {
            guard ContinuousClock.now < deadline else { return XCTFail("Missing season request") }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(playback.resolving)
        library.revision = UUID()
        gate.continuation.finish()
        await pending.value
        XCTAssertFalse(playback.resolving)
        XCTAssertFalse(session.busy)
        XCTAssertNil(session.failure)
    }
}
