import CoreModels
import Foundation
import XCTest
@testable import EnginePlozzigenMac

final class MacTrackMenuTests: XCTestCase {
    private let english = Locale(identifier: "en")

    func testAudioLabelsKeepSourceFormatAndAccessibilityRoles() {
        let tracks: [MediaTrack] = [
            .init(id: 4, kind: .audio, displayTitle: "Audio 4", language: "en", codec: "ac3",
                  channels: 6, isCommentary: true),
            .init(id: 8, kind: .audio, displayTitle: "Audio 8", language: "en", codec: "aac",
                  channels: 2, isVisualImpaired: true)
        ]
        XCTAssertEqual(MacTrackOption.rows(tracks, locale: english).map(\.title), [
            "English (Dolby Digital 5.1, Commentary)", "English (AAC Stereo, Audio Description)"
        ])
    }

    func testSubtitleLabelsDistinguishFormatsThenNumbersAndReserveOff() {
        let tracks: [MediaTrack] = [
            .init(id: 1, kind: .subtitle, displayTitle: "French", language: "fr", codec: "srt", isForced: true),
            .init(id: 2, kind: .subtitle, displayTitle: "French", language: "fr", codec: "ass", isForced: true),
            .init(id: 3, kind: .subtitle, displayTitle: "French", language: "fr", codec: "subrip", isForced: true),
            .init(id: 4, kind: .subtitle, displayTitle: "Off")
        ]
        XCTAssertEqual(MacTrackOption.rows(tracks, locale: english).map(\.title), [
            "French (Forced, SRT) (Track 1)", "French (Forced, ASS)",
            "French (Forced, SRT) (Track 3)", "Off (Track 4)"
        ])
    }

    func testSecondaryChoicesDistinguishSidecarsFromDecoderIDsAndRejectBitmaps() {
        let tracks: [MediaTrack] = [
            .init(id: 7, kind: .subtitle, displayTitle: "French", language: "fr", codec: "srt"),
            .init(id: 7, kind: .subtitle, displayTitle: "French", language: "fr", codec: "ass",
                  deliverySource: .localFile(URL(fileURLWithPath: "French.ass")), isExternal: true),
            .init(id: 9, kind: .subtitle, displayTitle: "English", language: "en", codec: "pgssub")
        ]
        let rows = MacTrackOption.rows(tracks, locale: english)
        XCTAssertEqual(rows.map(\.id), [.decoder(7), .sidecar(7), .decoder(9)])
        let secondary = rows.filter { $0.isAvailable(secondary: true, other: 7, bitmapPrimary: false) }
        XCTAssertEqual(secondary.map(\.title), ["French (ASS)"])
        XCTAssertFalse(rows.contains { $0.isAvailable(secondary: true, other: 9, bitmapPrimary: true) })
        var forced = tracks[1]
        forced.isForced = true
        XCTAssertEqual([tracks[0], forced].defaultSubtitleSelection(mode: .forcedOnly, preferredLanguage: "fr"), forced)
    }
}
