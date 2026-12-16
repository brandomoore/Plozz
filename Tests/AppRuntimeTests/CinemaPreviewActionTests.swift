import CoreModels
import SeerService
import XCTest
@testable import AppRuntime
@testable import TestSupportNetworking

@MainActor
final class CinemaPreviewActionTests: XCTestCase {
    private let owned = MediaItem(
        id: "movie", title: "Advertised", kind: .movie, providerIDs: ["Tmdb": "42"],
        sourceAccountID: "library"
    )
    private let discovery = MediaItem(
        id: "seer:movie:42", title: "Advertised", kind: .movie, providerIDs: ["Tmdb": "42"],
        availability: .unknown, locallyValidatedPlayableSource: false
    )

    func testBookmarkUsesAdvertisedMovieAndRechecksActionAndViewer() throws {
        let fixture = Fixture()
        let model = try XCTUnwrap(fixture.model(owned))
        XCTAssertNil(fixture.model(owned.markingAsTrailer()))
        XCTAssertNil(fixture.model(MediaItem(id: "intro", title: owned.title, kind: .video)))
        XCTAssertNil(fixture.model(MediaItem(id: "unknown", title: owned.title, kind: .movie)))
        var unscoped = owned
        unscoped.sourceAccountID = nil
        XCTAssertNil(fixture.model(unscoped))
        XCTAssertEqual(model.watchlistAction, .addToWatchlist)
        model.performWatchlist(.addToWatchlist)
        XCTAssertEqual(fixture.performed.map { $0.item }, [owned])

        model.apply(.init(itemIDs: [owned.id], scopedItemIDs: ["other:movie"], favorite: true))
        XCTAssertEqual(model.watchlistAction, .addToWatchlist)
        model.apply(.init(itemIDs: [owned.id], scopedItemIDs: ["library:movie"], favorite: true))
        XCTAssertEqual(model.watchlistAction, .removeFromWatchlist)
        model.performWatchlist(.addToWatchlist)
        fixture.current = false
        model.performWatchlist(.removeFromWatchlist)
        XCTAssertNil(model.watchlistAction)
        XCTAssertEqual(fixture.performed.map { $0.action }, [.addToWatchlist])
        XCTAssertTrue(fixture.interactions.isEmpty)
    }

    func testOwnedAndUnidentifiedTitlesNeverQuerySeerr() async throws {
        let fixture = Fixture()
        var noID = owned
        noID.locallyValidatedPlayableSource = false
        noID.providerIDs = [:]
        for movie in [owned, noID] {
            let model = try XCTUnwrap(fixture.model(movie))
            await model.refreshAvailability()
            XCTAssertFalse(model.canRequest)
        }
        fixture.sources = [.init(accountID: "library", itemID: owned.id, kind: .movie)]
        let indexed = try XCTUnwrap(fixture.model(discovery))
        await indexed.refreshAvailability()
        XCTAssertFalse(indexed.canRequest)
        XCTAssertTrue(fixture.http.sentPaths.isEmpty)
    }

    func testRequestNeedsVerifiedMissingStatusAndCurrentAdminConfirmation() async throws {
        let fixture = Fixture()
        let model = try XCTUnwrap(fixture.model(discovery))
        fixture.http.stub(pathSuffix: "/movie/42", json: "{}", status: 503)
        fixture.http.stub(pathSuffix: "/movie/42", json: #"{"id":42,"mediaInfo":{"status":2}}"#)
        fixture.http.stub(pathSuffix: "/movie/42", json: #"{"id":42}"#)
        for _ in 0..<2 {
            await model.refreshAvailability()
            XCTAssertFalse(model.canRequest)
            model.beginRequest()
        }
        XCTAssertTrue(fixture.interactions.isEmpty)
        await model.refreshAvailability()
        XCTAssertTrue(model.canRequest)
        model.beginRequest()
        XCTAssertNotNil(model.confirmation)
        XCTAssertNil(model.submission)
        fixture.current = false
        model.confirm()
        XCTAssertNil(model.submission)
        XCTAssertFalse(model.canRequest)
        XCTAssertEqual(fixture.interactions, [true, false])
        XCTAssertTrue(fixture.http.sentPaths.allSatisfy { $0.hasSuffix("/movie/42") })
    }

    func testChangingConnectionInvalidatesAnAlreadyConfirmedRequest() async throws {
        let fixture = Fixture()
        let model = try XCTUnwrap(fixture.model(discovery))
        fixture.http.stub(pathSuffix: "/movie/42", json: #"{"id":42}"#)
        await model.refreshAvailability()
        model.beginRequest()
        model.confirm()
        let submission = try XCTUnwrap(model.submission)
        fixture.seer.disconnect()
        let receipt = await model.submit(submission)
        XCTAssertNil(receipt)
        XCTAssertNil(model.failure)
        XCTAssertEqual(fixture.interactions, [true, false])
        XCTAssertEqual(fixture.http.sentPaths.count, 1)
    }

    func testPreviewKeepsInteractionThroughMovieChoicesAndReusesTheSavedQuality() async throws {
        let fixture = Fixture()
        let service = fixture.seer
        var viewer = Profile(id: "viewer", name: "Viewer")
        viewer.seerrUserID = 2
        viewer.seerrUserName = "Alex"
        viewer.seerrServerIdentity = service.serverIdentity
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [viewer], current: { viewer })
        fixture.http.stub(pathSuffix: "/movie/42", json: #"{"id":42}"#)
        fixture.http.stub(pathSuffix: "/auth/me", json: #"{"id":2,"permissions":8224}"#)
        fixture.http.stub(pathSuffix: "/service/radarr", json: #"[{"id":1,"isDefault":true}]"#)
        fixture.http.stub(pathSuffix: "/radarr/1", json: """
        {"server":{"id":1,"activeProfileId":2},"profiles":[{"id":1,"name":"Compact"},{"id":2,"name":"Original"}]}
        """)
        fixture.http.stub(pathSuffix: "/request", json: #"{"id":77,"media":{"tmdbId":42,"status":2}}"#, status: 201)

        func waitForChoice() async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while service.pendingDestination == nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            _ = try XCTUnwrap(service.pendingDestination)
        }

        let model = try XCTUnwrap(fixture.model(discovery))
        await model.refreshAvailability()
        for cancel in [true, false] {
            model.beginRequest()
            let submission = try XCTUnwrap(model.submission)
            let request = Task { await model.submit(submission) }
            defer { request.cancel(); service.chooseDestination(nil) }
            try await waitForChoice()
            let intro = try XCTUnwrap(service.pendingIntroduction)
            XCTAssertFalse(intro.isTV)
            service.chooseDestination(intro.chooseDefault)
            try await waitForChoice()
            XCTAssertEqual(fixture.interactions.last, true)
            XCTAssertFalse(fixture.http.sentPaths.contains { $0.hasSuffix("/request") })
            let compact = try XCTUnwrap(service.pendingQualities.first { $0.profileName == "Compact" })
            service.chooseDestination(cancel ? nil : compact.id)
            let receipt = await request.value
            XCTAssertEqual(receipt == nil, cancel)
            XCTAssertEqual(model.canRequest, cancel)
            XCTAssertNil(model.failure)
            XCTAssertEqual(fixture.interactions.last, false)
        }
        let next = try XCTUnwrap(fixture.model(discovery))
        await next.refreshAvailability()
        next.beginRequest()
        let submission = try XCTUnwrap(next.submission)
        let request = Task { await next.submit(submission) }
        defer { request.cancel(); service.chooseDestination(nil) }
        let deadline = ContinuousClock.now + .seconds(3)
        while next.submission != nil, service.pendingDestination == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(next.submission, "The saved movie quality must not prompt again")
        let bodies = fixture.http.sent.filter { $0.path.hasSuffix("/request") }.compactMap(\.json)
        XCTAssertEqual(bodies.compactMap { $0["profileId"] as? Int }, [1, 1])
        XCTAssertEqual(fixture.interactions, [true, false, true, false, true, false])
    }

    func testFailureIsNotAReceiptAndRetrySubmitsOnlyAdvertisedID() async throws {
        let fixture = Fixture()
        let model = try XCTUnwrap(fixture.model(discovery))
        fixture.http.stub(pathSuffix: "/movie/42", json: #"{"id":42}"#)
        fixture.http.stub(pathSuffix: "/service/radarr", json: "[]")
        fixture.http.stub(pathSuffix: "/request", json: #"{"message":"Permission denied"}"#, status: 403)
        fixture.http.stub(pathSuffix: "/request", json: #"{"id":77,"media":{"tmdbId":42,"status":2}}"#, status: 201)
        await model.refreshAvailability()
        model.beginRequest()
        model.confirm()
        let failed = await model.submit(try XCTUnwrap(model.submission))
        XCTAssertNil(failed)
        XCTAssertNotNil(model.failure)
        XCTAssertEqual(fixture.interactions, [true])
        model.dismiss()
        model.beginRequest()
        model.confirm()
        let accepted = await model.submit(try XCTUnwrap(model.submission))
        XCTAssertNotNil(accepted)
        XCTAssertNil(model.failure)
        XCTAssertFalse(model.canRequest)
        XCTAssertEqual(fixture.interactions, [true, false, true, false])
        let requests = fixture.http.sent.filter { $0.path.hasSuffix("/request") }
        XCTAssertEqual(requests.compactMap { $0.json?["mediaId"] as? Int }, [42, 42])
    }

    @MainActor
    private final class Fixture: MediaItemActionHandling {
        let http = RecordingHTTPClient()
        lazy var seer = SeerService(connectionStore: InMemorySeerConnectionStore(
            connection: SeerConnection(baseURL: URL(string: "https://requests.example")!, apiKey: "fixture")
        ), http: http)
        var current = true
        var sources: [MediaSourceRef] = []
        var interactions: [Bool] = []
        var performed: [(action: MediaItemAction, item: MediaItem)] = []

        func model(_ advertised: MediaItem) -> CinemaPreviewActionModel? {
            CinemaPreviewActionModel(
                advertised: advertised, handler: self, seer: seer,
                identitySources: { _ in self.sources }, multipleProfiles: { true },
                isCurrent: { self.current }, setInteracting: { self.interactions.append($0) }
            )
        }

        func actions(for item: MediaItem, context: MediaItemActionContext) -> [MediaItemAction] {
            [item.isFavorite ? .removeFromWatchlist : .addToWatchlist]
        }

        func perform(_ action: MediaItemAction, on item: MediaItem, context: MediaItemActionContext) {
            performed.append((action, item))
        }
    }
}
