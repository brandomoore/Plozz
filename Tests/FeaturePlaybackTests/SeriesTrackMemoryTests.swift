import XCTest
import CoreModels
@testable import FeaturePlayback

/// Tests the per-series audio/subtitle memory collaborator extracted from
/// `PlayerViewModel`. These pin the dual-provider promise: a remembered choice
/// keys first on the cross-server show identity so it follows a show between Plex
/// and Jellyfin, and audio/subtitle reconcile independently.
final class SeriesTrackMemoryTests: XCTestCase {
    /// Dictionary-backed fake store — no persistence, deterministic for tests.
    private final class FakeStore: SeriesTrackPreferenceStoring, @unchecked Sendable {
        var storage: [String: SeriesTrackPreference] = [:]
        func preference(forKey key: String) -> SeriesTrackPreference? { storage[key] }
        func setMovieAudio(_ choice: RememberedMovieAudio?, forKey key: String) {
            storage[key, default: .init()].movieAudio = choice
        }
        func setAudioLanguage(_ language: String?, forKey key: String) {
            var p = storage[key] ?? SeriesTrackPreference()
            p.audioLanguage = language
            p.seriesAudio = nil
            storage[key] = p.isEmpty ? nil : p
        }
        func setSeriesAudio(_ choice: RememberedSeriesAudio?, forKey key: String) {
            var p = storage[key] ?? .init()
            p.audioLanguage = choice?.language
            p.seriesAudio = choice
            storage[key] = p.isEmpty ? nil : p
        }
        func setSubtitle(_ selection: RememberedSubtitleSelection?, forKey key: String) {
            var p = storage[key] ?? SeriesTrackPreference()
            p.subtitle = selection
            storage[key] = p.isEmpty ? nil : p
        }
        func setVideoZoom(_ zoom: VideoZoomPreference?, forKey key: String) {
            var p = storage[key] ?? SeriesTrackPreference()
            p.videoZoom = zoom
            storage[key] = p.isEmpty ? nil : p
        }
    }

    private func memory(
        _ store: FakeStore,
        rememberAudio: Bool = true,
        rememberSubtitle: Bool = true,
        accountFallbackID: String? = "acct-a"
    ) -> SeriesTrackMemory {
        SeriesTrackMemory(
            store: store, accountFallbackID: accountFallbackID,
            rememberAudio: rememberAudio, rememberSubtitle: rememberSubtitle, zoomPlatform: .tablet)
    }

    private func episode(
        id: String = "ep1",
        seriesID: String? = "series-1",
        sourceAccountID: String? = nil,
        providerIDs: [String: String] = [:]
    ) -> MediaItem {
        MediaItem(
            id: id, title: "Pilot", kind: .episode,
            seriesID: seriesID, providerIDs: providerIDs,
            sourceAccountID: sourceAccountID)
    }

    // MARK: Key derivation

    func testMovieKeysCannotShareSeriesOrOtherAccountFallbacks() {
        let m = memory(FakeStore())
        let movie = MediaItem(id: "m1", title: "Film", kind: .movie)
        XCTAssertNotNil(m.localKey(for: movie))
        XCTAssertNotEqual(m.localKey(for: movie), m.localKey(for: episode(seriesID: "m1")))
        XCTAssertNotEqual(m.localKey(for: movie), memory(FakeStore(), accountFallbackID: "acct-b").localKey(for: movie))
        XCTAssertTrue(m.crossServerKeys(for: movie).isEmpty)
    }

    func testMovieAudioTransfersAcrossProvidersWithoutEnablingSeriesOrMovieSubtitles() {
        let store = FakeStore()
        let m = memory(store, rememberAudio: false)
        let movie = MediaItem(id: "plex-film", title: "Film", kind: .movie, providerIDs: ["IMDb": "tt123"])
        let other = MediaItem(id: "jf-film", title: "Film", kind: .movie, providerIDs: ["imdb": "tt123"],
                              sourceAccountID: "other")
        m.recordAudioSelection(language: "fra", for: movie)
        m.recordSubtitleSelection(.off, for: movie)
        XCTAssertEqual(m.rememberedAudioLanguage(for: other), "fr")
        XCTAssertNil(m.rememberedSubtitle(for: movie))
        XCTAssertNil(m.rememberedAudioLanguage(for: episode(providerIDs: ["SeriesImdb": "tt123"])))
        XCTAssertNil(m.rememberedAudioLanguage(for: MediaItem(id: "different", title: "Film", kind: .movie)))
    }

    func testManualZoomFollowsSeriesWithoutAffectingOtherTitlesOrDefaults() {
        let store = FakeStore()
        let m = memory(store)
        let first = episode()
        XCTAssertNil(m.rememberedVideoZoom(for: first))
        XCTAssertTrue(store.storage.isEmpty)
        m.recordVideoZoom(.init(mode: .custom, customPercent: 117), for: first)
        XCTAssertEqual(m.rememberedVideoZoom(for: episode(id: "ep2")), .init(mode: .custom, customPercent: 117))
        XCTAssertNil(m.rememberedVideoZoom(for: episode(seriesID: "other")))
        m.recordVideoZoom(.init(mode: .fit), for: first)
        XCTAssertEqual(m.rememberedVideoZoom(for: episode(id: "ep3"))?.mode, .fit)
    }

    func testLateSeriesIdentityImportsZoomButNeverReplacesAManualChoice() {
        let store = FakeStore()
        let m = memory(store)
        let first = episode()
        let enriched = episode(providerIDs: ["SeriesTvdb": "123"])
        let otherServer = episode(seriesID: "other", providerIDs: ["SeriesTvdb": "123"])
        m.recordVideoZoom(.init(mode: .custom, customPercent: 125), for: otherServer)
        let tv = SeriesTrackMemory(store: store, accountFallbackID: "acct-a", rememberAudio: true,
                                   rememberSubtitle: true, zoomPlatform: .television)
        XCTAssertNil(tv.reconcile(item: enriched, viewerChangedAudio: false, viewerChangedSubtitle: false).importedVideoZoom)
        tv.recordVideoZoom(.init(mode: .stretch), for: enriched)
        let imported = m.reconcile(item: enriched, viewerChangedAudio: false, viewerChangedSubtitle: false)
        XCTAssertEqual(imported.importedVideoZoom, .init(mode: .custom, customPercent: 125))
        m.recordVideoZoom(.init(mode: .fit), for: first)
        let manual = m.reconcile(item: enriched, viewerChangedAudio: false, viewerChangedSubtitle: false,
                                 viewerChangedVideoZoom: true)
        XCTAssertNil(manual.importedVideoZoom)
        XCTAssertEqual(m.rememberedVideoZoom(for: otherServer)?.mode, .fit)
        XCTAssertEqual(tv.rememberedVideoZoom(for: otherServer)?.mode, .stretch)
    }

    func testExtrasAndTrailersDoNotRememberTitleChoices() {
        let store = FakeStore()
        let m = memory(store)
        for trailer in [true, false] {
            var item = MediaItem(id: "film", title: "Bonus", kind: .movie)
            item.isTrailer = trailer
            item.isExtra = !trailer
            m.recordAudioSelection(language: "fr", for: item)
            m.recordVideoZoom(.init(mode: .custom, customPercent: 150), for: item)
            XCTAssertFalse(m.supportsTitlePreferences(for: item))
        }
        XCTAssertTrue(store.storage.isEmpty)
    }

    func testEpisodeLocalKeyUsesAccountFallback() {
        let m = memory(FakeStore(), accountFallbackID: "acct-a")
        let ep = episode(seriesID: "s9", sourceAccountID: nil)
        XCTAssertEqual(m.localKey(for: ep), "acct-a:s9")
    }

    func testPreferenceKeysPutCrossServerFirst() {
        let m = memory(FakeStore())
        let ep = episode(seriesID: "s1", providerIDs: ["seriestvdb": "12345"])
        XCTAssertEqual(m.preferenceKeys(for: ep), ["show:tvdb:12345", "acct-a:s1"])
    }

    // MARK: Read/write round trips

    func testRecordAndReadAudioNormalizesLanguage() {
        let store = FakeStore()
        let m = memory(store)
        let ep = episode()
        m.recordAudioSelection(language: "eng", for: ep)
        XCTAssertEqual(m.rememberedAudioLanguage(for: ep), "en")
    }

    func testRecordSubtitleOffIsRemembered() {
        let store = FakeStore()
        let m = memory(store)
        let ep = episode()
        m.recordSubtitleSelection(.off, for: ep)
        XCTAssertEqual(m.rememberedSubtitle(for: ep), .off)
    }

    func testAudioToggleOffSuppressesReadAndWrite() {
        let store = FakeStore()
        let m = memory(store, rememberAudio: false)
        let ep = episode()
        m.recordAudioSelection(language: "en", for: ep)
        XCTAssertTrue(store.storage.isEmpty)
        XCTAssertNil(m.rememberedAudioLanguage(for: ep))
    }

    func testNilAudioLanguageNotRemembered() {
        let store = FakeStore()
        let m = memory(store)
        m.recordAudioSelection(language: nil, for: episode())
        XCTAssertTrue(store.storage.isEmpty)
    }

    func testUntaggedChoiceMatchesOnlyDistinguishableTracksAndNeverSharesEpisodeIndices() throws {
        let picked = MediaTrack(id: 1, kind: .audio, displayTitle: "Track 1", language: "und", channels: 6)
        let stereo = MediaTrack(id: 1, kind: .audio, displayTitle: "Track 1", channels: 2)
        let surround = MediaTrack(id: 9, kind: .audio, displayTitle: "Track 9", channels: 6)
        let choice = try XCTUnwrap(RememberedSeriesAudio(track: picked))
        XCTAssertEqual(choice.match(in: [stereo, surround])?.id, 9)
        XCTAssertNil(choice.match(in: [stereo]))
        var ambiguous = surround
        ambiguous.id = 1
        XCTAssertNil(choice.match(in: [ambiguous, surround]))
        XCTAssertNil(RememberedSeriesAudio(track: .init(id: 9, kind: .audio, displayTitle: "Track 9")))
    }

    func testNamedDubOutranksItsOldChannelCountButGeneratedLanguageAndFormatLabelsDoNot() throws {
        for (oldName, keepName) in [("Original dub", true), ("English", false), ("English AAC", false)] {
            let pick = MediaTrack(id: 2, kind: .audio, displayTitle: oldName, language: "en", codec: "aac", channels: 2)
            let sameName = MediaTrack(id: 7, kind: .audio, displayTitle: oldName, language: "eng", codec: "aac", channels: 6)
            let sameLayout = MediaTrack(id: 9, kind: .audio, displayTitle: "Redub", language: "en", codec: "aac", channels: 2)
            let choice = try XCTUnwrap(RememberedSeriesAudio(track: pick))
            for tracks in [[sameLayout, sameName], [sameName, sameLayout]] {
                XCTAssertEqual(choice.match(in: tracks)?.id, keepName ? sameName.id : sameLayout.id, oldName)
            }
        }
    }

    func testNamedPickRequiresItsOwnDubEvenIfAnUnnamedTrackMatchesTheFormat() throws {
        let picked = MediaTrack(id: 1, kind: .audio, displayTitle: "Original dub", language: "en", codec: "aac", channels: 2)
        let redub = MediaTrack(id: 1, kind: .audio, displayTitle: "Anniversary redub", language: "en", codec: "aac", channels: 2)
        let unnamed = MediaTrack(id: 5, kind: .audio, displayTitle: "English AAC", language: "en", codec: "aac", channels: 2)
        let choice = try XCTUnwrap(RememberedSeriesAudio(track: picked))
        for tracks in [[redub], [unnamed], [redub, unnamed], [unnamed, redub]] {
            XCTAssertNil(choice.match(in: tracks))
        }
    }

    func testPreviouslySavedFormatLabelDoesNotBecomeARequiredDubName() throws {
        let json = #"{"language":"en","mix":{"title":"english aac","commentary":false,"described":false,"channels":2,"codec":"aac"}}"#
        let choice = try JSONDecoder().decode(RememberedSeriesAudio.self, from: Data(json.utf8))
        let stereo = MediaTrack(id: 8, kind: .audio, displayTitle: "English", language: "en", codec: "aac", channels: 2)
        let surround = MediaTrack(id: 3, kind: .audio, displayTitle: "English AAC", language: "en", codec: "aac",
                                  isDefault: true, channels: 6)
        XCTAssertEqual(choice.match(in: [surround, stereo])?.id, stereo.id)
    }

    func testTiedBestMixesAreNotIdentifiedByOrderOrDefault() throws {
        let picked = MediaTrack(id: 2, kind: .audio, displayTitle: "Original dub", language: "en", channels: 2)
        var first = picked, second = picked, surround = picked
        first.id = 7
        second.isDefault = true
        surround.id = 8
        surround.channels = 6
        let choice = try XCTUnwrap(RememberedSeriesAudio(track: picked))
        for tracks in [[first, second, surround], [first, surround, second], [surround, first, second],
                       [second, first, surround], [second, surround, first], [surround, second, first]] {
            XCTAssertNil(choice.match(in: tracks))
        }
        var otherSurround = surround
        otherSurround.id = 9
        XCTAssertEqual(choice.match(in: [otherSurround, surround, first])?.id, first.id)
    }

    func testSeriesRoleSurvivesReorderingAndNeverCrossesLanguageOrProfileToggle() throws {
        let store = FakeStore()
        let memory = memory(store)
        let original = episode()
        let request = PlaybackRequest(item: original, streamURL: URL(fileURLWithPath: "/episode"))
        var track = MediaTrack(id: 1, kind: .audio, displayTitle: "English", language: "eng", channels: 2)
        let regular = track
        track.isVisualImpaired = true
        memory.recordAudioSelection(track, for: request, providerTrack: nil, decoderLocal: false)
        let enriched = episode(providerIDs: ["SeriesTvdb": "123"])
        _ = memory.reconcile(item: enriched, viewerChangedAudio: true, viewerChangedSubtitle: false)
        let next = episode(id: "ep2", seriesID: "different-server-id", providerIDs: ["SeriesTvdb": "123"])
        let choice = try XCTUnwrap(memory.rememberedSeriesAudio(for: next))
        track.id = 5
        track.language = "en"
        var otherLanguage = track
        otherLanguage.language = "de"
        XCTAssertEqual(choice.match(in: [regular, otherLanguage, track])?.id, 5)
        XCTAssertNil(choice.match(in: [regular, otherLanguage]))
        XCTAssertNil(self.memory(store, rememberAudio: false).rememberedSeriesAudio(for: next))
        XCTAssertNil(memory.rememberedSeriesAudio(for: episode(seriesID: "different-series")))
    }

    func testRecordFansOutToAllKeys() {
        let store = FakeStore()
        let m = memory(store)
        let ep = episode(seriesID: "s1", providerIDs: ["seriestvdb": "12345"])
        m.recordAudioSelection(language: "en", for: ep)
        XCTAssertEqual(store.storage["show:tvdb:12345"]?.audioLanguage, "en")
        XCTAssertEqual(store.storage["acct-a:s1"]?.audioLanguage, "en")
    }

    // MARK: Cross-server reconciliation

    func testReconcileImportsCrossServerAudioWhenNotChanged() {
        let store = FakeStore()
        // Cross-server key already holds a choice made on another server.
        store.storage["show:tvdb:12345"] = SeriesTrackPreference(audioLanguage: "ja")
        let m = memory(store)
        let ep = episode(seriesID: "s1", providerIDs: ["seriestvdb": "12345"])

        let outcome = m.reconcile(item: ep, viewerChangedAudio: false, viewerChangedSubtitle: false)

        XCTAssertEqual(outcome.importedAudio?.language, "ja")
        // Backfilled onto the per-server key so later same-server episodes resolve it.
        XCTAssertEqual(store.storage["acct-a:s1"]?.audioLanguage, "ja")
    }

    func testReconcileMirrorsViewerAudioChangeOntoAllKeys() {
        let store = FakeStore()
        // A switch made before enrich resolved wrote only the per-server key.
        store.storage["acct-a:s1"] = SeriesTrackPreference(audioLanguage: "fr")
        let m = memory(store)
        let ep = episode(seriesID: "s1", providerIDs: ["seriestvdb": "12345"])

        let outcome = m.reconcile(item: ep, viewerChangedAudio: true, viewerChangedSubtitle: false)

        XCTAssertNil(outcome.importedAudio)
        XCTAssertEqual(store.storage["show:tvdb:12345"]?.audioLanguage, "fr")
    }

    func testReconcileSignalsSubtitleReapplyOnImport() {
        let store = FakeStore()
        store.storage["show:tvdb:12345"] = SeriesTrackPreference(subtitle: .language("en"))
        let m = memory(store)
        let ep = episode(seriesID: "s1", providerIDs: ["seriestvdb": "12345"])

        let outcome = m.reconcile(item: ep, viewerChangedAudio: false, viewerChangedSubtitle: false)

        XCTAssertTrue(outcome.shouldReapplyInitialSubtitle)
        XCTAssertEqual(store.storage["acct-a:s1"]?.subtitle, .language("en"))
    }

    func testReconcileNoCrossKeysIsNoOp() {
        let store = FakeStore()
        store.storage["acct-a:s1"] = SeriesTrackPreference(audioLanguage: "en")
        let m = memory(store)
        let ep = episode(seriesID: "s1") // no external ids -> no cross-server keys

        let outcome = m.reconcile(item: ep, viewerChangedAudio: false, viewerChangedSubtitle: false)

        XCTAssertEqual(outcome, SeriesTrackMemory.ReconcileOutcome())
    }
}
