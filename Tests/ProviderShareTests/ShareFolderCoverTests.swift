import CoreModels
import Foundation
import MediaTransportCore
@testable import ProviderShare
import ShareRuntimeCore
import XCTest

/// Covers for the plain folders of Browse Files: a scan's own inventory answers
/// first, and a folder no scan has listed is only listed when its tile asks.
final class ShareFolderCoverTests: XCTestCase {
    private let revision = CredentialRevision()

    // MARK: - Folders a scan has listed

    func testScannedFolderShowsItsCoverWithoutAnotherRequest() async throws {
        let share = CoverShare([
            "": [dir("Films")],
            "Films": [dir("Films/Drama"), dir("Films/Empty")],
            "Films/Drama": [
                file("Films/Drama/FOLDER.JPG"),
                file("Films/Drama/Heat (1995).mkv"),
                file("Films/Drama/Ronin (1998).mkv"),
            ],
            "Films/Empty": [file("Films/Empty/notes.txt")],
        ])
        let fixture = makeFixture(share)
        await fixture.scan()
        await share.forgetListings()

        let folders = try await fixture.provider.items(in: "d:Films", kind: .folder, page: PageRequest()).items
        let drama = try XCTUnwrap(folders.first { $0.id == "d:Films/Drama" })
        XCTAssertEqual(drama.kind, .folder, "a cover must not change what the folder is")
        let cover = try XCTUnwrap(networkReference(drama))
        let locator = await fixture.coordinator.artworkLocator(for: cover)
        XCTAssertEqual(locator?.relativePath, "Films/Drama/FOLDER.JPG")
        XCTAssertNil(networkReference(folders.first { $0.id == "d:Films/Empty" }))
        let listed = await share.listed
        XCTAssertEqual(listed, ["Films"], "the scan already knows both answers")
    }

    func testRecognizedTitlesKeepTheirPresentArtwork() async throws {
        let share = CoverShare([
            "": [dir("Alien (1979)"), dir("Severance")],
            "Alien (1979)": [file("Alien (1979)/Alien (1979).mkv"), file("Alien (1979)/folder.jpg")],
            "Severance": [dir("Severance/Season 01"), file("Severance/poster.jpg")],
            "Severance/Season 01": [
                file("Severance/Season 01/Severance S01E01.mkv"),
                file("Severance/Season 01/folder.jpg"),
            ],
        ])
        let fixture = makeFixture(share)
        await fixture.scan()
        let store = await fixture.store()

        for container in ["share:root", "d:Severance"] {
            let live = try await fixture.browse(container)
            let shown = try await fixture.provider.children(of: container)
            let titles = shown.filter { $0.kind != .folder }
            XCTAssertFalse(titles.isEmpty)
            for title in titles {
                let catalog = await store.item(id: title.id)
                XCTAssertEqual(title.artworkSelections, catalog?.artworkSelections)
            }
            XCTAssertEqual(live.map(\.id), shown.map(\.id))
        }
    }

    func testFolderBorrowingATitlesArtworkIsLeftAlone() async throws {
        let fixture = makeFixture(CoverShare([:]))
        let store = await fixture.store()
        var borrowed = MediaItem(id: "d:Shows/Show", title: "Show", kind: .folder)
        borrowed.posterURL = URL(string: "https://example.invalid/show.jpg")
        let shown = await store.foldersWithCovers([borrowed], usingInventory: true)
        XCTAssertEqual(shown, [borrowed])
    }

    // MARK: - Folders no scan has listed

    func testOpeningALargeFolderListsNoneOfItsFolders() async throws {
        let names = (0..<300).map { String(format: "Genre %03d", $0) }
        var tree = ["": names.map { dir($0) }]
        for name in names { tree[name] = [file("\(name)/folder.jpg")] }
        let share = CoverShare(tree)
        let fixture = makeFixture(share)

        let folders = try await fixture.provider.children(of: "share:root")
        XCTAssertEqual(folders.count, 300)
        var listed = await share.listed
        XCTAssertEqual(listed, [""], "opening a folder costs one listing however many folders it holds")

        // The tile asks once for its preview and once for its full size.
        let cover = try XCTUnwrap(networkReference(folders[7]))
        async let preview = fixture.locator(for: cover)
        async let full = fixture.locator(for: cover)
        let paths = await [preview?.relativePath, full?.relativePath]
        XCTAssertEqual(paths, ["Genre 007/folder.jpg", "Genre 007/folder.jpg"])
        listed = await share.listed
        XCTAssertEqual(listed, ["", "Genre 007"])
    }

    func testFolderWithoutACoverIsAskedOnce() async throws {
        let share = CoverShare([
            "": [dir("Plain")],
            // Neither belongs to the folder: one is a film's poster, one a backdrop.
            "Plain": [file("Plain/Heat-poster.jpg"), file("Plain/fanart.jpg")],
        ])
        let fixture = makeFixture(share)
        let folders = try await fixture.provider.children(of: "share:root")
        let cover = try XCTUnwrap(networkReference(folders.first))
        for _ in 0..<2 {
            let locator = await fixture.locator(for: cover)
            XCTAssertNil(locator)
        }
        let listed = await share.listed
        XCTAssertEqual(listed, ["", "Plain"])
    }

    /// The download runs under a permit every share needs, so it may not list.
    func testDownloadStepNeverListsTheFolder() async throws {
        let share = CoverShare(["": [dir("Drama")], "Drama": [file("Drama/folder.jpg")]])
        let fixture = makeFixture(share)
        let folders = try await fixture.provider.children(of: "share:root")
        let cover = try XCTUnwrap(networkReference(folders.first))
        let locator = await fixture.coordinator.artworkLocator(for: cover)
        XCTAssertNil(locator)
        let listed = await share.listed
        XCTAssertEqual(listed, [""])
    }

    func testBothRequestsOfATileShareAFailedListing() async throws {
        let share = CoverShare(["": [dir("Drama")], "Drama": [file("Drama/folder.jpg")]])
        let fixture = makeFixture(share)
        let folders = try await fixture.provider.children(of: "share:root")
        let cover = try XCTUnwrap(networkReference(folders.first))
        await share.setError(.permissionDenied)
        await share.holdListings()
        let preview = Task { await fixture.locator(for: cover) }
        await share.waitUntilHeld()
        let full = Task { await fixture.locator(for: cover) }
        try await Task.sleep(for: .milliseconds(100))
        await share.releaseListings()
        let found = await [preview.value, full.value]
        XCTAssertEqual(found, [nil, nil])
        let listed = await share.listed
        XCTAssertEqual(listed, ["", "Drama"])
    }

    func testCompletedScansDoNotAskAgainForAnUnlistedFolder() async throws {
        let share = CoverShare(["": [dir("Drama")], "Drama": [file("Drama/folder.jpg")]])
        let fixture = makeFixture(share)
        var shown = try await fixture.provider.children(of: "share:root")
        let first = try XCTUnwrap(networkReference(shown.first))
        _ = await fixture.locator(for: first)
        let store = await fixture.store()
        await store.setMeta("last_full_scan_at", "12345")
        shown = try await fixture.provider.children(of: "share:root")
        let second = try XCTUnwrap(networkReference(shown.first))
        XCTAssertEqual(second, first, "the same reference reuses the stored picture")
        _ = await fixture.locator(for: second)
        let listed = await share.listed
        XCTAssertEqual(listed.filter { $0 == "Drama" }.count, 1)
    }

    func testAddedAndReplacedCoversAreNoticedWithoutAnyScan() async throws {
        let share = CoverShare(["": [dir("Drama")], "Drama": []])
        let fixture = makeFixture(share)
        let store = await fixture.store()
        let folder = MediaItem(id: "d:Drama", title: "Drama", kind: .folder)
        func locator(after hours: Double) async throws -> NetworkFileLocator? {
            let shown = await store.foldersWithCovers(
                [folder], usingInventory: true, now: Date().addingTimeInterval(hours * 3_600)
            )
            return await fixture.locator(for: try XCTUnwrap(networkReference(shown.first)))
        }
        var found = try await locator(after: 0)
        XCTAssertNil(found)

        await share.replace("Drama", with: [file("Drama/folder.jpg")])
        found = try await locator(after: 0.5)
        XCTAssertNil(found, "still within the answer's lifetime")
        found = try await locator(after: 1.1)
        let added = try XCTUnwrap(found)

        await share.replace("Drama", with: [file("Drama/folder.jpg", size: 2_000)])
        found = try await locator(after: 2.2)
        XCTAssertEqual(found?.relativePath, added.relativePath)
        XCTAssertEqual(found?.representation.size, 2_000)
    }

    func testRejectedCoverIsNotDownloadedAgainUntilItsFileChanges() async throws {
        let share = CoverShare([
            "": [dir("Drama")], "Drama": [file("Drama/folder.jpg"), file("Drama/poster.jpg")],
        ])
        let fixture = makeFixture(share)
        let store = await fixture.store()
        let folder = MediaItem(id: "d:Drama", title: "Drama", kind: .folder)
        func reference(after hours: Double) async throws -> NetworkArtworkReference {
            let shown = await store.foldersWithCovers(
                [folder], usingInventory: true, now: Date().addingTimeInterval(hours * 3_600)
            )
            return try XCTUnwrap(networkReference(shown.first))
        }
        let cover = try await reference(after: 0)
        var found = await fixture.locator(for: cover)
        let corrupt = try XCTUnwrap(found)
        XCTAssertEqual(corrupt.relativePath, "Drama/folder.jpg")

        await fixture.coordinator.rejectArtwork(accountKey: cover.accountID, reference: cover)
        found = await fixture.locator(for: cover)
        XCTAssertEqual(found?.relativePath, "Drama/poster.jpg", "the next picture stands in")
        await fixture.coordinator.rejectArtwork(accountKey: cover.accountID, reference: cover)
        for hours in [0, 1.1] {
            found = await fixture.locator(for: try await reference(after: hours))
            XCTAssertNil(found)
        }

        await share.replace("Drama", with: [file("Drama/folder.jpg", size: 2_000)])
        found = await fixture.locator(for: try await reference(after: 2.2))
        XCTAssertEqual(found?.representation.size, 2_000)
    }

    /// Home keeps its rows on disk, references included. The path behind one is
    /// gone after a relaunch, so the refreshed row has to make its tile load again.
    func testPersistedFolderTileLoadsAgainAfterARelaunch() async throws {
        let share = CoverShare(["": [dir("Drama")], "Drama": [file("Drama/folder.jpg")]])
        let accountID = "folder-cover-\(UUID().uuidString)"
        let before = makeFixture(share, accountID: accountID)
        let row = try await before.provider.children(of: "share:root")
        let data = try JSONEncoder().encode(row.map { $0.sanitizingArtworkCredentials() })
        let persisted = try XCTUnwrap(
            networkReference(try JSONDecoder().decode([MediaItem].self, from: data).first)
        )
        await before.coordinator.invalidate(accountKey: accountID)

        let relaunched = makeFixture(share, accountID: accountID)
        _ = await relaunched.store()
        let early = await relaunched.locator(for: persisted)
        XCTAssertNil(early)
        let refreshedRow = try await relaunched.provider.children(of: "share:root")
        let refreshed = try XCTUnwrap(networkReference(refreshedRow.first))
        XCTAssertEqual(refreshed.catalogArtworkID, persisted.catalogArtworkID)
        XCTAssertNotEqual(refreshed.sourceRevision, persisted.sourceRevision, "an equal reference would not reload")
        let locator = await relaunched.locator(for: refreshed)
        XCTAssertEqual(locator?.relativePath, "Drama/folder.jpg")
    }

    func testIdleShareKeepsNoSessionOpenForCovers() async throws {
        let names = (0..<4).map { "Genre \($0)" }
        var tree = ["": names.map { dir($0) }]
        for name in names { tree[name] = [file("\(name)/folder.jpg")] }
        let share = CoverShare(tree)
        let fixture = makeFixture(share)
        let covers = try await fixture.provider.children(of: "share:root").compactMap(networkReference)
        let browsing = await share.openSessions
        await share.holdListings()
        let tiles = covers.map { cover in Task { await fixture.locator(for: cover) } }
        await share.waitUntilHeld()
        var open = await share.openSessions
        XCTAssertEqual(open, browsing + 1, "the tiles on screen share one session")
        await share.releaseListings()
        for tile in tiles { _ = await tile.value }
        open = await share.openSessions
        XCTAssertEqual(open, browsing)
    }

    func testFailedListingIsAskedAgain() async throws {
        let share = CoverShare(["": [dir("Drama")], "Drama": [file("Drama/poster.png")]])
        let fixture = makeFixture(share)
        let folders = try await fixture.provider.children(of: "share:root")
        let cover = try XCTUnwrap(networkReference(folders.first))
        await share.setError(.permissionDenied)
        let failed = await fixture.locator(for: cover)
        XCTAssertNil(failed)
        await share.setError(nil)
        let recovered = await fixture.locator(for: cover)
        XCTAssertEqual(recovered?.relativePath, "Drama/poster.png")
    }

    func testTileThatScrolledAwayDoesNotSettleItsFolderAsCoverless() async throws {
        let share = CoverShare(["": [dir("Drama")], "Drama": [file("Drama/folder.jpg")]])
        let fixture = makeFixture(share)
        let folders = try await fixture.provider.children(of: "share:root")
        let cover = try XCTUnwrap(networkReference(folders.first))
        await share.holdListings()
        let scrolledAway = Task { await fixture.locator(for: cover) }
        await share.waitUntilHeld()
        scrolledAway.cancel()
        await share.releaseListings()
        let abandoned = await scrolledAway.value
        XCTAssertNil(abandoned)
        let visible = await fixture.locator(for: cover)
        XCTAssertEqual(visible?.relativePath, "Drama/folder.jpg")
    }

    func testListingThatOutlivesItsTileIsKept() async throws {
        let share = CoverShare(["": [dir("Drama")], "Drama": [file("Drama/folder.jpg")]])
        let fixture = makeFixture(share)
        let folders = try await fixture.provider.children(of: "share:root")
        let cover = try XCTUnwrap(networkReference(folders.first))
        await share.holdListings(finishingWhenCancelled: true)
        let scrolledAway = Task { await fixture.locator(for: cover) }
        await share.waitUntilHeld()
        scrolledAway.cancel()
        await share.releaseListings()
        _ = await scrolledAway.value
        let visible = await fixture.locator(for: cover)
        XCTAssertEqual(visible?.relativePath, "Drama/folder.jpg")
        let listed = await share.listed
        XCTAssertEqual(listed, ["", "Drama"])
    }

    /// The protocol's default does nothing, so losing this step would go unnoticed.
    func testShareArtworkLoaderPreparesTheFolder() async throws {
        let share = CoverShare(["": [dir("Drama")], "Drama": [file("Drama/folder.jpg")]])
        let fixture = makeFixture(share)
        let folders = try await fixture.provider.children(of: "share:root")
        let cover = try XCTUnwrap(networkReference(folders.first))
        let loader: any ArtworkNetworkFileLoading = MediaShareArtworkLoader(
            resolver: UnusedResolver(), catalogCoordinator: fixture.coordinator
        )
        await loader.prepareArtwork(cover)
        let locator = await fixture.coordinator.artworkLocator(for: cover)
        XCTAssertEqual(locator?.relativePath, "Drama/folder.jpg")
    }

    func testPersonalVideosFolderIgnoresInventoryFromAnEarlierLibraryType() async throws {
        let share = CoverShare(["": [dir("Holiday")], "Holiday": [file("Holiday/cover.jpg")]])
        let fixture = makeFixture(share, contentType: .personalVideos)
        let store = await fixture.store()
        await store.recordDirectory(relPath: "Holiday", modifiedAt: nil, scanID: 1)
        let folders = try await fixture.provider.children(of: "share:root")
        let cover = try XCTUnwrap(networkReference(folders.first))
        let locator = await fixture.locator(for: cover)
        XCTAssertEqual(locator?.relativePath, "Holiday/cover.jpg")
    }

    func testReferenceCarriesNoPathAndDiesWithItsCredentials() async throws {
        let share = CoverShare(["": [dir("Private Name")], "Private Name": [file("Private Name/folder.jpg")]])
        let fixture = makeFixture(share)
        let folders = try await fixture.provider.children(of: "share:root")
        let cover = try XCTUnwrap(networkReference(folders.first))
        let encoded = try JSONEncoder().encode(cover)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("Private"))

        await fixture.rotateCredentials()
        let stale = await fixture.locator(for: cover)
        XCTAssertNil(stale)
    }

    // MARK: - Choosing the picture

    func testFolderCoverPrefersThePlainNameOverAlternatives() {
        let names = ["folder-2.jpg", "folder.fr.jpg", "folder.jpg", "season01-poster.jpg", "landscape.jpg", "Heat.jpg"]
        let covers = ShareFolderCoverPolicy.covers(in: ShareArtworkInventoryPolicy.candidates(
            entries: names.map { file("Drama/\($0)") }, parentDir: "Drama"
        ))
        XCTAssertEqual(covers.map(\.basename), ["folder.jpg", "folder.fr.jpg", "folder-2.jpg"])
    }

    // MARK: - Fixture

    private struct Fixture {
        let provider: ShareProvider
        let coordinator: ShareCatalogCoordinator
        let store: @Sendable () async -> ShareCatalogStore
        let rotateCredentials: @Sendable () async -> Void
        let share: CoverShare

        /// What a tile does: prepare outside the download permits, then load.
        func locator(for reference: NetworkArtworkReference) async -> NetworkFileLocator? {
            await coordinator.prepareArtwork(for: reference)
            return await coordinator.artworkLocator(for: reference)
        }

        func scan() async {
            let share = share
            let scanner = ShareScanner(store: await store(), makeLister: {
                .init(list: { try await share.list($0) }, close: {})
            })
            let outcome = await scanner.scan()
            XCTAssertEqual(outcome, .completedClean)
        }

        /// The catalog's own answer, before covers are added.
        func browse(_ container: String) async throws -> [MediaItem] {
            let browser = ShareTransportBrowser(role: .metadata, sessionFactory: { _ in CoverSession(share) })
            let live = try await ShareLibraryStore(browser: browser, serverName: "DAV").entries(forContainerID: container)
            return await store().browseItems(live)
        }
    }

    private func makeFixture(
        _ share: CoverShare,
        contentType: MediaShareLibraryConfiguration.ContentType = .automatic,
        accountID: String = "folder-cover-\(UUID().uuidString)"
    ) -> Fixture {
        let configuration = MediaShareLibraryConfiguration(name: "DAV", contentType: contentType)
        let coordinator = ShareCatalogCoordinator(initialWorkScope: .paused)
        let sessionFactory: ShareTransportSessionFactory = { _ in
            await share.sessionOpened()
            return CoverSession(share)
        }
        let session = UserSession(
            server: MediaServer(
                id: accountID, name: "DAV", baseURL: URL(string: "https://nas.example.com/dav")!,
                provider: .mediaShare, mediaShareLibraryConfiguration: configuration
            ),
            userID: "anon", userName: "", deviceID: "device", accessToken: ""
        )
        let provider = ShareProvider(
            session: session, credentialRevision: revision,
            sessionFactory: sessionFactory, catalogCoordinator: coordinator
        )
        addTeardownBlock {
            await provider.teardown()
            await coordinator.invalidate(accountKey: accountID)
        }
        let register: @Sendable (CredentialRevision) async -> ShareCatalogStore = {
            await coordinator.store(
                accountKey: accountID, displayName: "DAV", credentialRevision: $0,
                libraryConfiguration: configuration, scheduleScan: false, sessionFactory: sessionFactory
            )
        }
        let revision = revision
        return Fixture(
            provider: provider, coordinator: coordinator,
            store: { await register(revision) },
            rotateCredentials: { _ = await register(CredentialRevision()) },
            share: share
        )
    }

    private func networkReference(_ item: MediaItem?) -> NetworkArtworkReference? {
        guard case .networkFile(let reference) = item?.artworkReferences(for: .poster).first else { return nil }
        return reference
    }

    private func dir(_ path: String) -> RemoteFileEntry {
        try! RemoteFileEntry(relativePath: path, kind: .directory, modifiedAt: Date(timeIntervalSince1970: 100))
    }

    private func file(_ path: String, size: Int64 = 1_000) -> RemoteFileEntry {
        try! RemoteFileEntry(
            relativePath: path, kind: .file, size: size,
            modifiedAt: Date(timeIntervalSince1970: 100), strongETag: "\"\(path.utf8.count)\""
        )
    }
}

private struct UnusedResolver: MediaTransportNetworkFileResolving {
    func resolve(_ locator: NetworkFileLocator) async throws -> MediaTransportResolvedSource {
        throw MediaTransportError.unsupportedCapability("test")
    }
}

/// An in-memory share that records every directory it is asked for.
private actor CoverShare {
    private var tree: [String: [RemoteFileEntry]]
    private var error: MediaTransportError?
    private var isHolding = false
    private var finishesWhenCancelled = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var holdWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var listed: [String] = []
    private(set) var openSessions = 0

    init(_ tree: [String: [RemoteFileEntry]]) { self.tree = tree }

    func list(_ path: String) async throws -> [RemoteFileEntry] {
        listed.append(path)
        if isHolding {
            await withCheckedContinuation {
                held.append($0)
                holdWaiters.forEach { $0.resume() }
                holdWaiters.removeAll()
            }
        }
        if !finishesWhenCancelled { try Task.checkCancellation() }
        if let error { throw error }
        return tree[path] ?? []
    }

    func forgetListings() { listed.removeAll() }
    func replace(_ path: String, with entries: [RemoteFileEntry]) { tree[path] = entries }
    func sessionOpened() { openSessions += 1 }
    func sessionClosed() { openSessions -= 1 }
    func setError(_ error: MediaTransportError?) { self.error = error }
    func holdListings(finishingWhenCancelled: Bool = false) {
        isHolding = true
        finishesWhenCancelled = finishingWhenCancelled
    }

    func waitUntilHeld() async {
        guard held.isEmpty else { return }
        await withCheckedContinuation { holdWaiters.append($0) }
    }

    func releaseListings() {
        isHolding = false
        held.forEach { $0.resume() }
        held.removeAll()
    }
}

private final class CoverSession: MediaTransportSession, MediaTransportFileSystem, @unchecked Sendable {
    let key: MediaTransportSessionKey
    private let share: CoverShare
    var fileSystem: any MediaTransportFileSystem { self }

    init(_ share: CoverShare) {
        self.share = share
        key = MediaTransportSessionKey(
            accountID: "account", credentialRevision: CredentialRevision(),
            endpoint: try! MediaTransportEndpointIdentity(
                transportIdentifier: "https", host: "nas.example.com", rootPath: "/dav"
            ),
            trustRevision: UUID(), role: .metadata
        )
    }

    func shutdown() async { await share.sessionClosed() }
    func isHealthy() async -> Bool { true }
    func validate() async throws {}
    func probe() async throws -> MediaTransportProbe { throw MediaTransportError.unsupportedCapability("test") }
    func list(relativePath: String) async throws -> [RemoteFileEntry] { try await share.list(relativePath) }
    func stat(relativePath: String) async throws -> RemoteFileEntry {
        throw MediaTransportError.unsupportedCapability("test")
    }
    func readSmallFile(relativePath: String, maximumBytes: Int) async throws -> Data {
        throw MediaTransportError.unsupportedCapability("test")
    }
    func openSource(for locator: NetworkFileLocator) async throws -> MediaTransportSourceLease {
        throw MediaTransportError.unsupportedCapability("test")
    }
}
