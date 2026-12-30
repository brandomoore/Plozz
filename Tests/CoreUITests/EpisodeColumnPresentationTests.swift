#if canImport(SwiftUI)
import XCTest
import SwiftUI
import CoreModels
@testable import CoreUI

final class EpisodeColumnPresentationTests: XCTestCase {
    func testEpisodeOverviewCollapsesParagraphsWithoutChangingSourceMetadata() {
        let overview = "A guiding thought.\r\n\r\nThe crew investigate.\u{2028}\tMore details."
        let item = episode(overview: overview)
        let presentation = EpisodeColumnPresentation(item: item, spoilerSettings: .default)
        let expected = "A guiding thought. The crew investigate. More details."
        XCTAssertEqual(presentation.visibleOverview, expected)
        XCTAssertTrue(presentation.accessibilityLabel.contains(expected))
        XCTAssertEqual(item.overview, overview)
        XCTAssertEqual(EpisodeColumnPresentation.compactOverview(overview), expected)
        XCTAssertNil(EpisodeColumnPresentation.compactOverview(" \r\n\t\u{2029} "))
        for mode in [SpoilerSettings.Mode.blur, .placeholder] {
            let hidden = EpisodeColumnPresentation(
                item: item, spoilerSettings: SpoilerSettings(isEnabled: true, mode: mode)
            )
            XCTAssertNil(hidden.visibleOverview)
            XCTAssertFalse(hidden.accessibilityLabel.contains("A guiding thought"))
            XCTAssertFalse(hidden.debugDescription.contains("The crew investigate"))
        }
    }

    func testUnwatchedEpisodeShowsIdentityRuntimeAndOverview() {
        let presentation = EpisodeColumnPresentation(
            item: episode(runtime: 2_700),
            spoilerSettings: .default
        )

        XCTAssertEqual(presentation.titleLine, Text(verbatim: "E4 · The Hidden Room"))
        XCTAssertEqual(presentation.metadataText, "45m")
        XCTAssertNil(presentation.progress)
        XCTAssertFalse(presentation.isWatched)
        XCTAssertEqual(presentation.artworkTreatment, .visible)
        XCTAssertEqual(presentation.overviewTreatment, .visible)
        XCTAssertEqual(presentation.visibleOverview, "A secret is revealed.")
        XCTAssertTrue(presentation.accessibilityLabel.contains("Unwatched"))
    }

    func testInProgressEpisodeUsesRemainingTimeAndProgress() {
        let presentation = EpisodeColumnPresentation(
            item: episode(runtime: 3_600, resumePosition: 900, playedPercentage: 0.25),
            spoilerSettings: .default
        )

        XCTAssertEqual(presentation.metadataText, "45m left")
        XCTAssertEqual(presentation.progress, 0.25)
        XCTAssertFalse(presentation.isWatched)
        XCTAssertTrue(presentation.accessibilityLabel(locale: Locale(identifier: "en_US")).contains("25% watched"))
    }

    func testSpokenEpisodeAndProgressUseTheViewerLocaleWithoutRevealingSpoilers() {
        let item = episode(runtime: 3600, resumePosition: 900, playedPercentage: 0.25)
        let settings = SpoilerSettings(isEnabled: true, mode: .blur)
        let presentation = EpisodeColumnPresentation(item: item, spoilerSettings: settings)
        let locale = Locale(identifier: "fr_FR")
        var episode = settings.maskedTitle(for: item)
        episode.locale = locale
        let percent = 0.25.formatted(.percent.precision(.fractionLength(0)).locale(locale))
        let label = presentation.accessibilityLabel(locale: locale)
        XCTAssertTrue(label.hasPrefix(String(localized: episode)))
        XCTAssertTrue(label.contains(String(localized: LocalizedStringResource("\(percent) watched", locale: locale))))
        XCTAssertTrue(label.contains(String(localized: LocalizedStringResource("Hidden", locale: locale))))
        XCTAssertFalse(label.contains(item.title))
        XCTAssertFalse(label.contains("A secret is revealed."))
    }

    func testBriefPlayKeepsFullRuntimeUnwatchedAccessibilityAndSpoilerProtection() {
        let item = episode(runtime: 3600, resumePosition: 2, playedPercentage: 2.0 / 3600)
        let presentation = EpisodeColumnPresentation(item: item, spoilerSettings: .default)
        XCTAssertEqual(presentation.metadataText, "1h")
        XCTAssertNil(presentation.progress)
        XCTAssertFalse(presentation.isWatched)
        XCTAssertTrue(presentation.accessibilityLabel.contains("Unwatched"))
        XCTAssertFalse(presentation.accessibilityLabel.contains("%"))
        for mode in [SpoilerSettings.Mode.blur, .placeholder] {
            let protected = EpisodeColumnPresentation(
                item: item, spoilerSettings: SpoilerSettings(isEnabled: true, mode: mode)
            )
            XCTAssertEqual(protected.artworkTreatment, mode == .blur ? .blurred : .placeholder)
            XCTAssertNil(protected.visibleOverview)
        }
    }

    /// A rewatch shows where the viewer is, not where they once finished.
    ///
    /// "Already watched" was being read as "no progress" in every presentation
    /// path, which is why restarting something previously seen drew no bar and no
    /// remaining time while a title never opened before behaved correctly. A saved
    /// resume point is the stronger fact: it describes this viewing, whereas the
    /// watched flag describes a previous one.
    func testWatchedEpisodeWithAResumePointStillShowsItsProgress() {
        let presentation = EpisodeColumnPresentation(
            item: episode(runtime: 2_700, resumePosition: 1_000, playedPercentage: 0.4, isPlayed: true),
            spoilerSettings: .default
        )

        XCTAssertEqual(presentation.metadataText, "29m left")
        XCTAssertEqual(presentation.progress, 1_000.0 / 2_700.0)
        XCTAssertFalse(presentation.isWatched, "Progress outranks the watched mark while there is something to resume")
    }

    /// Watched with no resume point left is genuinely finished, and keeps the mark.
    func testWatchedEpisodeWithNoResumePointKeepsTheWatchedMark() {
        let presentation = EpisodeColumnPresentation(
            item: episode(runtime: 2_700, playedPercentage: 1, isPlayed: true),
            spoilerSettings: .default
        )

        XCTAssertEqual(presentation.metadataText, "45m")
        XCTAssertNil(presentation.progress)
        XCTAssertTrue(presentation.isWatched)
        XCTAssertTrue(presentation.accessibilityLabel.contains("Watched"))
    }

    func testBlurModeDoesNotLeakHiddenTextToPresentationOutputs() {
        let spoilerSettings = SpoilerSettings(isEnabled: true, mode: .blur)
        let item = episode()
        let presentation = EpisodeColumnPresentation(
            item: item,
            spoilerSettings: spoilerSettings
        )

        // Built the same way `EpisodeColumnPresentation` builds it, so this
        // proves the resource (not just its English resolution) matches.
        XCTAssertEqual(presentation.titleLine, Text(spoilerSettings.maskedTitle(for: item)))
        XCTAssertEqual(presentation.artworkTreatment, .blurred)
        XCTAssertEqual(presentation.overviewTreatment, .blurred)
        XCTAssertNil(presentation.visibleOverview)
        XCTAssertTrue(
            presentation.accessibilityLabel.contains(
                EpisodeColumnPresentation.hiddenOverviewLabel(locale: .current)
            )
        )
        XCTAssertFalse(presentation.accessibilityLabel.contains("The Hidden Room"))
        XCTAssertFalse(presentation.accessibilityLabel.contains("A secret is revealed."))
        XCTAssertFalse(presentation.debugDescription.contains("The Hidden Room"))
        XCTAssertFalse(presentation.debugDescription.contains("A secret is revealed."))
    }

    func testPlaceholderModeNeverCarriesHiddenOverview() {
        let presentation = EpisodeColumnPresentation(
            item: episode(),
            spoilerSettings: SpoilerSettings(isEnabled: true, mode: .placeholder)
        )

        XCTAssertEqual(presentation.artworkTreatment, .placeholder)
        XCTAssertEqual(presentation.overviewTreatment, .placeholder)
        XCTAssertNil(presentation.visibleOverview)
        XCTAssertFalse(presentation.accessibilityLabel.contains("A secret is revealed."))
        XCTAssertFalse(presentation.debugDescription.contains("A secret is revealed."))
    }

    func testMissingMetadataKeepsSafeEmptyValues() {
        let item = MediaItem(id: "missing", title: "", kind: .episode)
        let presentation = EpisodeColumnPresentation(
            item: item,
            spoilerSettings: .default
        )

        XCTAssertEqual(presentation.titleLine, Text(SpoilerSettings.default.maskedTitle(for: item)))
        XCTAssertNil(presentation.metadataText)
        XCTAssertEqual(presentation.overviewTreatment, .missing)
        XCTAssertNil(presentation.visibleOverview)
    }

    func testMissingOverviewNeverCreatesSpoilerPlaceholder() {
        for mode in [SpoilerSettings.Mode.blur, .placeholder] {
            for isPlayed in [false, true] {
                let presentation = EpisodeColumnPresentation(
                    item: episode(isPlayed: isPlayed, overview: " \n "),
                    spoilerSettings: SpoilerSettings(isEnabled: true, mode: mode)
                )

                XCTAssertEqual(presentation.overviewTreatment, .missing)
                XCTAssertNil(presentation.visibleOverview)
                XCTAssertFalse(
                    presentation.accessibilityLabel.contains(
                        EpisodeColumnPresentation.hiddenOverviewLabel(locale: .current)
                    )
                )
            }
        }
    }

    func testAirDateAndContentRatingAreExcluded() {
        let item = MediaItem(
            id: "rated",
            title: "The Hidden Room",
            kind: .episode,
            overview: "A secret is revealed.",
            episodeNumber: 4,
            productionYear: 2026,
            officialRating: "TV-MA",
            runtime: 2_700
        )
        let presentation = EpisodeColumnPresentation(
            item: item,
            spoilerSettings: .default
        )

        XCTAssertFalse(presentation.accessibilityLabel.contains("2026"))
        XCTAssertFalse(presentation.accessibilityLabel.contains("TV-MA"))
        XCTAssertFalse(presentation.debugDescription.contains("2026"))
        XCTAssertFalse(presentation.debugDescription.contains("TV-MA"))
    }

    private func episode(
        runtime: TimeInterval? = 2_700,
        resumePosition: TimeInterval? = nil,
        playedPercentage: Double? = nil,
        isPlayed: Bool = false,
        overview: String? = "A secret is revealed."
    ) -> MediaItem {
        MediaItem(
            id: "episode-4",
            title: "The Hidden Room",
            kind: .episode,
            overview: overview,
            parentTitle: "Example Show",
            seasonNumber: 1,
            episodeNumber: 4,
            runtime: runtime,
            resumePosition: resumePosition,
            playedPercentage: playedPercentage,
            isPlayed: isPlayed
        )
    }
}
#endif
