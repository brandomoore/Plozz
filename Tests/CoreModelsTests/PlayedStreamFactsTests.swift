import CoreModels
import Foundation
import XCTest

/// What playback read from a file a provider does not describe, kept and shown with the title afterwards.
final class PlayedStreamFactsTests: XCTestCase {
    private static let german = MediaTrack(
        id: 1, kind: .audio, displayTitle: "Deutsch", language: "deu", codec: "eac3", isDefault: true, isForced: false
    )

    func testEngineFactsBecomePlayedFactsOnceThePictureSizeIsKnown() throws {
        XCTAssertNil(PlayedStreamFacts(engine: .init(range: .dolbyVision), audioTracks: []),
                     "A range alone, before the picture size, is not kept.")
        let tracks = [
            Self.german,
            MediaTrack(id: 2, kind: .audio, displayTitle: "English", language: "ENG", isDefault: false, isForced: false),
            MediaTrack(id: 3, kind: .audio, displayTitle: "Commentary", language: "eng", isDefault: false, isForced: false),
            MediaTrack(id: 4, kind: .audio, displayTitle: "Track 4", language: "und", isDefault: false, isForced: false),
            MediaTrack(id: 5, kind: .subtitle, displayTitle: "Français", language: "fre", isDefault: false, isForced: false),
        ]
        let played = try XCTUnwrap(PlayedStreamFacts(
            engine: .init(range: .dolbyVision, videoWidth: 3840, videoHeight: 2160, audioCodec: "EAC3",
                          audioChannels: 6, activeAudioTrack: .init(codec: "eac3", channels: 6, language: "deu")),
            audioTracks: tracks
        ))
        XCTAssertEqual(played.probe.videoWidth, 3840)
        XCTAssertEqual(played.probe.videoHeight, 2160)
        XCTAssertEqual(played.probe.videoRangeType, "DOVI")
        XCTAssertEqual(played.probe.audioCodec, "eac3")
        XCTAssertEqual(played.probe.audioChannels, 6)
        XCTAssertEqual(played.audioLanguage, "deu")
        XCTAssertEqual(played.audioLanguages, ["deu", "eng"], "Audio tracks only, once each, without undetermined.")

        let decoded = try JSONDecoder().decode(PlayedStreamFacts.self, from: JSONEncoder().encode(played))
        XCTAssertEqual(decoded, played)
    }

    /// An IPTV movie listed only by name: before playing, at most the name's 4K claim; afterwards the real file.
    func testPlayedFactsReplaceTheNamesClaimAndFillTheLanguages() throws {
        var item = MediaItem(id: "movie:1", title: "Before", kind: .movie)
        item.mediaInfo = MediaSourceMetadata(container: "mkv", bitrate: 9_150_000, declaredResolution: "4K")
        let played = PlayedStreamFacts(
            probe: ProbedStreamFacts(videoWidth: 1920, videoHeight: 1080, videoRangeType: "SDR",
                                     audioCodec: "aac", audioChannels: 2),
            audioLanguage: "eng", audioLanguages: ["eng", "fre"]
        )
        let shown = item.applyingPlayedStreamFacts(played)
        let info = try XCTUnwrap(shown.mediaInfo)
        XCTAssertNil(info.declaredResolution, "The real picture size replaces the name's claim.")
        XCTAssertEqual(info.video?.height, 1080)
        XCTAssertEqual(info.bitrate, 9_150_000, "What the provider listed stays.")
        XCTAssertEqual(info.container, "mkv")
        XCTAssertEqual(info.audio?.language, "eng")
        XCTAssertEqual(info.audioLanguages, ["eng", "fre"])
        XCTAssertEqual(shown.technicalBadges.first?.label, "1080p")

        let bare = MediaItem(id: "movie:2", title: "Film", kind: .movie)
        let dolbyVision = PlayedStreamFacts(probe: ProbedStreamFacts(
            videoWidth: 3840, videoHeight: 2160, videoRangeType: "DOVI", audioCodec: "eac3", audioChannels: 6
        ))
        let badges = bare.applyingPlayedStreamFacts(dolbyVision).technicalBadges
        XCTAssertEqual(badges.first?.label, "4K")
        XCTAssertTrue(badges.map(\.accessibilityText).contains { $0.hasPrefix("Dolby Vision") }, "\(badges)")
    }

    func testProviderLanguagesAreNotReplacedByPlayback() {
        var item = MediaItem(id: "episode:1", title: "Pilot", kind: .episode)
        item.mediaInfo = MediaSourceMetadata(
            audio: .init(codec: "aac", channels: 2, language: "tur"), audioLanguages: ["tur"]
        )
        let shown = item.applyingPlayedStreamFacts(PlayedStreamFacts(
            probe: ProbedStreamFacts(videoWidth: 1280, videoHeight: 720), audioLanguage: "eng", audioLanguages: ["eng"]
        ))
        XCTAssertEqual(shown.mediaInfo?.audio?.language, "tur")
        XCTAssertEqual(shown.mediaInfo?.audioLanguages, ["tur"])
        XCTAssertEqual(shown.mediaInfo?.video?.height, 720)
    }
}
