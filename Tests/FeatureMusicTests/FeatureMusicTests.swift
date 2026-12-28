import XCTest
import CoreModels
import CoreUI
import AVFoundation
import MediaPlayer
@testable import FeatureMusic

@MainActor
final class MusicNowPlayingOwnershipTests: XCTestCase {
    func testVoiceQueueResolvesOnlyVisiblePlaylistsAndRechecksTheViewer() async throws {
        final class Source: SiriMediaSource {
            var siriMediaContext: SiriMediaContext?
        }
        let music = AudioPlaybackController(nowPlayingPublisher: MusicPublisherSpy())
        defer { music.stop() }
        let provider = MusicTestProvider {
            [MediaLibrary(id: "records", title: "Records", kind: .folder, isMusic: true)]
        }
        let account = provider.resolved()
        let source = Source()
        let session = SiriMediaSession()
        session.source = source
        func context(_ generation: Int, hidden: Set<String> = []) -> SiriMediaContext {
            .init(profile: Profile(id: "profile", name: "Viewer"), generation: generation,
                  authorization: "current", accounts: [account], hidden: hidden, controller: music,
                  resolver: RecordingAuthenticatedResolver(url: URL(string: "https://fixture.invalid")!),
                  live: HomeLiveTVModel(profileID: "profile"), settings: .default)
        }
        source.siriMediaContext = context(1, hidden: ["account:records"])
        let hidden = try await session.spokenMusic().musicSelections(matching: "Dawn", kind: .playlist)
        XCTAssertTrue(hidden.isEmpty)
        source.siriMediaContext = context(1)
        let stale = try session.spokenMusic()
        source.siriMediaContext = context(2)
        do {
            try await stale.playSpokenMusic("Dawn", kind: .playlist)
            XCTFail("A stale request must not replace playback")
        } catch AppError.cancelled {}
        music.play(tracks: [.init(id: "current", title: "Current", sourceAccountID: "account")],
                   startIndex: 0, resolveStreamURL: { _ in nil })
        try await session.spokenMusic().playSpokenMusic("Dawn", kind: .playlist, action: .next)
        XCTAssertEqual(music.queue.map(\.playlistEntryID), [nil, "list:0", "list:1"])
        XCTAssertEqual(music.currentTrack?.id, "current")
        XCTAssertThrowsError(try music.enqueue([.init(id: "foreign", title: "Foreign", sourceAccountID: "other")], next: false))
        source.siriMediaContext = nil
        XCTAssertThrowsError(try session.controlPlayback(.clearUpNext))
        XCTAssertEqual(music.queue.count, 3)
    }

    func testOutgoingEndCannotReplaceASelectionWaitingForItsStream() async throws {
        let publisher = MusicPublisherSpy()
        let controller = AudioPlaybackController(nowPlayingPublisher: publisher)
        let gate = MusicResolveGate()
        let started = expectation(description: "Outgoing track started")
        let resolving = expectation(description: "Requested track is resolving")
        let stopped = expectation(description: "Outgoing completion reported")
        let resolved = expectation(description: "Cancelled resolution returned")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { controller.stop() }
        addTeardownBlock {
            await gate.release()
            try FileManager.default.removeItem(at: file)
        }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 441_000))
        buffer.frameLength = 441_000
        let samples = try XCTUnwrap(buffer.floatChannelData)
        samples[0].initialize(repeating: 0, count: Int(buffer.frameLength))
        do {
            let audio = try AVAudioFile(forWriting: file, settings: format.settings)
            try audio.write(from: buffer)
        }
        var completions: [(String, Double)] = []
        controller.play(
            tracks: ["outgoing", "prefetched", "requested", "wrong"].map {
                MusicTrack(id: $0, title: $0, duration: 10)
            },
            startIndex: 0,
            resolveStreamURL: { track in
                if track.id == "requested" {
                    resolving.fulfill()
                    await gate.wait()
                    resolved.fulfill()
                }
                return .init(url: file)
            },
            reportPlayback: { track, event, position, _ in
                if track.id == "outgoing", event == .start { started.fulfill() }
                if event == .stop {
                    completions.append((track.id, position))
                    stopped.fulfill()
                }
            }
        )
        await fulfillment(of: [started], timeout: 3)
        let outgoing = try XCTUnwrap(publisher.player?.currentItem)
        controller.pause()
        let selectionPosition = controller.currentTime
        controller.play(at: 2)
        await fulfillment(of: [resolving], timeout: 3)
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: outgoing)
        await fulfillment(of: [stopped], timeout: 3)
        XCTAssertEqual(controller.index, 2)
        XCTAssertEqual(controller.currentTrack?.id, "requested")
        XCTAssertEqual(completions.map(\.0), ["outgoing"])
        #if os(iOS)
        XCTAssertEqual(completions.first?.1 ?? -1, selectionPosition, accuracy: 0.1)
        #else
        XCTAssertEqual(completions.first?.1 ?? -1, 10, accuracy: 0.1)
        #endif
        controller.stop()
        await gate.release()
        await fulfillment(of: [resolved], timeout: 3)
        XCTAssertNil(publisher.player?.currentItem)
        XCTAssertNil(controller.currentTrack)
    }

    func testGlobalScrobbleOrderDoesNotWaitForOutgoingProvider() async throws {
        let controller = AudioPlaybackController(nowPlayingPublisher: MusicPublisherSpy())
        let gate = MusicResolveGate()
        let oldStarted = expectation(description: "Old provider entered")
        let newStarted = expectation(description: "New track scrobbled")
        let oldStopped = expectation(description: "Old provider stopped")
        var scrobbles: [String] = []
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer {
            controller.stop()
            try? FileManager.default.removeItem(at: file)
        }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 441000))
        buffer.frameLength = 441000
        try XCTUnwrap(buffer.floatChannelData)[0].update(repeating: 0, count: Int(buffer.frameLength))
        let audio = try AVAudioFile(forWriting: file, settings: format.settings)
        try audio.write(from: buffer)
        controller.scrobbleObserver = { track, event, _, _ in
            scrobbles.append("\(track.id):\(event.rawValue)")
            if track.id == "new", event == .start { newStarted.fulfill() }
        }
        controller.play(
            tracks: [MusicTrack(id: "old", title: "Old", sourceAccountID: "a")],
            startIndex: 0, resolveStreamURL: { _ in .init(url: file) },
            reportPlayback: { _, event, _, _ in
                if event == .start {
                    oldStarted.fulfill()
                    await gate.wait()
                }
                if event == .stop { oldStopped.fulfill() }
            }
        )
        await fulfillment(of: [oldStarted], timeout: 2)
        controller.stop()
        controller.play(
            tracks: [MusicTrack(id: "new", title: "New", sourceAccountID: "b")],
            startIndex: 0, resolveStreamURL: { _ in .init(url: file) },
            reportPlayback: { _, _, _, _ in }
        )
        await fulfillment(of: [newStarted], timeout: 2)
        XCTAssertEqual(scrobbles, ["old:start", "old:stop", "new:start"])
        await gate.release()
        await fulfillment(of: [oldStopped], timeout: 2)
        XCTAssertEqual(scrobbles, ["old:start", "old:stop", "new:start"])
    }

    func testPauseCancelsInFlightResumeWithoutResurrectingPlayback() async throws {
        let publisher = MusicPublisherSpy()
        let controller = AudioPlaybackController(nowPlayingPublisher: publisher)
        let started = expectation(description: "Track started")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer {
            controller.stop()
            try? FileManager.default.removeItem(at: file)
        }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 441_000))
        buffer.frameLength = 441_000
        try XCTUnwrap(buffer.floatChannelData)[0].update(repeating: 0, count: Int(buffer.frameLength))
        let audio = try AVAudioFile(forWriting: file, settings: format.settings)
        try audio.write(from: buffer)

        controller.play(
            tracks: [MusicTrack(id: "track", title: "Track", duration: 10)],
            startIndex: 0,
            resolveStreamURL: { _ in .init(url: file) },
            reportPlayback: { _, event, _, _ in
                if event == .start { started.fulfill() }
            }
        )
        await fulfillment(of: [started], timeout: 3)
        let player = try XCTUnwrap(publisher.player)

        controller.pause()
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(player.rate, 0)

        controller.resume()
        let pendingResume = controller.resumeTask
        XCTAssertTrue(controller.isPlaying)
        controller.pause()
        XCTAssertFalse(controller.isPlaying)

        await pendingResume?.value
        XCTAssertFalse(controller.isPlaying)
        XCTAssertEqual(player.rate, 0)
    }

    func testDeferredReportsKeepOutgoingSinksAndLifecycleOrder() async throws {
        let controller = AudioPlaybackController(nowPlayingPublisher: MusicPublisherSpy())
        let gate = MusicResolveGate()
        let started = expectation(description: "Outgoing start entered")
        let stopped = expectation(description: "Outgoing stop delivered")
        let scrobbled = expectation(description: "Outgoing scrobble delivered")
        var oldEvents: [PlaybackEvent] = []
        var oldScrobbles: [PlaybackEvent] = []
        var incomingEvents: [PlaybackEvent] = []
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer {
            controller.stop()
            try? FileManager.default.removeItem(at: file)
        }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
        buffer.frameLength = 44100
        try XCTUnwrap(buffer.floatChannelData)[0].update(repeating: 0, count: Int(buffer.frameLength))
        let audio = try AVAudioFile(forWriting: file, settings: format.settings)
        try audio.write(from: buffer)
        controller.scrobbleObserver = { _, event, _, _ in
            oldScrobbles.append(event)
            if event == .stop { scrobbled.fulfill() }
        }
        controller.play(
            tracks: [MusicTrack(id: "old", title: "Old", duration: 100)],
            startIndex: 0, resolveStreamURL: { _ in .init(url: file) },
            reportPlayback: { track, event, _, _ in
                XCTAssertEqual(track.id, "old")
                oldEvents.append(event)
                if event == .start {
                    started.fulfill()
                    await gate.wait()
                }
                if event == .stop { stopped.fulfill() }
            }
        )
        await fulfillment(of: [started], timeout: 2)
        controller.pause()
        controller.play(
            tracks: [MusicTrack(id: "new", title: "New")],
            startIndex: 0, resolveStreamURL: { _ in nil },
            reportPlayback: { _, event, _, _ in incomingEvents.append(event) }
        )
        controller.scrobbleObserver = { _, event, _, _ in incomingEvents.append(event) }
        await Task.yield()
        XCTAssertEqual(oldEvents, [.start], "Pause and stop must await the start report")
        await gate.release()
        await fulfillment(of: [stopped, scrobbled], timeout: 2)
        XCTAssertEqual(oldEvents, [.start, .pause, .stop])
        XCTAssertEqual(oldScrobbles, [.start, .pause, .stop])
        XCTAssertTrue(incomingEvents.isEmpty)
    }

    func testRepeatedPlaylistEntriesAndCrossAccountIDsDoNotReuseCurrentTrack() async {
        let provider = MusicTestProvider()
        let account = provider.resolved()
        let playlist = PlaylistDetailViewModel(
            playlist: MusicPlaylist(id: "list", title: "List", sourceAccountID: account.account.id),
            context: MusicContext(accounts: [account])
        )
        await playlist.load()
        XCTAssertEqual(playlist.tracks.map(\.id), ["song", "song"])
        XCTAssertNotEqual(playlist.tracks[0].playlistEntryID, playlist.tracks[1].playlistEntryID)

        let controller = AudioPlaybackController(nowPlayingPublisher: MusicPublisherSpy())
        defer { controller.stop() }
        controller.play(tracks: playlist.tracks, startIndex: 0, resolveStreamURL: { _ in nil })
        controller.play(tracks: playlist.tracks, startIndex: 1, resolveStreamURL: { _ in nil })
        XCTAssertEqual(controller.index, 1)
        controller.toggleShuffle()
        controller.toggleShuffle()
        XCTAssertEqual(controller.index, 1, "Unshuffle must retain the selected occurrence")
        var other = playlist.tracks[1]
        other.sourceAccountID = "other-account"
        controller.play(tracks: [other], startIndex: 0, resolveStreamURL: { _ in nil })
        XCTAssertEqual(controller.currentTrack?.sourceAccountID, "other-account")
    }

    func testVideoTakeoverCancelsPendingMusicAndExplicitResumeReclaimsIt() async {
        let publisher = MusicPublisherSpy()
        let controller = AudioPlaybackController(nowPlayingPublisher: publisher)
        let began = expectation(description: "Music resolution began")
        let gate = MusicResolveGate()
        controller.play(tracks: [MusicTrack(id: "track", title: "Track")], startIndex: 0,
                        resolveStreamURL: { _ in
            began.fulfill()
            await gate.wait()
            return nil
        })
        await fulfillment(of: [began], timeout: 1)
        publisher.resign()
        await gate.release()
        await Task.yield()

        XCTAssertFalse(controller.isPlaying)
        XCTAssertFalse(publisher.isActive)
        XCTAssertEqual(publisher.activations, 1)
        XCTAssertEqual(controller.currentTrack?.id, "track", "Takeover preserves the queue")

        // A new explicit queue request may reclaim transport; asynchronous
        // completion of the old request must never do so.
        controller.play(tracks: [MusicTrack(id: "other", title: "Other")], startIndex: 0,
                        resolveStreamURL: { _ in nil })
        XCTAssertTrue(publisher.isActive)
        XCTAssertEqual(publisher.activations, 2)
        controller.stop()
        XCTAssertFalse(publisher.isActive)
    }

    func testCachedLandingCannotCrossProfileServerViewerOrLibraryBoundaries() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = MusicLandingCache(directory: directory)
        // Keep the warm snapshot observable after the request, unlike a confirmed empty response.
        let owner = MusicTestProvider(landingFailure: .serverUnreachable).resolved()
        let homeViewer = ResolvedAccount(account: owner.account, provider: owner.provider, plexHomeUserID: "child")
        let serverViewer = ResolvedAccount(account: owner.account,
                                           provider: MusicTestProvider(userID: "second", landingFailure: .serverUnreachable))
        let renewed = ResolvedAccount(account: owner.account, provider: owner.provider, credentialRevision: .init())
        func context(_ account: ResolvedAccount, _ profile: String, _ libraries: [String]) -> MusicContext {
            MusicContext(accounts: [account], visibleLibraryIDs: ["account": libraries], profileID: profile)
        }
        let original = context(owner, "first", ["a", "b"])
        await cache.store(.init(playlists: [.init(id: "mine", title: "Private playlist")]), for: original.landingCacheKey)
        for other in [context(owner, "second", ["a", "b"]), context(homeViewer, "first", ["a", "b"]),
                      context(serverViewer, "first", ["a", "b"]), context(renewed, "first", ["a", "b"]),
                      context(owner, "first", ["a"])] {
            let model = MusicLandingViewModel(context: other, cache: cache)
            await model.load(retryDelays: [])
            XCTAssertEqual(model.state, .failed(.serverUnreachable))
        }
        let same = MusicLandingViewModel(context: context(owner, "first", ["b", "a"]), cache: cache)
        await same.load(retryDelays: [])
        XCTAssertEqual(same.state.value?.playlists.map(\.id), ["mine"])
    }

    #if os(tvOS) || os(iOS)
    func testSearchAlbumRestoresOnlyItsOwnLibraryArtworkForDisplay() throws {
        let owner = MusicTestProvider().resolved()
        let other = MusicTestProvider(userID: "other")
        let accounts = [ResolvedAccount(account: Account(id: "other", from: other.session), provider: other), owner]
        let resource = try XCTUnwrap(URL(string: "https://music.example/cover"))
        func cover(_ url: URL, account: String) -> URL? {
            let hit = MusicSearchHit.album(.init(id: "album", title: "Dawn", artworkURL: url, sourceAccountID: account))
            let card = MusicSearchResultView(hit: hit, accounts: accounts) {}
            guard case .album(let album) = card.hit else { XCTFail("Expected album"); return nil }
            return album.artworkURL
        }
        XCTAssertEqual(cover(resource, account: "account"), resource.appendingPathComponent("user"))
        XCTAssertNil(cover(resource, account: "removed"))
        let publicCover = try XCTUnwrap(URL(string: "https://art.example/cover"))
        XCTAssertEqual(cover(publicCover, account: "account"), publicCover)
    }
    #endif

    func testSearchOpensDetailsOrQueuesOnlyAnAuthorizedSong() {
        let context = MusicContext(accounts: [MusicTestProvider().resolved()])
        let controller = AudioPlaybackController(nowPlayingPublisher: MusicPublisherSpy())
        defer { controller.stop() }
        let resolver = RecordingAuthenticatedResolver(url: URL(fileURLWithPath: "/unused"))
        var pushed: [MusicRoute] = []
        var presentations = 0
        func select(_ hit: MusicSearchHit, authorized: Bool = true) {
            MusicSearchSelection.open(hit, context: context, controller: controller, authenticatedHTTPResolver: resolver,
                                      isAuthorized: { authorized }, showNowPlaying: { presentations += 1 },
                                      push: { pushed.append($0.route) })
        }
        let album = MusicAlbum(id: "record", title: "Record", sourceAccountID: "account")
        let song = MusicTrack(id: "song", title: "Song", sourceAccountID: "account")
        select(.album(album))
        select(.track(song), authorized: false)
        select(.track(song.taggingSource("other")))
        XCTAssertEqual(pushed, [.album(album)])
        XCTAssertEqual(presentations, 0)
        XCTAssertTrue(controller.queue.isEmpty)
        select(.track(song))
        XCTAssertEqual(controller.queue, [song])
        XCTAssertEqual(presentations, 1)
        XCTAssertEqual(pushed, [.album(album)])
        // Reselecting the same song after dismissal is a new presentation,
        // not another page in Search or a second occurrence in the queue.
        select(.track(song))
        XCTAssertEqual(presentations, 2)
        XCTAssertEqual(controller.queue, [song])
        XCTAssertEqual(pushed, [.album(album)])
    }

    func testArtistPagesRetryTheSameCursorAndKeepServerOrder() async {
        var offsets: [Int] = []
        let provider = MusicTestProvider(page: { request in
            offsets.append(request.startIndex)
            if offsets.count == 2 { throw AppError.serverUnreachable }
            let names = ["The Aces", "Blossoms", "Clouds", "Delta", "Echo"]
            let artists = names.dropFirst(request.startIndex).prefix(request.limit).map { MusicArtist(id: $0, name: $0) }
            return MusicPage(artists: artists, startIndex: request.startIndex, totalCount: names.count)
        })
        let model = MusicGridViewModel(context: MusicContext(accounts: [provider.resolved()]), kind: .artist, pageLimit: 2)
        await model.loadFirstPageIfNeeded()
        await model.loadMore()
        XCTAssertEqual(model.artists.map(\.name), ["The Aces", "Blossoms"])
        XCTAssertEqual(model.pageError, .serverUnreachable)
        XCTAssertTrue(model.hasMore)
        XCTAssertFalse(model.canLoadMore)
        await model.retry()
        await model.loadMore()
        await model.loadMore()
        XCTAssertEqual(offsets, [0, 2, 2, 4])
        XCTAssertEqual(model.artists.map(\.name), ["The Aces", "Blossoms", "Clouds", "Delta", "Echo"])
        XCTAssertNil(model.pageError)
        XCTAssertFalse(model.hasMore)
    }

    func testArtistRequestsCannotOverlapOrCommitAfterCancellation() async {
        let gate = MusicResolveGate()
        let entered = expectation(description: "First page pending")
        var offsets: [Int] = []
        let provider = MusicTestProvider(page: { request in
            offsets.append(request.startIndex)
            if offsets.count == 1 {
                entered.fulfill()
                await gate.wait()
            }
            return MusicPage(artists: [.init(id: "1", name: "Artist")], totalCount: 1)
        })
        let model = MusicGridViewModel(context: MusicContext(accounts: [provider.resolved()]), kind: .artist)
        let pending = Task { await model.loadFirstPageIfNeeded() }
        await fulfillment(of: [entered], timeout: 2)
        await model.loadMore()
        pending.cancel()
        await gate.release()
        await pending.value
        XCTAssertTrue(model.isEmpty)
        await model.loadFirstPageIfNeeded()
        XCTAssertEqual(offsets, [0, 0])
        XCTAssertEqual(model.artists.map(\.sourceAccountID), ["account"])
    }

    func testAvailabilityDropsOldProviderDuringViewerSwitch() {
        let owner = MusicTestProvider().resolved()
        let child = ResolvedAccount(account: owner.account, provider: owner.provider, plexHomeUserID: "child")
        let model = MusicAvailabilityModel(store: EphemeralMusicAvailabilityStore(seed: ["account": ["music"]]))
        model.seedFromCache(accounts: [owner], visibility: .default)
        XCTAssertTrue(model.currentDetectedAccounts(in: [child]).isEmpty)
        model.seedFromCache(accounts: [child], visibility: .default)
        XCTAssertEqual(model.currentDetectedAccounts(in: [child]).first?.plexHomeUserID, "child")
    }

    @MainActor
    final class MusicAvailabilityTests: XCTestCase {
        func testFailedProbePreservesOnlyActiveEnabledCachedLibraries() async {
            let provider = MusicTestProvider(libraryProbe: { throw AppError.serverUnreachable })
            let store = EphemeralMusicAvailabilityStore(seed: ["account": ["music"], "removed": ["old"]])
            let model = MusicAvailabilityModel(store: store)
            await model.probe(accounts: [provider.resolved()], visibility: .default, retryDelays: [])
            XCTAssertTrue(model.hasMusic)
            XCTAssertEqual(store.load(), ["account": ["music"]])
            await model.probe(accounts: [provider.resolved()],
                              visibility: HomeLibraryVisibility(disabledKeys: ["account:music"]), retryDelays: [])
            XCTAssertFalse(model.hasMusic)
            XCTAssertEqual(store.load(), ["account": ["music"]])
        }

        func testSuccessfulEmptyResponseRemovesCachedMusic() async {
            let provider = MusicTestProvider(libraryProbe: { [] })
            let store = EphemeralMusicAvailabilityStore(seed: ["account": ["music"]])
            let model = MusicAvailabilityModel(store: store)
            await model.probe(accounts: [provider.resolved()], visibility: .default, retryDelays: [])
            XCTAssertFalse(model.hasMusic)
            XCTAssertTrue(store.load().isEmpty)
        }

        func testTransientFailureRecoversWithinBoundedRetry() async {
            let probe = MusicLibraryProbe(results: [.failure(.serverUnreachable), .success(["music"])])
            let provider = MusicTestProvider(libraryProbe: { try await probe.load() })
            let model = MusicAvailabilityModel(store: EphemeralMusicAvailabilityStore())
            await model.probe(accounts: [provider.resolved()], visibility: .default, retryDelays: [.zero])
            XCTAssertTrue(model.hasMusic)
            let calls = await probe.calls
            XCTAssertEqual(calls, 2)
        }

        func testPersistentFailureHasBoundedRetriesAndAuthenticationDoesNotRetry() async {
            for (error, expectedCalls) in [(AppError.serverUnreachable, 3), (.unauthorized, 1), (.rateLimited(retryAfter: 60), 1)] {
                let probe = MusicLibraryProbe(results: [.failure(error)])
                let provider = MusicTestProvider(libraryProbe: { try await probe.load() })
                let model = MusicAvailabilityModel(store: EphemeralMusicAvailabilityStore(seed: ["account": ["music"]]))
                await model.probe(accounts: [provider.resolved()], visibility: .default, retryDelays: [.zero, .zero])
                let calls = await probe.calls
                XCTAssertEqual(calls, expectedCalls)
                XCTAssertTrue(model.hasMusic)
            }
        }

        func testSupersededAndCancelledProbesCannotPublish() async {
            for cancel in [false, true] {
                let gate = MusicResolveGate()
                let entered = expectation(description: "Probe entered")
                let provider = MusicTestProvider(libraryProbe: {
                    entered.fulfill()
                    await gate.wait()
                    return [MediaLibrary(id: "stale", title: "Stale", kind: .folder)]
                })
                let store = EphemeralMusicAvailabilityStore()
                let model = MusicAvailabilityModel(store: store)
                let pending = Task {
                    await model.probe(accounts: [provider.resolved()], visibility: .default, retryDelays: [])
                }
                await fulfillment(of: [entered], timeout: 1)
                if cancel { pending.cancel() }
                else { await model.probe(accounts: [], visibility: .default, retryDelays: []) }
                await gate.release()
                await pending.value
                XCTAssertTrue(store.load().isEmpty)
                XCTAssertFalse(model.hasMusic)
            }
        }
    }

    private actor MusicLibraryProbe {
        let results: [Result<[String], AppError>]
        private(set) var calls = 0
        init(results: [Result<[String], AppError>]) { self.results = results }
        func load() throws -> [MediaLibrary] {
            let result = results[min(calls, results.count - 1)]
            calls += 1
            return try result.get().map { MediaLibrary(id: $0, title: $0, kind: .folder) }
        }
    }

    private final class MusicTestProvider: MediaProvider, MusicProvider, Sendable {
        let kind = ProviderKind.jellyfin
        let session: UserSession
        let libraryProbe: @Sendable () async throws -> [MediaLibrary]
        let page: @MainActor @Sendable (PageRequest) async throws -> MusicPage
        let landingFailure: AppError?
        init(userID: String = "user", landingFailure: AppError? = nil,
             page: @escaping @MainActor @Sendable (PageRequest) async throws -> MusicPage = { _ in MusicPage() },
             libraryProbe: @escaping @Sendable () async throws -> [MediaLibrary] = { [] }) {
            session = UserSession(
                server: MediaServer(id: "server", name: "Server", baseURL: URL(string: "https://music.example")!, provider: .jellyfin),
                userID: userID, userName: "User", deviceID: "device", accessToken: ""
            )
            self.libraryProbe = libraryProbe
            self.page = page
            self.landingFailure = landingFailure
        }
        func resolved() -> ResolvedAccount {
            ResolvedAccount(account: Account(id: "account", from: session), provider: self)
        }
        func musicLibraries() async throws -> [MediaLibrary] { try await libraryProbe() }
        func searchMusic(_ term: String, in libraryID: String, kind: MusicItemKind, page: PageRequest) async throws -> MusicPage {
            guard libraryID == "records", kind == .playlist else { throw AppError.notFound }
            return MusicPage(playlists: [.init(id: "list", title: "Dawn")], totalCount: 1)
        }
        func tracks(in containerID: String) async throws -> [CoreModels.MusicTrack] {
            [MusicTrack(id: "song", title: "Song"), MusicTrack(id: "song", title: "Song")]
        }
        func musicItems(in containerID: String, kind: MusicItemKind, page: PageRequest) async throws -> MusicPage {
            if let landingFailure { throw landingFailure }
            return try await self.page(page)
        }
        func audioPlaybackInfo(for trackID: String, queueContext: [String]?) async throws -> AudioPlaybackRequest { throw AppError.notFound }
        func libraries() async throws -> [MediaLibrary] { [] }
        func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
        func latest(limit: Int) async throws -> [MediaItem] { [] }
        func item(id: String) async throws -> MediaItem { throw AppError.notFound }
        func children(of itemID: String) async throws -> [MediaItem] { [] }
        func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
            MediaPage(items: [], startIndex: page.startIndex, totalCount: 0)
        }
        func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
        func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
        func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
        func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
        func ownsPersistedImageURL(_ url: URL) -> Bool { url.host == "music.example" && url.path == "/cover" }
        func reauthenticatedImageURL(_ url: URL, maxWidth: Int?) -> URL? {
            ownsPersistedImageURL(url) ? url.appendingPathComponent(session.userID) : nil
        }
    }
}

private actor MusicResolveGate {
    var continuation: CheckedContinuation<Void, Never>?
    var released = false
    func wait() async {
        if released { return }
        await withCheckedContinuation { continuation = $0 }
    }

    @MainActor
    final class MusicPlaybackReportQueueTests: XCTestCase {
        func testHeartbeatsCoalesceAndAnotherAccountDoesNotWaitForSlowServer() async {
            let queue = MusicPlaybackReportQueue()
            let gate = MusicResolveGate()
            let started = expectation(description: "Slow server entered")
            let healthy = expectation(description: "Other server delivered")
            let latest = expectation(description: "Latest heartbeat delivered")
            var positions: [Int] = []
            queue.enqueue(accountID: "slow", event: .start) {
                started.fulfill()
                await gate.wait()
            }
            await fulfillment(of: [started], timeout: 1)
            for position in 1...20 {
                queue.enqueue(accountID: "slow", event: .progress) {
                    positions.append(position)
                    if position == 20 { latest.fulfill() }
                }
            }
            queue.enqueue(accountID: "healthy", event: .start) { healthy.fulfill() }
            await fulfillment(of: [healthy], timeout: 1)
            XCTAssertTrue(positions.isEmpty)
            await gate.release()
            await fulfillment(of: [latest], timeout: 1)
            XCTAssertEqual(positions, [20])
        }

        func testStopDiscardsPendingHeartbeatsButRetainsLifecycleOrder() async {
            let queue = MusicPlaybackReportQueue()
            let gate = MusicResolveGate()
            let started = expectation(description: "Start entered")
            let stopped = expectation(description: "Stop delivered")
            var events: [PlaybackEvent] = []
            queue.enqueue(accountID: "account", event: .start) {
                events.append(.start)
                started.fulfill()
                await gate.wait()
            }
            await fulfillment(of: [started], timeout: 1)
            for _ in 0..<20 {
                queue.enqueue(accountID: "account", event: .progress) { events.append(.progress) }
            }
            queue.enqueue(accountID: "account", event: .pause) { events.append(.pause) }
            queue.enqueue(accountID: "account", event: .stop) {
                events.append(.stop)
                stopped.fulfill()
            }
            await gate.release()
            await fulfillment(of: [stopped], timeout: 1)
            XCTAssertEqual(events, [.start, .pause, .stop])
        }
    }
    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
private final class MusicPublisherSpy: NowPlayingPublishing {
    weak var player: AVPlayer?
    var isActive = false
    var activations = 0
    var resigned: (@MainActor () -> Void)?
    func bind(player: AVPlayer?) {
        self.player = player
        player?.isMuted = true
    }
    func activate(onCommand: @escaping @MainActor (NowPlayingCommand) -> Void,
                  onResigned: @escaping @MainActor () -> Void) {
        isActive = true
        activations += 1
        resigned = onResigned
    }
    func publish(_ info: [String: Any], state: MPNowPlayingPlaybackState,
                 transport: NowPlayingTransport) {}
    func invalidate() { isActive = false }
    func resign() {
        isActive = false
        resigned?()
    }
}

final class MusicFormatTests: XCTestCase {
    func testDurationUnderAnHour() {
        XCTAssertEqual(MusicFormat.duration(187), "3:07")
        XCTAssertEqual(MusicFormat.duration(0), "0:00")
        XCTAssertEqual(MusicFormat.duration(59), "0:59")
    }

    func testDurationOverAnHour() {
        XCTAssertEqual(MusicFormat.duration(3753), "1:02:33")
    }

    func testDurationHandlesNilAndInvalid() {
        XCTAssertEqual(MusicFormat.duration(nil), "--:--")
        XCTAssertEqual(MusicFormat.duration(-5), "--:--")
        XCTAssertEqual(MusicFormat.duration(.infinity), "--:--")
    }
}

final class MusicPagePagingTests: XCTestCase {
    func testCountAndHasMore() {
        let page = MusicPage(
            albums: [MusicAlbum(id: "a", title: "A"), MusicAlbum(id: "b", title: "B")],
            startIndex: 0,
            totalCount: 10
        )
        XCTAssertEqual(page.count, 2)
        XCTAssertEqual(page.endIndex, 2)
        XCTAssertTrue(page.hasMore)
    }

    func testNoMoreWhenExhausted() {
        let page = MusicPage(
            tracks: [MusicTrack(id: "t", title: "T")],
            startIndex: 9,
            totalCount: 10
        )
        XCTAssertFalse(page.hasMore)
    }
}

final class MusicTrackSubtitleTests: XCTestCase {
    func testSubtitleCombinesArtistAndAlbum() {
        let track = MusicTrack(id: "t", title: "Song", albumTitle: "LP", artistName: "Artist")
        XCTAssertEqual(track.subtitle, "Artist · LP")
    }

    func testSubtitleFallsBackToWhateverIsPresent() {
        XCTAssertEqual(MusicTrack(id: "t", title: "S", artistName: "Only Artist").subtitle, "Only Artist")
        XCTAssertNil(MusicTrack(id: "t", title: "S").subtitle)
    }
}

/// Authority matrix for caching a *negative* (no synced lyrics) resolve. These
/// guard the v2→v5 cache-poisoning regression history — particularly H1a, where
/// a background prefetch (title-only fallback disabled) that finds nothing for a
/// track filed under a different artist must NOT cache an authoritative negative,
/// or it suppresses the visible play's full fallback for 7 days.
final class LyricsNegativeAuthorityTests: XCTestCase {
    /// Baseline: every needed source answered with full effort → authoritative.
    func testFullEffortReachableNegativeIsAuthoritative() {
        XCTAssertTrue(LyricsNegativeAuthority.isAuthoritative(
            serverReachable: true,
            lrclibSkippedForMissingArtist: false,
            lrclibSkippedForDisabled: false,
            lrclibAvailable: true,
            lrclibReachable: true,
            allowedTitleOnlyFallback: true,
            hasUsableDuration: true
        ))
    }

    /// H1a: a prefetch that skipped the title-only fallback while a duration was
    /// available is reduced-effort — the fallback that finds different-artist
    /// filings never ran — so its negative is NOT authoritative.
    func testPrefetchWithoutTitleOnlyFallbackIsNotAuthoritative() {
        XCTAssertFalse(LyricsNegativeAuthority.isAuthoritative(
            serverReachable: true,
            lrclibSkippedForMissingArtist: false,
            lrclibSkippedForDisabled: false,
            lrclibAvailable: true,
            lrclibReachable: true,
            allowedTitleOnlyFallback: false,
            hasUsableDuration: true
        ))
    }

    /// Without a usable duration the visible resolve couldn't run the title-only
    /// fallback either (it's duration-gated), so a fallback-disabled negative is
    /// as complete as it'll get and stays authoritative.
    func testFallbackDisabledButNoDurationStaysAuthoritative() {
        XCTAssertTrue(LyricsNegativeAuthority.isAuthoritative(
            serverReachable: true,
            lrclibSkippedForMissingArtist: false,
            lrclibSkippedForDisabled: false,
            lrclibAvailable: true,
            lrclibReachable: true,
            allowedTitleOnlyFallback: false,
            hasUsableDuration: false
        ))
    }

    /// An unreachable server (offline/DNS/TLS) can never produce a trusted
    /// negative regardless of the other signals.
    func testUnreachableServerIsNeverAuthoritative() {
        XCTAssertFalse(LyricsNegativeAuthority.isAuthoritative(
            serverReachable: false,
            lrclibSkippedForMissingArtist: false,
            lrclibSkippedForDisabled: false,
            lrclibAvailable: true,
            lrclibReachable: true,
            allowedTitleOnlyFallback: true,
            hasUsableDuration: true
        ))
    }

    /// LRCLIB skipped purely for a missing artist → incomplete → not authoritative.
    func testMissingArtistSkipIsNotAuthoritative() {
        XCTAssertFalse(LyricsNegativeAuthority.isAuthoritative(
            serverReachable: true,
            lrclibSkippedForMissingArtist: true,
            lrclibSkippedForDisabled: false,
            lrclibAvailable: false,
            lrclibReachable: false,
            allowedTitleOnlyFallback: true,
            hasUsableDuration: true
        ))
    }

    /// LRCLIB available but unreachable (throttled/cancelled mid-skip) → the song
    /// it might have had goes unconfirmed → not authoritative.
    func testAvailableButUnreachableLRCLIBIsNotAuthoritative() {
        XCTAssertFalse(LyricsNegativeAuthority.isAuthoritative(
            serverReachable: true,
            lrclibSkippedForMissingArtist: false,
            lrclibSkippedForDisabled: false,
            lrclibAvailable: true,
            lrclibReachable: false,
            allowedTitleOnlyFallback: true,
            hasUsableDuration: true
        ))
    }

    /// B / H1b: lyrics were turned OFF, so LRCLIB was skipped and only the server
    /// was consulted. That skip is a temporary user setting, not a verdict — the
    /// server-only negative must NOT be cached as authoritative, or enabling
    /// lyrics and replaying would keep reading the poisoned negative for 7 days.
    func testLyricsDisabledServerOnlyNegativeIsNotAuthoritative() {
        XCTAssertFalse(LyricsNegativeAuthority.isAuthoritative(
            serverReachable: true,
            lrclibSkippedForMissingArtist: false,
            lrclibSkippedForDisabled: true,
            lrclibAvailable: false,
            lrclibReachable: false,
            allowedTitleOnlyFallback: true,
            hasUsableDuration: true
        ))
    }

    /// The disabled-skip guard holds even with no usable duration: re-enabling
    /// lyrics should still trigger a fresh LRCLIB lookup, so the negative formed
    /// while disabled is never authoritative.
    func testLyricsDisabledStaysNonAuthoritativeWithoutDuration() {
        XCTAssertFalse(LyricsNegativeAuthority.isAuthoritative(
            serverReachable: true,
            lrclibSkippedForMissingArtist: false,
            lrclibSkippedForDisabled: true,
            lrclibAvailable: false,
            lrclibReachable: false,
            allowedTitleOnlyFallback: true,
            hasUsableDuration: false
        ))
    }
}

@MainActor
final class MusicStreamResolutionTests: XCTestCase {
    func testResolverMaterializesAuthenticatedSourceAtPlaybackBoundary() async throws {
        let credentialRevision = CredentialRevision(rawValue: UUID())
        let locator = try AuthenticatedHTTPPlaybackLocator(
            provider: .jellyfin,
            accountID: "account",
            credentialRevision: credentialRevision,
            itemID: "track",
            deliveryMode: .directFile,
            formatHint: MediaFormatHint(container: "flac"),
            purpose: .audioStream,
            resource: try AuthenticatedHTTPResource(
                pathBase: .serverRoot,
                path: "/Audio/track/universal"
            )
        )
        let provider = ResolverMusicProvider(
            request: AudioPlaybackRequest(
                track: MusicTrack(id: "track", title: "Track"),
                playbackSource: .authenticatedHTTP(locator)
            )
        )
        let expectedURL = URL(
            string: "https://media.example/Audio/track/universal?api_key=secret"
        )!
        let resolver = RecordingAuthenticatedResolver(url: expectedURL)

        let resolved = await streamURLResolver(
            for: provider,
            authenticatedHTTPResolver: resolver
        )(MusicTrack(id: "track", title: "Track"))

        XCTAssertEqual(resolved?.url, expectedURL)
        let captured = await resolver.capturedLocator()
        XCTAssertEqual(captured, locator)
    }
}

private final class ResolverMusicProvider: MusicProvider, @unchecked Sendable {
    let accountID = "account"
    let providerKind = ProviderKind.jellyfin
    private let request: AudioPlaybackRequest

    init(request: AudioPlaybackRequest) {
        self.request = request
    }

    func musicLibraries() async throws -> [MediaLibrary] { [] }

    func musicItems(
        in containerID: String,
        kind: MusicItemKind,
        page: PageRequest
    ) async throws -> MusicPage {
        MusicPage()
    }

    func audioPlaybackInfo(
        for trackID: String,
        queueContext: [String]?
    ) async throws -> AudioPlaybackRequest {
        request
    }
}

@MainActor
private final class RecordingAuthenticatedResolver:
    AuthenticatedHTTPResourceResolving
{
    private let url: URL
    private var locator: AuthenticatedHTTPPlaybackLocator?

    init(url: URL) {
        self.url = url
    }

    func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL {
        self.locator = locator
        return url
    }

    func capturedLocator() -> AuthenticatedHTTPPlaybackLocator? {
        locator
    }
}
