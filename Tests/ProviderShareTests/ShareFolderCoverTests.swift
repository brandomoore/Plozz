import CoreModels
import Foundation
import MediaTransportCore
@testable import ProviderShare
import ShareRuntimeCore
import XCTest
#if canImport(UIKit)
@testable import CoreUI
import UIKit
#endif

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

    /// A scan walks these folders for videos alone, so it cannot say that one has no picture.
    func testScannedExtrasFoldersStillShowTheirCovers() async throws {
        let share = CoverShare([
            "": [dir("Films")],
            "Films": [dir("Films/Extras"), dir("Films/Shorts")],
            "Films/Extras": [
                file("Films/Extras/folder.jpg"), file("Films/Extras/Premiere.mkv"), dir("Films/Extras/Trailers"),
            ],
            "Films/Extras/Trailers": [file("Films/Extras/Trailers/poster.jpg"), file("Films/Extras/Trailers/One.mkv")],
            "Films/Shorts": [file("Films/Shorts/cover.jpg"), file("Films/Shorts/Paperman.mkv")],
        ])
        let fixture = makeFixture(share)
        await fixture.scan()
        let store = await fixture.store()
        for (folder, picture) in [
            "Films/Extras": "folder.jpg", "Films/Extras/Trailers": "poster.jpg", "Films/Shorts": "cover.jpg",
        ] {
            let shown = await store.foldersWithCovers(
                [MediaItem(id: "d:\(folder)", title: folder, kind: .folder)], usingInventory: true
            )
            let cover = try XCTUnwrap(networkReference(shown.first), folder)
            let locator = await fixture.locator(for: cover)
            XCTAssertEqual(locator?.relativePath, "\(folder)/\(picture)")
        }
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
        found = try await locator(after: 2.0 / 60)
        XCTAssertNil(found, "still within the answer's lifetime")
        found = try await locator(after: 6.0 / 60)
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
        let loader = try await makeLoader(fixture)
        let cover = try await fixture.reference()
        await assertUnavailable(loader, cover)
        var downloads = await share.downloads
        XCTAssertEqual(downloads, ["Drama/folder.jpg", "Drama/poster.jpg"])
        for hours in [0, 1.1] {
            await assertUnavailable(loader, try await fixture.reference(after: hours))
        }
        downloads = await share.downloads
        XCTAssertEqual(downloads.count, 2, "neither file is a picture, and neither changed")

        await share.replace("Drama", with: [file("Drama/folder.jpg", size: 2_000)])
        let found = await fixture.locator(for: try await fixture.reference(after: 2.2))
        XCTAssertEqual(found?.representation.size, 2_000)
    }

    /// NFS tells versions apart by a token, even where size and date agree.
    func testRepairedCoverWithTheSameSizeAndDateIsShown() async throws {
        func folderJPG(_ token: String) -> RemoteFileEntry {
            try! RemoteFileEntry(
                relativePath: "Drama/folder.jpg", kind: .file, size: 1_000,
                modifiedAt: Date(timeIntervalSince1970: 100), stableFileID: "7", changeToken: token
            )
        }
        let share = CoverShare(["": [dir("Drama")], "Drama": [folderJPG("1")]])
        let fixture = makeFixture(share)
        let loader = try await makeLoader(fixture)
        await assertUnavailable(loader, try await fixture.reference())
        let downloads = await share.downloads
        XCTAssertEqual(downloads, ["Drama/folder.jpg"])
        var found = await fixture.locator(for: try await fixture.reference(after: 1.1))
        XCTAssertNil(found, "the same version stays passed over")

        await share.replace("Drama", with: [folderJPG("2")])
        found = await fixture.locator(for: try await fixture.reference(after: 2.2))
        XCTAssertEqual(found?.relativePath, "Drama/folder.jpg")
    }

    /// A tile resolves its references once, and an unlisted folder has only one.
    func testLoadMovesOnToTheNextPictureByItself() async throws {
        for size: Int64 in [1_000, 64 << 20] {
            let share = CoverShare([
                "": [dir("Drama")],
                "Drama": [file("Drama/folder.jpg", size: size), picture("Drama/poster.jpg")],
            ])
            let fixture = makeFixture(share)
            let loader = try await makeLoader(fixture)
            let cover = try await fixture.reference()
            await loader.prepareArtwork(cover)
            let data = try await loader.loadArtwork(cover, maximumBytes: 32 << 20)
            XCTAssertEqual(data, CoverShare.png)
            let listed = await share.listed
            XCTAssertEqual(listed, ["", "Drama"], "a download permit is held here, so nothing may be listed")
        }
    }

    func testOneLoadTriesTwoPicturesAtMost() async throws {
        let share = CoverShare([
            "": [dir("Drama")],
            "Drama": [file("Drama/cover.jpg"), file("Drama/folder.jpg"), picture("Drama/poster.jpg")],
        ])
        let fixture = makeFixture(share)
        let loader = try await makeLoader(fixture)
        let cover = try await fixture.reference()
        await assertUnavailable(loader, cover)
        let downloads = await share.downloads
        XCTAssertEqual(downloads.count, 2)
        let data = try await loader.loadArtwork(cover, maximumBytes: 32 << 20)
        XCTAssertEqual(data, CoverShare.png, "the picture nobody tried is not blamed")
    }

    func testUnreadableCoverFallsBackWithoutPermanentlyRejectingIt() async throws {
        let share = CoverShare([
            "": [dir("Drama")],
            "Drama": [picture("Drama/folder.jpg"), picture("Drama/poster.jpg")],
        ])
        let fixture = makeFixture(share)
        let loader = try await makeLoader(fixture)
        let first = try await fixture.reference()
        await share.denyRead(of: "Drama/folder.jpg")
        await loader.prepareArtwork(first)
        let data = try await loader.loadArtwork(first, maximumBytes: 32 << 20)
        XCTAssertEqual(data, CoverShare.png)
        let downloads = await share.downloads
        XCTAssertEqual(downloads, ["Drama/folder.jpg", "Drama/poster.jpg"])
        await share.denyRead(of: nil)
        let next = try await fixture.reference(after: 0.1)
        let recovered = await fixture.locator(for: next)
        XCTAssertEqual(recovered?.relativePath, "Drama/folder.jpg")
    }

    #if canImport(UIKit)
    func testDiskReuseAcrossFolderRefreshDependsOnTheSelectedFile() async throws {
        let share = CoverShare(["": [dir("Drama")], "Drama": [picture("Drama/folder.jpg")]])
        let fixture = makeFixture(share)
        let loader = try await makeLoader(fixture)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = LocalArtworkDerivedCache(directory: directory)
        func cache() -> ArtworkImageCache {
            let cache = ArtworkImageCache(derivedCache: disk)
            cache.configure(networkFileService: .init(loader: loader, failureReporter: loader))
            return cache
        }
        let original = cache()
        let first = ArtworkReference.networkFile(try await fixture.reference())
        let image = await original.image(for: first, variant: .posterCard)
        XCTAssertNotNil(image)
        let refreshed = ArtworkReference.networkFile(try await fixture.reference(after: 0.1))
        XCTAssertNil(original.cachedImage(for: refreshed, variant: .posterCard))
        let reused = await cache().image(for: refreshed, variant: .posterCard)
        XCTAssertNotNil(reused)
        await share.replace("Drama", with: [picture("Drama/poster.jpg")])
        let replaced = ArtworkReference.networkFile(try await fixture.reference(after: 0.2))
        let updated = await cache().image(for: replaced, variant: .posterCard)
        XCTAssertNotNil(updated)
        let downloads = await share.downloads
        XCTAssertEqual(downloads, ["Drama/folder.jpg", "Drama/poster.jpg"])
    }

    /// Both sizes of a tile load at once, so a damaged file fails twice.
    func testImageCacheShowsTheNextPictureAndLaterTheRepairedOne() async throws {
        let repaired = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 8, height: 4)).pngData { _ in })
        func folderJPG(_ token: String) -> RemoteFileEntry {
            try! RemoteFileEntry(
                relativePath: "Drama/folder.jpg", kind: .file, size: Int64(repaired.count),
                modifiedAt: Date(timeIntervalSince1970: 100), changeToken: token
            )
        }
        let share = CoverShare([
            "": [dir("Drama")], "Drama": [folderJPG("1"), picture("Drama/poster.jpg")],
        ])
        let fixture = makeFixture(share)
        let loader = try await makeLoader(fixture)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ArtworkImageCache(derivedCache: LocalArtworkDerivedCache(directory: directory))
        cache.configure(networkFileService: ArtworkNetworkFileService(loader: loader, failureReporter: loader))

        let cover = ArtworkReference.networkFile(try await fixture.reference())
        await share.holdReads(of: "Drama/folder.jpg")
        let preview = Task { await cache.image(for: cover, variant: .posterPreview)?.cgImage?.width }
        await share.waitUntilReading(1)
        let fullSize = Task { await cache.image(for: cover, variant: .posterCard)?.cgImage?.width }
        await share.waitUntilReading(2)
        await share.releaseOneRead()
        _ = await preview.value
        await share.releaseReads()
        let widths = [await preview.value, await fullSize.value]
        XCTAssertEqual(widths, [1, 1])
        let again = await cache.image(for: cover, variant: .original)
        XCTAssertEqual(again?.cgImage?.width, 1, "the late failure must not cost the next picture its place")

        await share.setContents(repaired, of: "Drama/folder.jpg")
        await share.replace("Drama", with: [folderJPG("2"), picture("Drama/poster.jpg")])
        let refreshed = ArtworkReference.networkFile(try await fixture.reference(after: 1.1))
        let shown = await cache.image(for: refreshed, variant: .posterCard)
        XCTAssertEqual(shown?.cgImage?.width, Int(8 * UIGraphicsImageRendererFormat.default().scale))
    }
    #endif

    func testInterruptedDownloadDoesNotRejectThePicture() async throws {
        let share = CoverShare([
            "": [dir("Drama")], "Drama": [file("Drama/folder.jpg"), picture("Drama/poster.jpg")],
        ])
        let fixture = makeFixture(share)
        let loader = try await makeLoader(fixture)
        let cover = try await fixture.reference()
        await loader.prepareArtwork(cover)
        await share.holdReads(of: "Drama/folder.jpg")
        let load = Task { try await loader.loadArtwork(cover, maximumBytes: 32 << 20) }
        await share.waitUntilReading(1)
        load.cancel()
        await share.releaseReads()
        let result = await load.result
        XCTAssertThrowsError(try result.get())
        let found = await fixture.locator(for: cover)
        XCTAssertEqual(found?.relativePath, "Drama/folder.jpg")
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

    /// The old tile can still be loading when the refreshed row replaces it.
    func testPersistedTileDoesNotTakeTheRefreshedTilesAnswer() async throws {
        let share = CoverShare(["": [dir("Drama")], "Drama": [file("Drama/folder.jpg")]])
        let accountID = "folder-cover-\(UUID().uuidString)"
        let before = makeFixture(share, accountID: accountID)
        let persisted = try await before.reference()
        await before.coordinator.invalidate(accountKey: accountID)

        let relaunched = makeFixture(share, accountID: accountID)
        let refreshed = try await relaunched.reference()
        XCTAssertNotEqual(persisted, refreshed)
        await share.holdListings()
        let old = Task { await relaunched.locator(for: persisted) }
        await share.waitUntilHeld()
        let new = Task { await relaunched.locator(for: refreshed) }
        try await Task.sleep(for: .milliseconds(200))
        await share.releaseListings()
        let paths = [await old.value?.relativePath, await new.value?.relativePath]
        XCTAssertEqual(paths, ["Drama/folder.jpg", "Drama/folder.jpg"])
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

    /// Each refresh brings new references for the same folders.
    func testOnlyTheLatestAnswersAreKept() async throws {
        let names = ["A", "B", "C"]
        var tree = ["": names.map { dir($0) }]
        for name in names { tree[name] = [file("\(name)/folder.jpg")] }
        let share = CoverShare(tree)
        let fixture = makeFixture(share)
        let covers = try await fixture.provider.children(of: "share:root").compactMap(networkReference)
        XCTAssertEqual(covers.count, 3)
        let resolver = ShareFolderCoverResolver(
            accountID: fixture.accountID, credentialRevision: revision, store: await fixture.store(),
            sessionFactory: { _ in CoverSession(share) }, answerLimit: 2
        )
        await share.forgetListings()
        await resolver.prepare(covers[0])
        await resolver.prepare(covers[1])
        // The first tile is still loading, so the second answer is the oldest.
        var found = await resolver.locator(for: covers[0])
        XCTAssertEqual(found?.relativePath, "A/folder.jpg")
        await resolver.prepare(covers[2])

        found = await resolver.locator(for: covers[0])
        XCTAssertEqual(found?.relativePath, "A/folder.jpg")
        found = await resolver.locator(for: covers[2])
        XCTAssertEqual(found?.relativePath, "C/folder.jpg")
        found = await resolver.locator(for: covers[1])
        XCTAssertNil(found)
        await resolver.prepare(covers[1])
        found = await resolver.locator(for: covers[1])
        XCTAssertEqual(found?.relativePath, "B/folder.jpg", "a dropped answer is found again")
        let listed = await share.listed
        XCTAssertEqual(listed, ["A", "B", "C", "B"])
        await resolver.close()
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

    /// The second request can pass the first check, then wait for the catalog until
    /// the first one is done.
    func testRequestOvertakenByAnotherDoesNotListAgain() async throws {
        let share = CoverShare(["": [dir("Drama")], "Drama": [file("Drama/folder.jpg")]])
        let fixture = makeFixture(share)
        let cover = try await fixture.reference()
        await share.forgetListings()
        await share.holdListings()
        let first = Task { await fixture.coordinator.prepareArtwork(for: cover) }
        await share.waitUntilHeld()
        let store = await fixture.store()
        let catalog = DispatchSemaphore(value: 0)
        let busy = Task { await store.wait(for: catalog) }
        let second = Task { await fixture.coordinator.prepareArtwork(for: cover) }
        try await Task.sleep(for: .milliseconds(200))
        await share.releaseListings()
        await first.value
        catalog.signal()
        await busy.value
        await second.value
        let found = await fixture.coordinator.artworkLocator(for: cover)
        XCTAssertEqual(found?.relativePath, "Drama/folder.jpg")
        let listed = await share.listed
        XCTAssertEqual(listed, ["Drama"])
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
        let accountID: String
        let store: @Sendable () async -> ShareCatalogStore
        let rotateCredentials: @Sendable () async -> Void
        let share: CoverShare

        /// What a tile does: prepare outside the download permits, then load.
        func locator(for reference: NetworkArtworkReference) async -> NetworkFileLocator? {
            await coordinator.prepareArtwork(for: reference)
            return await coordinator.artworkLocator(for: reference)
        }

        /// The Drama folder's cover as its tile gets it some hours from now.
        func reference(after hours: Double = 0) async throws -> NetworkArtworkReference {
            if hours == 0 { _ = try await provider.children(of: "share:root") }
            let shown = await store().foldersWithCovers(
                [MediaItem(id: "d:Drama", title: "Drama", kind: .folder)],
                usingInventory: true, now: Date().addingTimeInterval(hours * 3_600)
            )
            guard case .networkFile(let reference) = shown.first?.artworkReferences(for: .poster).first else {
                throw MediaTransportError.unsupportedCapability("test")
            }
            return reference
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
            provider: provider, coordinator: coordinator, accountID: accountID,
            store: { await register(revision) },
            rotateCredentials: { _ = await register(CredentialRevision()) },
            share: share
        )
    }

    /// The app's loader over a session that serves the share's files.
    private func makeLoader(_ fixture: Fixture) async throws -> MediaShareArtworkLoader {
        let session = CoverSession(
            fixture.share, accountID: fixture.accountID, credentialRevision: revision, role: .playback
        )
        let registry = MediaTransportResolverRegistry()
        try await registry.register(session: session)
        let key = session.key
        return MediaShareArtworkLoader(
            resolver: MediaTransportNetworkFileResolver(registry: registry) { _ in key },
            catalogCoordinator: fixture.coordinator
        )
    }

    private func assertUnavailable(
        _ loader: MediaShareArtworkLoader, _ reference: NetworkArtworkReference, line: UInt = #line
    ) async {
        await loader.prepareArtwork(reference)
        do {
            _ = try await loader.loadArtwork(reference, maximumBytes: 32 << 20)
            XCTFail("expected no picture", line: line)
        } catch let error as ArtworkNetworkFileLoadError {
            XCTAssertEqual(error.failure, .unavailable, line: line)
            await loader.reportArtworkFailure(error.failure, for: reference)
        } catch {
            XCTFail("\(error)", line: line)
        }
    }

    /// Unless told otherwise, `CoverShare` serves a picture for this size and text
    /// for any other.
    private func picture(_ path: String) -> RemoteFileEntry { file(path, size: Int64(CoverShare.png.count)) }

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
            modifiedAt: Date(timeIntervalSince1970: 100), strongETag: "\"\(path.utf8.count)-\(size)\""
        )
    }
}

private extension ShareCatalogStore {
    /// Keeps the catalog busy, as a large query does.
    func wait(for signal: DispatchSemaphore) { signal.wait() }
}

private struct UnusedResolver: MediaTransportNetworkFileResolving {
    func resolve(_ locator: NetworkFileLocator) async throws -> MediaTransportResolvedSource {
        throw MediaTransportError.unsupportedCapability("test")
    }
}

/// An in-memory share that records every directory it is asked for.
private actor CoverShare {
    static let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    )!

    private var tree: [String: [RemoteFileEntry]]
    private var error: MediaTransportError?
    private var isHolding = false
    private var finishesWhenCancelled = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var holdWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var listed: [String] = []
    private(set) var openSessions = 0
    private(set) var downloads: [String] = []
    private var contents: [String: Data] = [:]
    private var heldPath: String?
    private var heldReads: [CheckedContinuation<Void, Never>] = []
    private var readWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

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
    func holdReads(of path: String) { heldPath = path }
    func setContents(_ data: Data, of path: String) { contents[path] = data }
    private var deniedPath: String?
    func denyRead(of path: String?) { deniedPath = path }
    func read(_ path: String) async throws -> Data? {
        downloads.append(path)
        if path == deniedPath { throw MediaTransportError.permissionDenied }
        readWaiters.removeAll { waiter in
            guard downloads.count >= waiter.count else { return false }
            waiter.continuation.resume()
            return true
        }
        if path == heldPath { await withCheckedContinuation { heldReads.append($0) } }
        return contents[path]
    }
    func waitUntilReading(_ count: Int) async {
        guard downloads.count < count else { return }
        await withCheckedContinuation { readWaiters.append((count, $0)) }
    }
    func releaseOneRead() { heldReads.removeFirst().resume() }
    func releaseReads() {
        heldPath = nil
        heldReads.forEach { $0.resume() }
        heldReads.removeAll()
    }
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

    init(
        _ share: CoverShare, accountID: String = "account",
        credentialRevision: CredentialRevision = .init(), role: MediaTransportRole = .metadata
    ) {
        self.share = share
        key = MediaTransportSessionKey(
            accountID: accountID, credentialRevision: credentialRevision,
            endpoint: try! MediaTransportEndpointIdentity(
                transportIdentifier: "https", host: "nas.example.com", rootPath: "/dav"
            ),
            trustRevision: UUID(), role: role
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
        MediaTransportSourceLease(source: CoverSource(share, locator))
    }
}

private final class CoverSource: MediaTransportByteSource {
    let byteSize: Int64
    let supportsPersistentByteReuse = true
    let preferredReadSize = 1 << 20
    private let path: String
    private let share: CoverShare

    init(_ share: CoverShare, _ locator: NetworkFileLocator) {
        self.share = share
        path = locator.relativePath
        byteSize = locator.representation.size
    }

    func read(at offset: Int64, length: Int) async throws -> Data {
        let contents = try await share.read(path)
        try Task.checkCancellation()
        let bytes = contents ?? (byteSize == Int64(CoverShare.png.count) ? CoverShare.png : Data(repeating: 0x61, count: Int(byteSize)))
        return bytes.subdata(in: Int(offset)..<min(bytes.count, Int(offset) + length))
    }
    func shutdown() async {}
}
