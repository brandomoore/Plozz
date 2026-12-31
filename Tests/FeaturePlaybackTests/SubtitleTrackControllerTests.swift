#if canImport(AVFoundation)
@testable import CoreModels
import XCTest

@testable import FeaturePlayback

@MainActor
final class SubtitleTrackControllerTests: XCTestCase {

    private var retainedHosts: [SpyTrackHost] = []

    override func tearDown() {
        retainedHosts.removeAll()
        super.tearDown()
    }

    // MARK: Harness

    private func makeSUT(
        engineKind: PlaybackEngineKind = .native,
        capabilities: PlayerEngineCapabilities = [],
        plozzigenAvailable: Bool = true
    ) -> (SubtitleTrackController, SpyTrackHost, SpyTrackEngine) {
        let engine = SpyTrackEngine()
        engine.capabilities = capabilities
        let host = SpyTrackHost(engine: engine, engineKind: engineKind)
        host.plozzigenAvailable = plozzigenAvailable
        retainedHosts.append(host)
        let sut = SubtitleTrackController(host: host)
        host.controller = sut
        return (sut, host, engine)
    }

    private func textSidecar(_ id: Int, language: String? = "en") -> MediaTrack {
        MediaTrack(
            id: id, kind: .subtitle, displayTitle: "Sub \(id)", language: language,
            deliverySource: .localFile(URL(fileURLWithPath: "/tmp/\(id).vtt"))
        )
    }

    private func embeddedText(_ id: Int, language: String? = "en") -> MediaTrack {
        MediaTrack(id: id, kind: .subtitle, displayTitle: "Emb \(id)", language: language)
    }

    private func imageSub(_ id: Int, language: String? = "en") -> MediaTrack {
        MediaTrack(
            id: id, kind: .subtitle, displayTitle: "PGS \(id)", language: language,
            isImageBasedSubtitle: true
        )
    }

    private func audio(_ id: Int, language: String?, isDefault: Bool = false) -> MediaTrack {
        MediaTrack(id: id, kind: .audio, displayTitle: "Aud \(id)", language: language, isDefault: isDefault)
    }

    // MARK: - Subtitle OFF

    #if canImport(UIKit)
    func testDiscAuthoredSubtitleIsRestoredAfterLoadResetsTheLiveOverlay() {
        for selectedID: Int? in [9, nil] {
            let (sut, host, engine) = makeSUT(engineKind: .plozzigen)
            let disc = DiscMenuPlaybackState()
            engine.discMenu = disc
            engine.subtitleTracks = [embeddedText(9, language: "ja")]
            disc.hasSubtitleSelection = true
            disc.subtitleTrackID = selectedID
            sut.loadTrackOptions()
            sut.resetForNewLoad()
            host.liveSubtitles.clear()
            let request = PlaybackRequest(
                item: .init(id: "disc", title: "Disc", kind: .movie),
                streamURL: URL(fileURLWithPath: "/fixture/index.bdmv")
            )
            sut.applyInitialSubtitleForNewLoad(for: request)
            XCTAssertEqual(sut.selectedSubtitleTrackID, selectedID)
            XCTAssertEqual(host.liveSubtitles.rendersPrimary, selectedID != nil)
            XCTAssertTrue(host.recordedSubtitle.isEmpty)
        }
    }

    func testDiscSelectionsOwnTheOverlayWithoutChangingRememberedPreferences() {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen)
        let disc = DiscMenuPlaybackState()
        engine.discMenu = disc
        engine.subtitleTracks = [embeddedText(5), embeddedText(9, language: "ja")]
        engine.audioTracks = [audio(1, language: "en"), audio(2, language: "ja")]
        engine.currentAudioTrackID = 1
        disc.hasSubtitleSelection = true
        disc.subtitleTrackID = 9
        sut.loadTrackOptions()
        XCTAssertEqual(sut.selectedSubtitleTrackID, 9)
        XCTAssertEqual(engine.lastSelectedSubtitleID, 9)
        XCTAssertTrue(host.recordedSubtitle.isEmpty)
        disc.subtitleTrackID = nil
        sut.loadTrackOptions()
        XCTAssertNil(sut.selectedSubtitleTrackID)
        XCTAssertTrue(engine.lastSubtitleSelectionCleared)
        sut.selectAudioOption(id: 2)
        XCTAssertTrue(host.recordedAudioLanguage.isEmpty)
        XCTAssertEqual(sut.selectedAudioTrackID, 1, "Disc controls reflect confirmed playback, not an optimistic pick")
        sut.queueImportedAudio(.init(language: "ja"))
        XCTAssertEqual(engine.audioSelections.count, 1, "Series memory must not override disc navigation")
    }
    #endif

    func testAudioSelectionImportAndRestorationUseHostRouting() {
        for action in 0..<3 {
            let (sut, host, engine) = makeSUT(engineKind: .plozzigen)
            let target = audio(4, language: "jpn")
            engine.audioTracks = [audio(3, language: "eng", isDefault: true), target]
            engine.currentAudioTrackID = 3
            var routedIDs: [Int] = []
            host.audioSelectionHandler = { routedIDs.append($0.id); return true }
            sut.loadTrackOptions()
            switch action {
            case 0: sut.selectAudioOption(id: 4)
            case 1: sut.queueImportedAudio(.init(language: "jpn"))
            default:
                _ = sut.restoreStreamSnapshot(.init(audio: target, primary: nil, secondary: nil))
            }
            XCTAssertEqual(routedIDs, [4])
            XCTAssertEqual(engine.currentAudioTrackID, 3, "The host owns server-rendition replacement.")
        }
    }

    func testManualAudioMemoryKeepsTitleWhenRenditionSwitchRetiresRequest() {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen)
        engine.audioTracks = [audio(1, language: "eng"), audio(2, language: "fra")]
        let item = MediaItem(id: "movie", title: "Film", kind: .movie)
        host.request = .init(item: item, streamURL: URL(string: "https://fixture.invalid/master.m3u8")!)
        host.audioSelectionHandler = { _ in host.request = nil; return true }
        sut.selectAudioOption(id: 2)
        XCTAssertEqual(host.recordedAudioLanguage, ["fra"])
        XCTAssertEqual(host.recordedAudioItems.first??.id, item.id)
        XCTAssertTrue(sut.viewerChangedAudioThisSession)
    }

    func testServerBurnInKeepsSelectionWithoutClientRenderingOrTimingControls() {
        for kind in [PlaybackEngineKind.native, .plozzigen] {
            let (sut, host, engine) = makeSUT(engineKind: kind)
            var track = textSidecar(3)
            track.codec = "ass"
            engine.subtitleTracks = [track, textSidecar(4)]
            var request = PlaybackRequest(
                item: .init(id: "episode", title: "Episode", kind: .episode),
                streamURL: URL(string: "https://fixture.test/master.m3u8")!,
                subtitleTracks: engine.subtitleTracks, isTranscoding: true
            )
            request.burnedInSubtitleTrackID = 3
            host.request = request
            host.liveSubtitles.beginLiveFeed()
            host.liveSubtitles.updateLiveCues([
                .init(id: 1, start: 0, end: 10, body: .text(.init("Duplicate")))
            ])
            host.liveSubtitles.tick(1)
            XCTAssertFalse(host.liveSubtitles.primary.isEmpty)
            host.liveSubtitles.beginSecondaryLiveFeed()
            host.liveSubtitles.updateSecondaryLiveCues([
                .init(id: 2, start: 0, end: 10, body: .text(.init("Intentional second track")))
            ])

            sut.applyInitialSubtitleForNewLoad(for: request)
            XCTAssertEqual(sut.selectedSubtitleTrackID, 3)
            XCTAssertTrue(engine.lastSubtitleSelectionCleared)
            XCTAssertTrue(host.liveSubtitles.primary.isEmpty)
            XCTAssertFalse(host.liveSubtitles.supportsPrimaryTimingOffset)
            XCTAssertTrue(host.controls.primarySubtitleIsBurnedIn)
            XCTAssertFalse(host.controls.subtitleStyleAdjustable)
            XCTAssertEqual(host.liveSubtitles.secondary.compactMap(\.text), ["Intentional second track"])
            XCTAssertTrue(host.controls.secondarySubtitleOptions.contains { $0.id == 4 },
                          "Burn-in ownership must not disable intentional dual subtitles")
            sut.selectSubtitleOption(id: 3)
            host.liveSubtitles.updateLiveCues([
                .init(id: 3, start: 0, end: 10, body: .text(.init("Late duplicate callback")))
            ])
            XCTAssertTrue(host.liveSubtitles.primary.isEmpty, "Reselecting the burned track must not fetch its text copy")
            XCTAssertTrue(engine.lastSubtitleSelectionCleared)
        }

    }

    func testBurnInStyleAvailabilityTracksSecondarySelectionAndNewRenditions() {
        let (sut, host, engine) = makeSUT()
        engine.subtitleTracks = [textSidecar(3), textSidecar(4)]
        var request = PlaybackRequest(
            item: .init(id: "episode", title: "Episode", kind: .episode),
            streamURL: URL(string: "https://fixture.test/master.m3u8")!,
            subtitleTracks: engine.subtitleTracks, isTranscoding: true
        )
        request.burnedInSubtitleTrackID = 3
        host.request = request
        sut.applyInitialSubtitleForNewLoad(for: request)
        XCTAssertFalse(host.controls.subtitleStyleAdjustable)
        sut.selectSecondarySubtitleOption(id: 4)
        XCTAssertTrue(host.controls.subtitleStyleAdjustable)
        sut.selectSecondarySubtitleOption(id: PlayerTrackOption.offID)
        XCTAssertFalse(host.controls.subtitleStyleAdjustable)
        request.burnedInSubtitleTrackID = nil
        host.request = request
        sut.selectSubtitleOption(id: 3)
        XCTAssertFalse(host.controls.primarySubtitleIsBurnedIn)
        XCTAssertTrue(host.controls.subtitleStyleAdjustable)
        host.overlay.cancelAll()
    }

    func testSelectOffClearsSelectionAndRecordsMemory() {
        let (sut, host, engine) = makeSUT(engineKind: .native)
        engine.subtitleTracks = [embeddedText(1)]
        sut.selectSubtitleOption(id: 1)                 // land on a track first
        sut.selectSubtitleOption(id: PlayerTrackOption.offID)
        XCTAssertNil(sut.selectedSubtitleTrackID, "Off clears the primary selection")
        XCTAssertTrue(engine.lastSubtitleSelectionCleared, "Off tells the engine to draw nothing")
        XCTAssertEqual(host.recordedSubtitle.last ?? nil, .off)
        XCTAssertTrue(host.isPrimarySubtitleOffProxy)
    }

    // MARK: - Text-with-sidecar → overlay (engine draw suppressed)

    func testTextSidecarOnNativeRoutesThroughOverlay() {
        let (sut, host, engine) = makeSUT(engineKind: .native)
        engine.subtitleTracks = [textSidecar(3)]
        sut.selectSubtitleOption(id: 3)
        XCTAssertEqual(sut.selectedSubtitleTrackID, 3)
        XCTAssertTrue(engine.lastSubtitleSelectionCleared)
        XCTAssertFalse(host.liveSubtitles.rendersPrimary, "sidecar timeline, not a live feed")
    }

    // MARK: - Embedded text (no sidecar) → AVPlayer draw

    func testEmbeddedTextOnNativeLetsAVPlayerDraw() {
        let (sut, _, engine) = makeSUT(engineKind: .native)
        engine.subtitleTracks = [embeddedText(4)]
        sut.selectSubtitleOption(id: 4)
        XCTAssertEqual(sut.selectedSubtitleTrackID, 4)
        XCTAssertEqual(engine.lastSelectedSubtitleID, 4)
    }

    // MARK: - Image-based on native → Plozzigen swap

    func testImageSubtitleOnNativeTriggersEngineSwap() async {
        let (sut, host, engine) = makeSUT(engineKind: .native, plozzigenAvailable: true)
        host.request = PlaybackRequest(
            item: MediaItem(id: "m1", title: "Movie", kind: .movie),
            streamURL: URL(string: "https://example.test/m.m3u8")!,
            isTranscoding: false
        )
        engine.subtitleTracks = [imageSub(5)]
        sut.selectSubtitleOption(id: 5)
        XCTAssertEqual(sut.selectedSubtitleTrackID, 5, "selection is seeded optimistically before the swap")
        await waitUntil { host.swapCalls == 1 }
        XCTAssertEqual(host.swapCalls, 1, "an image sub on native must swap to Plozzigen")
    }

    func testImageSubtitleWithoutPlozzigenDoesNotSwap() async {
        let (sut, host, engine) = makeSUT(engineKind: .native, plozzigenAvailable: false)
        host.request = PlaybackRequest(
            item: MediaItem(id: "m1", title: "Movie", kind: .movie),
            streamURL: URL(string: "https://example.test/m.m3u8")!,
            isTranscoding: false
        )
        engine.subtitleTracks = [imageSub(6)]
        sut.selectSubtitleOption(id: 6)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(host.swapCalls, 0, "no Plozzigen → never attempt the swap")
    }

    // MARK: - Plozzigen → live-feed overlay

    func testSubtitleOnPlozzigenUsesLiveFeed() {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen)
        engine.subtitleTracks = [embeddedText(7)]
        sut.selectSubtitleOption(id: 7)
        XCTAssertEqual(sut.selectedSubtitleTrackID, 7)
        XCTAssertEqual(engine.lastSelectedSubtitleID, 7, "Plozzigen decodes and emits cues itself")
        XCTAssertTrue(host.liveSubtitles.rendersPrimary, "the overlay draws Plozzigen's live-fed cues")
    }

    // MARK: - Load-time default: once-per-load guard

    func testFrameRouteUsesActualLanguageAndOffMemoryAndDefersForOffset() {
        let (sut, host, _) = makeSUT(engineKind: .plozzigen)
        let tracks = [embeddedText(3, language: "ja"), embeddedText(4)]
        let request = PlaybackRequest(item: .init(id: "show", title: "Show", kind: .episode),
                                      streamURL: URL(fileURLWithPath: "/episode.mkv"), subtitleTracks: tracks)
        host.rule = .init(mode: .all, preferredLanguages: ["en"])
        XCTAssertEqual(sut.frameSubtitleCandidate(tracks, request: request), 4)
        host.remembered = .off
        XCTAssertNil(sut.frameSubtitleCandidate(tracks, request: request))
        host.remembered = .language("ja")
        XCTAssertEqual(sut.frameSubtitleCandidate(tracks, request: request), 3)
        host.style.opacity = 0.5
        XCTAssertNil(sut.frameSubtitleCandidate(tracks, request: request))
        host.style = .default
        host.liveSubtitles.offset = -0.5
        XCTAssertNil(sut.frameSubtitleCandidate(tracks, request: request))
    }

    func testFrameAdmissionUsesTheActualWinnerWhenServerAlsoOffersSidecars() throws {
        for language in ["en", "ja"] {
            let (sut, host, engine) = makeSUT(engineKind: .plozzigen)
            var embedded = embeddedText(3)
            embedded.codec = "ass"
            var duplicate = textSidecar(3)
            duplicate.isExternal = true
            var japanese = textSidecar(4, language: "ja")
            japanese.isExternal = true
            let request = PlaybackRequest(item: .init(id: "show", title: "Show", kind: .episode),
                                          streamURL: URL(fileURLWithPath: "/episode.mkv"),
                                          subtitleTracks: [duplicate, japanese])
            host.request = request
            host.remembered = .language(language)
            let candidate = sut.frameSubtitleCandidate([embedded], request: request)
            engine.subtitleTracks = [embedded]
            sut.applyInitialSubtitleSelectionIfReady(for: request)
            if language == "en" {
                XCTAssertEqual(sut.selectedSubtitleTrackID, 3)
                XCTAssertEqual(candidate, 3, "An unused server rendition must not veto an embedded ASS track.")
            } else {
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(sut.selectedSubtitleTrackID), 900_000)
                XCTAssertNil(candidate, "A winning sidecar must not switch the video to frame composition.")
            }
        }
    }

    func testForcedFrenchLeavesEngineAndOverlayOffWithOnlyEnglishForced() {
        for kind in [PlaybackEngineKind.native, .plozzigen] {
            let (sut, host, engine) = makeSUT(engineKind: kind)
            var forced = embeddedText(4, language: "eng")
            forced.isForced = true
            engine.subtitleTracks = [forced, embeddedText(8, language: "fre")]
            host.rule = .init(mode: .forcedOnly, preferredLanguages: ["fr"])
            let request = PlaybackRequest(
                item: .init(id: "movie", title: "The Martian", kind: .movie),
                streamURL: URL(fileURLWithPath: "/movie.mkv"), subtitleTracks: engine.subtitleTracks
            )
            host.request = request
            sut.applyInitialSubtitleForNewLoad(for: request)
            XCTAssertNil(sut.selectedSubtitleTrackID)
            XCTAssertTrue(engine.lastSubtitleSelectionCleared)
            XCTAssertFalse(host.liveSubtitles.rendersPrimary)
        }
    }

    func testManualForcedPickSurvivesResumeAndRenumberedEpisodeTracks() throws {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen)
        func load(_ id: String, forcedID: Int?) {
            var tracks = [embeddedText(1, language: "deu")]
            if let forcedID {
                var forced = embeddedText(forcedID, language: "deu")
                forced.isForced = true
                tracks.append(forced)
            }
            engine.subtitleTracks = tracks
            let request = PlaybackRequest(item: .init(id: id, title: id, kind: .episode),
                                          streamURL: URL(fileURLWithPath: "/episode.mkv"), subtitleTracks: tracks)
            host.request = request
            sut.applyInitialSubtitleForNewLoad(for: request)
        }
        host.rule = .init(mode: .all, preferredLanguages: ["de"])
        load("first", forcedID: 4)
        XCTAssertEqual(sut.selectedSubtitleTrackID, 1)
        sut.selectSubtitleOption(id: 4)
        host.remembered = try XCTUnwrap(host.recordedSubtitle.last ?? nil)
        load("first", forcedID: 4)
        XCTAssertEqual(sut.selectedSubtitleTrackID, 4)
        load("next", forcedID: 7)
        XCTAssertEqual(sut.selectedSubtitleTrackID, 7)
        load("last", forcedID: nil)
        XCTAssertNil(sut.selectedSubtitleTrackID)
        host.remembered = .language("de")
        host.rule = .init(mode: .forcedOnly, preferredLanguages: ["de"])
        load("next", forcedID: 7)
        XCTAssertEqual(sut.selectedSubtitleTrackID, 7, "Old language-only memory must not select full subtitles.")
    }

    func testSDHDefaultsApplyAcrossEnginesAndPreserveManualChoice() throws {
        for kind in [PlaybackEngineKind.native, .plozzigen] {
            let (sut, host, engine) = makeSUT(engineKind: kind)
            let regular = embeddedText(1)
            var sdh = embeddedText(2)
            sdh.isHearingImpaired = true
            engine.subtitleTracks = [regular, sdh]
            host.behavior.hearingImpairedPreference = .preferSDH
            host.rule = .init(mode: .all, preferredLanguages: ["en"])
            let request = PlaybackRequest(
                item: .init(id: "movie", title: "Movie", kind: .movie),
                streamURL: URL(string: "https://example.test/movie.mp4")!,
                subtitleTracks: engine.subtitleTracks
            )
            host.request = request
            sut.applyInitialSubtitleForNewLoad(for: request)
            XCTAssertEqual(sut.selectedSubtitleTrackID, 2)
            XCTAssertEqual(engine.lastSelectedSubtitleID, 2)
            sut.selectSubtitleOption(id: 1)
            sut.applyInitialSubtitleSelectionIfReady(for: request)
            XCTAssertEqual(sut.selectedSubtitleTrackID, 1)
            sut.selectSubtitleOption(id: PlayerTrackOption.offID)
            sut.applyInitialSubtitleSelectionIfReady(for: request)
            XCTAssertNil(sut.selectedSubtitleTrackID)
        }
    }

    func testSDHSelectionWaitsForEmbeddedTracksAndManualOffWins() throws {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen)
        host.behavior.hearingImpairedPreference = .onlySDH
        host.rule = .init(mode: .all, preferredLanguages: ["en"])
        var sdh = imageSub(2)
        sdh.isHearingImpaired = true
        let request = PlaybackRequest(
            item: .init(id: "movie", title: "Movie", kind: .movie),
            streamURL: URL(string: "https://example.test/movie.mkv")!,
            subtitleTracks: [embeddedText(1), sdh]
        )
        host.request = request
        engine.status = .loading
        sut.applyInitialSubtitleForNewLoad(for: request)
        XCTAssertTrue(engine.subtitleSelections.isEmpty)
        engine.subtitleTracks = [embeddedText(1), imageSub(2)]
        sut.applyInitialSubtitleSelectionIfReady(for: request)
        XCTAssertEqual(engine.lastSelectedSubtitleID, 2, "Provider SDH metadata must reach automatic bitmap selection")
        XCTAssertTrue(host.liveSubtitles.rendersPrimary)
        engine.subtitleTracks = []
        sut.applyInitialSubtitleForNewLoad(for: request)
        sut.selectSubtitleOption(id: PlayerTrackOption.offID)
        engine.subtitleTracks = [sdh]
        sut.applyInitialSubtitleSelectionIfReady(for: request)
        XCTAssertNil(sut.selectedSubtitleTrackID)
    }

    func testStrictSDHAndRememberedOffNeverChooseRegularSubtitle() {
        let (sut, host, engine) = makeSUT()
        engine.subtitleTracks = [embeddedText(1)]
        host.behavior.hearingImpairedPreference = .onlySDH
        host.rule = .init(mode: .all, preferredLanguages: ["en"])
        host.remembered = .language("en")
        let request = PlaybackRequest(
            item: .init(id: "episode", title: "Episode", kind: .episode),
            streamURL: URL(string: "https://example.test/movie.mp4")!,
            subtitleTracks: engine.subtitleTracks
        )
        host.request = request
        sut.applyInitialSubtitleForNewLoad(for: request)
        XCTAssertNil(sut.selectedSubtitleTrackID)
        engine.subtitleTracks[0].isHearingImpaired = true
        host.remembered = .off
        sut.applyInitialSubtitleForNewLoad(for: request)
        XCTAssertNil(sut.selectedSubtitleTrackID)
    }

    func testSDHSidecarWinsOverRegularEmbeddedTrack() throws {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen)
        var sidecar = textSidecar(2)
        sidecar.isExternal = true
        sidecar.isHearingImpaired = true
        engine.subtitleTracks = [embeddedText(1)]
        host.behavior.hearingImpairedPreference = .preferSDH
        host.rule = .init(mode: .all, preferredLanguages: ["en"])
        let request = PlaybackRequest(
            item: .init(id: "movie", title: "Movie", kind: .movie),
            streamURL: URL(string: "https://example.test/movie.mkv")!,
            subtitleTracks: [embeddedText(1), sidecar]
        )
        host.request = request
        sut.applyInitialSubtitleForNewLoad(for: request)
        let selected = try XCTUnwrap(sut.selectedSubtitleTrackID)
        XCTAssertGreaterThanOrEqual(selected, 900_000)
        XCTAssertTrue(try XCTUnwrap(sut.subtitleTrack(id: selected)).isSDHSubtitle)
        XCTAssertTrue(engine.lastSubtitleSelectionCleared)
        host.overlay.cancelAll()
    }

    func testInitialDefaultAppliesOncePerLoad() {
        let (sut, host, engine) = makeSUT(engineKind: .native)
        host.remembered = .off                       // deterministic default route → clear
        let request = PlaybackRequest(
            item: MediaItem(id: "e1", title: "Ep", kind: .episode),
            streamURL: URL(string: "https://example.test/e.m3u8")!,
            subtitleTracks: [textSidecar(1)]
        )
        host.request = request
        engine.subtitleTracks = [textSidecar(1)]

        sut.applyInitialSubtitleForNewLoad(for: request)
        let afterFirst = engine.subtitleSelections.count
        XCTAssertGreaterThanOrEqual(afterFirst, 1, "the default routes once")
        sut.applyInitialSubtitleSelectionIfReady(for: request)
        XCTAssertEqual(engine.subtitleSelections.count, afterFirst, "guarded to once per load")
    }

    // MARK: - Optimistic pending audio

    func testAudioMenuUsesPlaybackLanguageOrder() {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen)
        var request = PlaybackRequest(
            item: MediaItem(id: "e1", title: "Episode", kind: .episode),
            streamURL: URL(string: "https://example.test/e.mkv")!
        )
        request.preferredAudioLanguages = ["en"]
        host.request = request
        engine.audioTracks = [
            audio(1, language: "pt-BR", isDefault: true),
            audio(2, language: "en", isDefault: true)
        ]

        sut.loadTrackOptions()

        XCTAssertEqual(
            host.controls.audioOptions.map(\.id),
            [2, 1],
            "the menu must describe the same language order playback used"
        )
    }

    func testAudioMenuPreservesSourceOrderWithoutPlaybackPreference() {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen)
        host.request = PlaybackRequest(
            item: MediaItem(id: "e1", title: "Episode", kind: .episode),
            streamURL: URL(string: "https://example.test/e.mkv")!
        )
        engine.audioTracks = [
            audio(1, language: "pt-BR", isDefault: true),
            audio(2, language: "en", isDefault: true)
        ]

        sut.loadTrackOptions()

        XCTAssertEqual(
            host.controls.audioOptions.map(\.id),
            [1, 2],
            "no playback preference means no unrelated device-language re-sort"
        )
    }

    func testSelectAudioShowsTargetOptimisticallyBeforeEngineConfirms() {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen)
        engine.audioTracks = [audio(1, language: "en", isDefault: true), audio(2, language: "ja")]
        engine.currentAudioTrackID = 1               // engine still on the old track
        sut.selectAudioOption(id: 2)
        XCTAssertEqual(sut.selectedAudioTrackID, 2)
        XCTAssertTrue(sut.viewerChangedAudioThisSession)
        XCTAssertEqual(engine.lastSelectedAudioID, 2, "the pick is routed through the engine")
        XCTAssertEqual(host.recordedAudioLanguage.last ?? nil, "ja", "the language is remembered for the series")
        let selected = host.controls.audioOptions.first { $0.isSelected }
        XCTAssertEqual(selected?.id, 2, "optimistic indicator holds the target until the engine confirms")
    }

    // MARK: - Cross-server audio import

    func testLateNamedDubImportDoesNotSwitchAwayFromPlaybackUntilTheDubIsIdentifiable() throws {
        let (sut, _, engine) = makeSUT(engineKind: .plozzigen)
        let current = audio(1, language: "en")
        let redub = MediaTrack(id: 2, kind: .audio, displayTitle: "Redub", language: "en", isDefault: true, channels: 2)
        let original = MediaTrack(id: 7, kind: .audio, displayTitle: "Original dub", language: "en", channels: 2)
        engine.audioTracks = [redub, current]
        engine.currentAudioTrackID = current.id
        sut.queueImportedAudio(try XCTUnwrap(.init(track: original)))
        XCTAssertTrue(engine.audioSelections.isEmpty)
        engine.audioTracks.append(original)
        sut.applyImportedAudioIfPossible()
        XCTAssertEqual(engine.audioSelections.compactMap { $0?.id }, [original.id])
    }

    func testImportedMixReconsidersProvisionalEnglishUnlessViewerMakesANewPick() throws {
        for manual in [false, true] {
            for namedDub in [false, true] {
                let (sut, _, engine) = makeSUT(engineKind: .plozzigen)
                let regular = audio(1, language: "en", isDefault: true)
                let target = MediaTrack(id: 7, kind: .audio, displayTitle: namedDub ? "Original dub" : "Director Commentary",
                                        language: "en", isCommentary: !namedDub)
                engine.audioTracks = [regular]
                engine.currentAudioTrackID = regular.id
                sut.queueImportedAudio(try XCTUnwrap(.init(track: target)))
                if manual { sut.selectAudioOption(id: regular.id) }
                engine.audioTracks.append(target)
                sut.applyImportedAudioIfPossible()
                sut.applyImportedAudioIfPossible()
                XCTAssertEqual(engine.audioSelections.compactMap { $0?.id }, [manual ? regular.id : target.id])
            }
        }
    }

    func testQueuedAudioImportAppliesWhenMatchingTrackExists() {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen)
        engine.audioTracks = [audio(1, language: "en"), audio(2, language: "de")]
        engine.currentAudioTrackID = 1
        sut.queueImportedAudio(.init(language: "de"))
        XCTAssertEqual(sut.selectedAudioTrackID, 2)
        XCTAssertEqual(engine.lastSelectedAudioID, 2)
        _ = host  // silence unused in some configs
    }

    func testQueuedAudioImportStaysPendingUntilTrackArrives() {
        let (sut, _, engine) = makeSUT(engineKind: .plozzigen)
        engine.audioTracks = [audio(1, language: "en")]  // no German track yet
        engine.currentAudioTrackID = 1
        sut.queueImportedAudio(.init(language: "de"))
        XCTAssertNil(sut.selectedAudioTrackID, "no match → nothing applied")
        XCTAssertTrue(engine.audioSelections.isEmpty)
        engine.audioTracks.append(audio(2, language: "de"))
        sut.applyImportedAudioIfPossible()
        XCTAssertEqual(sut.selectedAudioTrackID, 2, "retry applies the import once the track is known")
    }

    // MARK: - Hot-loaded downloaded subtitle

    func testHotLoadAssignsSyntheticIdAndBecomesSelectable() {
        let (sut, host, engine) = makeSUT(engineKind: .native)
        engine.subtitleTracks = []
        let assigned = sut.hotLoadSubtitleTrack(embeddedText(0, language: "fr"), preferredLanguage: "fr", forced: false)
        XCTAssertGreaterThanOrEqual(assigned, 900_000, "synthetic id can't collide with a stream id")
        let assigned2 = sut.hotLoadSubtitleTrack(embeddedText(0, language: "es"), preferredLanguage: "es", forced: false)
        XCTAssertEqual(assigned2, assigned + 1, "ids increment monotonically")
        XCTAssertTrue(host.controls.subtitleOptions.contains { $0.id == assigned }, "hot-loaded row is in the menu")
        sut.selectSubtitleOption(id: assigned)
        XCTAssertEqual(sut.selectedSubtitleTrackID, assigned)
        XCTAssertTrue(engine.lastSubtitleSelectionCleared)
    }

    func testEmbeddedExtractionsKeepOneSelectableRowPerSourceStreamWhenDemuxArrives() throws {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen, capabilities: [.dualSubtitleDecode])
        var french = textSidecar(0, language: "fr")
        french.originalSubtitleStreamIndex = 7
        french.sourceTitle = "French (France)"
        var english = textSidecar(7, language: "en")
        english.originalSubtitleStreamIndex = 9
        english.isHearingImpaired = true
        var otherFrench = textSidecar(8, language: "fr")
        otherFrench.isExternal = true
        host.request = PlaybackRequest(
            item: .init(id: "episode", title: "Episode", kind: .episode),
            streamURL: URL(fileURLWithPath: "/fixture/episode.mkv"), subtitleTracks: [french, english, otherFrench])
        sut.loadTrackOptions()
        let originalIDs = host.controls.subtitleOptions.map(\.id)
        XCTAssertEqual(Set(originalIDs), [-1, 7, 9, 900_000])
        sut.selectSubtitleOption(id: 7)
        XCTAssertTrue(engine.lastSubtitleSelectionCleared, "Before demux the same row uses its extraction URL")
        engine.subtitleTracks = [embeddedText(7, language: "fr"), embeddedText(9, language: "en-US")]
        sut.loadTrackOptions()
        XCTAssertEqual(host.controls.subtitleOptions.map(\.id), originalIDs)
        XCTAssertEqual(host.controls.subtitleOptions.first { $0.id == 7 }?.nativeTitle, "French (France)")
        XCTAssertEqual(host.controls.subtitleOptions.first { $0.id == 9 }?.nativeTitle, "English (United States) (SDH)")
        XCTAssertEqual(host.controls.subtitleOptions.filter(\.isSelected).map(\.id), [7])
        XCTAssertEqual(Set(host.controls.secondarySubtitleOptions.map(\.id)), [-1, 9, 900_000])
        sut.selectSubtitleOption(id: 7)
        sut.selectSecondarySubtitleOption(id: 9)
        XCTAssertEqual(engine.lastSelectedSubtitleID, 7)
        XCTAssertEqual(engine.secondarySelections.last.flatMap { $0 }?.id, 9)
    }

    func testHotLoadingSameNativeDeliveryDoesNotAddASecondRow() {
        let (sut, host, engine) = makeSUT()
        let existing = textSidecar(5)
        engine.subtitleTracks = [existing, textSidecar(6)]
        sut.loadTrackOptions()
        XCTAssertEqual(sut.hotLoadSubtitleTrack(existing, preferredLanguage: "en", forced: false), 5)
        XCTAssertEqual(host.controls.subtitleOptions.map(\.id), [-1, 5, 6])
    }

    func testRenegotiatedSessionDoesNotKeepTheOldSidecarInEitherMenu() {
        let (sut, host, _) = makeSUT(engineKind: .plozzigen, capabilities: [.dualSubtitleDecode])
        for session in [1, 2] {
            var track = textSidecar(session)
            track.isExternal = true
            host.request = PlaybackRequest(item: .init(id: "movie", title: "Movie", kind: .movie),
                                           streamURL: URL(fileURLWithPath: "/fixture/movie.mkv"),
                                           playSessionID: String(session), subtitleTracks: [track])
            sut.loadTrackOptions()
            for options in [host.controls.subtitleOptions, host.controls.secondarySubtitleOptions] {
                XCTAssertEqual(options.filter { $0.id != PlayerTrackOption.offID }.count, 1)
            }
        }
    }

    func testRenegotiationRestoresBothNamedSidecarsWithNewURLsAndMenuIDs() throws {
        let (sut, host, _) = makeSUT(engineKind: .plozzigen, capabilities: [.dualSubtitleDecode])
        func load(session: Int, names: [String] = ["Full", "Signs & Songs", "Commentary"]) -> [MediaTrack] {
            let tracks = names.enumerated().map { index, name in
                var track = textSidecar(index + 10 * session)
                track.sourceTitle = name
                track.isExternal = true
                return track
            }
            host.request = PlaybackRequest(item: .init(id: "movie", title: "Movie", kind: .movie),
                                           streamURL: URL(fileURLWithPath: "/fixture/movie.mkv"),
                                           playSessionID: String(session), subtitleTracks: tracks)
            sut.loadTrackOptions()
            return tracks
        }
        _ = load(session: 1)
        func id(_ name: String) throws -> Int {
            try XCTUnwrap(host.controls.subtitleOptions.first { sut.subtitleTrack(id: $0.id)?.sourceTitle == name }?.id)
        }
        sut.selectSubtitleOption(id: try id("Signs & Songs"))
        sut.selectSecondarySubtitleOption(id: try id("Commentary"))
        let saved = sut.streamSnapshot()
        let newTracks = load(session: 2)
        var options = StreamingPlaybackOptions(quality: .original)
        options.subtitleTrack = saved.primary
        XCTAssertEqual(options.selectedSubtitle(in: newTracks)?.deliverySource, newTracks[1].deliverySource)
        XCTAssertNil(options.selectedSubtitle(in: [newTracks[0]]), "A missing selection is not a different English track")
        XCTAssertTrue(sut.restoreStreamSnapshot(saved))
        let restored = sut.streamSnapshot()
        XCTAssertEqual(restored.primary?.deliverySource, newTracks[1].deliverySource)
        XCTAssertEqual(restored.secondary?.deliverySource, newTracks[2].deliverySource)
        _ = load(session: 3, names: ["Full"])
        sut.selectSubtitleOption(id: try id("Full"), userInitiated: false)
        XCTAssertTrue(sut.restoreStreamSnapshot(saved))
        XCTAssertNil(sut.selectedSubtitleTrackID)
        XCTAssertNil(sut.selectedSecondarySubtitleTrackID)
    }

    func testNamedSubtitlesWaitForDecoderInventoryAndExplicitOffClearsBothLanes() {
        let (sut, host, engine) = makeSUT(engineKind: .native, capabilities: [.dualSubtitleDecode])
        let delivered = ["Full", "Signs", "Songs"].enumerated().map { index, name in
            var track = textSidecar(index + 20)
            track.isExternal = true
            track.sourceTitle = name
            track.providerSubtitleID = name
            return track
        }
        let saved = PlaybackTrackSnapshot(audio: nil, selectableSubtitles: delivered, primaryID: 21, secondaryID: 22)
        let original = delivered.enumerated().map { index, source in
            var track = source
            track.isExternal = false
            track.id = 4 + index
            track.deliverySource = nil
            return track
        }
        host.request = PlaybackRequest(item: .init(id: "m", title: "Film", kind: .movie),
                                       streamURL: URL(fileURLWithPath: "/movie"), subtitleTracks: original)
        engine.isSessionReloading = true
        engine.subtitleTracks = [original[0]]
        XCTAssertFalse(sut.restoreStreamSnapshot(saved))
        XCTAssertNil(engine.lastSelectedSubtitleID)
        XCTAssertNil(sut.selectedSecondarySubtitleTrackID)
        engine.isSessionReloading = false
        XCTAssertFalse(sut.restoreStreamSnapshot(saved))
        XCTAssertNil(sut.selectedSubtitleTrackID)
        XCTAssertNil(sut.selectedSecondarySubtitleTrackID)
        engine.subtitleTracks = original
        XCTAssertTrue(sut.restoreStreamSnapshot(saved))
        XCTAssertEqual(engine.lastSelectedSubtitleID, 5)
        XCTAssertEqual(sut.selectedSecondarySubtitleTrackID, 6)
        let off = PlaybackTrackSnapshot()
        XCTAssertTrue(sut.restoreStreamSnapshot(off))
        XCTAssertNil(sut.selectedSubtitleTrackID)
        XCTAssertNil(sut.selectedSecondarySubtitleTrackID)
    }

    func testPrimaryAndSecondaryFollowSiloTracksBetweenHLSAndOriginalFile() throws {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen, capabilities: [.dualSubtitleDecode])
        func load(_ session: Int, embedded: Bool) {
            let tracks = [0, 1, 2].map { index in
                var track = textSidecar(session * 10 + index)
                track.sourceTitle = "English"
                track.providerSubtitleID = "sub\(index)"
                track.isExternal = !embedded
                track.originalSubtitleStreamIndex = embedded ? index + 4 : nil
                return track
            }
            engine.subtitleTracks = embedded ? [4, 5, 6].map { embeddedText($0) } : []
            host.request = PlaybackRequest(item: .init(id: "movie", title: "Movie", kind: .movie),
                                           streamURL: URL(fileURLWithPath: "/fixture/movie"),
                                           playSessionID: String(session), subtitleTracks: tracks)
            sut.loadTrackOptions()
        }
        load(1, embedded: false)
        let options = host.controls.subtitleOptions.compactMap { sut.subtitleTrack(id: $0.id) }
        sut.selectSubtitleOption(id: try XCTUnwrap(options.first { $0.providerSubtitleID == "sub2" }).id)
        sut.selectSecondarySubtitleOption(id: try XCTUnwrap(options.first { $0.providerSubtitleID == "sub1" }).id)
        let sidecars = sut.streamSnapshot()
        load(2, embedded: true)
        XCTAssertTrue(sut.restoreStreamSnapshot(sidecars))
        XCTAssertEqual(sut.selectedSubtitleTrackID, 6)
        XCTAssertEqual(sut.selectedSecondarySubtitleTrackID, 5)
        let original = sut.streamSnapshot()
        load(3, embedded: false)
        XCTAssertTrue(sut.restoreStreamSnapshot(original))
        XCTAssertEqual(sut.streamSnapshot().primary?.providerSubtitleID, "sub2")
        XCTAssertEqual(sut.streamSnapshot().secondary?.providerSubtitleID, "sub1")
    }

    func testDiscSidecarsFollowTheSelectedPlaylist() async throws {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen)
        let tracks = ["00001", "00002"].enumerated().map { index, clip in
            var track = textSidecar(index, language: index == 0 ? "el" : "en")
            track.isExternal = true
            track.discClipID = clip
            return track
        }
        host.request = PlaybackRequest(item: .init(id: "disc", title: "Disc", kind: .movie),
                                       streamURL: URL(fileURLWithPath: "/BDMV/index.bdmv"), subtitleTracks: tracks)
        sut.loadTrackOptions()
        XCTAssertFalse(host.controls.subtitleOptions.contains { $0.id >= 900_000 })
        engine.subtitleClipRanges = ["00001": [8..<16]]
        sut.loadTrackOptions()
        XCTAssertTrue(sut.availableProviderSubtitles.hasSuitableSubtitle(forLanguage: "el"))
        let first = try XCTUnwrap(host.controls.subtitleOptions.first { $0.id >= 900_000 })
        XCTAssertEqual(sut.subtitleTrack(id: first.id)?.discClipID, "00001")
        XCTAssertEqual(host.controls.secondarySubtitleOptions.filter { $0.id >= 900_000 }.count, 1)
        sut.selectSubtitleOption(id: first.id)
        await waitUntil { host.liveSubtitles.rendersPrimary }
        host.liveSubtitles.tick(5)
        XCTAssertTrue(host.liveSubtitles.primary.isEmpty)
        host.liveSubtitles.tick(13)
        XCTAssertEqual(host.liveSubtitles.primary.first?.text, "Downloaded dialogue.")
        host.liveSubtitles.tick(16)
        XCTAssertTrue(host.liveSubtitles.primary.isEmpty)
        engine.subtitleClipRanges = ["00002": [0..<8]]
        sut.loadTrackOptions()
        XCTAssertFalse(sut.availableProviderSubtitles.hasSuitableSubtitle(forLanguage: "el"))
        XCTAssertNil(sut.subtitleTrack(id: first.id))
        XCTAssertFalse(host.liveSubtitles.rendersPrimary)
        XCTAssertEqual(host.controls.subtitleOptions.compactMap { sut.subtitleTrack(id: $0.id)?.discClipID }, ["00002"])
    }

    func testServerSidecarRemainsAvailableOnReplayWithoutCollidingWithPGS() async throws {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen, capabilities: [.dualSubtitleDecode])
        var sidecar = textSidecar(5)
        sidecar.codec = "srt"
        sidecar.isExternal = true
        host.request = PlaybackRequest(
            item: MediaItem(id: "episode", title: "Episode", kind: .episode),
            streamURL: URL(string: "https://example.test/e.mkv")!,
            subtitleTracks: [sidecar]
        )
        engine.subtitleTracks = [imageSub(5)]
        sut.loadTrackOptions()
        let added = try XCTUnwrap(host.controls.subtitleOptions.first { $0.id >= 900_000 })
        sut.loadTrackOptions()
        XCTAssertEqual(host.controls.subtitleOptions.filter { $0.id >= 900_000 }.count, 1)
        XCTAssertEqual(sut.hotLoadSubtitleTrack(sidecar, preferredLanguage: "en", forced: false), added.id)

        sut.selectSubtitleOption(id: 5)
        XCTAssertNotNil(host.controls.secondarySubtitleImagePrimaryFormat)
        sut.selectSubtitleOption(id: added.id)
        XCTAssertNil(host.controls.secondarySubtitleImagePrimaryFormat)
        XCTAssertTrue(engine.lastSubtitleSelectionCleared)
        await waitUntil { host.liveSubtitles.rendersPrimary }
        engine.currentTime = 5
        engine.subtitlePresentationTime = 4_205
        host.liveSubtitles.tick(engine: engine)
        XCTAssertEqual(host.liveSubtitles.primary.first?.text, "Downloaded dialogue.")
        var moved = host.style
        moved.verticalPosition = 0.5
        host.trackApplySubtitleStyle(moved)
        XCTAssertEqual(host.liveSubtitles.style.verticalPosition, 0.5)

        let (replayed, replayHost, replayEngine) = makeSUT(engineKind: .plozzigen)
        replayHost.request = host.request
        replayHost.remembered = .language("en")
        replayEngine.subtitleTracks = [imageSub(5, language: "ja")]
        replayed.applyInitialSubtitleSelectionIfReady(for: try XCTUnwrap(replayHost.request))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(replayed.selectedSubtitleTrackID), 900_000)
        XCTAssertTrue(replayEngine.lastSubtitleSelectionCleared)
    }

    func testEarlyServerSidecarDoesNotConsumeInitialSelectionBeforeDemuxCompletes() throws {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen)
        var sidecar = textSidecar(5)
        sidecar.isExternal = true
        host.request = PlaybackRequest(
            item: MediaItem(id: "episode", title: "Episode", kind: .episode),
            streamURL: URL(string: "https://example.test/e.mkv")!,
            subtitleTracks: [sidecar]
        )
        host.remembered = .language("en")
        engine.status = .loading
        sut.applyInitialSubtitleSelectionIfReady(for: try XCTUnwrap(host.request))
        XCTAssertNil(sut.selectedSubtitleTrackID)
        XCTAssertTrue(engine.subtitleSelections.isEmpty)
        engine.status = .ready
        sut.applyInitialSubtitleSelectionIfReady(for: try XCTUnwrap(host.request))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(sut.selectedSubtitleTrackID), 900_000)
    }

    func testDownloadedSecondaryUsesSidecarEvenWhenEngineSupportsDualDecode() async throws {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen, capabilities: [.dualSubtitleDecode])
        engine.subtitleTracks = [embeddedText(1)]
        sut.selectSubtitleOption(id: 1)
        let sidecarID = sut.hotLoadSubtitleTrack(textSidecar(2), preferredLanguage: "en", forced: false)
        XCTAssertTrue(host.controls.secondarySubtitleOptions.contains { $0.id == sidecarID })
        sut.selectSecondarySubtitleOption(id: sidecarID)
        XCTAssertTrue(engine.secondarySelections.last.map { $0 == nil } ?? false)
        await waitUntil { host.controls.secondarySubtitleStatus == .loaded(cueCount: 1) }
        engine.currentTime = 5
        engine.subtitlePresentationTime = 4_205
        host.liveSubtitles.tick(engine: engine)
        XCTAssertEqual(host.liveSubtitles.secondary.first?.text, "Downloaded dialogue.")
    }

    // MARK: - Dual (secondary) subtitle

    func testProviderVersionTagsReachPrimaryAndEngineDecodedSecondaryMenus() {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen, capabilities: [.dualSubtitleDecode])
        engine.subtitleTracks = [10, 11].map {
            MediaTrack(id: $0, kind: .subtitle, displayTitle: "French", language: "fr",
                       codec: "subrip", isForced: true)
        }
        host.request = PlaybackRequest(
            item: MediaItem(id: "movie", title: "Movie", kind: .movie),
            streamURL: URL(string: "https://fixture.test/movie.mkv")!,
            subtitleTracks: ["VFF", "VFQ"].enumerated().map {
                MediaTrack(id: $0.offset + 10, kind: .subtitle, displayTitle: "French (\($0.element))",
                           language: "fr", codec: "subrip", isForced: true)
            }
        )
        sut.loadTrackOptions()
        for options in [host.controls.subtitleOptions, host.controls.secondarySubtitleOptions] {
            XCTAssertEqual(options.map(\.id), [-1, 10, 11])
            XCTAssertEqual(options.dropFirst().map(\.nativeTitle), ["French (VFF, Forced)", "French (VFQ, Forced)"])
            XCTAssertEqual(options.filter(\.isSelected).map(\.id), [-1])
        }
        sut.selectSubtitleOption(id: 10)
        sut.selectSecondarySubtitleOption(id: 11)
        sut.loadTrackOptions()
        XCTAssertEqual(engine.lastSelectedSubtitleID, 10)
        XCTAssertEqual(engine.secondarySelections.last.flatMap { $0 }?.id, 11)
        XCTAssertEqual(host.controls.subtitleOptions.filter(\.isSelected).map(\.nativeTitle), ["French (VFF, Forced)"])
        XCTAssertEqual(host.controls.secondarySubtitleOptions.map(\.id), [-1, 11])
        XCTAssertEqual(host.controls.secondarySubtitleOptions.filter(\.isSelected).map(\.nativeTitle), ["French (VFQ, Forced)"])
        XCTAssertEqual(engine.subtitleTracks.map(\.displayTitle), ["French", "French"])
    }

    func testSessionReloadPreservesSecondaryUntilReplacementTracksAreReady() {
        let (sut, host, engine) = makeSUT(engineKind: .plozzigen, capabilities: [.dualSubtitleDecode])
        let primary = embeddedText(7)
        let secondary = embeddedText(8, language: "ja")
        engine.subtitleTracks = [primary, secondary]
        sut.selectSubtitleOption(id: primary.id)
        sut.selectSecondarySubtitleOption(id: secondary.id)
        let style = host.style
        let secondarySelections = engine.secondarySelections.count
        let options = host.controls.secondarySubtitleOptions

        engine.isSessionReloading = true
        engine.subtitleTracks = []
        sut.loadTrackOptions()
        XCTAssertEqual(sut.selectedSecondarySubtitleTrackID, secondary.id)
        XCTAssertEqual(host.style, style)
        XCTAssertEqual(engine.secondarySelections.count, secondarySelections)
        XCTAssertEqual(host.controls.secondarySubtitleOptions, options)

        engine.subtitleTracks = [primary, secondary]
        engine.isSessionReloading = false
        sut.loadTrackOptions()
        XCTAssertEqual(sut.selectedSecondarySubtitleTrackID, secondary.id)
        XCTAssertEqual(host.style, style)
        XCTAssertEqual(host.controls.secondarySubtitleOptions.filter(\.isSelected).map(\.id), [secondary.id])

        engine.subtitleTracks = [primary]
        sut.loadTrackOptions()
        XCTAssertNil(sut.selectedSecondarySubtitleTrackID)
        XCTAssertNil(host.style.secondary)
    }

    func testSelectSecondaryEnablesStylingAndLoadingStatus() {
        let (sut, host, engine) = makeSUT(engineKind: .native)   // non-dual engine → sidecar overlay
        let secondary = textSidecar(8, language: "ja")
        host.request = PlaybackRequest(
            item: MediaItem(id: "m1", title: "Movie", kind: .movie),
            streamURL: URL(string: "https://example.test/m.m3u8")!,
            subtitleTracks: [secondary]
        )
        engine.subtitleTracks = [secondary]
        sut.selectSecondarySubtitleOption(id: 8)
        XCTAssertEqual(sut.selectedSecondarySubtitleTrackID, 8)
        XCTAssertNotNil(host.style.secondary, "picking a second line seeds the secondary style")
        XCTAssertEqual(host.controls.secondarySubtitleStatus, .loading)
    }

    func testTurnSecondaryOffClearsSelectionStyleAndStatus() {
        let (sut, host, engine) = makeSUT(engineKind: .native)
        let secondary = textSidecar(9, language: "ja")
        host.request = PlaybackRequest(
            item: MediaItem(id: "m1", title: "Movie", kind: .movie),
            streamURL: URL(string: "https://example.test/m.m3u8")!,
            subtitleTracks: [secondary]
        )
        engine.subtitleTracks = [secondary]
        sut.selectSecondarySubtitleOption(id: 9)
        sut.selectSecondarySubtitleOption(id: PlayerTrackOption.offID)
        XCTAssertNil(sut.selectedSecondarySubtitleTrackID)
        XCTAssertNil(host.style.secondary, "turning the second line off clears its styling")
        XCTAssertEqual(host.controls.secondarySubtitleStatus, .idle)
    }

    // MARK: helpers

    private func waitUntil(
        timeout: TimeInterval = 2,
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}

// MARK: - Spies

@MainActor
private final class SpyTrackHost: SubtitleTrackControllerHost, SubtitleOverlayLoaderHost {
    private let engine: SpyTrackEngine
    weak var controller: SubtitleTrackController?

    var engineKind: PlaybackEngineKind
    var request: PlaybackRequest?
    var behavior = SubtitleBehavior.default
    let controls = PlayerControlsModel()
    let liveSubtitles = LiveSubtitleModel()
    lazy var overlay = SubtitleOverlayLoader(host: self, fetch: { _ in
        Data("1\n00:00:00,000 --> 00:01:00,000\nDownloaded dialogue.\n".utf8)
    })
    var style = SubtitleStyle.default
    var plozzigenAvailable = true
    var remembered: RememberedSubtitleSelection?
    var rule = SubtitlePolicy.Rule()

    private(set) var recordedAudioLanguage: [String?] = []
    private(set) var recordedAudioItems: [MediaItem?] = []
    var audioSelectionHandler: ((MediaTrack) -> Bool)?
    private(set) var recordedSubtitle: [RememberedSubtitleSelection?] = []
    private(set) var refreshDelayCalls = 0
    private(set) var swapCalls = 0

    var isPrimarySubtitleOffProxy: Bool { controller?.selectedSubtitleTrackID == nil }

    init(engine: SpyTrackEngine, engineKind: PlaybackEngineKind) {
        self.engine = engine
        self.engineKind = engineKind
    }

    var trackEngine: any VideoEngine { engine }
    var trackEngineKind: PlaybackEngineKind { engineKind }
    var trackRequest: PlaybackRequest? { request }
    var trackBehavior: SubtitleBehavior { behavior }
    var trackControls: PlayerControlsModel { controls }
    var trackLiveSubtitles: LiveSubtitleModel { liveSubtitles }
    var trackSubtitleOverlay: SubtitleOverlayLoader { overlay }
    var trackStyle: SubtitleStyle { style }
    var trackPlozzigenAvailable: Bool { plozzigenAvailable }
    var trackAppLocale: Locale = Locale(identifier: "en_US")
    var trackAuthenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)? { nil }

    func trackApplySubtitleStyle(_ style: SubtitleStyle) {
        self.style = style
        liveSubtitles.style = style
        controls.subtitleStyle = style
    }
    func trackRememberedSubtitle(for item: MediaItem) -> RememberedSubtitleSelection? { remembered }
    func trackEffectiveSubtitleRule(for item: MediaItem) -> SubtitlePolicy.Rule { rule }
    func trackRecordAudioSelection(_ track: MediaTrack, request: PlaybackRequest?) {
        recordedAudioLanguage.append(track.language)
        recordedAudioItems.append(request?.item)
    }
    func trackSelectAudioTrack(_ track: MediaTrack) -> Bool {
        if let audioSelectionHandler { return audioSelectionHandler(track) }
        engine.selectAudioTrack(track)
        return true
    }
    func trackRecordSubtitleSelection(_ selection: RememberedSubtitleSelection?) { recordedSubtitle.append(selection) }
    func trackRefreshSubtitleDelayAvailability() { refreshDelayCalls += 1 }

    func trackPlayResolvedForImageSubtitleSwap(
        _ request: PlaybackRequest, startPosition: TimeInterval
    ) async {
        swapCalls += 1
        engineKind = .plozzigen   // mimic the real handoff so a follow-up applies against Plozzigen
    }
    var primarySubtitleSelectionID: Int? { controller?.selectedSubtitleTrackID }
    var secondarySubtitleSelectionID: Int? { controller?.selectedSecondarySubtitleTrackID }
    func overlayResolveDeliveryURL(_ track: MediaTrack) async throws -> URL? { track.deliverySource?.immediateURL }
    func overlayApplyPrimaryCues(_ stream: SubtitleCueStream?) { liveSubtitles.loadPrimary(stream) }
    func overlayApplySecondaryCues(_ stream: SubtitleCueStream?) { liveSubtitles.loadSecondary(stream) }
    func overlayDetectedLanguage(for id: Int) -> String? { nil }
    func overlayRecordDetectedLanguage(_ language: String, for id: Int) {}
    func overlayReloadTrackOptions() {}
    func overlaySetSecondaryStatus(_ status: SecondarySubtitleStatus) { controls.secondarySubtitleStatus = status }
    #if DEBUG
    func overlaySetPrimaryDiagnostic(route: String, cues: Int?) {}
    #endif
}

@MainActor
private final class SpyTrackEngine: VideoEngine {
    let displayName = "track-spy"
    var status: VideoEngineStatus = .ready
    var isSessionReloading = false
    var isPaused = false
    var preventsDisplaySleep = false
    var currentTime: TimeInterval = 0
    var subtitlePresentationTime: TimeInterval = 0
    var subtitleClipRanges: [String: [Range<Double>]] = [:]
    var duration: TimeInterval = 1_000
    var furthestObservedPosition: TimeInterval = 0
    var capabilities: PlayerEngineCapabilities = []
    var audioTracks: [MediaTrack] = []
    var subtitleTracks: [MediaTrack] = []
    var currentAudioTrackID: Int?
    #if canImport(UIKit)
    var discMenu: DiscMenuPlaybackState?
    #endif

    var onProgress: (@MainActor () -> Void)?
    var onFailure: (@MainActor (AppError) -> Void)?
    var onEnded: (@MainActor () -> Void)?
    var onTracksChanged: (@MainActor () -> Void)?
    var onSubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    var onSecondarySubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    var onProbedSourceFactsChanged: (@MainActor (EngineProbedSourceFacts) -> Void)?

    private(set) var audioSelections: [MediaTrack?] = []
    private(set) var subtitleSelections: [MediaTrack?] = []
    private(set) var secondarySelections: [MediaTrack?] = []

    var lastSelectedAudioID: Int? { audioSelections.last.flatMap { $0 }?.id }
    var lastSelectedSubtitleID: Int? { subtitleSelections.last.flatMap { $0 }?.id }
    var lastSubtitleSelectionCleared: Bool { !subtitleSelections.isEmpty && subtitleSelections.last! == nil }

    func load(request: PlaybackRequest, startPosition: TimeInterval) async {}
    func play() {}
    func pause() {}
    func seek(to seconds: TimeInterval) async {}
    func seek(to seconds: TimeInterval, kind: VideoSeekKind) async {}
    func stop() {}
    func setPlaybackSpeed(_ rate: Double) {}
    func setAudioDelay(_ seconds: TimeInterval) {}
    func setSubtitleDelay(_ seconds: TimeInterval) {}
    func updateSubtitleStyle(_ style: SubtitleStyle) {}
    func setDialogEnhanceEnabled(_ enabled: Bool) {}
    func setScrubRefreshBoost(_ enabled: Bool) {}

    func selectAudioTrack(_ track: MediaTrack?) { audioSelections.append(track) }
    func selectSubtitleTrack(_ track: MediaTrack?) { subtitleSelections.append(track) }
    func selectSecondarySubtitleTrack(_ track: MediaTrack?) { secondarySelections.append(track) }

    #if canImport(UIKit)
    func makeVideoOutputView() -> UIView { UIView() }
    #endif
}
#endif
