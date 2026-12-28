import AVFoundation
import CoreModels
import EnginePlozzigen
@testable import FeaturePlayback
import XCTest

@MainActor
final class NativeAudioSelectionHostedTests: XCTestCase {
    // The eight-second synthetic MP4 has black video and two silent English AAC tracks.
    func testProviderSoundtrackChoiceAndDiagnosticsFollowConfirmedNativeOption() async throws {
        let server = try SubtitleFixtureServer(directory: fixtureDirectory())
        let port = try await server.start()
        defer { server.stop() }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/soundtracks.mp4"))
        let main = MediaTrack(id: 91, kind: .audio, displayTitle: "English stereo", sourceTitle: "Main Mix",
                              language: "en", codec: "aac")
        let commentary = MediaTrack(id: 37, kind: .audio, displayTitle: "English commentary", sourceTitle: "Director Commentary",
                                    language: "en", codec: "aac")
        var request = PlaybackRequest(item: .init(id: "audio", title: "Audio fixture", kind: .movie),
                                      streamURL: url, audioTracks: [commentary, main])
        request.preferredAudioLanguages = ["en"]
        let engine = NativeVideoEngine(startsMuted: true)
        let sampler = PlaybackDiagnosticsSampler()
        defer { sampler.stop(); engine.stop() }
        await engine.load(request: request, startPosition: 0)
        // Even a pick made before asynchronous discovery must win over the preference.
        engine.selectAudioTrack(commentary)
        let item = try XCTUnwrap(engine.underlyingPlayer?.currentItem)
        let audible = try await item.asset.loadMediaSelectionGroup(for: .audible)
        let group = try XCTUnwrap(audible)
        XCTAssertEqual(group.options.count, 2)
        guard group.options.count == 2 else { return }
        try await wait { item.status == .readyToPlay && engine.currentAudioTrackID == commentary.id }
        engine.pause()
        sampler.start(player: engine.underlyingPlayer, mode: .directPlay,
                      metadata: .init(audio: .init(codec: "truehd", profile: "Atmos", channels: 8,
                                                   channelLayout: "7.1", sampleRate: 96_000, bitrate: 4_000_000)),
                      probedFacts: { engine.probedSourceFacts }, includesSystemMetrics: false)
        func check(_ track: MediaTrack, index: Int, channels: Int, sampleRate: Int) async throws {
            try await wait {
                engine.currentAudioTrackID == track.id && engine.probedSourceFacts?.activeAudioTrack?.sampleRate == sampleRate
            }
            let reading = await NativeMediaSelectionReader.shared.read(item: item, group: group)
            XCTAssertEqual(reading?.option, group.options[index])
            XCTAssertTrue(engine.underlyingPlayer?.currentItem === item)
            sampler.sampleTick()
            XCTAssertEqual(sampler.latest?.audioCodec, "AAC")
            XCTAssertEqual(sampler.latest?.audioChannels, channels)
            XCTAssertEqual(sampler.latest?.audioSampleRate, sampleRate)
            XCTAssertNil(sampler.latest?.audioProfile)
            XCTAssertNotEqual(sampler.latest?.audioChannelLayout, "7.1")
            XCTAssertEqual(sampler.latest?.audioChannelLayout, engine.probedSourceFacts?.activeAudioTrack?.channelLayout)
            XCTAssertNotEqual(sampler.latest?.audioBitrate, 4_000_000)
        }
        try await check(commentary, index: 1, channels: 1, sampleRate: 44_100)
        // An external native selection must refresh the same item, even while paused.
        item.select(group.options[0], in: group)
        try await check(main, index: 0, channels: 2, sampleRate: 48_000)
        engine.selectAudioTrack(commentary)
        try await check(commentary, index: 1, channels: 1, sampleRate: 44_100)
        engine.stop()
        XCTAssertNil(engine.probedSourceFacts)
        XCTAssertNil(engine.currentAudioTrackID)
    }

    func testSavedSameLanguageMixSelectsTheActualNativeOptionAtLoad() async throws {
        let url = try fixtureDirectory().appendingPathComponent("soundtracks.mp4")
        let main = MediaTrack(id: 91, kind: .audio, displayTitle: "Main Mix", sourceTitle: "Main Mix", language: "en")
        let other = MediaTrack(id: 37, kind: .audio, displayTitle: "Director Commentary",
                               sourceTitle: "Director Commentary", language: "en")
        var request = PlaybackRequest(item: .init(id: "audio", title: "Audio fixture", kind: .movie),
                                      streamURL: url, audioTracks: [other, main])
        request.audioSourceID = "file"
        request.preferredAudioLanguages = ["en"]
        request.rememberedMovieAudio = RememberedMovieAudio(track: other, copyID: request.audioSourceID)
        let engine = NativeVideoEngine(startsMuted: true)
        defer { engine.stop() }
        await engine.load(request: request, startPosition: 0)
        try await wait { engine.currentAudioTrackID == other.id }
        let item = try XCTUnwrap(engine.underlyingPlayer?.currentItem)
        let audible = try await item.asset.loadMediaSelectionGroup(for: .audible)
        let group = try XCTUnwrap(audible)
        let reading = await NativeMediaSelectionReader.shared.read(item: item, group: group)
        XCTAssertEqual(group.options.count, 2)
        XCTAssertEqual(reading?.option, group.options.last)
    }

    func testRememberedEpisodeCommentarySelectsNativeOptionAfterProviderIDsSwap() async throws {
        let url = try fixtureDirectory().appendingPathComponent("soundtracks.mp4")
        var main = MediaTrack(id: 37, kind: .audio, displayTitle: "Main Mix", sourceTitle: "Main Mix", language: "en")
        var commentary = MediaTrack(id: 91, kind: .audio, displayTitle: "Director Commentary",
                                    sourceTitle: "Director Commentary", language: "en")
        let first = NativeVideoEngine(startsMuted: true)
        defer { first.stop() }
        await first.load(request: .init(item: .init(id: "e1", title: "First", kind: .episode, seriesID: "show"),
                                        streamURL: url, audioTracks: [main, commentary]), startPosition: 0)
        try await wait { first.currentAudioTrackID == main.id }
        first.selectAudioTrack(commentary)
        try await wait { first.currentAudioTrackID == commentary.id }
        let selected = try XCTUnwrap(first.audioTracks.first { $0.id == first.currentAudioTrackID })
        let choice = try XCTUnwrap(RememberedSeriesAudio(track: selected))
        first.stop()

        swap(&main.id, &commentary.id)
        var request = PlaybackRequest(item: .init(id: "e2", title: "Next", kind: .episode, seriesID: "show"),
                                      streamURL: url, audioTracks: [commentary, main])
        request.rememberedSeriesAudio = choice
        let next = NativeVideoEngine(startsMuted: true)
        defer { next.stop() }
        await next.load(request: request, startPosition: 0)
        try await wait { next.currentAudioTrackID == commentary.id }
        let item = try XCTUnwrap(next.underlyingPlayer?.currentItem)
        let audible = try await item.asset.loadMediaSelectionGroup(for: .audible)
        let group = try XCTUnwrap(audible)
        let reading = await NativeMediaSelectionReader.shared.read(item: item, group: group)
        XCTAssertEqual(group.options.count, 2)
        XCTAssertEqual(reading?.option, group.options.last)
        XCTAssertNotEqual(next.currentAudioTrackID, selected.id)
    }

    func testRememberedSeriesMixOpensTheMatchingDemuxedStream() async throws {
        let url = try fixtureDirectory().appendingPathComponent("soundtracks.mp4")
        let main = MediaTrack(id: 1, kind: .audio, displayTitle: "Main Mix", language: "en", channels: 2)
        let commentary = MediaTrack(id: 2, kind: .audio, displayTitle: "Director Commentary", language: "en", channels: 1)
        var old = commentary
        old.id = main.id
        var request = PlaybackRequest(item: .init(id: "e2", title: "Next", kind: .episode, seriesID: "show"),
                                      streamURL: url, audioTracks: [commentary, main])
        request.rememberedSeriesAudio = try XCTUnwrap(RememberedSeriesAudio(track: old))
        request.preferredAudioLanguages = ["en"]
        request.preferredAudioTrackID = request.preferredAudioTrack(in: request.decoderIndexedAudioTracks)?.id
        let engine = try PlozzigenVideoEngine()
        engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true))
        defer { engine.stop() }
        await engine.load(request: request, startPosition: 0)
        try await wait { engine.isPlaybackPositionReady && engine.currentAudioTrackID == commentary.id }
        let active = try XCTUnwrap(engine.audioTracks.first { $0.id == engine.currentAudioTrackID })
        XCTAssertEqual(active.channels, 1)
        XCTAssertNotEqual(active.id, old.id)
    }

    func testMissingNamedCommentaryLeavesTheActualNativeDefaultSelected() async throws {
        let url = try fixtureDirectory().appendingPathComponent("soundtracks.mp4")
        let main = MediaTrack(id: 91, kind: .audio, displayTitle: "Main Mix", sourceTitle: "Main Mix", language: "en")
        let director = MediaTrack(id: 37, kind: .audio, displayTitle: "Director Commentary",
                                  sourceTitle: "Director Commentary", language: "en")
        let missing = MediaTrack(id: director.id, kind: .audio, displayTitle: "Cast Commentary", language: "en", channels: 1)
        var request = PlaybackRequest(item: .init(id: "e2", title: "Next", kind: .episode, seriesID: "show"),
                                      streamURL: url, audioTracks: [director, main])
        request.rememberedSeriesAudio = try XCTUnwrap(RememberedSeriesAudio(track: missing))
        let engine = NativeVideoEngine(startsMuted: true)
        defer { engine.stop() }
        await engine.load(request: request, startPosition: 0)
        try await wait { engine.currentAudioTrackID != nil && engine.probedSourceFacts?.activeAudioTrack?.channels != nil }
        let item = try XCTUnwrap(engine.underlyingPlayer?.currentItem)
        let audible = try await item.asset.loadMediaSelectionGroup(for: .audible)
        let group = try XCTUnwrap(audible)
        let reading = await NativeMediaSelectionReader.shared.read(item: item, group: group)
        XCTAssertEqual(engine.currentAudioTrackID, main.id)
        XCTAssertEqual(try XCTUnwrap(reading?.option), group.options.first)
        XCTAssertEqual(engine.probedSourceFacts?.activeAudioTrack?.channels, 2)
    }

    func testAmbiguousProviderRowsDoNotGuessByOrderOrDeselectCurrentOption() async throws {
        let url = try fixtureDirectory().appendingPathComponent("soundtracks.mp4")
        let indistinguishable = [1, 0].map {
            MediaTrack(id: $0, kind: .audio, displayTitle: "English", language: "eng", codec: "aac")
        }
        let engine = NativeVideoEngine(startsMuted: true)
        defer { engine.stop() }
        await engine.load(request: .init(item: .init(id: "audio", title: "Audio fixture", kind: .movie),
                                         streamURL: url, audioTracks: indistinguishable), startPosition: 0)
        try await wait { engine.currentAudioTrackID != nil }
        let commentary = try XCTUnwrap(engine.audioTracks.first { $0.sourceTitle == "Director Commentary" })
        XCTAssertTrue(Set(engine.audioTracks.map(\.id)).isDisjoint(with: indistinguishable.map(\.id)))
        engine.selectAudioTrack(commentary)
        try await wait { engine.currentAudioTrackID == commentary.id }
        let item = try XCTUnwrap(engine.underlyingPlayer?.currentItem)
        let audible = try await item.asset.loadMediaSelectionGroup(for: .audible)
        let group = try XCTUnwrap(audible)
        engine.selectAudioTrack(indistinguishable[0])
        let reading = await NativeMediaSelectionReader.shared.read(item: item, group: group)
        XCTAssertEqual(reading?.option, group.options.last)
    }

    private func fixtureDirectory() throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Fixtures", withExtension: nil))
            .appendingPathComponent("native-audio")
    }

    private func wait(file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "Native audio selection did not settle", file: file, line: line)
    }
}
