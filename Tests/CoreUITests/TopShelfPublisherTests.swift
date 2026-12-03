import CoreModels
import Observation
@testable import TopShelfKit
import XCTest

final class TopShelfPublisherTests: XCTestCase {
    @MainActor @Observable
    fileprivate final class Inputs {
        var viewer: TopShelfPublication.Viewer? = .init(homeScope: "alice", accountIDs: ["plex"])
        var displayOwner: Data? = Data("alice".utf8)
        var retainedOwners: Set<Data>?
        var settings = TopShelfSettings.default
        let files = TopShelfStore.SnapshotFiles(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString))
        var saved: TopShelfSnapshot? { files.load() }
        var onChange: (() -> Void)?

        deinit { try? FileManager.default.removeItem(at: files.directory) }

        func publication() -> TopShelfPublication {
            let result = TopShelfPublication(
                displayOwner: { self.displayOwner }, retainedOwners: { self.retainedOwners },
                viewer: { self.viewer }, settings: { self.settings },
                files: files, notifyChange: { self.onChange?() }
            )
            result.start()
            return result
        }
    }

    func testDisabledSnapshotIsEmptyWithoutResolvingArtwork() async throws {
        let snapshot = await TopShelfPublisher.makeSnapshot(
            continueWatching: items("resume", count: 30), latest: items("latest", count: 30),
            settings: .init(isEnabled: false, continueWatchingItems: 20, recentlyAddedItems: 20),
            resolveArtwork: { _ in
                XCTFail("Disabled Top Shelf must not resolve artwork")
                return nil
            }
        )
        XCTAssertTrue(try XCTUnwrap(snapshot).sections.isEmpty)
    }

    @MainActor
    func testDisableOrViewerChangeWhileLockedRevokesAndRejectsSuspendedAndLateHomeWork() async throws {
        for disable in [false, true] {
            let input = Inputs()
            let publication = input.publication()
            await publication.publish(for: "alice") { _, _ in TopShelfSnapshot(sections: []) }
            let previous = try XCTUnwrap(input.saved?.authorizationID)
            let started = expectation(description: "Old artwork suspended")
            var resume: CheckedContinuation<TopShelfSnapshot?, Never>?
            let old = Task {
                await publication.publish(for: "alice") { _, _ in
                    await withCheckedContinuation {
                        resume = $0
                        started.fulfill()
                    }
                }
            }
            await fulfillment(of: [started], timeout: 5)
            input.viewer = nil
            XCTAssertEqual(input.saved?.authorizationID, previous, "A PIN gate suspends writes, not display")
            XCTAssertNil(publication.authorizationID)
            let discarded = expectation(description: "Old selection discarded")
            input.onChange = { discarded.fulfill() }
            if disable { input.settings.isEnabled = false } else { input.displayOwner = Data("bob".utf8) }
            XCTAssertNil(input.saved, "Revocation must not wait for a view update or Home load")
            XCTAssertNil(publication.authorizationID)
            await publication.publish(for: "alice") { _, _ in XCTFail("Gate must precede artwork"); return nil }
            await fulfillment(of: [discarded], timeout: 5)
            input.onChange = nil
            let nextViewer = disable ? "alice" : "bob"
            if disable { input.settings.isEnabled = true }
            input.viewer = .init(homeScope: nextViewer, accountIDs: ["plex"])
            let ready = expectation(description: "New viewer authorized")
            withObservationTracking { _ = publication.authorizationID } onChange: { ready.fulfill() }
            await fulfillment(of: [ready], timeout: 5)
            resume?.resume(returning: TopShelfSnapshot(sections: [.init(id: "old", title: "Old", items: [])]))
            await old.value
            XCTAssertNil(input.saved, "Old work must fail even before a new publication supersedes it")
            if !disable {
                await publication.publish(for: "alice") { _, _ in XCTFail("Retired Home cannot publish"); return nil }
            }

            await publication.publish(for: nextViewer) { _, _ in
                TopShelfSnapshot(sections: [.init(id: "new", title: "New", items: [])])
            }
            XCTAssertEqual(input.saved?.sections.map(\.id), ["new"])
            XCTAssertNotEqual(input.saved?.authorizationID, previous)
        }
    }

    @MainActor
    func testLockedLaunchKeepsOnlyMatchingOwnersAuthorizedCards() async throws {
        let input = Inputs()
        let publication = input.publication()
        await publication.publish(for: "alice") { _, _ in
            TopShelfSnapshot(sections: [.init(id: "alice", title: "Alice", items: [])])
        }
        let snapshot = try XCTUnwrap(input.saved)
        let launch = Inputs()
        launch.viewer = nil
        try launch.files.save(snapshot)
        XCTAssertNil(launch.publication().authorizationID)
        XCTAssertEqual(launch.saved, snapshot)
        let switched = Inputs()
        switched.displayOwner = Data("bob".utf8)
        try switched.files.save(snapshot)
        switched.viewer = nil
        XCTAssertNil(switched.publication().authorizationID)
        XCTAssertNil(switched.saved)
    }

    @MainActor
    func testReturningProfileRestoresOnlyItsPublishedShelfWithoutHomeOrWriter() async throws {
        let input = Inputs()
        let alice = try XCTUnwrap(input.displayOwner)
        let bob = Data("bob".utf8)
        let publication = input.publication()
        func select(_ owner: Data) async {
            let selected = expectation(description: "Selection committed")
            input.onChange = { selected.fulfill() }
            input.displayOwner = owner
            XCTAssertNil(input.saved, "The retired viewer must not remain on screen")
            await fulfillment(of: [selected], timeout: 5)
            input.onChange = nil
        }
        func publish(_ title: String, for viewer: String) async {
            await publication.publish(for: viewer) { _, _ in
                guard let owner = TopShelfStore.artworkOwner else { XCTFail("Missing artwork owner"); return nil }
                let directory = input.files.artworkDirectory(for: owner)
                let art = directory.appendingPathComponent("poster.png")
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try Data(title.utf8).write(to: art)
                } catch { XCTFail("Failed to create fixture artwork: \(error)"); return nil }
                return .init(sections: [.init(id: "continue", title: "Continue", items: [
                    .init(id: "shared-id", accountID: "plex", title: title, imageURL: art)
                ])])
            }
        }
        await publish("Alice's movie", for: "alice")
        let old = try XCTUnwrap(input.saved)
        input.viewer = .init(homeScope: "bob", accountIDs: ["plex"])
        await select(bob)
        XCTAssertNil(input.saved, "A first-time viewer gets no borrowed shelf")
        await publish("Bob's movie", for: "bob")
        let bobsShelf = try XCTUnwrap(input.saved)

        input.viewer = nil
        input.displayOwner = alice
        XCTAssertNil(input.saved)
        publication.prepareForHomeScreen() // No yield to Observation and no Home load.
        XCTAssertNil(publication.authorizationID)
        let restored = try XCTUnwrap(input.saved)
        XCTAssertEqual(restored.sections, old.sections)
        let art = try XCTUnwrap(restored.sections.first?.items.first?.imageURL)
        XCTAssertEqual(try Data(contentsOf: art), Data("Alice's movie".utf8))
        XCTAssertNotEqual(restored.authorizationID, old.authorizationID)
        XCTAssertFalse(input.files.isAuthorized(bobsShelf))
        await select(bob)
        XCTAssertEqual(input.saved?.sections, bobsShelf.sections)

        input.retainedOwners = [bob]
        publication.prepareForHomeScreen()
        XCTAssertNil(input.files.cached(for: alice))
        XCTAssertFalse(FileManager.default.fileExists(atPath: art.path))
        XCTAssertEqual(input.saved?.sections, bobsShelf.sections)

        let disabled = expectation(description: "Disabled")
        input.onChange = { disabled.fulfill() }
        input.settings.isEnabled = false
        await fulfillment(of: [disabled], timeout: 5)
        input.onChange = nil
        XCTAssertNil(input.saved)
        XCTAssertNil(input.files.cached(for: alice))
        XCTAssertNil(input.files.cached(for: bob))
    }

    @MainActor
    func testPreviouslyAuthorizedSingleShelfSurvivesUpgradeAndAVisitToAnotherProfile() throws {
        let input = Inputs()
        input.viewer = nil
        let owner = try XCTUnwrap(input.displayOwner)
        var old = TopShelfSnapshot(sections: [.init(id: "continue", title: "Continue", items: [
            .init(id: "a", title: "Old shelf")
        ])])
        let grant = UUID()
        old.authorizationID = grant
        old.displayOwner = owner
        try FileManager.default.createDirectory(at: input.files.directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(old).write(to: input.files.directory.appendingPathComponent(TopShelf.snapshotFileName))
        try Data(grant.uuidString.utf8).write(to: input.files.directory.appendingPathComponent("topshelf-authorization"))
        let publication = input.publication()
        input.displayOwner = Data("other".utf8)
        publication.prepareForHomeScreen()
        XCTAssertNil(input.saved)
        input.displayOwner = owner
        publication.prepareForHomeScreen()
        XCTAssertEqual(input.saved?.sections, old.sections)
        XCTAssertNotEqual(input.saved?.authorizationID, grant)
    }

    @MainActor
    func testNewerPublicationWinsAndCancelledPublicationCannotSave() async {
        let input = Inputs()
        let publication = input.publication()
        let started = expectation(description: "Old artwork suspended")
        var resume: CheckedContinuation<TopShelfSnapshot?, Never>?
        let old = Task {
            await publication.publish(for: "alice") { _, _ in
                await withCheckedContinuation {
                    resume = $0
                    started.fulfill()
                }
            }
        }
        await fulfillment(of: [started], timeout: 5)
        await publication.publish(for: "alice") { _, _ in
            TopShelfSnapshot(sections: [.init(id: "new", title: "New", items: [])])
        }
        resume?.resume(returning: TopShelfSnapshot(sections: [.init(id: "old", title: "Old", items: [])]))
        await old.value
        let cancelled = Task {
            await publication.publish(for: "alice") { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return TopShelfSnapshot(sections: [])
            }
        }
        await cancelled.value
        XCTAssertEqual(input.saved?.sections.map(\.id), ["new"])
    }

    @MainActor
    func testOnlyResolvedAccountItemsReachSnapshotAndResolvers() async {
        let input = Inputs()
        let publication = input.publication()
        let items: [MediaItem] = ["other", nil, "plex"].map {
            .init(id: "1", title: $0 ?? "unknown", kind: .movie, sourceAccountID: $0)
        }
        await TopShelfPublisher.publish(
            for: "alice", publication: publication, continueWatching: [], latest: items,
            resolveArtwork: { item in XCTAssertEqual(item.sourceAccountID, "plex"); return nil }
        )
        XCTAssertEqual(input.saved?.sections.first?.items.map(\.title), ["plex"])
    }

    func testDefaultSnapshotHasFourItemsInEachSection() async throws {
        let snapshot = await TopShelfPublisher.makeSnapshot(
            continueWatching: items("resume", count: 30),
            latest: items("latest", count: 30),
            locale: Locale(identifier: "en_US")
        )
        let sections = try XCTUnwrap(snapshot).sections
        XCTAssertEqual(sections.map(\.id), ["continue", "latest"])
        XCTAssertEqual(sections.map(\.title), ["Continue Watching", "Recently Added"])
        XCTAssertEqual(sections.map { $0.items.count }, [4, 4])
    }

    func testIndependentLimitsPreserveOrderAndAccountIdentity() async throws {
        for (resumeCount, recentCount) in [(1, 20), (20, 1), (7, 12)] {
            let resume = items("resume", count: 30)
            let latest = items("latest", count: 30)
            let snapshot = await TopShelfPublisher.makeSnapshot(
                continueWatching: resume, latest: latest,
                settings: .init(continueWatchingItems: resumeCount, recentlyAddedItems: recentCount)
            )
            let sections = try XCTUnwrap(snapshot).sections
            XCTAssertEqual(sections[0].items.map(\.id), Array(resume.prefix(resumeCount)).map(\.id))
            XCTAssertEqual(sections[1].items.map(\.id), Array(latest.prefix(recentCount)).map(\.id))
            for item in sections.flatMap(\.items) {
                XCTAssertEqual(item.accountID, "account-\(item.id)")
                XCTAssertEqual(item.shelfIdentifier, "account-\(item.id):\(item.id)")
            }
        }
    }

    func testShortFeedsAreNotPaddedAndEmptySectionsAreOmitted() async throws {
        let short = await TopShelfPublisher.makeSnapshot(
            continueWatching: [], latest: items("latest", count: 2),
            settings: .init(continueWatchingItems: 20, recentlyAddedItems: 20)
        )
        XCTAssertEqual(try XCTUnwrap(short).sections.map(\.id), ["latest"])
        XCTAssertEqual(short?.sections.first?.items.count, 2)
        let empty = await TopShelfPublisher.makeSnapshot(continueWatching: [], latest: [])
        XCTAssertTrue(try XCTUnwrap(empty).sections.isEmpty)
    }

    func testCancelledPublishDoesNotProduceAPartialSnapshot() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await TopShelfPublisher.makeSnapshot(
                continueWatching: self.items("resume", count: 30),
                latest: self.items("latest", count: 30)
            )
        }
        let snapshot = await task.value
        XCTAssertNil(snapshot)
    }

    private func items(_ prefix: String, count: Int) -> [MediaItem] {
        (0..<count).map { index in
            let id = "\(prefix)-\(index)"
            return MediaItem(
                id: id, title: id, kind: .movie,
                posterURL: URL(string: "https://example.com/\(id).jpg"),
                sourceAccountID: "account-\(id)"
            )
        }
    }
}
