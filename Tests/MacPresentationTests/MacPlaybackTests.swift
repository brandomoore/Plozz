import AppKit
import AVFoundation
import AVKit
import CoreModels
import DownloadRuntime
import FeatureAuthCore
@testable import MediaDownloads
import FeatureShareOnboarding
import MetadataKit
import ProviderShare
import ProviderSilo
import ProviderSubsonic
import ShareRuntimeCore
import SwiftUI
import XCTest
@testable import AppShellMac
@testable import EnginePlozzigenMac

@MainActor
final class MacPlaybackTests: XCTestCase {
    func testVersionSwitchMatchesSubtitlesByRoleAndRejectsAmbiguousTracks() {
        let original = MediaTrack(id: 2, kind: .subtitle, displayTitle: "English", language: "eng")
        let reused = MediaTrack(id: 2, kind: .subtitle, displayTitle: "English", language: "en", isForced: true)
        let alternate = MediaTrack(id: 4, kind: .subtitle, displayTitle: "English", language: "en", isHearingImpaired: true)
        let match = MediaTrack(id: 7, kind: .subtitle, displayTitle: "English", language: "en")
        let other = MediaTrack(id: 8, kind: .subtitle, displayTitle: "Other", language: "en")
        XCTAssertEqual(MacPlayer.matchingSubtitle(original, in: [reused, alternate, match]), 7)
        XCTAssertNil(MacPlayer.matchingSubtitle(original, in: [reused, alternate]))
        XCTAssertNil(MacPlayer.matchingSubtitle(original, in: [match, other]))
        XCTAssertNil(MacPlayer.matchingSubtitle(nil, in: [match]))
        let french = MediaTrack(id: 2, kind: .subtitle, displayTitle: "French", language: "fr")
        let commentary = MediaTrack(id: 9, kind: .subtitle, displayTitle: "English", language: "eng", isCommentary: true)
        XCTAssertNil(MacPlayer.matchingSubtitle(original, in: [french, commentary]))
        var named = original
        named.sourceTitle = "Dialogue"
        var dialogue = match
        dialogue.sourceTitle = "Dialogue"
        XCTAssertEqual(MacPlayer.matchingSubtitle(named, in: [other, dialogue]), 7)
        named.language = "und"
        var unknown = other
        unknown.language = "und"
        XCTAssertNil(MacPlayer.matchingSubtitle(named, in: [unknown]))
        dialogue.language = nil
        XCTAssertEqual(MacPlayer.matchingSubtitle(named, in: [unknown, dialogue]), 7)
    }

    func testPartialResultsRespectCancellationAndLibraryRetirement() async throws {
        let store = AccountStore(secureStore: InMemorySecureStore())
        let accounts = try [ProviderKind.jellyfin, .emby].map { kind in
            let address = try XCTUnwrap(URL(string: "https://\(kind.rawValue).invalid"))
            let server = MediaServer(id: kind.rawValue, name: "Fixture", baseURL: address, provider: kind)
            let login = UserSession(server: server, userID: "fixture", userName: "Fixture", deviceID: "test", accessToken: "fixture")
            return try store.registerAuthenticatedSession(login).account
        }
        let root = try MacLibrary(account: accounts[0], store: store)
        root.include(accounts.dropFirst(), store: store, profileID: ProfileStore.defaultProfileID, localState: nil)
        defer { root.deactivate() }
        enum Action: CaseIterable { case complete, cancel, retire }
        for action in Action.allCases {
            let gate = AsyncStream.makeStream(of: Void.self)
            var publications: [[String]] = []
            let request = Task {
                try await root.combined(onResults: { publications.append($0.map(\.id)) }) { provider, _ in
                    if provider.kind == .jellyfin {
                        for await _ in gate.stream { break }
                    }
                    return [MediaItem(id: provider.kind.rawValue, title: provider.kind.rawValue, kind: .movie)]
                }
            }
            defer { gate.continuation.finish(); request.cancel() }
            try await eventually("Fast source did not publish") { !publications.isEmpty }
            XCTAssertEqual(publications, [["emby"]])
            if action == .cancel { request.cancel() }
            if action == .retire { root.deactivate() }
            gate.continuation.finish()
            do {
                let result = try await request.value
                XCTAssertEqual(action, .complete)
                XCTAssertEqual(result.value.map(\.id), ["jellyfin", "emby"])
                XCTAssertEqual(publications.last, ["jellyfin", "emby"])
            } catch is CancellationError {
                XCTAssertEqual(action, .cancel)
            } catch AppError.unauthorized {
                XCTAssertEqual(action, .retire)
            }
            if action != .complete { XCTAssertEqual(publications, [["emby"]]) }
        }
    }

    func testRestrictedInventoryDoesNotBlockAnotherServersHome() async throws {
        let gate = AsyncStream.makeStream(of: Void.self)
        let slow = try LoopbackHTTPServer { request in
            if request.target.contains("/Views") {
                for await _ in gate.stream { break }
                return .json(#"{"Items":[{"Id":"hidden","Name":"Private","CollectionType":"movies"}]}"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { gate.continuation.finish(); await slow.stop() }
        let fast = try LoopbackHTTPServer { request in
            if request.target.contains("/Latest") {
                return .json(#"[{"Id":"ready","Name":"Ready","Type":"Movie"}]"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await fast.stop() }
        let session = try localSession()
        for (id, listener) in [("slow", slow), ("fast", fast)] {
            let server = MediaServer(id: id, name: id, baseURL: try await listener.start(), provider: .jellyfin)
            session.choosingServer = true
            try session.connect(UserSession(server: server, userID: id, userName: id, deviceID: "test", accessToken: "fixture"))
        }
        let root = try XCTUnwrap(session.library)
        let restricted = try XCTUnwrap(root.additional.first)
        root.home.setEnabled(false, for: "\(restricted.account.id):hidden")
        let task = Task { await root.refresh() }
        defer { gate.continuation.finish(); task.cancel(); root.deactivate() }
        try await eventually("A hidden library blocked a different server") { root.recent.first?.id == "ready" }
        XCTAssertTrue(restricted.libraries.isEmpty)
        gate.continuation.finish()
        await task.value
        XCTAssertTrue(restricted.libraries.contains { $0.id == "hidden" })
        XCTAssertFalse(root.visibleLibraries(of: restricted).contains { $0.id == "hidden" })
        XCTAssertEqual(root.recent.map(\.id), ["ready"])
        let requests = await slow.requests
        XCTAssertFalse(requests.contains { $0.target.contains("/Latest") })
        XCTAssertEqual(requests.filter { $0.target.contains("/Views") }.count, 1)
    }

    func testHomeOnlyLoadsGlobalFeedsUsedByRowsOrFeaturedTitles() async throws {
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.prefix { $0 != "?" }
            if path.hasSuffix("/Views") {
                return .json(#"{"Items":[{"Id":"films","Name":"Films","CollectionType":"movies"}]}"#)
            }
            if path.hasSuffix("/Latest") {
                return .json(#"[{"Id":"new","Name":"New arrival","Type":"Movie"}]"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { await listener.stop() }
        let address = try await listener.start()
        let session = try localSession()
        for id in ["cinema", "family"] {
            let server = MediaServer(id: id, name: id, baseURL: address, provider: .jellyfin)
            session.choosingServer = true
            try session.connect(UserSession(server: server, userID: id, userName: id, deviceID: "test", accessToken: "fixture"))
        }
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        library.home.setEnabled(false, for: "\(library.account.id):excluded")
        library.home.setGlobalRowEnabled(false, for: .recentlyAdded)
        library.home.setGlobalRowEnabled(false, for: .continueWatching)
        library.hero.settings.isEnabled = false
        await library.refresh()
        XCTAssertNil(library.failure)
        XCTAssertTrue(library.loaded)
        XCTAssertEqual(library.homeLibraries.filter { $0.library.id == "films" }.count, 2)
        let hidden = await listener.requests.map(\.target)
        XCTAssertEqual(hidden.filter { $0.contains("BoxSet") }.count, 2)
        XCTAssertEqual(hidden.filter { !$0.contains("BoxSet") }.map { String($0.prefix { $0 != "?" }) }.sorted(),
                       ["/Users/cinema/Views", "/Users/family/Views"])
        XCTAssertTrue(library.recent.isEmpty)
        library.hero.settings.sources = [.recentlyAdded]
        library.hero.settings.isEnabled = true
        await library.refresh()
        XCTAssertEqual(library.recent.first?.id, "new")
        let featured = await listener.requests.dropFirst(hidden.count).map(\.target)
        XCTAssertEqual(featured.filter { $0.contains("/Latest") }.count, 2)
        XCTAssertFalse(featured.contains { $0.contains("/Resume") || $0.contains("/NextUp") })
        library.hero.settings.isEnabled = false
        library.home.setGlobalRowEnabled(true, for: .continueWatching)
        await library.refresh()
        let history = await listener.requests.dropFirst(hidden.count + featured.count).map(\.target)
        XCTAssertFalse(history.contains { $0.contains("/Latest") })
        XCTAssertEqual(history.filter { $0.contains("/Resume") }.count, 2)
        XCTAssertTrue(library.recent.isEmpty)
    }

    func testHomeShowsReadyTitlesWhileSidebarIsPending() async throws {
        let gate = AsyncStream.makeStream(of: Void.self)
        let listener = try LoopbackHTTPServer { request in
            let path = request.target.split(separator: "?").first ?? ""
            if path.hasSuffix("/Views") {
                for await _ in gate.stream { break }
                return .json(#"{"Items":[{"Id":"lib","Name":"Movies","CollectionType":"movies"}]}"#)
            }
            if path.hasSuffix("/Latest") {
                return .json(#"[{"Id":"title","Name":"Fixture","Type":"Movie"}]"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { gate.continuation.finish(); await listener.stop() }
        let address = try await listener.start()
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "fixture", name: "Fixture", baseURL: address, provider: .jellyfin)
        let login = UserSession(server: server, userID: "fixture", userName: "Fixture", deviceID: "test", accessToken: "fixture")
        let library = try MacLibrary(account: store.registerAuthenticatedSession(login).account, store: store)
        let refresh = Task { await library.refresh() }
        defer { gate.continuation.finish(); refresh.cancel(); library.deactivate() }
        try await eventually("Home waited for the sidebar") { library.recent.first?.id == "title" }
        XCTAssertTrue(library.libraries.isEmpty)
        gate.continuation.finish()
        await refresh.value
        XCTAssertEqual(library.libraries.first?.id, "lib")
    }

    func testHomeRefreshKeepsPendingEmbyHistoryUntilItsOwnEmptyResponse() async throws {
        actor Phase {
            var pending: ProviderKind?
            func hold(_ kind: ProviderKind) { pending = kind }
        }
        let phase = Phase()
        let embyGate = AsyncStream.makeStream(of: Void.self)
        let jellyfinGate = AsyncStream.makeStream(of: Void.self)
        let session = try localSession()
        for kind in [ProviderKind.emby, .jellyfin] {
            let id = kind.rawValue
            let gate = kind == .emby ? embyGate : jellyfinGate
            let server = try LoopbackHTTPServer { request in
                if request.target.contains("/Latest") { return .json("[]") }
                if request.target.contains("/Resume") {
                    if let pending = await phase.pending {
                        if kind == pending { for await _ in gate.stream { break } }
                    } else {
                        return .json("""
                        {"Items":[{"Id":"\(id)","Name":"\(id)","Type":"Movie","RunTimeTicks":36000000000,
                        "UserData":{"PlaybackPositionTicks":1200000000,"PlayedPercentage":3,"Played":false}}],"TotalRecordCount":1}
                        """)
                    }
                }
                return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
            addTeardownBlock { gate.continuation.finish(); await server.stop() }
            let media = MediaServer(id: id, name: id, baseURL: try await server.start(), provider: kind)
            session.choosingServer = true
            try session.connect(UserSession(server: media, userID: id, userName: id, deviceID: "test", accessToken: "fixture"))
        }
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        await root.refresh()
        let emby = try XCTUnwrap(root.continuing.first { $0.id == ProviderKind.emby.rawValue })
        XCTAssertEqual(root.continuing.count, 2)

        await phase.hold(.emby)
        root.revision = UUID()
        let refresh = Task { await root.refresh() }
        defer { embyGate.continuation.finish(); refresh.cancel() }
        try await eventually("Jellyfin's empty response did not publish") {
            !root.continuing.contains { $0.id == ProviderKind.jellyfin.rawValue }
        }
        XCTAssertEqual(root.continuing, [emby])
        XCTAssertNil(root.feeds.confirmedWatching(in: root))
        refresh.cancel()
        embyGate.continuation.finish()
        await refresh.value

        await phase.hold(.jellyfin)
        root.revision = UUID()
        let retry = Task { await root.refresh() }
        defer { jellyfinGate.continuation.finish(); retry.cancel() }
        try await eventually("Emby's empty response did not publish") {
            !root.continuing.contains { $0.id == emby.id }
        }
        XCTAssertTrue(root.continuing.isEmpty, "The cancelled refresh already confirmed Jellyfin was empty")
        jellyfinGate.continuation.finish()
        await retry.value
        XCTAssertEqual(root.feeds.confirmedWatching(in: root), [])
        XCTAssertTrue(root.continuing.isEmpty)
    }

    func testHomeInterleavesServersAndKeepsActualPlaybackOriginThroughAFailedRead() async throws {
        actor ResponseState {
            var status = 200
            func set(_ status: Int) { self.status = status }
        }
        let origin = ResponseState()
        let session = try localSession()
        for name in ["west", "east"] {
            let server = try LoopbackHTTPServer { request in
                if request.target.contains("/Views") {
                    return .json(#"{"Items":[{"Id":"films","Name":"Films","CollectionType":"movies"}]}"#)
                }
                if request.target.contains("/Latest") {
                    let items = (1...3).map { #"{"Id":"\#(name)\#($0)","Name":"\#(name) \#($0)","Type":"Movie"}"# }
                    return .json("[\(items.joined(separator: ","))]")
                }
                if request.target.contains("/Resume") {
                    let status = name == "west" ? await origin.status : 200
                    if status == 204 { return .json(#"{"Items":[],"TotalRecordCount":0}"#) }
                    let position = name == "west" ? 120 : 440
                    return .json("""
                    {"Items":[{"Id":"\(name)","Name":"Orbit","Type":"Movie","RunTimeTicks":36000000000,
                    "ProviderIds":{"Imdb":"tt1234567"},"UserData":{"PlaybackPositionTicks":\(position * 10_000_000),
                    "PlayedPercentage":\(position / 36),"Played":false}}],"TotalRecordCount":1}
                    """, status: status)
                }
                return .json(#"{"Items":[],"TotalRecordCount":0}"#)
            }
            addTeardownBlock { await server.stop() }
            let media = MediaServer(id: name, name: name, baseURL: try await server.start(), provider: .jellyfin)
            session.choosingServer = true
            try session.connect(UserSession(server: media, userID: name, userName: name, deviceID: "test", accessToken: "fixture"))
        }
        let root = try XCTUnwrap(session.library)
        defer { root.deactivate() }
        let west = try XCTUnwrap(root.additional.first)
        root.feeds.recordPlayback(MediaItem(id: "west", title: "Orbit", kind: .movie,
                                            providerIDs: ["Imdb": "tt1234567"]), owner: west)
        await root.refresh()
        XCTAssertEqual(root.recent.map(\.id), ["east1", "west1", "east2", "west2", "east3", "west3"])
        XCTAssertEqual(root.continuing.map(\.id), ["west"])
        XCTAssertEqual(root.continuing.first?.resumePosition, 120)
        XCTAssertEqual(root.continuing.first?.usesPlaybackOriginForHistory, true)
        XCTAssertEqual(root.continuing.first?.sources.count, 2)
        await origin.set(503)
        await root.refresh()
        XCTAssertNotNil(root.feeds.rowFailures[.continueWatching])
        XCTAssertEqual(root.homeIssues.map(\.id), [.global(.continueWatching)])
        XCTAssertEqual(root.continuing.map(\.id), ["west"])
        await origin.set(204)
        await root.refresh()
        XCTAssertNil(root.feeds.rowFailures[.continueWatching])
        XCTAssertTrue(root.homeIssues.isEmpty)
        XCTAssertTrue(root.continuing.isEmpty, "An absent origin must not be replaced by a stale peer")
    }

    func testHomeRelaunchHydratesOnlyStableRowsInMatchingViewerAndLibraryScope() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let hold = AsyncStream.makeStream(of: Void.self)
        actor Gate {
            var blocked = false
            func block() { blocked = true }
        }
        let gate = Gate()
        let server = try LoopbackHTTPServer { request in
            if request.target.contains("/Views") {
                return .json(#"{"Items":[{"Id":"films","Name":"Films","CollectionType":"movies"}]}"#)
            }
            if request.target.contains("/Resume") {
                if await gate.blocked { for await _ in hold.stream { break } }
                return .json(#"{"Items":[{"Id":"resume","Name":"Voyage","Type":"Movie","RunTimeTicks":36000000000,"UserData":{"PlaybackPositionTicks":18000000000,"PlayedPercentage":50}}],"TotalRecordCount":1}"#)
            }
            if request.target.contains("/Latest") {
                let blocked = await gate.blocked
                if blocked { for await _ in hold.stream { break } }
                let id = blocked ? "fresh" : "cached"
                return .json(#"[{"Id":"\#(id)","Name":"Orbit","Type":"Movie","ImageTags":{"Primary":"art"}}]"#)
            }
            return .json(#"{"Items":[],"TotalRecordCount":0}"#)
        }
        addTeardownBlock { hold.continuation.finish(); await server.stop() }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let media = MediaServer(id: "cinema", name: "Cinema", baseURL: try await server.start(), provider: .jellyfin)
        let account = try store.registerAuthenticatedSession(UserSession(
            server: media, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "private-fixture-value")).account
        func make(_ profile: String = "viewer") throws -> MacLibrary {
            let root = try MacLibrary(account: account, store: store, profileID: profile,
                                      viewer: MacViewer(profileID: profile, defaults: defaults))
            root.feeds.cacheDirectory = directory
            return root
        }
        let original = try make()
        await original.refresh()
        XCTAssertEqual(original.continuing.map(\.id), ["resume"])
        let poster = try XCTUnwrap(original.recent.first?.posterURL)
        original.deactivate()
        let files = try XCTUnwrap(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil))
        let snapshot = try XCTUnwrap(files.compactMap { $0 as? URL }.first { $0.pathExtension == "json" })
        let data = try Data(contentsOf: snapshot)
        XCTAssertNil(data.range(of: Data("private-fixture-value".utf8)))
        XCTAssertNil(data.range(of: Data("Voyage".utf8)))
        await gate.block()
        let restored = try make()
        let other = try make("other")
        let restricted = try make()
        restricted.home.setEnabled(false, for: "\(account.id):hidden")
        let loads = [restored, other, restricted].map { root in Task { await root.refresh() } }
        defer {
            hold.continuation.finish()
            loads.forEach { $0.cancel() }
            [restored, other, restricted].forEach { $0.deactivate() }
        }
        try await eventually("Warm Home waited for Latest") { restored.recent.first?.id == "cached" }
        try await eventually("Other scopes did not start a live read") {
            !other.libraries.isEmpty && !restricted.libraries.isEmpty
        }
        let hydrated = try XCTUnwrap(restored.recent.first?.posterURL)
        XCTAssertEqual(SyncURLSanitizer.sanitize(hydrated), SyncURLSanitizer.sanitize(poster))
        XCTAssertTrue(SyncURLSanitizer.containsCredential(hydrated))
        XCTAssertTrue(restored.continuing.isEmpty)
        XCTAssertTrue(other.recent.isEmpty && restricted.recent.isEmpty)
        hold.continuation.finish()
        for load in loads { await load.value }
        XCTAssertEqual(restored.recent.map(\.id), ["fresh"])
        XCTAssertEqual(restored.continuing.map(\.id), ["resume"])
        XCTAssertEqual(other.recent.map(\.id), ["fresh"])
        try store.remove(id: account.id)
        await restored.refresh()
        XCTAssertTrue(restored.libraries.isEmpty && restored.continuing.isEmpty && restored.recent.isEmpty)
        XCTAssertNotNil(restored.failure)
    }

    #if DEBUG
    func testArtworkSharesWorkUntilLastReaderLeavesAndRetiresWithLibrary() async throws {
        let bytes = try XCTUnwrap(NSApp.applicationIconImage.tiffRepresentation)
        let listener = try LoopbackHTTPServer { _ in
            .init(headers: ["Content-Type": "image/tiff"], body: bytes, delay: .milliseconds(250))
        }
        addTeardownBlock { await listener.stop() }
        let address = try await listener.start()
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "fixture", name: "Fixture", baseURL: address, provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "fixture", userName: "Fixture", deviceID: "test", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        let cache = library.artwork
        let first = Task { try await cache.image(url: address, maxPixels: 64, library: library) }
        let second = Task { try await cache.image(url: address, maxPixels: 64, library: library) }
        try await eventually("Expected one shared artwork request") { cache.joins == 1 }
        first.cancel()
        let image = try await second.value
        XCTAssertLessThanOrEqual(max(image.width, image.height), 64)
        do { _ = try await first.value; XCTFail("Cancelled reader received artwork") }
        catch is CancellationError {}
        let requests = await listener.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertNotNil(cache.cached(address, maxPixels: 64))
        XCTAssertNil(cache.cached(address, maxPixels: 512))
        library.deactivate()
        XCTAssertNil(cache.cached(address, maxPixels: 64))
        do { _ = try await cache.image(url: address, maxPixels: 64, library: library); XCTFail("Retired cache loaded artwork") }
        catch is CancellationError {}
    }
    #endif
    struct TemporaryStorage: DownloadStorageLocating {
        let root: URL
        func pinnedMediaDirectory() throws -> URL { root }
    }

    actor OriginalFixture {
        var interrupted = true
        func reconnect() { interrupted = false }

        func response(_ request: LoopbackHTTPServer.Request, media: Data) -> LoopbackHTTPServer.Response {
            switch request.target.split(separator: "?").first {
            case "/Items/fixture/PlaybackInfo", "/Items/alternate/PlaybackInfo":
                return .json("""
                {"MediaSources":[{"Id":"source","Container":"mp4","SupportsDirectPlay":true,
                 "MediaStreams":[{"Index":0,"Type":"Video","Codec":"h264"}]}]}
                """)
            case "/Users/fixture/Items/fixture":
                return .json(#"{"Id":"fixture","Name":"Fixture","Type":"Movie","RunTimeTicks":350000000}"#)
            case "/Users/fixture/Items/alternate":
                return .json(#"{"Id":"alternate","Name":"The final ascent","Type":"Episode","RunTimeTicks":350000000}"#)
            case "/Videos/fixture/stream.mp4", "/Videos/alternate/stream.mp4":
                return .init(headers: ["Content-Type": "video/mp4"], body: media, disconnect: interrupted)
            default: return .init(status: 404)
            }
        }
    }

    func testEmbyOriginalTransfersCompleteBodyAndReportFinalProgress() async throws {
        var body = Data(repeating: 0x67, count: 32 * 1_024 * 1_024 + 137)
        for index in stride(from: 0, to: body.count, by: 16_381) {
            body[index] = UInt8(truncatingIfNeeded: index)
        }
        let payload = body
        let server = try LoopbackHTTPServer { _ in
            .init(headers: ["Content-Type": "video/mp4", "ETag": "\"movie\""], body: payload)
        }
        addTeardownBlock { await server.stop() }
        let address = try await server.start()
        let root = DownloadTestFactory.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("movie.mp4")
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore())
        let engine = ManagedDownloadEngine(profileID: UUID().uuidString, registry: registry) { _, _, _, _ in
            .init(url: address, expectedDuration: nil, cleanupURL: nil)
        }
        let record = DownloadedMediaRecord(
            identity: .sameItemID("movie"), sourceKind: .managedHTTP, status: .downloading,
            managedHTTPSource: .init(provider: .emby, accountID: "test", itemID: "movie"),
            localFileName: file.lastPathComponent, totalBytes: Int64(payload.count),
            snapshot: .init(title: "Movie", kind: .movie))
        let progress = Progress(totalUnitCount: Int64(payload.count))
        for _ in 0..<3 {
            let start = ContinuousClock.now
            let count = try await engine.download(record: record, to: file) { written, total in
                XCTAssertEqual(total, Int64(payload.count))
                progress.completedUnitCount = written
            }
            let elapsed = start.duration(to: .now)
            XCTAssertEqual(count, Int64(payload.count))
            XCTAssertEqual(progress.completedUnitCount, count)
            XCTAssertEqual(try Data(contentsOf: file), payload)
            print("Emby loopback \(count) bytes in \(elapsed)")
            progress.completedUnitCount = 0
        }
    }

    func testUnverifiedHTTPPartialsRestartAndWrongRangesCannotComplete() async throws {
        let payload = Data("new media bytes".utf8)
        let server = try LoopbackHTTPServer { request in
            var headers = ["Content-Type": "application/octet-stream", "ETag": "\"same\""]
            if request.headers["range"] != nil {
                headers["Content-Range"] = "bytes 0-\(payload.count - 1)/\(payload.count)"
                return .init(status: 206, headers: headers, body: payload)
            }
            return .init(headers: headers, body: payload)
        }
        addTeardownBlock { await server.stop() }
        let address = try await server.start()
        let root = DownloadTestFactory.tempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("media.mp4")
        let validator = file.appendingPathExtension("source")
        let registry = DownloadedMediaRegistry(store: InMemoryDownloadedMediaStore())
        let engine = ManagedDownloadEngine(profileID: UUID().uuidString, registry: registry) { _, _, _, _ in
            .init(url: address, expectedDuration: nil, cleanupURL: nil)
        }
        let record = DownloadedMediaRecord(
            identity: .sameItemID("movie"), sourceKind: .managedHTTP, status: .downloading,
            managedHTTPSource: .init(provider: .jellyfin, accountID: "test", itemID: "movie"),
            localFileName: file.lastPathComponent, totalBytes: Int64(payload.count),
            snapshot: .init(title: "Movie", kind: .movie))
        let partial = Data("old".utf8)
        try partial.write(to: file)
        try JSONEncoder().encode(["eTag": "\"same\""]).write(to: validator)
        do {
            _ = try await engine.download(record: record, to: file) { _, _ in }
            XCTFail("Mismatched range was accepted")
        } catch MediaDownloadError.cannotOpenSource {}
        XCTAssertEqual(try Data(contentsOf: file), partial)
        XCTAssertFalse(FileManager.default.fileExists(atPath: validator.path))
        _ = try await engine.download(record: record, to: file) { _, _ in }
        let requests = await server.requests
        XCTAssertEqual(requests.map { $0.headers["range"] }, ["bytes=3-", nil])
        XCTAssertEqual(try Data(contentsOf: file), payload)
    }

    private struct RestartFixture {
        let session: MacSession
        let downloads: MacDownloads
        let listener: LoopbackHTTPServer
        let storage: PlatformDownloadStorageLocator
        let directory: URL
        let movie: URL
        let media: Data
        let window: NSWindow

        @MainActor func mount() throws {
            let observers = MacDownloadObservers(library: try XCTUnwrap(session.library)).environment(session)
            window.contentView = NSHostingView(rootView: observers)
            window.orderBack(nil)
        }
    }

    // Simulate process interruption by keeping the transfer open through host exit. Do not
    // first stop the server, retire the library or cancel the queue.
    private static var interruptedDownload: RestartFixture?

    private func restartFixture(producing: Bool, offline: Bool = false) async throws -> RestartFixture {
        guard let value = ProcessInfo.processInfo.environment["PLOZZ_MAC_DOWNLOAD_RUN"] else {
            throw XCTSkip("Requires separate Mac download producer and recovery hosts.")
        }
        let run = try XCTUnwrap(UUID(uuidString: value)).uuidString
        let directory = try PlatformDownloadStorageLocator(subdirectory: "MacDownloadTests/\(run)").pinnedMediaDirectory()
        let marker = directory.appendingPathComponent("producer.pid")
        if producing {
            guard try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty else {
                throw AppError.invalidResponse
            }
        } else {
            let pid = try String(contentsOf: marker, encoding: .utf8)
            guard try XCTUnwrap(Int32(pid)) != ProcessInfo.processInfo.processIdentifier else {
                XCTFail("Recovery must run in a new host")
                throw AppError.invalidResponse
            }
        }
        let movie = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let media = try Data(contentsOf: movie)
        let endpoint = OriginalFixture()
        let listener = try LoopbackHTTPServer { request in
            guard request.target.hasPrefix("/Videos/") else { return await endpoint.response(request, media: media) }
            if producing {
                return .init(headers: ["Content-Type": "video/mp4", "ETag": "\"restart\"",
                                       "Content-Length": String(media.count)],
                             body: media.prefix(256 * 1024), liveDuration: .seconds(60))
            }
            return Self.mediaResponse(request, media: media, type: "video/mp4", etag: "\"restart\"")
        }
        addTeardownBlock { @MainActor in
            if Self.interruptedDownload?.listener !== listener { await listener.stop() }
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(offline, forKey: OfflineMode.preferenceKey)
        let previous = OfflineMode.shared.isEnabled
        addTeardownBlock {
            OfflineMode.shared.setEnabled(previous)
            defaults.removePersistentDomain(forName: suite)
        }
        let disk = OfflineValidationDiskStore(url: directory.appendingPathComponent("catalog.json"))
        let state = try DurableLocalStateStore(secureStore: disk)
        let session = MacSession(defaults: defaults, initialVolume: 0, localState: state, liveTVStorage: InMemorySecureStore())
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "restart-\(run)", name: "Local", baseURL: try await listener.start(), provider: .jellyfin)
        try session.connect(.init(server: server, userID: "fixture", userName: "Fixture", deviceID: run, accessToken: "fixture"))
        let viewer = try XCTUnwrap(session.viewer)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        let downloads = try XCTUnwrap(session.library?.downloads)
        let storage = PlatformDownloadStorageLocator(subdirectory: "PlozzDownloads/\(downloads.catalog)")
        if producing {
            let root = try storage.pinnedMediaDirectory()
            guard try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty else { throw AppError.invalidResponse }
        }
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        addTeardownBlock { @MainActor in
            if Self.interruptedDownload?.session !== session {
                session.closePlayer()
                session.library?.deactivate()
                window.close()
            }
        }
        return RestartFixture(session: session, downloads: downloads, listener: listener, storage: storage,
                              directory: directory, movie: movie, media: media, window: window)
    }

    func testPrepareActiveAndPausedDownloadsForProcessExit() async throws {
        let fixture = try await restartFixture(producing: true)
        let downloads = fixture.downloads
        try fixture.mount()
        try await eventually("Download observation did not start") { downloads.hasLoadedRecords }
        XCTAssertTrue(downloads.records.isEmpty)
        for id in ["fixture", "alternate"] {
            await downloads.save(MediaItem(id: id, title: id, kind: id == "fixture" ? .movie : .episode), version: nil)
            XCTAssertNil(downloads.failure)
            try await eventually("No partial transfer for \(id)") {
                downloads.records.contains { $0.snapshot.sourceItemID == id && $0.status == .downloading && $0.bytesDownloaded > 0 }
            }
            let record = try XCTUnwrap(downloads.records.first { $0.snapshot.sourceItemID == id })
            let file = try fixture.storage.pinnedFileURL(for: record)
            XCTAssertGreaterThan(try Data(contentsOf: file).count, 0)
            XCTAssertLessThan(record.bytesDownloaded, try XCTUnwrap(record.totalBytes))
            if id == "fixture" {
                await downloads.pause(record)
                await downloads.queue.drainForTesting()
            }
        }
        let saved = await downloads.registry.all()
        XCTAssertEqual(saved.first { $0.snapshot.sourceItemID == "fixture" }?.pauseReason, .manual)
        XCTAssertEqual(saved.first { $0.snapshot.sourceItemID == "alternate" }?.status, .downloading)
        guard testRun?.failureCount == 0 else { return }
        let pid = ProcessInfo.processInfo.processIdentifier
        try String(pid).write(to: fixture.directory.appendingPathComponent("producer.pid"), atomically: true, encoding: .utf8)
        Self.interruptedDownload = fixture
        print("MAC_DOWNLOAD producer=\(pid) manual=paused automatic=downloading")
    }

    func testRecoverDownloadsAfterProcessExitAndPlayOffline() async throws {
        try await verifyDownloadRestart(startOffline: false)
    }

    func testOfflineRestartDefersInterruptedDownloadsUntilOnline() async throws {
        try await verifyDownloadRestart(startOffline: true)
    }

    private func verifyDownloadRestart(startOffline: Bool) async throws {
        let fixture = try await restartFixture(producing: false, offline: startOffline)
        let session = fixture.session
        let downloads = fixture.downloads
        let storage = fixture.storage
        let records = await downloads.registry.all()
        XCTAssertEqual(records.count, 2)
        let manual = try XCTUnwrap(records.first { $0.snapshot.sourceItemID == "fixture" })
        let active = try XCTUnwrap(records.first { $0.snapshot.sourceItemID == "alternate" })
        XCTAssertEqual(manual.status, .paused)
        XCTAssertEqual(manual.pauseReason, .manual)
        XCTAssertEqual(active.status, .downloading)
        let offsets = try [active, manual].map { record in
            let partial = try Data(contentsOf: storage.pinnedFileURL(for: record))
            XCTAssertGreaterThan(record.bytesDownloaded, 0)
            XCTAssertGreaterThanOrEqual(Int64(partial.count), record.bytesDownloaded)
            XCTAssertLessThan(partial.count, fixture.media.count)
            XCTAssertEqual(partial, fixture.media.prefix(partial.count))
            return partial.count
        }
        try fixture.mount()
        XCTAssertEqual(session.offlineMode, startOffline)
        if startOffline {
            try await eventually("Offline launch did not load the partial downloads") { downloads.records.count == 2 }
            await downloads.resume(manual)
            let playable = await downloads.playable(itemID: "alternate", version: nil)
            XCTAssertNil(playable)
            let requests = await fixture.listener.requests
            XCTAssertTrue(requests.isEmpty)
            session.setOfflineMode(false)
            XCTAssertFalse(session.offlineMode)
        }
        try await eventually("Interrupted transfer was not automatically recovered", timeout: .seconds(30)) {
            downloads.records.contains { $0.identityKey == active.identityKey && $0.status == .completed }
        }
        let paused = await downloads.registry.record(forKey: manual.identityKey)
        XCTAssertEqual(paused?.pauseReason, .manual)
        let automatic = await fixture.listener.requests.filter { $0.target.hasPrefix("/Videos/") }
        XCTAssertEqual(automatic.map { $0.target.prefix { $0 != "?" } }, ["/Videos/alternate/stream.mp4"])
        await downloads.resume(manual)
        try await eventually("Manual resume did not complete", timeout: .seconds(30)) {
            downloads.records.count == 2 && downloads.records.allSatisfy { $0.status == .completed }
        }
        await downloads.queue.drainForTesting()
        let transfers = await fixture.listener.requests.filter { $0.target.hasPrefix("/Videos/") }
        XCTAssertEqual(transfers.map { $0.target.prefix { $0 != "?" } }, ["/Videos/alternate/stream.mp4", "/Videos/fixture/stream.mp4"])
        XCTAssertEqual(transfers.map { $0.headers["range"] }, offsets.map { "bytes=\($0)-" })
        XCTAssertEqual(transfers.map { $0.headers["if-range"] }, ["\"restart\"", "\"restart\""])
        for record in downloads.records {
            XCTAssertTrue(FileManager.default.contentsEqual(atPath: try storage.pinnedFileURL(for: record).path, andPath: fixture.movie.path))
        }
        await fixture.listener.stop()
        session.setOfflineMode(true)
        XCTAssertTrue(session.offlineMode)
        fixture.window.contentView = NSHostingView(rootView: MacRootView(session: session))
        let completed = try XCTUnwrap(downloads.records.first { $0.identityKey == active.identityKey })
        let item = try await downloads.offline.item(id: "alternate")
        session.play(item)
        try await eventually("Offline selection did not open the recovered file") { session.player != nil || session.failure != nil }
        let player = try XCTUnwrap(session.player)
        guard case .video(let request) = player.request else { return XCTFail("Expected a downloaded movie or episode") }
        XCTAssertEqual(request.streamURL, try storage.pinnedFileURL(for: completed))
        try await eventually("Recovered video did not advance offline") {
            player.engine.hasFirstFrameReadyForDisplay && player.state == .playing && player.engine.currentTime > 1
        }
        XCTAssertEqual(player.engine.volume, 0)
        session.closePlayer()
        await player.stop()?.value
        let progress = await downloads.registry.record(forKey: active.identityKey)?.snapshot.resumePosition
        XCTAssertGreaterThan(try XCTUnwrap(progress), 0)
        session.addProfile(named: "Other", sourceIDs: [downloads.account.id])
        let other = try XCTUnwrap(session.library?.downloads)
        XCTAssertNotEqual(other.catalog, downloads.catalog)
        XCTAssertFalse(downloads.available)
        await other.reload()
        XCTAssertTrue(other.records.isEmpty)
        await other.play(completed, session: session)
        XCTAssertNil(session.player)
        XCTAssertNotNil(other.failure)
        guard testRun?.failureCount == 0 else { return }
        print("MAC_DOWNLOAD recovery=\(ProcessInfo.processInfo.processIdentifier) offsets=\(offsets) startedOffline=\(startOffline)")
        try FileManager.default.removeItem(at: storage.pinnedMediaDirectory())
        try FileManager.default.removeItem(at: fixture.directory)
    }

    func testManualPauseResumesValidatedBytesAfterRelaunch() async throws {
        let bytes = Data((0..<(512 * 1024)).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 8)) })
        let endpoint = OriginalFixture()
        let listener = try LoopbackHTTPServer { request in
            guard request.target.hasPrefix("/Videos/fixture/stream.mp4") else {
                return await endpoint.response(request, media: bytes)
            }
            let offset = request.headers["range"].flatMap { Int($0.dropFirst(6).dropLast()) } ?? 0
            guard bytes.indices.contains(offset) else { return .init(status: 416) }
            var headers = ["Content-Type": "video/mp4", "ETag": "\"fixture-one\""]
            if offset > 0 { headers["Content-Range"] = "bytes \(offset)-\(bytes.count - 1)/\(bytes.count)" }
            return .init(status: offset == 0 ? 200 : 206, headers: headers, body: Data(bytes.dropFirst(offset)))
        }
        addTeardownBlock { await listener.stop() }
        let suite = UUID().uuidString
        let directory = DownloadTestFactory.tempDirectory()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        let store = AccountStore(secureStore: InMemorySecureStore())
        session.restore { store }
        session.choosingServer = true
        let server = MediaServer(id: suite, name: "Local", baseURL: try await listener.start(), provider: .jellyfin)
        try session.connect(.init(server: server, userID: "fixture", userName: "Fixture", deviceID: suite, accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        let state = try DurableLocalStateStore(secureStore: InMemorySecureStore())
        let storage = TemporaryStorage(root: directory)
        library.viewer.downloadSettings.policy.maximumBytesPerSecond = 128 * 1024
        let restored = MacDownloadSettings(defaults: defaults, profileID: library.profileID)
        XCTAssertEqual(restored.policy.maximumBytesPerSecond, 128 * 1024)
        XCTAssertNil(MacDownloadSettings(defaults: defaults, profileID: "other").policy.maximumBytesPerSecond)
        func makeDownloads() throws -> MacDownloads {
            try MacDownloads(library: library, profileID: session.profileID, store: state, storageOverride: storage,
                             observer: StaticDownloadNetworkObserver())
        }
        let first = try makeDownloads()
        defer { first.retire(); library.deactivate() }
        let item = MediaItem(id: "fixture", title: "Fixture", kind: .movie)
        XCTAssertFalse(first.eligible(item.taggingSource("another-account"), version: nil))
        await first.save(item, version: nil)
        let deadline = ContinuousClock.now + .seconds(8)
        while await first.registry.all().first?.bytesDownloaded == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let active = await first.registry.all().first
        let record = try XCTUnwrap(active)
        XCTAssertEqual(record.status, .downloading)
        await first.pause(record)
        await first.queue.drainForTesting()
        let file = try storage.pinnedFileURL(for: record)
        let offset = try Data(contentsOf: file).count
        XCTAssertGreaterThan(offset, 0)
        XCTAssertLessThan(offset, bytes.count)
        first.retire()
        let second = try makeDownloads()
        defer { second.retire() }
        await second.queue.resumeInterrupted()
        let paused = await second.registry.all().first
        XCTAssertEqual(paused?.pauseReason, .manual)
        await second.resume(try XCTUnwrap(paused))
        await second.queue.drainForTesting()
        let saved = await second.registry.all().first
        XCTAssertEqual(saved?.status, .completed)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        let transfers = await listener.requests.filter { $0.target.hasPrefix("/Videos/fixture/stream.mp4") }
        XCTAssertEqual(transfers.count, 2)
        XCTAssertEqual(transfers.last?.headers["range"], "bytes=\(offset)-")
        XCTAssertEqual(transfers.last?.headers["if-range"], "\"fixture-one\"")
        try store.remove(id: library.account.id)
        await second.play(try XCTUnwrap(saved), session: session)
        XCTAssertNil(session.player)
        await second.reload()
        XCTAssertTrue(second.records.isEmpty)
    }

    func testInterruptedDownloadRestartOfflinePlaybackAndRemoval() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let media = try Data(contentsOf: fixture)
        let endpoint = OriginalFixture()
        let listener = try LoopbackHTTPServer { await endpoint.response($0, media: media) }
        addTeardownBlock { await listener.stop() }
        let address = try await listener.start()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "fixture", name: "Fixture", baseURL: address, provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "fixture", userName: "Fixture", deviceID: "fixture", accessToken: "fixture"))
        let library = try XCTUnwrap(session.library)
        let state = try DurableLocalStateStore(secureStore: InMemorySecureStore())
        let storage = TemporaryStorage(root: root)
        let downloads = try MacDownloads(library: library, profileID: session.profileID, store: state, storageOverride: storage)
        defer { downloads.retire(); session.closePlayer(); library.deactivate() }
        await downloads.save(MediaItem(id: "fixture", title: "Fixture", kind: .movie), version: nil)
        XCTAssertNil(downloads.failure)
        let deadline = ContinuousClock.now + .seconds(12)
        while await downloads.registry.all().first?.status.isActive == true && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        let interrupted = await downloads.registry.all().first
        let record = try XCTUnwrap(interrupted)
        XCTAssertEqual(record.status, .failed)
        let file = try storage.pinnedFileURL(for: record)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        await endpoint.reconnect()
        let events = await downloads.registry.events()
        await downloads.queue.resume(identityKey: record.identityKey)
        let retryDeadline = ContinuousClock.now + .seconds(12)
        while await downloads.registry.all().first?.status.isActive == true && ContinuousClock.now < retryDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        let saved = await downloads.registry.all().first
        let completed = try XCTUnwrap(saved)
        XCTAssertEqual(completed.status, .completed)
        if completed.status == .completed {
            var sawPartial = false
            for await event in events {
                guard case .item(let item) = event else { continue }
                if item.status == .completed { break }
                if let fraction = item.fractionCompleted, fraction > 0, fraction < 1 { sawPartial = true }
            }
            XCTAssertTrue(sawPartial, "Download completed without publishing intermediate progress")
        }
        await listener.stop()
        XCTAssertTrue(FileManager.default.contentsEqual(atPath: file.path, andPath: fixture.path))
        let other = try MacDownloads(library: library, profileID: "other", store: state, storageOverride: storage)
        await other.play(completed, session: session)
        XCTAssertNil(session.player)
        XCTAssertNotNil(other.failure)
        other.retire()
        await downloads.play(completed, session: session)
        let player = try XCTUnwrap(session.player)
        player.volume = 0
        let window = NSWindow(contentViewController: NSHostingController(rootView: MacRootView(session: session)))
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.close() }
        try await eventually("Offline frame missing") { player.engine.hasFirstFrameReadyForDisplay && player.engine.currentTime > 1 }
        session.closePlayer()
        await player.stop()?.value
        let progress = await downloads.registry.record(forKey: completed.identityKey)?.snapshot.resumePosition
        XCTAssertGreaterThan(try XCTUnwrap(progress), 0)
        await downloads.remove(completed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        await downloads.play(completed, session: session)
        XCTAssertNil(session.player)
        XCTAssertNotNil(downloads.failure)
    }

    private actor TestLease: LiveTVStreamLease {
        nonisolated let playbackSource: PlaybackSource
        var reports: [LiveTVPlaybackUpdate] = []
        var closes = 0

        init(url: URL) throws { playbackSource = .publicURL(try SecretFreeURLSource(url: url)) }
        func report(_ update: LiveTVPlaybackUpdate) { reports.append(update) }
        func close() { closes += 1 }
    }

    func testLiveReportsDrainBeforeSingleClose() async throws {
        let url = try XCTUnwrap(URL(string: "https://example.invalid/live"))
        let lease = try TestLease(url: url)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Test", baseURL: url, provider: .jellyfin)
        let login = UserSession(server: server, userID: "u", userName: "Test", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(login).account
        let library = try MacLibrary(account: account, store: store)
        let viewer = try XCTUnwrap(try localSession().viewer)
        let player = try MacPlayer(url: url, title: "Live", request: .live(lease), provider: library.provider,
                                   subtitles: viewer.subtitles)
        player.volume = 0
        viewer.subtitles.style.textColor = .cyan
        XCTAssertEqual(player.captionStyle.textColor, .cyan)
        viewer.subtitles.usesSeparateLiveTVStyle = true
        viewer.subtitles.resolvedLiveTVStyle.textColor = .yellow
        XCTAssertEqual(player.captionStyle.textColor, .yellow)
        XCTAssertEqual(viewer.subtitles.style.textColor, .cyan)
        viewer.subtitles.usesSeparateLiveTVStyle = false
        XCTAssertEqual(player.captionStyle.textColor, .cyan)
        player.update(.playing)
        player.update(.seeking)
        player.update(.playing)
        player.update(.paused)
        player.update(.seeking)
        player.update(.paused)
        player.update(.playing)
        player.stop()
        await player.stop()?.value
        let states = await lease.reports.map(\.state)
        let closes = await lease.closes
        XCTAssertEqual(states, [.started, .paused, .playing])
        XCTAssertEqual(closes, 1)
    }

    nonisolated static func mediaResponse(
        _ request: LoopbackHTTPServer.Request, media: Data, type: String, etag: String
    ) -> LoopbackHTTPServer.Response {
        var headers = ["Content-Type": type, "Accept-Ranges": "bytes", "ETag": etag]
        if request.method == "HEAD" { return .init(headers: headers, body: media) }
        if request.method == "GET", request.headers["range"] == nil { return .init(headers: headers, body: media) }
        guard request.method == "GET", let range = request.headers["range"], range.hasPrefix("bytes=") else {
            return .init(status: 400)
        }
        let bounds = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let start = Int(bounds[0]), media.indices.contains(start),
              let end = bounds[1].isEmpty ? media.count - 1 : Int(bounds[1]), end >= start else {
            return .init(status: 416)
        }
        let last = min(end, media.count - 1)
        headers["Content-Range"] = "bytes \(start)-\(last)/\(media.count)"
        return .init(status: 206, headers: headers, body: media.subdata(in: start..<(last + 1)))
    }

    func testDolbyVisionUsesProfileModeAndDeviceConversionPreference() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = URL(fileURLWithPath: "/movie.mkv")
        let request = PlaybackRequest(item: .init(id: "42", title: "Video", kind: .movie), streamURL: url)
        let player = try MacPlayer(url: url, title: request.item.title, request: .video(request),
                                   settings: .init(dolbyVisionProfile7: .hdr10))
        defer { player.stop() }
        player.deviceDefaults = defaults
        XCTAssertFalse(player.onDemandLoadOptions().convertsHDR10PlusToDolbyVision)
        defaults.set(true, forKey: HDR10PlusConversion.storageKey)
        let options = player.onDemandLoadOptions()
        XCTAssertTrue(options.convertsHDR10PlusToDolbyVision)
        XCTAssertEqual(options.dolbyVisionHandling, .baseLayerOnlyForProfile7)
        XCTAssertFalse(options.foldsDolbyVisionFEL)
    }

    func testMatroskaUsesTheResolvedURLAndCurrentBufferPreference() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = PlaybackReadAheadStore(defaults: defaults)
        let url = try XCTUnwrap(URL(string: "https://fixture.invalid/videos/42/stream"))
        var request = PlaybackRequest(item: .init(id: "42", title: "Orbit", kind: .movie), streamURL: url,
                                      sourceMetadata: .init(container: "mkv", video: .init(codec: "hvc1")))
        func check(_ resolved: URL, bounded: Bool, short: Bool, segments: Int? = nil, line: UInt = #line) throws {
            let player = try MacPlayer(url: resolved, title: request.item.title, request: .video(request))
            defer { player.stop() }
            player.deviceDefaults = defaults
            let options = player.onDemandLoadOptions()
            XCTAssertEqual(options.boundsResumedHeadFetch, bounded, line: line)
            XCTAssertEqual(options.vodSegmentDuration, short ? 1 : nil, line: line)
            XCTAssertEqual(options.forwardBufferSegments, segments, line: line)
            XCTAssertTrue(options.progressiveSegmentDelivery, line: line)
        }
        for bitrate: Int? in [nil, 15_999_999, 16_000_000] {
            request.sourceMetadata?.video?.bitrate = bitrate
            try check(url, bounded: true, short: bitrate == 16_000_000)
        }
        for (preference, count) in zip(PlaybackReadAhead.allCases.dropFirst(), [15, 75, 150, 2_700]) {
            store.save(preference)
            try check(url, bounded: true, short: false, segments: count)
        }
        try check(URL(fileURLWithPath: "/movie.mkv"), bounded: false, short: false)
        store.save(.automatic)
        request.sourceMetadata?.video?.codec = "avc1"
        try check(url, bounded: true, short: true)
        request.isManifestStream = true
        try check(url, bounded: false, short: false)
        request.isManifestStream = false
        request.deliveryMode = .remux
        try check(url, bounded: false, short: false)
        request.deliveryMode = .plozzigen
        request.sourceMetadata?.video?.codec = "av1"
        try check(url, bounded: false, short: false)
    }

    func testRemoteMatroskaResumeBoundsTheOpeningReadAndPlaysFromTheSavedPosition() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "song-performance", withExtension: "mkv"))
        let media = try Data(contentsOf: fixture)
        let server = try LoopbackHTTPServer {
            Self.mediaResponse($0, media: media, type: "video/x-matroska", etag: "\"fixture\"")
        }
        addTeardownBlock { await server.stop() }
        let origin = try await server.start()
        try await checkRemoteMatroska(server: server, url: origin.appendingPathComponent("videos/42/stream"), start: 15)
        try await checkRemoteMatroska(server: server, url: origin.appendingPathComponent("videos/43/stream"), start: 0)
    }

    private func checkRemoteMatroska(server: LoopbackHTTPServer, url: URL, start: TimeInterval) async throws {
        let request = PlaybackRequest(
            item: MediaItem(id: "42", title: "Orbit", kind: .movie), streamURL: url, startPosition: start,
            sourceMetadata: .init(container: "mkv", video: .init(codec: "h264", bitrate: 16_000_000))
        )
        let player = try MacPlayer(url: url, title: request.item.title, request: .video(request))
        player.volume = 0
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        defer { player.stop(); window.close() }
        window.contentView = NSHostingView(rootView: MacPlayerView(player: player, close: {}))
        window.orderBack(nil)
        try await eventually("The MKV did not present at the requested position") {
            player.state == .playing && player.engine.hasFirstFrameReadyForDisplay && !player.engine.isSeeking
                && abs(player.engine.currentTime - request.startPosition) < 2
        }
        let first = player.engine.currentTime
        try await eventually("The MKV did not advance") { player.engine.currentTime > first + 0.5 }
        XCTAssertEqual(player.engine.volume, 0)
        let requests = await server.requests
        let head = try XCTUnwrap(requests.first {
            $0.method == "GET" && $0.target == url.path && ($0.headers["range"]?.hasPrefix("bytes=0-") ?? true)
        })
        XCTAssertEqual(head.headers["range"], start > 0 ? "bytes=0-4194303" : "bytes=0-33554431")
    }

    func testWebDAVPersonalVideoPlaybackAndProfileResumeIsolation() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let files = MacShareFixture(files: [
            "Clip.mp4": try Data(contentsOf: fixture),
            "Subs/Clip.es.srt": Data("1\n00:00:00,100 --> 00:00:18,000\nFixture\n\n".utf8)
        ])
        let suite = files.root
        let listener = try LoopbackHTTPServer { files.response(to: $0) }
        addTeardownBlock { await listener.stop() }
        let address = try await listener.start().appendingPathComponent(suite, isDirectory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secure = InMemorySecureStore()
        let localState = try DurableLocalStateStore(secureStore: InMemorySecureStore())
        let store = AccountStore(
            secureStore: secure,
            mediaCredentialVault: MediaCredentialVault(secureStore: secure),
            credentialJournal: try CredentialMutationJournal(store: localState)
        )
        let session = MacSession(defaults: defaults, initialVolume: 0, localState: localState)
        session.restore { store }
        defer { session.cancelPreparation(); session.closePlayer(); session.library?.deactivate() }
        session.choosingServer = true
        let setup = UnifiedAddShareModel()
        let form = MacShareForm(model: setup) { prepare in try session.connectShare(prepare) }
        let setupWindow = offscreenWindow(size: .init(width: 460, height: 440))
        setupWindow.contentViewController = NSHostingController(rootView: VStack { form }.frame(width: 460))
        setupWindow.orderFront(nil)
        defer { setupWindow.close() }
        try await eventually("Share form did not open") { setup.step == .connect }
        setup.applyTransport(.webDAV)
        setup.address = address.absoluteString
        XCTAssertTrue(setup.canConnect)
        setup.connect()
        try await eventually("WebDAV setup did not validate the folder") {
            setup.step == .pickLocation && setup.locationLoad == .loaded
        }
        setup.displayName = "Family"
        setup.libraryContentType = .personalVideos
        setup.useCurrentFolder()
        XCTAssertFalse(session.choosingServer)
        setupWindow.orderOut(nil)
        let original = session.profileID
        let library = try XCTUnwrap(session.library)
        XCTAssertEqual(library.provider.kind, .mediaShare)
        let viewer = try XCTUnwrap(session.viewer)
        XCTAssertEqual(viewer.step, .libraries)
        try session.moveSetup(viewer, to: .theme)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        await library.refresh()
        XCTAssertNil(library.failure)
        XCTAssertEqual(library.libraries.map(\.title), ["Family"])
        let section = try XCTUnwrap(library.libraries.first)
        XCTAssertEqual(section.kind, .folder)
        let page = try await library.provider.items(in: section.id, kind: .folder, page: .init(limit: 10))
        let item = try XCTUnwrap(page.items.first { $0.kind == .video })
        let preview = try XCTUnwrap(item.artworkReferences(for: .poster).first)
        let grid = MacSectionPage(owner: library, section: section, request: .init(), mode: .titles, clearFilters: {})
        XCTAssertTrue(grid.landscape)
        setupWindow.contentView = NSHostingView(rootView: grid.environment(session))
        setupWindow.orderBack(nil)
        try await eventually("Personal video card did not load a frame") {
            library.artwork.cachedBitmap(preview, maxPixels: 560, blurred: false) != nil
        }
        XCTAssertNil(session.player)
        setupWindow.orderOut(nil)
        let detail = try await library.detail(for: item)
        XCTAssertNil(detail.resumePosition)

        session.play(detail)
        try await eventually("WebDAV negotiation stalled") { !session.busy }
        let player = try XCTUnwrap(session.player)
        guard case .networkFile(let locator) = player.request?.playbackSource else {
            return XCTFail("Expected a network file from the connected share")
        }
        XCTAssertEqual(locator.accountID, library.account.id)
        XCTAssertEqual(locator.relativePath, "Clip.mp4")
        guard case .video(let video) = player.request else { return XCTFail("Expected video playback") }
        let revision = try XCTUnwrap(video.sourceMetadata?.sourceRevision)
        var stoppedRevision: String?
        let report = player.onPlaybackReport
        player.onPlaybackReport = { request, progress, event in
            if event == .stop { stoppedRevision = progress.measuredFileRevision }
            report?(request, progress, event)
        }
        XCTAssertEqual(player.volume, 0)
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        let host = NSHostingView(rootView: MacRootView(session: session).transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        try await eventually("WebDAV video did not render") {
            player.engine.hasFirstFrameReadyForDisplay && player.state == .playing
        }
        XCTAssertEqual(player.engine.volume, 0)
        let initial = player.engine.currentTime
        try await eventually("WebDAV clock stalled") { player.engine.currentTime > initial + 0.5 }
        if let track = player.sidecars.first(where: { $0.language == "es" }) {
            player.selectMenuTrack(.init(track: track, title: track.displayTitle), secondary: false)
        }
        try await eventually("WebDAV sidecar not decoded") { !player.engine.subtitleCues.isEmpty }
        player.toggle()
        try await eventually("Pause failed") { player.state == .paused }
        player.seek(14)
        try await eventually("WebDAV seek did not land") {
            player.pendingPosition == nil && !player.engine.isSeeking && player.state == .paused &&
                abs(player.engine.currentTime - 14) < 0.5
        }
        let position = player.engine.currentTime
        session.closePlayer()
        await player.stop()?.value
        XCTAssertEqual(stoppedRevision, revision)
        XCTAssertEqual(player.engine.state, .idle)
        XCTAssertNil(session.player)
        let requests = await listener.requests
        XCTAssertTrue(requests.contains { $0.method == "GET" && $0.target.hasSuffix("/Clip.mp4") && $0.headers["range"] != nil })
        XCTAssertTrue(requests.contains { $0.method == "GET" && $0.target.hasSuffix("/Subs/Clip.es.srt") })

        session.addProfile(named: "Second")
        XCTAssertNotEqual(session.profileID, original)
        let other = try XCTUnwrap(session.library)
        XCTAssertEqual(other.account.id, library.account.id)
        let fresh = try await other.detail(for: detail)
        XCTAssertNil(fresh.resumePosition)
        session.select(profile: original)
        XCTAssertEqual(session.profileID, original)
        let restored = try XCTUnwrap(session.library)
        let resumed = try await restored.detail(for: detail)
        XCTAssertEqual(try XCTUnwrap(resumed.resumePosition), position, accuracy: 0.5)
        restored.hero.settings.isEnabled = false
        restored.home.setContinueWatchingAction(.play)
        restored.home.applyRows(.init(enabled: [.global(.continueWatching)],
                                      disabled: [.global(.recentlyAdded), .libraries]),
                                choices: MacHome.choices(for: restored))
        try await eventually("The original profile did not recover its Continue Watching card") {
            restored.loaded && restored.continuing.first?.id == resumed.id
        }
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try click(window, at: host.convert(.init(x: 320, y: host.isFlipped ? 115 : host.bounds.height - 115), to: nil))
        try await eventually("Clicking Continue Watching did not start playback") { session.busy || session.player != nil }
        try await eventually("WebDAV resume negotiation stalled") { !session.busy }
        let replay = try XCTUnwrap(session.player)
        let expected = restored.playback.settings.resumeRewindInterval.applied(to: position)
        guard case .video(let request) = replay.request else { return XCTFail("Expected a resumed video") }
        XCTAssertEqual(request.startPosition, expected, accuracy: 0.5)
        try await eventually("WebDAV playback did not resume") {
            replay.engine.hasFirstFrameReadyForDisplay && replay.state == .playing && replay.engine.currentTime > 0
        }
        XCTAssertEqual(replay.engine.currentTime, expected, accuracy: 1)
        XCTAssertEqual(replay.engine.volume, 0)
        session.closePlayer()
        await replay.stop()?.value
        session.disconnect()
        XCTAssertNil(session.library)
        XCTAssertTrue(store.loadAccounts().isEmpty)
        session.choosingServer = true
        ProfileStore(defaults: defaults).setActiveAccountIDs(["other"], forProfile: original)
        XCTAssertThrowsError(try session.connectShare { service in
            try service.prepareWebDAV(baseURL: address, auth: .anonymous, trustPin: nil, displayName: "Stale")
        })
        XCTAssertTrue(store.loadAccounts().isEmpty)
    }

    func testLiveJellyfin() async throws { try await exerciseServer(.jellyfin) }
    func testLiveEmby() async throws { try await exerciseServer(.emby) }
    func testLivePlex() async throws { try await exerciseServer(.plex) }

    func testLiveJellyfinAndEmbyAdvanceTogetherAndStopIndependently() async throws {
        let jellyfin = try await login(.jellyfin)
        let emby = try await login(.emby)
        guard jellyfin.server.baseURL != emby.server.baseURL, jellyfin.server.id != emby.server.id else {
            return XCTFail("Overlap requires two distinct servers")
        }
        for (first, second) in [(jellyfin, emby), (emby, jellyfin)] {
            let left = try localSession()
            let right = try localSession()
            let leftWindow = offscreenWindow(size: .init(width: 960, height: 540))
            let rightWindow = offscreenWindow(size: .init(width: 960, height: 540))
            defer {
                for session in [left, right] {
                    session.cancelPreparation()
                    session.closePlayer()
                    session.library?.deactivate()
                }
                leftWindow.close()
                rightWindow.close()
            }
            do {
                let mp4 = try await mountVideo(first, in: left, window: leftWindow, format: "mp4")
                let mkv = try await mountVideo(second, in: right, window: rightWindow, format: "mkv")
                try await requireAdvancingPictures([mp4, mkv], intervals: 3)
                let survivor = try XCTUnwrap(mkv.engine.nativePlayerLayer?.player?.currentItem)
                left.closePlayer()
                await mp4.stop()?.value
                guard left.player == nil, mp4.engine.state == .idle, right.player === mkv,
                      mkv.engine.nativePlayerLayer?.player?.currentItem === survivor else {
                    return XCTFail("Closing the first player affected the other session")
                }
                try await requireAdvancingPictures([mkv], intervals: 2)
                right.closePlayer()
                await mkv.stop()?.value
                guard right.player == nil, mkv.engine.state == .idle, mp4.engine.state == .idle else {
                    return XCTFail("Both players must finish idle")
                }
                print("MAC_LIVE overlap mp4=\(first.server.provider.rawValue) mkv=\(second.server.provider.rawValue) stoppedFirst=mp4 survivor=advanced both=idle")
            } catch {
                XCTFail("Overlapping \(first.server.provider.rawValue) and \(second.server.provider.rawValue) playback failed: \(type(of: error))")
                return
            }
        }
    }

    private func mountVideo(_ login: UserSession, in session: MacSession, window: NSPanel, format: String) async throws -> MacPlayer {
        session.choosingServer = true
        try session.connect(login)
        let owner = try XCTUnwrap(session.library)
        owner.viewer.playback.settings.versionSelectionMode = .serverOrder
        owner.libraries = try await owner.provider.libraries()
        let (detail, version) = try await scopedVideo(owner, format: format)
        session.play(detail, version: version, restart: true)
        try await eventually("\(format) negotiation stalled", timeout: .seconds(35)) { !session.busy }
        let player = try XCTUnwrap(session.player)
        guard case .authenticatedHTTP(let source) = player.request?.playbackSource,
              source.provider == login.server.provider, source.accountID == owner.account.id,
              source.credentialRevision == owner.account.credentialRevision, source.itemID == detail.id,
              version == nil || source.mediaSourceID == version?.id, player.volume == 0, player.engine.volume == 0 else {
            throw AppError.accessRestricted
        }
        window.contentView = NSHostingView(rootView: MacPlayerView(player: player, close: session.closePlayer))
        window.orderBack(nil)
        try await eventually("\(format) playback did not start", timeout: .seconds(40)) {
            player.engine.hasFirstFrameReadyForDisplay && player.engine.playbackPhase == .playing
                && player.engine.nativePlayerLayer?.player?.timeControlStatus == .playing
                && player.engine.currentTime > 0.5
        }
        let demuxers = try XCTUnwrap(player.engine.sourceContainerFormat).lowercased().split(separator: ",")
        guard demuxers.contains(format == "mkv" ? "matroska" : "mp4") else { throw AppError.invalidResponse }
        return player
    }

    private func requireAdvancingPictures(_ players: [MacPlayer], intervals: Int) async throws {
        let items = try players.map { try XCTUnwrap($0.engine.nativePlayerLayer?.player?.currentItem) }
        let outputs = items.map { _ in AVPlayerItemVideoOutput(outputSettings: nil) }
        for (item, output) in zip(items, outputs) { item.add(output) }
        defer { for (item, output) in zip(items, outputs) { item.remove(output) } }
        var frames = [(time: Double, observed: ContinuousClock.Instant)?](repeating: nil, count: players.count)
        func sample() -> [Double] {
            for index in players.indices {
                let player = players[index], item = items[index]
                let engine = player.engine
                guard engine.playbackPhase == .playing, !engine.isSeeking, engine.volume == 0,
                      let native = engine.nativePlayerLayer?.player, native.currentItem === item,
                      native.timeControlStatus == .playing else { return [] }
                var displayed = CMTime.invalid
                guard outputs[index].copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &displayed) != nil,
                      let time = engine.presentationAxisMap.sourceSeconds(forItemSeconds: displayed.seconds),
                      abs(time - engine.currentTime) < 0.5 else { continue }
                frames[index] = (time, .now)
            }
            let now = ContinuousClock.now
            return frames.compactMap { frame in
                guard let frame, now - frame.observed < .milliseconds(100) else { return nil }
                return frame.time
            }
        }
        var previous: [Double] = []
        try await eventually("Missing simultaneous decoded frames") {
            previous = sample()
            return previous.count == players.count
        }
        for _ in 0..<intervals {
            let start = ContinuousClock.now
            let clocks = players.map { $0.engine.currentTime }
            var current: [Double] = []
            let limit = Duration.milliseconds(1500)
            try await eventually("Decoded pictures did not advance together", timeout: limit) {
                current = sample()
                return current.count == players.count && zip(current, previous).allSatisfy { $0 - $1 >= 1 }
                    && zip(players, clocks).allSatisfy { $0.engine.currentTime - $1 >= 1 }
            }
            let elapsed = start.duration(to: .now)
            XCTAssertLessThan(elapsed, limit)
            let deltas = zip(current, previous).map { (($0 - $1) * 1000).rounded() }
            let clockDeltas = zip(players, clocks).map { (($0.engine.currentTime - $1) * 1000).rounded() }
            print("MAC_LIVE overlap players=\(players.count) elapsed=\(elapsed) decodedMs=\(deltas) clockMs=\(clockDeltas)")
            previous = current
        }
    }

    func testLiveScopedSources() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let selection = environment["PLOZZ_MAC_TEST_SOURCES"], environment["PLOZZ_MAC_TEST_BROKER"] != nil else {
            throw XCTSkip("Requires an explicit internal source selection and broker.")
        }
        let names = selection.split(separator: ",").map(String.init)
        let format = environment["PLOZZ_MAC_TEST_FORMAT"] ?? "mp4"
        let allowed = Set(["smb", "nfs", "webdav", "ftp", "ftps", "sftp", "subsonic", "silo", "jellyfin", "emby", "plex"])
        guard ["mp4", "mkv"].contains(format), !names.isEmpty, Set(names).count == names.count,
              Set(names).isSubset(of: allowed) else {
            throw AppError.invalidResponse
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secure = InMemorySecureStore()
        let state = try DurableLocalStateStore(secureStore: InMemorySecureStore())
        let store = AccountStore(secureStore: secure, mediaCredentialVault: MediaCredentialVault(secureStore: secure),
                                 credentialJournal: try CredentialMutationJournal(store: state))
        let session = MacSession(defaults: defaults, initialVolume: 0, localState: state, liveTVStorage: InMemorySecureStore())
        session.restore { store }
        defer { session.cancelPreparation(); session.closePlayer(); session.library?.deactivate() }
        var accounts: [(String, String)] = []
        var stage = "setup"
        do {
            for name in names {
                stage = "\(name) sign-in"
                session.choosingServer = true
                if let kind = ProviderKind(rawValue: name), [.jellyfin, .emby, .plex].contains(kind) {
                    try session.connect(try await login(kind, route: "combined"))
                } else if name == "silo" {
                    let config: SiloFixture = try await brokerConfiguration(name)
                    let auth = SiloAuthentication(baseURL: config.baseURL)
                    guard config.tokens.user.username == config.username, config.tokens.expires_in > 360 else {
                        throw AppError.accessRestricted
                    }
                    let profiles = try await auth.profiles(token: config.tokens.access_token)
                    let matches = profiles.filter { $0.name == config.profile }
                    guard matches.count == 1, let profile = matches.first, !profile.has_pin, !profile.is_child else {
                        throw AppError.accessRestricted
                    }
                    try session.connect(try await auth.makeSession(tokens: config.tokens, profile: profile,
                                                                  profileToken: nil, deviceID: config.deviceID))
                } else {
                    let config: LivePlaybackConfiguration = try await brokerConfiguration(name)
                    if name == "subsonic" {
                        let login = try await SubsonicProvider.signIn(address: config.required(config.baseURL?.absoluteString),
                            username: config.required(config.username), password: config.required(config.password),
                            usesAPIKey: false, deviceID: suite)
                        try session.connect(login)
                    } else {
                        let folder = ["ftp", "ftps", "webdav"].contains(name) ? config.baseURL?.path : config.path
                        guard let path = folder, !path.split(separator: "/").contains(".."),
                              !path.split(separator: "/").isEmpty else { throw AppError.accessRestricted }
                        try session.connectShare { service in
                            try config.prepareShare(name, service: service, library: .init(name: name, contentType: .personalVideos))
                        }
                    }
                }
                accounts.append((name, try XCTUnwrap(session.library).account.id))
            }
            let root = try XCTUnwrap(session.library)
            guard root.additional.count + 1 == names.count else { throw AppError.accessRestricted }
            root.viewer.playback.settings.versionSelectionMode = .serverOrder
            for (name, id) in accounts {
                stage = "\(name) browse"
                guard let owner = root.source(id), owner.authorized else { throw AppError.accessRestricted }
                owner.libraries = try await owner.provider.libraries()
                var expectedFile: String?
                let music = owner.provider as? any MusicProvider
                if name == "subsonic", let music {
                    let albums = try await music.musicItems(in: "", kind: .album, page: .init(limit: 3))
                    let album = try XCTUnwrap(albums.albums.first)
                    let section = try XCTUnwrap(owner.libraries.first(where: \.isMusic))
                    let scope = MacMusicScope(owner: owner, provider: music, section: section)
                    let tracks = try await scope.tracks(in: album.id, playlist: false, session: session)
                    guard tracks.first?.sourceAccountID == id else { throw AppError.accessRestricted }
                    scope.play(tracks, startingAt: 0, in: session)
                } else {
                    let (detail, version) = try await scopedVideo(owner, format: format)
                    guard detail.sourceAccountID == id else { throw AppError.accessRestricted }
                    expectedFile = owner.provider.kind == .mediaShare ? ShareProvider.exactFileRelativePath(for: detail) : version?.id
                    session.play(detail, version: version, restart: true)
                }
                stage = "\(name) negotiation"
                try await eventually("Source negotiation timed out", timeout: .seconds(35)) { !session.busy }
                let player = try XCTUnwrap(session.player)
                defer { session.closePlayer() }
                switch player.request?.playbackSource {
                case .networkFile(let locator):
                    guard locator.accountID == id, owner.provider.kind == .mediaShare,
                          locator.relativePath == expectedFile else { throw AppError.accessRestricted }
                case .authenticatedHTTP(let locator):
                    guard locator.accountID == id, locator.provider == owner.provider.kind,
                          expectedFile == nil || locator.mediaSourceID == expectedFile,
                          locator.credentialRevision == owner.account.credentialRevision else { throw AppError.accessRestricted }
                default: throw AppError.invalidResponse
                }
                guard player.volume == 0 else { throw AppError.invalidResponse }
                stage = "\(name) playback"
                let window = offscreenWindow(size: .init(width: 960, height: 540))
                window.contentView = NSHostingView(rootView: MacPlayerView(player: player, close: session.closePlayer))
                window.orderBack(nil)
                defer { window.close() }
                try await eventually("No advancing media", timeout: .seconds(40)) {
                    player.state == .playing && (player.isMusic || player.engine.hasFirstFrameReadyForDisplay)
                        && player.engine.currentTime > 0.5
                }
                if !player.isMusic {
                    let demuxers = try XCTUnwrap(player.engine.sourceContainerFormat).lowercased().split(separator: ",")
                    guard demuxers.contains(format == "mkv" ? "matroska" : "mp4") else { throw AppError.invalidResponse }
                }
                guard player.engine.volume == 0 else { throw AppError.invalidResponse }
                let target = min(12, player.engine.duration / 2)
                guard target > 2 else { throw AppError.invalidResponse }
                stage = "\(name) seek"
                let seek = try XCTUnwrap(player.seek(target))
                await seek.value
                guard abs(player.engine.currentTime - target) < 0.5 else { throw AppError.invalidResponse }
                try await eventually("Seek did not advance") {
                    player.state == .playing && player.engine.currentTime > target + 0.3 && player.engine.currentTime < target + 3
                }
                session.closePlayer()
                await player.stop()?.value
                guard session.library === root, session.player == nil, player.engine.state == .idle else {
                    throw AppError.invalidResponse
                }
                print("MAC_LIVE scoped \(name) sources=\(names.count) format=\(player.isMusic ? "music" : format) playback/seek/stop=passed")
            }
        } catch {
            XCTFail("Scoped playback failed during \(stage): \(type(of: error))")
        }
    }

    private func scopedVideo(_ owner: MacLibrary, format: String) async throws -> (MediaItem, MediaVersion?) {
        if let share = owner.provider as? ShareProvider {
            var folders = [share.fileBrowserLibrary.id]
            for _ in 0..<12 {
                guard !folders.isEmpty else { break }
                let page = try await share.items(in: folders.removeFirst(), kind: .folder, page: .init(limit: 30))
                if let file = page.items.first(where: { $0.kind == .video && $0.id.lowercased().hasSuffix(".\(format)") }) {
                    return (try await owner.detail(for: file.taggingSource(owner.account.id)), nil)
                }
                folders += page.items.filter { $0.kind == .folder }.map(\.id)
            }
        } else {
            let movies = try XCTUnwrap(owner.libraries.first { $0.kind == .movie })
            let page = try await owner.provider.items(in: movies.id, kind: .movie, page: .init(limit: 40))
            for item in page.items where item.kind == .movie && (item.runtime ?? 0) > 30 {
                let detail = try await owner.playbackInventory(for: item)
                if let version = detail.versions.first(where: {
                    !$0.isExternalSource && containerFormat($0.container, $0.fileName) == format
                }) { return (detail, version) }
                if containerFormat(detail.mediaInfo?.container, detail.mediaInfo?.fileName) == format { return (detail, nil) }
            }
        }
        throw AppError.notFound
    }

    private func livePlaybackWindow(_ session: MacSession, viewer: MacViewer) -> NSPanel {
        viewer.heroBackground.settings.trailerSources = .off
        viewer.playback.settings.versionSelectionMode = .serverOrder
        let window = offscreenWindow(size: .init(width: 960, height: 540))
        window.contentView = NSHostingView(rootView: MacRootView(session: session))
        window.orderBack(nil)
        return window
    }

    func testLiveRapidJellyfinMusic() async throws { try await rapidMusic(.jellyfin) }
    func testLiveRapidPlexMusic() async throws { try await rapidMusic(.plex) }

    private func rapidMusic(_ kind: ProviderKind) async throws {
        let login = try await login(kind)
        let session = try localSession()
        session.choosingServer = true
        try session.connect(login)
        let root = try XCTUnwrap(session.library)
        defer { session.cancelPreparation(); session.closePlayer(); root.deactivate() }
        let music = try XCTUnwrap(root.provider as? any MusicProvider)
        let viewer = try XCTUnwrap(session.viewer)
        try session.moveSetup(viewer, to: .theme)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        XCTAssertFalse(session.needsSetup)
        root.hero.settings.isEnabled = false
        root.home.setGlobalRowEnabled(false, for: .recentlyAdded)
        root.home.setGlobalRowEnabled(false, for: .continueWatching)
        let window = NSWindow(contentViewController: NSHostingController(rootView: MacRootView(session: session)))
        window.isReleasedWhenClosed = false
        window.setContentSize(.init(width: 960, height: 540))
        window.orderFront(nil)
        defer { window.close() }
        try await eventually("Missing music library") { root.loaded && root.libraries.contains(where: \.isMusic) }
        let library = try XCTUnwrap(root.visibleLibraries(of: root).first(where: \.isMusic))
        let scope = MacMusicScope(owner: root, provider: music, section: library)
        let page = try await music.musicItems(in: "", kind: .track, page: .init(limit: 12), libraryIDs: [library.id])
        let tracks = page.tracks.prefix(6).map { $0.taggingSource(root.account.id) }
        guard tracks.count == 6 else { return XCTFail("Six music tracks are required") }
        for sample in 0...5 {
            scope.play(tracks, startingAt: 2, in: session)
            try await eventually("Seed song did not advance") {
                session.queueIndex == 2 && (session.player?.engine.currentTime ?? 0) > 0.3
            }
            try await Self.checkRapidSelection(session: session, label: "\(kind.rawValue)-\(sample)",
                                               expectedID: tracks[5].id) { index in
                scope.play(tracks, startingAt: index, in: session)
            }
        }
    }

    static func checkRapidSelection(session: MacSession, label: String, expectedID: String,
                                    select: (Int) throws -> Void, release: () -> Void = {}) async throws {
        let old = try XCTUnwrap(session.player)
        let outgoing = try XCTUnwrap(old.engine.nativeAudioOnlyPlayer)
        XCTAssertEqual(old.engine.volume, 0)
        XCTAssertGreaterThan(outgoing.currentTime().seconds, 0.2)
        let begin = ContinuousClock.now
        func elapsed() -> Int {
            let duration = begin.duration(to: .now).components
            return Int(duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000)
        }
        try select(3)
        let stopped = elapsed()
        let oldRate = outgoing.rate
        let first = session.queueIndex
        try await Task.sleep(for: .milliseconds(50))
        try select(0)
        let second = session.queueIndex
        try await Task.sleep(for: .milliseconds(50))
        try select(5)
        let selected = elapsed()
        print("MAC_RUN rapid \(label) stop=\(stopped) finalSelection=\(selected) selectedIndex=\(session.queueIndex)")
        XCTAssertEqual(oldRate, 0, "Outgoing song did not stop synchronously")
        XCTAssertEqual(first, 3)
        XCTAssertEqual(second, 0)
        guard session.queueIndex == 5 else { return XCTFail("The final selection was dropped") }
        let deadline = ContinuousClock.now + .seconds(25)
        var ready: Int?
        while ContinuousClock.now < deadline {
            if let player = session.player, player !== old, case .audio(let request) = player.request,
               request.track.id == expectedID, session.queueIndex == 5,
               let native = player.engine.nativeAudioOnlyPlayer, native !== outgoing,
               native.currentItem?.status == .readyToPlay {
                if ready == nil { ready = elapsed() }
                let position = native.currentTime().seconds
                if native.timeControlStatus == .playing, position > 0.2, player.engine.playbackPhase == .playing {
                    let playback = elapsed()
                    XCTAssertEqual(player.engine.volume, 0)
                    XCTAssertEqual(request.queueIndex, 5)
                    let order = session.queueOccurrences
                    release()
                    try await Task.sleep(for: .milliseconds(500))
                    let progress = native.currentTime().seconds - position
                    XCTAssertGreaterThan(progress, 0.3)
                    XCTAssertTrue(session.player === player)
                    XCTAssertEqual(session.queueIndex, 5)
                    XCTAssertEqual(session.queueOccurrences, order)
                    XCTAssertEqual(outgoing.rate, 0)
                    XCTAssertNil(session.failure)
                    print("MAC_RUN rapid \(label) ready=\(try XCTUnwrap(ready)) playing=\(playback) sustained=\(Int(progress * 1000))")
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The sixth song did not sustain playback while earlier requests were pending")
    }

    private struct SiloFixture: Decodable {
        let baseURL: URL
        let deviceID: String
        let username: String
        let profile: String
        let tokens: SiloTokenPair
    }

    private struct Connection: Decodable {
        let baseURL: URL
        let username: String
        let password: String?
        let serverID: String?
        let userID: String?
        let token: String?
    }

    private func brokerConfiguration<Value: Decodable>(_ name: String, route: String? = nil) async throws -> Value {
        guard let address = ProcessInfo.processInfo.environment["PLOZZ_MAC_TEST_BROKER"], !address.isEmpty else {
            throw XCTSkip("An authorized internal server broker is required.")
        }
        guard let broker = URL(string: address), broker.scheme == "http", broker.host == "127.0.0.1",
              broker.user == nil, broker.password == nil, broker.query == nil else { throw AppError.invalidResponse }
        let endpoint = route.map { broker.appendingPathComponent($0) } ?? broker
        let client = URLSession(configuration: .ephemeral)
        defer { client.invalidateAndCancel() }
        let (bytes, response) = try await client.data(from: endpoint.appendingPathComponent(name))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AppError.invalidResponse }
        return try JSONDecoder().decode(Value.self, from: bytes)
    }

    private func login(_ kind: ProviderKind, route: String? = nil) async throws -> UserSession {
        do {
            let config: Connection = try await brokerConfiguration(kind.rawValue, route: route)
            let server = MediaServer(id: config.serverID ?? "test", name: "Test", baseURL: config.baseURL, provider: kind)
            let login: UserSession
            if kind == .plex {
                login = UserSession(server: server, userID: try XCTUnwrap(config.userID), userName: config.username,
                                    deviceID: "PlozzMacTests", accessToken: try XCTUnwrap(config.token))
            } else {
                login = try await PasswordSignInService(server: server, deviceID: "PlozzMacTests")
                    .signIn(username: config.username, password: config.password ?? "")
            }
            guard login.userName == config.username else { throw AppError.unauthorized }
            return login
        } catch let skip as XCTSkip {
            throw skip
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as AppError {
            // Keep live failures diagnostic without exposing account or server details.
            switch error {
            case .unknown: throw AppError.invalidResponse
            case .profilePINRequired: throw AppError.accessRestricted
            default: throw error
            }
        } catch is URLError {
            throw AppError.serverUnreachable
        } catch is DecodingError {
            throw AppError.decoding
        } catch {
            throw AppError.invalidResponse
        }
    }

    func testLiveCombinedIndexedShareSearch() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["PLOZZ_MAC_INDEXED_SEARCH"] == "1", environment["PLOZZ_MAC_TEST_BROKER"] != nil else {
            throw XCTSkip("Requires a dedicated, read-only WebDAV movie folder and three matching test libraries.")
        }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secure = InMemorySecureStore()
        let state = try DurableLocalStateStore(secureStore: InMemorySecureStore())
        let store = AccountStore(secureStore: secure, mediaCredentialVault: MediaCredentialVault(secureStore: secure),
                                 credentialJournal: try CredentialMutationJournal(store: state))
        let metadata = MacMetadataRuntime(defaults: defaults,
                                          baseline: .init(disabledSources: Set(MetadataEnrichmentConfig.defaultBaseOrder)))
        let shares = MacShares(store: store, metadata: metadata)
        var stage = "share scope"
        do {
            let config: LivePlaybackConfiguration = try await brokerConfiguration("webdav")
            guard let path = config.baseURL?.path.split(separator: "/"), path.count >= 2,
                  !path.contains(".."), !path.contains(".") else { throw AppError.accessRestricted }
            stage = "share account"
            let prepared = try config.prepareShare("webdav", service: .init(accountStore: store),
                                                   library: .init(name: "Fixture", contentType: .movies))
            // Catalogs are keyed by account, not viewer. Isolate the test account to
            // avoid opening an installed viewer's index.
            var account = prepared.account
            account.id = suite
            try store.addMediaShare(account, credential: prepared.credential, generatedPrivateKey: nil)
            let saved = try XCTUnwrap(store.loadAccounts().first)
            let viewer = MacViewer(profileID: suite, defaults: defaults, liveTVStorage: secure)
            stage = "share library"
            let root = try MacLibrary(account: saved, store: store, profileID: suite, localState: state,
                                      viewer: viewer, shares: shares)
            defer { root.deactivate() }
            let catalog = shares.catalog
            addTeardownBlock {
                await catalog.invalidate(accountKey: suite)
                let directory = URL.cachesDirectory.appendingPathComponent("Plozz", isDirectory: true)
                let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                for file in files where file.lastPathComponent.hasPrefix("share-catalog-\(suite)-") {
                    try FileManager.default.removeItem(at: file)
                }
            }
            let share = try XCTUnwrap(root.provider as? ShareProvider)
            stage = "bounded folder inventory"
            var folders = [share.fileBrowserLibrary.id]
            for index in 0..<12 {
                guard index < folders.count else { break }
                let page = try await share.items(in: folders[index], kind: .folder, page: .init(limit: 30))
                guard !page.hasMore, index != 0 || !page.items.isEmpty else { throw AppError.accessRestricted }
                folders += page.items.filter { $0.kind == .folder }.map(\.id)
                guard folders.count <= 12 else { throw AppError.accessRestricted }
            }
            stage = "index"
            let scanned = expectation(description: "Read-only share indexed")
            var reporter = ShareScanReporter.noop
            reporter.scanFinished = { id in if id == suite { scanned.fulfill() } }
            await catalog.configure(reporter: reporter)
            await share.rescan()
            await fulfillment(of: [scanned], timeout: 45)
            stage = "indexed movie"
            let indexed = try await share.latest(limit: 2)
            guard indexed.count == 1, let movie = indexed.first, movie.kind == .movie,
                  !movie.title.isEmpty, share.searchesOnDevice else { throw AppError.invalidResponse }
            var servers: [Account] = []
            for kind in [ProviderKind.jellyfin, .emby, .plex] {
                stage = "\(kind.rawValue) sign-in"
                let login = try await login(kind, route: "combined")
                servers.append(try store.registerAuthenticatedSession(login).account)
            }
            stage = "account membership"
            root.include(servers[...], store: store, profileID: suite, localState: state)
            guard Set(root.customRowAccounts.map(\.account.id)) == Set(servers.map(\.id) + [saved.id]),
                  root.additional.count == servers.count else { throw AppError.accessRestricted }
            stage = "search"
            try await verifyIndexedSearch(movie, in: root)
        } catch {
            XCTFail("Indexed search failed during \(stage): \(type(of: error))")
        }
    }

    private func verifyIndexedSearch(_ movie: MediaItem, in root: MacLibrary) async throws {
        let search = MacSearchState()
        let local = MediaItemSourceIdentity(accountID: root.account.id, itemID: movie.id)
        for cancel in [true, false] {
            search.query = movie.title
            let request = search.request(in: root)
            let start = ContinuousClock.now
            let task = Task { await search.load(request, in: root) }
            defer { task.cancel() }
            try await eventually("Missing indexed search result") {
                !search.results(for: request, in: root).items.isEmpty
            }
            let first = start.duration(to: .now)
            let partial = search.results(for: request, in: root)
            guard partial.loading, partial.failure == nil, partial.items.count == 1,
                  let hit = partial.items.first, local.matches(hit), !hit.hasMultipleSources else {
                return XCTFail("Indexed share was not the first independent source")
            }
            if cancel {
                task.cancel()
                await task.value
                let cancelled = search.results(for: request, in: root)
                guard cancelled.loading, cancelled.items == partial.items else {
                    return XCTFail("Cancelled search published a later result")
                }
                search.query = ""
                guard search.results(for: request, in: root).items.isEmpty,
                      search.results(for: search.request(in: root), in: root).items.isEmpty else {
                    return XCTFail("Cancelled results survived clearing Search")
                }
                continue
            }
            await task.value
            let elapsed = start.duration(to: .now)
            let final = search.results(for: request, in: root)
            guard !final.loading, final.failure == nil, final.items.contains(where: {
                local.matches($0) || $0.source(forAccountID: root.account.id)?.itemID == movie.id
            }) else {
                return XCTFail("Final search did not preserve the indexed movie")
            }
            let term = LibrarySearchQuery(movie.title)
            for owner in root.additional {
                let kind = owner.provider.kind.rawValue
                let match = final.items.first { item in
                    item.kind == .movie && term.matchesWholeDisplayTitle(item) &&
                        (item.sourceAccountID == owner.account.id || item.source(forAccountID: owner.account.id) != nil)
                }
                guard owner.authorized, let match else { return XCTFail("Missing matching \(kind) source") }
                let selected = match.source(forAccountID: owner.account.id).map { match.selectingSource($0, explicit: true) } ?? match
                let verified = try await owner.provider.item(id: selected.id)
                guard selected.sourceAccountID == owner.account.id, verified.id == selected.id, verified.kind == .movie,
                      term.matchesWholeDisplayTitle(verified) else { return XCTFail("Wrong \(kind) item or owner") }
                print("MAC_LIVE scoped \(kind) indexed-search owner=verified")
            }
            print("MAC_LIVE scoped webdav indexed-search first=\(first) final=\(elapsed) cancel=passed owner=verified")
        }
    }

    func testLiveCombinedHomeSearchAndSecondaryPlayback() async throws {
        let session = try localSession()
        defer { session.cancelPreparation(); session.closePlayer(); session.library?.deactivate() }
        for kind in [ProviderKind.jellyfin, .emby, .plex] {
            session.choosingServer = true
            try session.connect(try await login(kind, route: "combined"))
        }
        do {
            try await exerciseCombinedPlayback(session)
        } catch {
            XCTFail("Combined live playback failed: \(type(of: error))")
        }
    }

    private func exerciseCombinedPlayback(_ session: MacSession) async throws {
        let root = try XCTUnwrap(session.library)
        XCTAssertEqual(root.additional.count, 2)
        let viewer = try XCTUnwrap(session.viewer)
        try session.moveSetup(viewer, to: .theme)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        let startHome = ContinuousClock.now
        let refresh = Task { await root.refresh() }
        defer { refresh.cancel() }
        try await eventually("No usable Home titles") { !root.recent.isEmpty || !root.continuing.isEmpty }
        let first = startHome.duration(to: .now)
        await refresh.value
        print("MAC_HOME first=\(first) complete=\(startHome.duration(to: .now))")
        XCTAssertTrue(root.failure == nil, "Combined Home failed")
        XCTAssertFalse(root.recent.isEmpty)
        XCTAssertTrue(root.recent.allSatisfy { $0.sourceAccountID != nil && root.source($0.sourceAccountID) != nil })
        let feeds = try root.customRowAccounts.map { account in
            let owner = try XCTUnwrap(root.source(account.account.id))
            let films = try XCTUnwrap(owner.libraries.first { $0.kind == .movie })
            return HomeContentSource(feed: .library(.movie), accountID: owner.account.id,
                                     serverUserID: account.plexHomeUserID ?? owner.provider.session.userID,
                                     libraryID: films.id, title: films.title)
        }
        let custom = CollectionSection(name: "Mixed films", sources: feeds + [.init(home: .recentlyAdded)])
        try root.home.saveCollectionSection(custom, catalog: root.shelves.catalog(for: root.homeLibraries))
        let pager = try root.customRowPager(for: custom)
        let firstPage = try await pager.loadNext(limit: 12)
        XCTAssertFalse(firstPage.partial)
        XCTAssertTrue(firstPage.hasMore)
        let secondPage = try await pager.loadNext(limit: 12)
        XCTAssertFalse(secondPage.partial)
        XCTAssertGreaterThan(secondPage.items.count, firstPage.items.count)
        XCTAssertTrue(secondPage.items.allSatisfy { $0.sourceAccountID != nil && root.source($0.sourceAccountID)?.authorized == true })
        XCTAssertEqual(Set(secondPage.items.map(\.stablePresentationID)).count, secondPage.items.count)
        let secondary = try XCTUnwrap(root.additional.first { $0.provider.kind == .jellyfin })
        XCTAssertTrue(([root] + root.additional).allSatisfy { !$0.libraries.isEmpty })
        let section = try XCTUnwrap(secondary.libraries.first { $0.kind == .movie })
        let page = try await secondary.provider.items(in: section.id, kind: .movie, page: .init(limit: 12))
        let item = try XCTUnwrap(page.items.first { $0.kind == .movie && ($0.runtime ?? 0) > 120 })
        let search = MacSearchState()
        search.query = item.title
        let request = search.request(in: root)
        await search.load(request, in: root)
        let hits = search.results(for: request, in: root)
        XCTAssertFalse(hits.loading)
        XCTAssertTrue(hits.failure == nil, "Combined search failed")
        let hit = try XCTUnwrap(hits.items.first {
            ($0.id == item.id && $0.sourceAccountID == secondary.account.id) ||
            $0.sources.contains { $0.accountID == secondary.account.id && $0.itemID == item.id }
        })
        let selected = hit.source(forAccountID: secondary.account.id).map { hit.selectingSource($0, explicit: true) } ?? hit
        let detail = try await secondary.detail(for: selected)
        XCTAssertTrue(detail.id == item.id && detail.sourceAccountID == secondary.account.id,
                      "Search detail lost the secondary item or owner")
        let window = livePlaybackWindow(session, viewer: viewer)
        defer { window.close() }
        try await exerciseMergedRouting(root.continuing + root.recent + [hit], root: root, session: session)
        for owner in [root] + root.additional {
            try await exerciseContainers(owner, root: root, session: session, seed: owner === secondary ? detail : nil)
        }
        if let music = secondary.provider as? any MusicProvider,
           let musicSection = secondary.libraries.first(where: \.isMusic) {
            let page = try await music.musicItems(in: "", kind: .track, page: .init(limit: 8), libraryIDs: [musicSection.id])
            let songs = page.tracks.filter { ($0.duration ?? 0) > 15 }.map { $0.taggingSource(secondary.account.id) }
            if songs.count >= 2 {
                let scope = MacMusicScope(owner: secondary, provider: music, section: musicSection)
                scope.play(songs, startingAt: 0, in: session)
                try await eventually("Secondary music stalled") { session.player?.engine.currentTime ?? 0 > 1 }
                XCTAssertEqual(session.player?.engine.volume, 0)
                XCTAssertTrue(session.library === root)
                session.advance(.next)
                try await eventually("Secondary queue stalled") { session.player?.engine.currentTime ?? 0 > 1 }
                XCTAssertEqual(session.queueIndex, 1)
                let last = try XCTUnwrap(session.player)
                XCTAssertEqual(last.engine.volume, 0)
                last.toggle()
                try await eventually("Music did not pause before queue edits") { last.state == .paused }
                let position = last.engine.currentTime
                let occurrence = session.queueOccurrences[1]
                session.editQueue(.shuffle, for: last)
                session.enqueue([songs[1]], at: .next, from: scope, for: last)
                session.editQueue(.move(session.queueOccurrences[1], by: 1), for: last)
                session.editQueue(.shuffle, for: last)
                XCTAssertTrue(session.player === last)
                XCTAssertEqual(session.queue.count, songs.count + 1)
                XCTAssertEqual(session.queueIndex, 1)
                XCTAssertEqual(session.queueOccurrences[session.queueIndex], occurrence)
                XCTAssertTrue(session.queue[2] == songs[1], "Play Next lost the queued song")
                XCTAssertEqual(last.state, .paused)
                XCTAssertEqual(last.engine.currentTime, position, accuracy: 0.05)
                let edited = session.queueOccurrences
                let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
                session.open(file)
                let video = try XCTUnwrap(session.player)
                XCTAssertEqual(video.engine.volume, 0)
                try await eventually("Local takeover did not render") { video.engine.hasFirstFrameReadyForDisplay }
                XCTAssertEqual(last.engine.state, .idle)
                session.closePlayer()
                let suspended = try XCTUnwrap(session.musicReturn)
                XCTAssertNil(session.player)
                XCTAssertEqual(suspended.position, position, accuracy: 0.05)
                let start = ContinuousClock.now
                session.resumeMusic(suspended.id)
                try await eventually("Secondary music did not return after video") {
                    session.player?.isMusic == true && (session.player?.engine.currentTime ?? 0) > position + 0.1
                }
                let returned = try XCTUnwrap(session.player)
                XCTAssertEqual(returned.engine.volume, 0)
                guard case .authenticatedHTTP(let locator) = returned.request?.playbackSource else {
                    return XCTFail("No authenticated return source")
                }
                XCTAssertTrue(locator.accountID == secondary.account.id, "Music returned on the wrong server")
                XCTAssertEqual(try XCTUnwrap(returned.request).startPosition, position, accuracy: 0.05)
                XCTAssertEqual(session.queueOccurrences, edited)
                XCTAssertEqual(session.queueOccurrences[session.queueIndex], occurrence)
                print("MAC_LIVE secondary music return advancing=\(start.duration(to: .now))")
                returned.toggle()
                try await eventually("Returned music did not pause") { returned.state == .paused }
                let paused = returned.engine.currentTime
                session.editQueue(.clearHistory, for: returned)
                session.editQueue(.clearUpNext, for: returned)
                XCTAssertEqual(session.queueOccurrences, [occurrence])
                returned.toggle()
                try await eventually("Edited queue failed to resume") { returned.engine.currentTime > paused + 0.5 }
                XCTAssertEqual(returned.engine.volume, 0)
                session.closePlayer()
                await returned.stop()?.value
                XCTAssertTrue(session.queue.isEmpty)
                print("MAC_LIVE combined secondary music queue=passed")
            } else {
                print("MAC_LIVE combined secondary music skipped=insufficient-tracks")
            }
        } else {
            print("MAC_LIVE combined secondary music skipped=\(musicUnavailableReason(secondary))")
        }
        print("MAC_LIVE combined home/search/secondary playback=passed")
    }

    private func musicUnavailableReason(_ library: MacLibrary) -> String {
        library.provider is any MusicProvider ? "no-music-library" : "unsupported-provider"
    }

    private func exerciseMergedRouting(_ items: [MediaItem], root: MacLibrary, session: MacSession) async throws {
        let samples = items.compactMap { card -> (card: MediaItem, target: MediaItem)? in
            guard card.kind == .movie, card.hasMultipleSources, (card.runtime ?? 0) > 120,
                  !card.explicitSourceSelection, !card.explicitVersionSelection, card.editionOpeningSource == nil,
                  !card.isExtra, !card.isTrailer, let target = root.mergedPlayItem(card), target.hasMultipleSources else { return nil }
            return (card, target)
        }
        let switches = samples.filter { $0.target.sourceAccountID != $0.card.sourceAccountID }
        let sample = switches.first { $0.card.usesPlaybackOriginForHistory } ?? switches.first
            ?? samples.first { $0.card.usesPlaybackOriginForHistory } ?? samples.first
        guard let (card, target) = sample else {
            print("MAC_LIVE automatic skipped=no-eligible-merged-movie")
            return
        }
        let owner = try XCTUnwrap(root.source(target.sourceAccountID))
        let resume = card.usesPlaybackOriginForHistory ? card.resumePosition : target.resumePosition
        let position = root.playback.settings.resumeRewindInterval.applied(to: resume ?? 0)
        session.play(card)
        defer { session.cancelPreparation(); session.closePlayer() }
        try await eventually("Merged playback negotiation stalled") { !session.busy }
        let player = try XCTUnwrap(session.player)
        guard case .video(let video) = player.request, case .authenticatedHTTP(let source) = video.playbackSource,
              source.accountID == owner.account.id, source.provider == owner.provider.kind,
              source.credentialRevision == owner.account.credentialRevision, source.itemID == target.id,
              abs(video.startPosition - position) < 0.5 else {
            XCTFail("Merged playback lost the selected source or resume position")
            throw AppError.invalidResponse
        }
        XCTAssertEqual(player.engine.volume, 0)
        try await eventually("Merged playback first frame stalled") {
            player.engine.hasFirstFrameReadyForDisplay && player.state == .playing
        }
        let first = player.engine.currentTime
        try await eventually("Merged playback clock stalled") { player.engine.currentTime > first + 0.5 }
        XCTAssertEqual(player.engine.volume, 0)
        session.closePlayer()
        await player.stop()?.value
        let switched = owner.account.id != card.sourceAccountID
        print("MAC_LIVE automatic history=\(card.usesPlaybackOriginForHistory) switched=\(switched) resume=\(position > 0)")
        if !switched { print("MAC_LIVE automatic switch skipped=no-switch-in-sample") }
        if !card.usesPlaybackOriginForHistory { print("MAC_LIVE automatic history skipped=no-origin-on-selected-card") }
    }

    private func containerFormat(_ container: String?, _ fileName: String?) -> String? {
        let ext = fileName.map { ($0 as NSString).pathExtension.lowercased() }
        if ext == "mp4" || ext == "mkv" { return ext }
        return container?.lowercased()
    }

    private func exerciseContainers(_ owner: MacLibrary, root: MacLibrary, session: MacSession, seed: MediaItem?) async throws {
        let kind = owner.provider.kind.rawValue
        var missing: Set<String> = ["mp4", "mkv"]
        var candidates = [seed].compactMap { $0 }
        for section in owner.libraries.filter({ $0.kind == .movie }).prefix(3) {
            let page = try await owner.provider.items(in: section.id, kind: .movie, page: .init(limit: 120))
            candidates += page.items.filter { $0.kind == .movie && ($0.runtime ?? 0) > 120 && $0.id != seed?.id }
        }
        for offset in stride(from: 0, to: candidates.count, by: 40) {
            let batch = candidates.dropFirst(offset).prefix(40)
            let inventory: [MediaItem]
            if let provider = owner.provider as? any DownloadVersionBatchProviding,
               batch.contains(where: { $0.mediaInfo?.container == nil && $0.versions.isEmpty }) {
                let files = try await provider.downloadVersionItems(ids: batch.map(\.id))
                inventory = batch.compactMap { item in files.first { $0.id == item.id } }
            } else {
                inventory = Array(batch)
            }
            for candidate in inventory {
                let containers = candidate.versions.compactMap { containerFormat($0.container, $0.fileName) }
                    + [containerFormat(candidate.mediaInfo?.container, candidate.mediaInfo?.fileName)].compactMap { $0 }
                guard !missing.isDisjoint(with: containers) else { continue }
                let detail = try await owner.playbackInventory(for: candidate)
                guard detail.id == candidate.id, !detail.opensExternalSource else { continue }
                for target in missing.sorted() {
                    let version = detail.versions.first { containerFormat($0.container, $0.fileName) == target && !$0.isExternalSource }
                    guard version != nil || containerFormat(detail.mediaInfo?.container, detail.mediaInfo?.fileName) == target else { continue }
                    let selected = seed.flatMap { $0.id == detail.id ? $0 : nil } ?? detail
                    try await exerciseVideo(selected, version: version, format: target, owner: owner, root: root, session: session)
                    missing.remove(target)
                }
                if missing.isEmpty { return }
            }
        }
        XCTFail("\(kind) missing playable test containers: \(missing.sorted())")
        throw AppError.notFound
    }

    private func exerciseVideo(_ detail: MediaItem, version: MediaVersion?, format: String,
                               owner: MacLibrary, root: MacLibrary, session: MacSession) async throws {
        let mode = root.additional.isEmpty ? "single" : "combined"
        let label = "\(mode) \(owner.provider.kind.rawValue) \(format)"
        let start = ContinuousClock.now
        session.play(detail, version: version, restart: true)
        defer { session.cancelPreparation(); session.closePlayer() }
        try await eventually("\(label) negotiation stalled") { !session.busy }
        let player = try XCTUnwrap(session.player, "\(label) negotiation failed")
        guard case .authenticatedHTTP(let locator) = player.request?.playbackSource,
              locator.accountID == owner.account.id, locator.provider == owner.provider.kind,
              locator.itemID == detail.id, locator.credentialRevision == owner.account.credentialRevision else {
            XCTFail("\(label) playback source did not match the selected account and title")
            throw AppError.accessRestricted
        }
        XCTAssertEqual(player.volume, 0)
        try await eventually("\(label) first frame stalled") {
            player.engine.hasFirstFrameReadyForDisplay && player.state == .playing && player.engine.duration > 30
        }
        let frame = start.duration(to: .now)
        let demuxers = try XCTUnwrap(player.engine.sourceContainerFormat).lowercased().split(separator: ",")
        XCTAssertTrue(demuxers.contains(format == "mkv" ? "matroska" : "mp4"), "\(label) unexpected demuxer")
        XCTAssertEqual(player.engine.volume, 0)
        let initial = player.engine.currentTime
        try await eventually("\(label) clock stalled") { player.engine.currentTime > initial + 0.5 }
        player.toggle()
        try await eventually("\(label) pause failed") { player.state == .paused }
        let seek = ContinuousClock.now
        for target in [22.0, 5.0] {
            player.seek(target)
            try await eventually("\(label) seek to \(target) failed") {
                player.pendingPosition == nil && !player.engine.isSeeking && player.state == .paused &&
                    abs(player.engine.currentTime - target) < 0.5
            }
        }
        let seeking = seek.duration(to: .now)
        player.toggle()
        try await eventually("\(label) resume failed") { player.state == .playing && player.engine.currentTime > 6 }
        XCTAssertTrue(session.library === root && root.source(detail.sourceAccountID) === owner)
        print("MAC_LIVE \(label) frame=\(frame) twoSeeks=\(seeking)")
        var current = player
        for quality in [StreamingQuality.sd480, .original] {
            let position = current.engine.currentTime
            let change = ContinuousClock.now
            try XCTUnwrap(current.streamMenu).select(.quality(quality))
            try await eventually("\(label) \(quality.diagnosticName) negotiation stalled") { !session.busy }
            let replacement = try XCTUnwrap(session.player, "\(label) \(quality.diagnosticName) negotiation failed")
            XCTAssertFalse(replacement === current)
            XCTAssertEqual(current.engine.state, .idle)
            guard case .video(let video) = replacement.request,
                  case .authenticatedHTTP(let source) = video.playbackSource,
                  source.provider == locator.provider, source.accountID == locator.accountID,
                  source.credentialRevision == locator.credentialRevision, source.itemID == locator.itemID,
                  source.mediaSourceID == locator.mediaSourceID else {
                XCTFail("\(label) quality change lost the selected account or file")
                throw AppError.accessRestricted
            }
            XCTAssertEqual(video.streamingOptions?.quality ?? .original, quality)
            if owner.provider.kind == .emby, video.isTranscoding, quality != .original {
                XCTAssertEqual(video.negotiatedStreamingVideoCodec, .h264)
            }
            XCTAssertEqual(video.startPosition, position, accuracy: 0.5)
            XCTAssertEqual(replacement.engine.volume, 0)
            // Remote HLS conversion may need the engine's full 45-second first-segment
            // budget.
            var slow = false
            try await eventually("\(label) \(quality.diagnosticName) replacement did not advance",
                                 timeout: video.isTranscoding ? .seconds(55) : .seconds(12)) {
                if !slow, change.duration(to: .now) > .seconds(12) {
                    slow = true
                    let engine = replacement.engine
                    print("MAC_LIVE slow \(label) codec=\(video.negotiatedStreamingVideoCodec?.rawValue ?? "unknown") "
                          + "route=\(engine.videoRoute) frame=\(engine.hasFirstFrameReadyForDisplay) clock=\(engine.currentTime) "
                          + "rate=\(engine.currentAVPlayer?.rate ?? 0) canChange=\(replacement.canChangeStream)")
                }
                return replacement.failed || (replacement.engine.hasFirstFrameReadyForDisplay && replacement.state == .playing &&
                    replacement.engine.currentTime > position + 0.5 && replacement.canChangeStream)
            }
            guard !replacement.failed else {
                XCTFail("\(label) \(quality.diagnosticName) decoder failed, codec=\(video.negotiatedStreamingVideoCodec?.rawValue ?? "unknown")")
                throw AppError.invalidResponse
            }
            XCTAssertLessThan(replacement.engine.currentTime, position + 3)
            XCTAssertEqual(replacement.engine.volume, 0)
            XCTAssertTrue(session.library === root && root.source(detail.sourceAccountID) === owner)
            print("MAC_LIVE switch \(label) \(quality.diagnosticName) converted=\(video.isTranscoding) advancing=\(change.duration(to: .now))")
            current = replacement
        }
        session.closePlayer()
        await current.stop()?.value
        XCTAssertEqual(current.engine.state, .idle)
    }

    @MainActor private final class ScrollProbe: NSObject {
        let scroll: NSScrollView
        let distance: CGFloat
        private var previous: CFTimeInterval?
        private(set) var gaps: [Double] = []
        private(set) var travel: CGFloat = 0
        private(set) var finished = false
        private let origin: CGFloat
        private let direction: CGFloat
        private let horizontal: Bool

        init(scroll: NSScrollView, distance: CGFloat, returning: Bool, horizontal: Bool) {
            self.scroll = scroll
            self.distance = distance
            self.horizontal = horizontal
            origin = horizontal ? scroll.contentView.bounds.minX : scroll.contentView.bounds.minY
            direction = returning ? -1 : 1
        }

        @objc func tick(_ link: CADisplayLink) {
            guard !finished else { return }
            let now = CACurrentMediaTime()
            if let previous { gaps.append((now - previous) * 1000) }
            previous = now
            let position = origin + direction * min(distance, CGFloat(gaps.count + 1) * 18)
            scroll.contentView.scroll(to: horizontal ? NSPoint(x: position, y: 0) : NSPoint(x: 0, y: position))
            scroll.reflectScrolledClipView(scroll.contentView)
            travel = abs((horizontal ? scroll.contentView.bounds.minX : scroll.contentView.bounds.minY) - origin)
            finished = travel >= distance - 1 || gaps.count > Int(distance / 18) + 2
        }
    }

    func testLiveArtworkScrolling() async throws {
        let login = try await login(.jellyfin, route: "scroll")
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        try session.connect(login)
        let library = try XCTUnwrap(session.library)
        defer { library.deactivate() }
        let libraries = try await library.provider.libraries()
        let section = try XCTUnwrap(libraries.first { $0.kind == .movie })
        let page = try await library.provider.items(in: section.id, kind: .movie, page: .init(limit: 144))
        let items = page.items.filter { $0.posterURL != nil }
        XCTAssertGreaterThanOrEqual(items.count, 90)
        try await measureScroll(NavigationStack { ScrollView { MacGrid(items: items) } }.environment(session),
                                library: library, horizontal: false)
        let rail = NavigationStack {
            ScrollView {
                MacRail(title: "Recently Added", items: Array(items.prefix(48)))
            }
        }.environment(session)
        try await measureScroll(rail, library: library, horizontal: true)
    }

    private func measureScroll(_ content: some View, library: MacLibrary, horizontal: Bool) async throws {
        let host = NSHostingController(rootView: content.frame(width: 1000, height: 720))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.setContentSize(.init(width: 1000, height: 720))
        window.center()
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func find(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, let rect = scroll.documentView?.bounds,
               (horizontal ? rect.width : rect.height) > 3500 { return scroll }
            for child in view.subviews {
                if let scroll = find(child) { return scroll }
            }
            return nil
        }
        try await eventually(horizontal ? "Home rail was not scrollable" : "Poster grid was not scrollable") { find(host.view) != nil }
        let scroll = try XCTUnwrap(find(host.view))
        let bounds = try XCTUnwrap(scroll.documentView).bounds
        let length = horizontal ? bounds.width - scroll.contentView.bounds.width : bounds.height - scroll.contentView.bounds.height
        let distance = min(4500, length - 100)
        for pass in 0..<(horizontal ? 2 : 4) {
            let probe = ScrollProbe(scroll: scroll, distance: distance, returning: !pass.isMultiple(of: 2), horizontal: horizontal)
            let link = host.view.displayLink(target: probe, selector: #selector(ScrollProbe.tick(_:)))
            defer { link.invalidate() }
            let cpu = clock()
            link.add(to: .main, forMode: .common)
            do {
                try await eventually("Scroll stalled") { probe.finished }
            } catch {
                print("MAC_RUN stalled axis=\(horizontal ? "rail" : "grid") pass=\(pass) visible=\(window.occlusionState.contains(.visible)) "
                      + "samples=\(probe.gaps.count) travel=\(probe.travel)")
                throw error
            }
            let used = Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
            XCTAssertGreaterThanOrEqual(probe.travel, distance - 1)
            let gaps = probe.gaps.sorted()
            XCTAssertGreaterThan(gaps.count, 100)
            guard !gaps.isEmpty else { return }
            print("MAC_RUN \(horizontal ? "rail" : "grid") scroll=\(pass) points=\(Int(probe.travel)) samples=\(gaps.count) p50=\(gaps[gaps.count/2]) p95=\(gaps[gaps.count*95/100]) max=\(gaps.last ?? 0) over33=\(gaps.filter { $0 > 33.33 }.count) cpu=\(used)")
            #if DEBUG
            print("MAC_RUN artwork decoded=\(library.artwork.decodes) cacheHits=\(library.artwork.hits)")
            XCTAssertGreaterThan(library.artwork.decodes, 30)
            if pass > 0 { XCTAssertGreaterThan(library.artwork.hits, 0) }
            #endif
        }
    }

    private func exerciseServer(_ kind: ProviderKind) async throws {
        let login = try await login(kind)
        var stage = "account"
        do {
            let session = try localSession()
            defer { session.cancelPreparation(); session.closePlayer(); session.library?.deactivate() }
            session.choosingServer = true
            try session.connect(login)
            let library = try XCTUnwrap(session.library)
            XCTAssertTrue(library.additional.isEmpty)
            let viewer = try XCTUnwrap(session.viewer)
            XCTAssertEqual(viewer.step, .libraries)
            try session.moveSetup(viewer, to: .theme)
            try session.moveSetup(viewer, to: .lockOffer)
            try session.moveSetup(viewer, to: nil)
            XCTAssertFalse(session.needsSetup)
            stage = "home"
            let start = ContinuousClock.now
            await library.refresh()
            guard library.loaded, library.failure == nil else { return XCTFail("Home failed") }
            let home = start.duration(to: .now)
            stage = "browse"
            let section = try XCTUnwrap(library.libraries.first { $0.kind == .movie })
            let page = try await library.provider.items(in: section.id, kind: .movie, page: .init(limit: 12))
            let item = try XCTUnwrap(page.items.first { $0.kind == .movie && ($0.runtime ?? 0) > 120 })
            stage = "detail and search"
            let detail = try await library.provider.item(id: item.id)
            let hits = try await library.provider.search(query: detail.title, limit: 20)
            XCTAssertTrue(hits.contains { $0.id == item.id })
            stage = "playback"
            let window = livePlaybackWindow(session, viewer: viewer)
            defer { window.close() }
            let playback = ContinuousClock.now
            session.play(detail)
            try await eventually("Negotiation timed out") { !session.busy }
            let player = try XCTUnwrap(session.player)
            XCTAssertEqual(player.volume, 0)
            try await eventually("No real frame") { player.engine.hasFirstFrameReadyForDisplay && player.state == .playing }
            let frame = playback.duration(to: .now)
            let initial = player.engine.currentTime
            try await eventually("Clock stalled") { player.engine.currentTime > initial + 3 }
            XCTAssertEqual(player.engine.volume, 0)
            player.toggle()
            try await eventually("Pause failed") { player.state == .paused }
            let paused = player.engine.currentTime
            player.skip(10)
            try await eventually("Seek failed") { abs(player.engine.currentTime - paused - 10) < 1 && !player.engine.isSeeking }
            player.toggle()
            try await eventually("Resume failed") { player.state == .playing && player.engine.currentTime > paused + 11 }
            session.closePlayer()
            await player.stop()?.value
            XCTAssertEqual(player.engine.state, .idle)
            print("MAC_LIVE \(kind.rawValue) home=\(home) frame=\(frame) browse/search/pause/seek/resume/stop=passed")
            stage = "single server containers"
            try await exerciseContainers(library, root: library, session: session, seed: nil)
            stage = "music browse"
            if let music = library.provider as? any MusicProvider, let section = library.libraries.first(where: \.isMusic) {
                let songs = try await music.musicItems(in: "", kind: .track, page: .init(limit: 8), libraryIDs: [section.id])
                let tracks = songs.tracks.filter { ($0.duration ?? 0) > 15 }
                if tracks.count >= 2 {
                    stage = "music queue"
                    session.playTracks(tracks, startingAt: 0)
                    try await eventually("First song stalled") { session.player?.engine.currentTime ?? 0 > 1 }
                    XCTAssertEqual(session.player?.engine.volume, 0)
                    session.advance(.next)
                    try await eventually("Second song stalled") { session.player?.engine.currentTime ?? 0 > 1 }
                    XCTAssertEqual(session.queueIndex, 1)
                    XCTAssertEqual(session.player?.engine.volume, 0)
                    let second = try XCTUnwrap(session.player)
                    session.closePlayer()
                    await second.stop()?.value
                    print("MAC_LIVE \(kind.rawValue) music queue=passed")
                } else {
                    print("MAC_LIVE \(kind.rawValue) music skipped=insufficient-tracks")
                }
            } else {
                print("MAC_LIVE \(kind.rawValue) music skipped=\(musicUnavailableReason(library))")
            }
        } catch { XCTFail("Live \(kind.rawValue) failed during \(stage): \(type(of: error))") }
    }

    private func eventually(_ description: String, timeout: Duration = .seconds(12), until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !predicate() {
            guard ContinuousClock.now < deadline else {
                XCTFail(description)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func key(_ characters: String, code: UInt16, in window: NSWindow, repeatKey: Bool = false) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil,
                                                   characters: characters, charactersIgnoringModifiers: characters,
                                                   isARepeat: repeatKey, keyCode: code))
        NSApp.sendEvent(event)
    }

    private func localSession() throws -> MacSession {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        XCTAssertNil(session.failure)
        return session
    }

    func testPlayerWindowKeyboardAndMutedPlayback() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let session = try localSession()
        let start = ContinuousClock.now
        session.open(url)
        let player = try XCTUnwrap(session.player)
        player.volume = 0
        let host = NSHostingController(rootView: MacRootView(session: session))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.setContentSize(.init(width: 960, height: 540))
        window.collectionBehavior = .fullScreenPrimary
        window.makeKeyAndOrderFront(nil)
        defer {
            session.closePlayer()
            window.close()
        }
        try await eventually("No displayed frame") {
            player.window === window && player.engine.hasFirstFrameReadyForDisplay && player.state == .playing
        }
        print("MAC_METRIC first-frame \(start.duration(to: .now))")
        XCTAssertEqual(player.engine.volume, 0)
        try await eventually("Playback clock did not advance") { player.engine.currentTime > 0.3 }
        try await eventually("Controls stayed visible while playing") { !player.controls }
        func trackingView(in view: NSView) -> PlayerWindow.KeyMonitor? {
            if let monitor = view as? PlayerWindow.KeyMonitor { return monitor }
            for child in view.subviews {
                if let monitor = trackingView(in: child) { return monitor }
            }
            return nil
        }
        let monitor = try XCTUnwrap(trackingView(in: host.view))
        XCTAssertTrue(monitor.visibleRect.contains(CGPoint(x: 480, y: 270)))
        let movement = try XCTUnwrap(NSEvent.mouseEvent(with: .mouseMoved, location: .init(x: 480, y: 270),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
        monitor.mouseMoved(with: movement)
        XCTAssertTrue(player.controls, "Moving over the picture should reveal the controls immediately")
        let editor = NSTextView(frame: .init(x: 0, y: 0, width: 200, height: 40))
        host.view.addSubview(editor)
        XCTAssertTrue(window.makeFirstResponder(editor))
        try key("f", code: 3, in: window)
        XCTAssertFalse(window.styleMask.contains(.fullScreen))
        XCTAssertEqual(editor.string, "f")
        editor.removeFromSuperview()
        window.makeFirstResponder(nil)
        try key(" ", code: 49, in: window)
        try await eventually("Space did not pause") { player.state == .paused }
        XCTAssertTrue(player.controls)
        let pausedAt = player.engine.currentTime
        let seekStart = ContinuousClock.now
        try key("\u{f703}", code: 124, in: window)
        try await eventually("Right arrow did not seek") {
            abs(player.engine.currentTime - pausedAt - 10) < 1 && !player.engine.isSeeking && player.state == .paused
        }
        print("MAC_METRIC paused-seek \(seekStart.duration(to: .now))")
        try key("\u{f702}", code: 123, in: window)
        try await eventually("Left arrow did not seek") {
            abs(player.engine.currentTime - pausedAt) < 1 && !player.engine.isSeeking && player.state == .paused
        }
        try key("\u{f703}", code: 124, in: window)
        try key("\u{f703}", code: 124, in: window, repeatKey: true)
        XCTAssertEqual(try XCTUnwrap(player.pendingPosition), pausedAt + 20, accuracy: 1)
        try await eventually("Repeated skips lost part of the requested distance") {
            player.pendingPosition == nil && abs(player.engine.currentTime - pausedAt - 20) < 1 && player.state == .paused
        }
        try key("f", code: 3, in: window, repeatKey: true)
        XCTAssertFalse(window.styleMask.contains(.fullScreen))
        let entered = expectation(forNotification: NSWindow.didEnterFullScreenNotification, object: window)
        try key("f", code: 3, in: window)
        await fulfillment(of: [entered], timeout: 6)
        XCTAssertTrue(window.styleMask.contains(.fullScreen))
        player.panel = .title
        try key("\u{1b}", code: 53, in: window)
        XCTAssertNil(player.panel)
        XCTAssertTrue(window.styleMask.contains(.fullScreen))
        XCTAssertTrue(session.player === player)
        let exited = expectation(forNotification: NSWindow.didExitFullScreenNotification, object: window)
        try key("f", code: 3, in: window)
        await fulfillment(of: [exited], timeout: 6)
        XCTAssertFalse(window.styleMask.contains(.fullScreen))
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            let button = try XCTUnwrap(window.standardWindowButton(kind))
            XCTAssertFalse(button.isHiddenOrHasHiddenAncestor)
            XCTAssertTrue(button.isEnabled)
        }
        try key(" ", code: 49, in: window)
        try await eventually("Space did not resume") { player.state == .playing }
        try key("\u{1b}", code: 53, in: window)
        XCTAssertNil(session.player)
        XCTAssertEqual(player.engine.state, .idle)
    }

    func testPictureInPictureRoundTrip() async throws {
        try XCTSkipUnless(AVPictureInPictureController.isPictureInPictureSupported())
        let session = try localSession()
        // AVKit inserts its transition view alongside the SwiftUI root in the window
        // content.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let content = try XCTUnwrap(window.contentView)
        let host = NSHostingView(rootView: MacRootView(session: session))
        host.frame = content.bounds
        host.autoresizingMask = [.width, .height]
        content.addSubview(host)
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        defer { session.closePlayer(); window.close() }
        for (name, ext) in [("glow-hd", "mp4"), ("glow-software", "mkv")] {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext))
            session.open(url)
            let player = try XCTUnwrap(session.player)
            player.volume = 0
            try await eventually("No PiP source for \(name)") {
                player.engine.hasFirstFrameReadyForDisplay && player.pip.possible
            }
            player.pip.toggle()
            try await eventually("PiP did not open for \(name)") { player.pip.active || player.pip.failed }
            XCTAssertFalse(player.pip.failed)
            XCTAssertTrue(player.engine.pictureInPictureActive)
            let start = player.engine.currentTime
            try await eventually("Playback stopped in PiP") { player.engine.currentTime > start + 0.3 }
            XCTAssertEqual(player.engine.volume, 0)
            player.pip.toggle()
            try await eventually("PiP did not return to the window") {
                !player.pip.active && !player.pip.transitioning && !player.engine.pictureInPictureActive
            }
            let restored = player.engine.currentTime
            try await eventually("Inline playback did not resume") { player.engine.currentTime > restored + 0.25 }
            session.closePlayer()
            XCTAssertFalse(player.pip.possible)
        }
    }

    func testLocalFormatChangesAndWindowResizing() async throws {
        let session = try localSession()
        let window = NSWindow(contentViewController: NSHostingController(rootView: MacRootView(session: session)))
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { session.closePlayer(); window.close() }
        for (name, ext) in [("glow-software", "mkv"), ("embedded", "mp4"), ("anamorphic", "mp4"), ("four-three", "mp4")] {
            let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext))
            session.open(url)
            let player = try XCTUnwrap(session.player)
            player.volume = 0
            try await eventually("Missing \(name) frame") { player.engine.hasFirstFrameReadyForDisplay && player.state == .playing }
            let initial = player.engine.currentTime
            for width in [960, 1280, 1024] {
                window.setContentSize(.init(width: width, height: 720))
                window.contentView?.layoutSubtreeIfNeeded()
            }
            try await eventually("Stalled after resizing \(name)") { player.engine.currentTime > initial + 0.3 }
            XCTAssertEqual(player.engine.volume, 0)
            session.closePlayer()
            await player.stop()?.value
            XCTAssertEqual(player.engine.state, .idle)
        }
    }

    func testUpNextLiftsDialogueOnlyWhenControlAvoidanceIsEnabled() async throws {
        let movie = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".srt")
        try "1\n00:00:00,000 --> 00:00:27,000\nStill watching\n\n".write(to: file, atomically: true, encoding: .utf8)
        defer { XCTAssertNoThrow(try FileManager.default.removeItem(at: file)) }
        let session = try localSession()
        let viewer = try XCTUnwrap(session.viewer)
        viewer.subtitles.style = .init(avoidsPlayerControls: false)
        session.open(movie)
        let player = try XCTUnwrap(session.player)
        player.upNext = { MacNextVideo(label: "Play Next", play: {}) }
        let host = NSHostingView(rootView: MacVideoChrome(player: player, visible: false, close: {})
            .background(.black)
            .onReceive(player.engine.$state) { player.update($0) })
        let window = offscreenWindow(size: .init(width: 760, height: 440))
        window.contentView = host
        window.orderBack(nil)
        defer { session.closePlayer(); window.close() }
        player.startPlayback()
        try await eventually("Silent playback did not begin") { player.state == .playing && player.engine.currentTime > 0 }
        player.importSubtitle(file)
        await player.seek(12)?.value
        let action = try await renderedPoint("Play Next", in: host)
        let resting = try await renderedPoint("Still watching", in: host)
        viewer.subtitles.style.avoidsPlayerControls = true
        _ = try await renderedPoint("Still watching", in: host) { $0.y > action.y + 20 }
        viewer.subtitles.style.avoidsPlayerControls = false
        _ = try await renderedPoint("Still watching", in: host) { abs($0.y - resting.y) < 2 }
    }

    func testAdvancingHebrewCaptionsChangeDirectionallyAndClear() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".srt")
        let lines = """
        1
        00:00:02,000 --> 00:00:04,000
        ו        שמש

        2
        00:00:04,000 --> 00:00:06,000
        שמש        ו

        3
        00:00:08,000 --> 00:00:12,000
        ו        שמש

        """
        try lines.write(to: file, atomically: true, encoding: .utf8)
        defer { XCTAssertNoThrow(try FileManager.default.removeItem(at: file)) }
        try await checkAdvancingCaptions(sidecar: file)
    }

    func testAdvancingPrimaryPGSChangesPositionAndClears() async throws {
        try await checkAdvancingCaptions(sidecar: nil)
    }

    private func checkAdvancingCaptions(sidecar: URL?) async throws {
        let movie = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "caption-changes", withExtension: "mkv"))
        let session = try localSession()
        let viewer = try XCTUnwrap(session.viewer)
        viewer.subtitles.style = .init(textColor: sidecar == nil ? .cyan : .yellow)
        session.open(movie)
        let player = try XCTUnwrap(session.player)
        XCTAssertEqual(player.engine.volume, 0)
        let host = NSHostingView(rootView: MacPlayerView(player: player, close: session.closePlayer))
        let sampleWidth = 480, sampleHeight = 270
        let window = offscreenWindow(size: .init(width: CGFloat(sampleWidth * 2), height: CGFloat(sampleHeight * 2)))
        window.contentView = host
        window.orderBack(nil)
        defer { session.closePlayer(); window.close() }
        try await eventually("Silent fixture did not begin playing") {
            player.state == .playing && player.engine.hasFirstFrameReadyForDisplay && player.engine.currentTime > 0
        }
        if let sidecar {
            player.importSubtitle(sidecar)
        } else {
            let track = try XCTUnwrap(player.engine.subtitleTracks.first { $0.codec.contains("pgs") })
            player.chooseSubtitle(track.id)
        }
        let label = sidecar == nil ? "PGS" : "Hebrew"
        var previous = player.engine.currentTime
        func sample(at seconds: Double) async throws -> (left: Int, right: Int) {
            try await eventually("\(label) did not advance to \(seconds)") { player.engine.currentTime >= seconds }
            let time = player.engine.currentTime
            XCTAssertGreaterThan(time, previous)
            XCTAssertLessThan(time, seconds + 0.75)
            previous = time
            XCTAssertEqual(player.state, .playing)
            XCTAssertEqual(player.engine.volume, 0)
            let frame = try renderedShelf(host)
            try captureControl(frame, name: "\(label) at \(Int(seconds))s")
            var left = 0, right = 0
            for row in 0..<sampleHeight {
                let y = row * frame.pixelsHigh / sampleHeight
                for column in 0..<sampleWidth {
                    let x = column * frame.pixelsWide / sampleWidth
                    guard let color = frame.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          color.brightnessComponent > 0.7, color.saturationComponent > 0.45,
                          (0.10...0.20).contains(color.hueComponent) else { continue }
                    if column < sampleWidth / 2 { left += 1 } else { right += 1 }
                }
            }
            return (left, right)
        }
        let first = try await sample(at: 3)
        let replacement = try await sample(at: 5)
        let gap = try await sample(at: 7)
        let returned = try await sample(at: 9)
        player.selectSubtitleOff(secondary: false)
        let off = try await sample(at: 10)
        for (wide, narrow) in [(first.left, first.right), (replacement.right, replacement.left), (returned.left, returned.right)] {
            if sidecar == nil {
                XCTAssertEqual(Double(wide) / Double(sampleWidth * sampleHeight), 0.02, accuracy: 0.002)
                XCTAssertEqual(narrow, 0, "Previous bitmap still present")
            } else {
                XCTAssertGreaterThan(narrow, 0, "Missing single Hebrew letter")
                XCTAssertGreaterThan(wide, max(20, 2 * narrow), "Incorrect RTL glyph order: \(wide), \(narrow)")
            }
        }
        XCTAssertEqual(gap.left + gap.right, 0, "\(label) stayed visible between cues")
        XCTAssertEqual(off.left + off.right, 0, "\(label) stayed visible after Off")
    }

    func testSustainedPlaybackWithExternalCaptions() async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let caption = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".srt")
        try Data("1\n00:00:00,000 --> 00:00:27,000\nFixture caption\n\n".utf8).write(to: caption)
        defer { try? FileManager.default.removeItem(at: caption) }
        let session = try localSession()
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.open(file)
        let player = try XCTUnwrap(session.player)
        player.volume = 0
        let window = NSWindow(contentViewController: NSHostingController(rootView: MacRootView(session: session)))
        window.isReleasedWhenClosed = false
        window.setContentSize(.init(width: 1240, height: 800))
        window.orderFront(nil)
        defer { session.closePlayer(); window.close() }
        try await eventually("Missing frame") { player.engine.hasFirstFrameReadyForDisplay && player.state == .playing }
        player.importSubtitle(caption)
        try await eventually("No decoded local caption") {
            player.engine.activeSubtitleTrackIndex != nil && !player.engine.subtitleCues.isEmpty
        }
        let start = ContinuousClock.now
        let initial = player.engine.currentTime
        let cpu = clock()
        for offset in [5.0, 10, 15, 20] {
            try await eventually("Playback stalled") { player.engine.currentTime >= initial + offset }
            XCTAssertEqual(player.engine.volume, 0)
            XCTAssertEqual(player.state, .playing)
        }
        let elapsed = start.duration(to: .now)
        let used = Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
        print("MAC_RUN sustained=20s wall=\(elapsed) cpu=\(used)")
        player.chooseSubtitle(nil)
        try await eventually("Subtitles remained active") { player.engine.activeSubtitleTrackIndex == nil }
    }

    func testPlaybackUnderRepeatedInputAndResizing() async throws {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let player = try MacPlayer(url: file, title: "Fixture")
        player.volume = 0
        let window = NSWindow(contentViewController: NSHostingController(rootView: MacPlayerView(player: player, close: {})))
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        defer { player.stop(); window.close() }
        try await eventually("Player never became seekable") {
            player.window === window && player.state == .playing && player.engine.duration > 27 && player.engine.currentTime > 0
        }
        let start = ContinuousClock.now
        let cpu = clock()
        for cycle in 0..<12 {
            try key(" ", code: 49, in: window)
            try await eventually("Pause failed") { player.state == .paused }
            let target = cycle.isMultiple(of: 2) ? 3.0 : 17.0
            player.seek(target)
            try key("\u{f703}", code: 124, in: window, repeatKey: true)
            try key("\u{f702}", code: 123, in: window, repeatKey: true)
            XCTAssertEqual(player.pendingPosition, target)
            window.setContentSize(.init(width: cycle.isMultiple(of: 2) ? 1280 : 960, height: 720))
            try await eventually("Seek did not settle while paused") {
                player.pendingPosition == nil && player.state == .paused && abs(player.engine.currentTime - target) < 0.5
            }
            try key(" ", code: 49, in: window)
            try await eventually("Playback did not advance after resizing") {
                player.state == .playing && player.engine.currentTime >= target + 5
            }
            XCTAssertEqual(player.engine.volume, 0)
            if cycle % 4 == 3 {
                var usage = rusage()
                XCTAssertEqual(getrusage(RUSAGE_SELF, &usage), 0)
                let used = Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
                print("MAC_INPUT cycles=\(cycle + 1) wall=\(start.duration(to: .now)) cpu=\(used) peakRSS=\(usage.ru_maxrss)")
            }
        }
        player.skipForward()
        player.stop()
        XCTAssertNil(player.pendingPosition)
        XCTAssertEqual(player.engine.state, .idle)
    }

    private final class PlayerProbe {
        weak var player: MacPlayer?
    }

    // Return from the async frame retaining the player before checking deallocation.
    private func exercisePlayer(_ session: MacSession, url: URL, cycle: Int) async throws -> PlayerProbe {
        let probe = PlayerProbe()
        let start = ContinuousClock.now
        session.open(url)
        let player = try XCTUnwrap(session.player)
        probe.player = player
        player.volume = 0
        try await eventually("No first frame") { player.engine.hasFirstFrameReadyForDisplay && player.state == .playing }
        let frame = start.duration(to: .now)
        try await eventually("No sustained playback") { player.engine.currentTime >= 1 }
        XCTAssertEqual(player.engine.volume, 0)
        let seekStart = ContinuousClock.now
        player.skip(10)
        try await eventually("Seek failed") {
            player.engine.currentTime >= 10 && player.engine.currentTime < 14 &&
                !player.engine.isSeeking && player.state == .playing
        }
        print("MAC_RUN cycle=\(cycle) frame=\(frame) seek=\(seekStart.duration(to: .now))")
        session.closePlayer()
        XCTAssertEqual(player.engine.state, .idle)
        return probe
    }

    func testRepeatedMutedHDPlaybackAndTeardown() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "glow-hd", withExtension: "mp4"))
        let session = try localSession()
        let window = NSWindow(contentViewController: NSHostingController(rootView: MacRootView(session: session)))
        window.setContentSize(.init(width: 960, height: 540))
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { session.closePlayer(); window.close() }
        let runStart = ContinuousClock.now
        let cpuStart = clock()
        for cycle in 1...5 {
            let probe = try await exercisePlayer(session, url: url, cycle: cycle)
            try await eventually("The player survived teardown") { probe.player == nil }
        }
        var usage = rusage()
        XCTAssertEqual(getrusage(RUSAGE_SELF, &usage), 0)
        let cpu = Double(clock() - cpuStart) / Double(CLOCKS_PER_SEC)
        print("MAC_USAGE wall=\(runStart.duration(to: .now)) cpu=\(cpu) peakRSS=\(usage.ru_maxrss)")
    }
}
