import XCTest
@testable import CoreModels

final class AudioLanguagePolicyTests: XCTestCase {

    // MARK: Remembered wins over everything

    func testRememberedLanguageTakesPrecedence() {
        let result = AudioLanguagePolicy.preferredAudioLanguages(
            remembered: "en",
            preference: .original,
            originalLanguage: "ja",
            deviceLanguage: "de"
        )
        XCTAssertEqual(result, ["en"], "A remembered per-series language overrides the policy preference and device.")
    }

    func testRememberedWhitespaceIsIgnored() {
        let result = AudioLanguagePolicy.preferredAudioLanguages(
            remembered: "   ",
            preference: .device,
            originalLanguage: nil,
            deviceLanguage: "fr"
        )
        XCTAssertEqual(result, ["fr"], "A blank remembered value is treated as no memory and falls through.")
    }

    // MARK: Original preference

    func testOriginalWithKnownOriginalLanguage() {
        let result = AudioLanguagePolicy.preferredAudioLanguages(
            remembered: nil,
            preference: .original,
            originalLanguage: "ja",
            deviceLanguage: "en"
        )
        XCTAssertEqual(result, ["ja"], "Anime (original ja) with .original requests Japanese, not the device language.")
    }

    func testOriginalWithUnknownOriginalDefersToContainer() {
        let result = AudioLanguagePolicy.preferredAudioLanguages(
            remembered: nil,
            preference: .original,
            originalLanguage: nil,
            deviceLanguage: "en"
        )
        XCTAssertEqual(result, [], "Unknown original language expresses no preference so the container default (≈ original) wins.")
    }

    func testOriginalIgnoresBlankOriginal() {
        let result = AudioLanguagePolicy.preferredAudioLanguages(
            remembered: nil,
            preference: .original,
            originalLanguage: "  ",
            deviceLanguage: "en"
        )
        XCTAssertEqual(result, [], "A blank original language is treated as unknown.")
    }

    // MARK: Device preference

    func testDeviceLanguageUsedForDevicePreference() {
        let result = AudioLanguagePolicy.preferredAudioLanguages(
            remembered: nil,
            preference: .device,
            originalLanguage: "ja",
            deviceLanguage: "en"
        )
        XCTAssertEqual(result, ["en"], "With .device the device language drives dub selection.")
    }

    func testEmptyWhenDevicePreferenceAndNoDeviceLanguage() {
        let result = AudioLanguagePolicy.preferredAudioLanguages(
            remembered: nil,
            preference: .device,
            originalLanguage: "ja",
            deviceLanguage: nil
        )
        XCTAssertEqual(result, [], "No device language → no preference (container default).")
    }

    func testEmptyWhenDeviceLanguageBlank() {
        let result = AudioLanguagePolicy.preferredAudioLanguages(
            remembered: nil,
            preference: .device,
            originalLanguage: nil,
            deviceLanguage: ""
        )
        XCTAssertEqual(result, [], "A blank device language yields no preference.")
    }

    // MARK: Explicit language preference

    func testExplicitLanguageWins() {
        let result = AudioLanguagePolicy.preferredAudioLanguages(
            remembered: nil,
            preference: .language("es"),
            originalLanguage: "ja",
            deviceLanguage: "en"
        )
        XCTAssertEqual(result, ["es"], "An explicit language preference requests that language regardless of original/device.")
    }

    func testExplicitBlankLanguageExpressesNoPreference() {
        let result = AudioLanguagePolicy.preferredAudioLanguages(
            remembered: nil,
            preference: .language("  "),
            originalLanguage: "ja",
            deviceLanguage: "en"
        )
        XCTAssertEqual(result, [], "A blank explicit language is treated as no preference.")
    }

    // MARK: Untagged-track fallback

    func testRegionalPreferencesRespectExplicitTagsAndOnlyUnambiguousFrenchDubNames() {
        let tracks: [MediaTrack] = [
            .init(id: 1, kind: .audio, displayTitle: "VF", language: "fra", isDefault: true),
            .init(id: 2, kind: .audio, displayTitle: "VFF", language: "fra_CA"),
            .init(id: 3, kind: .audio, displayTitle: "French", sourceTitle: "VFF", language: "fr"),
            .init(id: 4, kind: .audio, displayTitle: "VFQ / VFF", language: "fr")
        ]
        XCTAssertEqual(AudioLanguagePolicy.regionalTrack(["fr-FR"], in: tracks)?.id, 3)
        XCTAssertEqual(AudioLanguagePolicy.regionalTrack(["fr-CA"], in: tracks)?.id, 2)
        XCTAssertEqual(AudioLanguagePolicy.matchingTrack("fr-BE", in: tracks)?.id, 1)
        XCTAssertEqual(AudioLanguagePolicy.trackLanguage(tracks[3]), "fr")
    }

    func testRegionalAudioMatchingIsNotFrenchSpecificAndScriptsDoNotIdentifySpokenChinese() {
        for (wanted, other) in [("es-419", "es-ES"), ("pt-PT", "pt-BR"), ("cmn", "zh-Hans"), ("yue", "cmn")] {
            let alternative = MediaTrack(id: 1, kind: .audio, displayTitle: "", language: other, isDefault: true)
            let exact = MediaTrack(id: 2, kind: .audio, displayTitle: "", language: wanted == "yue" ? "zh-yue" : wanted)
            XCTAssertEqual(AudioLanguagePolicy.regionalTrack([wanted], in: [alternative, exact])?.id, 2)
        }
        XCTAssertNil(AudioLanguagePolicy.matchingTrack("cmn", in: [
            MediaTrack(id: 1, kind: .audio, displayTitle: "", language: "zh-Hant")
        ]))
        let english = MediaTrack(id: 1, kind: .audio, displayTitle: "", language: "en", isDefault: true)
        let cantonese = MediaTrack(id: 2, kind: .audio, displayTitle: "", language: "yue")
        XCTAssertEqual(AudioLanguagePolicy.regionalTrack(["zh"], in: [english, cantonese])?.id, 2)
        let regional = MediaTrack(id: 3, kind: .audio, displayTitle: "", language: "fr-Latn-CA")
        let generic = MediaTrack(id: 4, kind: .audio, displayTitle: "", language: "fr", isDefault: true)
        XCTAssertEqual(AudioLanguagePolicy.regionalTrack(["fr-CA"], in: [generic, regional])?.id, 3)
    }

    func testTaggedLanguageMatchDoesNotForceProviderDefault() {
        let tracks = [
            MediaTrack(
                id: 1,
                kind: .audio,
                displayTitle: "Portuguese",
                language: "pt-BR",
                isDefault: true
            ),
            MediaTrack(
                id: 2,
                kind: .audio,
                displayTitle: "English",
                language: "en"
            )
        ]
        XCTAssertNil(
            AudioLanguagePolicy.fallbackTrackID(
                preferredLanguages: ["en"],
                tracks: tracks
            ),
            "Aether should resolve the tagged English track by language"
        )
    }

    func testUntaggedTracksFallBackToProviderDefault() {
        let tracks = [
            MediaTrack(
                id: 1,
                kind: .audio,
                displayTitle: "DTS 7.1",
                language: nil,
                isDefault: true
            ),
            MediaTrack(
                id: 6,
                kind: .audio,
                displayTitle: "DTS 5.1",
                language: nil
            )
        ]
        XCTAssertEqual(
            AudioLanguagePolicy.fallbackTrackID(
                preferredLanguages: ["en"],
                tracks: tracks
            ),
            1,
            "An untagged file should honor the provider-declared default, not FFmpeg's best-stream pick"
        )
    }

    func testTransportStreamMapsAudioByVerifiedFormatInsteadOfOverlappingIDs() throws {
        let rows = [
            MediaTrack(id: 4, kind: .audio, displayTitle: "Main", codec: "dts", isDefault: true, channels: 8),
            MediaTrack(id: 5, kind: .audio, displayTitle: "Second", codec: "truehd", channels: 6),
            MediaTrack(id: 6, kind: .audio, displayTitle: "Dolby Digital", codec: "ac3", channels: 6),
            MediaTrack(id: 7, kind: .audio, displayTitle: "Alternate", codec: "dts", channels: 6),
            MediaTrack(id: 8, kind: .audio, displayTitle: "Alternate", codec: "dts", channels: 6)
        ]
        let played = [
            MediaTrack(id: 1, kind: .audio, displayTitle: "Track 1", codec: "dca", channels: 8),
            MediaTrack(id: 4, kind: .audio, displayTitle: "Track 4", codec: "dca", channels: 6),
            MediaTrack(id: 6, kind: .audio, displayTitle: "Track 6", codec: "dca", channels: 6)
        ]
        var request = PlaybackRequest(item: .init(id: "film", title: "Film", kind: .movie),
                                      streamURL: try XCTUnwrap(URL(string: "https://fixture.invalid/stream")),
                                      audioTracks: rows, sourceMetadata: .init(container: "ts"), sourceProvider: .jellyfin)
        request.preferredAudioLanguages = ["ja"]
        XCTAssertTrue(request.decoderIndexedAudioTracks.isEmpty)
        XCTAssertEqual(request.transportAudioPreference(in: played)?.id, 1)
        XCTAssertEqual(request.providerAudioTrack(for: played[0], in: played, engine: .plozzigen)?.id, 4)
        XCTAssertNil(request.providerAudioTrack(for: played[2], in: played, engine: .plozzigen))
        let menu = request.enrichedAudioTracks(played, engine: .plozzigen)
        XCTAssertEqual(menu.map(\.id), [1, 4, 6])
        XCTAssertEqual(menu[2], played[2])
        var tagged = played
        tagged[1].language = "jpn"
        XCTAssertNil(request.transportAudioPreference(in: tagged))
        request.isTranscoding = true
        XCTAssertFalse(request.independentAudioIDs(engine: .plozzigen))
        XCTAssertNil(request.transportAudioPreference(in: played))
    }

    func testNoResolvedLanguageDoesNotForceATrack() {
        let tracks = [
            MediaTrack(
                id: 1,
                kind: .audio,
                displayTitle: "Track 1",
                language: nil,
                isDefault: true
            )
        ]
        XCTAssertNil(
            AudioLanguagePolicy.fallbackTrackID(
                preferredLanguages: [],
                tracks: tracks
            )
        )
    }
}
