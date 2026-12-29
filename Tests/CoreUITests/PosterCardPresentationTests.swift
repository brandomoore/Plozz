#if canImport(SwiftUI)
import XCTest
import SwiftUI
import CoreModels
@testable import CoreUI
final class MediaFileBrowserNavigationTests: XCTestCase {
    func testFileBrowserTargetsOwningShareNotSelectedPlaybackServer() throws {
        let item = MediaItem(
            id: "series:show", title: "Show", kind: .series,
            fileBrowserContainerID: "share:files:d:TV/Show",
            sourceAccountID: "owning-share",
            additionalSourceAccountIDs: ["other-server"],
            selectedSourceAccountID: "other-server"
        )
        let target = try XCTUnwrap(item.navigationTarget(for: .browseFiles))
        XCTAssertEqual(target.id, "share:files:d:TV/Show")
        XCTAssertEqual(target.kind, .folder)
        XCTAssertEqual(target.sourceAccountID, "owning-share")
        XCTAssertFalse(target.allowsTitleBasedMetadataMatching)
        XCTAssertTrue(target.sources.isEmpty)
        XCTAssertNil(target.selectedSourceAccountID)
        XCTAssertNil(target.fileBrowserContainerID)
        XCTAssertNil(target.navigationTarget(for: .browseFiles))
    }
}

#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

#if canImport(UIKit)
@MainActor
final class PreviewCardLayoutTests: XCTestCase {
    func testRelatedPresetTitlesReserveIdenticalHeightsAtEveryWidthAndTextSize() {
        let titles = CardCaptionPreference.allCases.map(\.displayName)
        for width in [CGFloat(180), 260, 340] {
            for textSize in [DynamicTypeSize.large, .accessibility3] {
                let heights = titles.map { title in
                    let card = PreviewCard(
                        title: title, isSelected: false, accent: .blue,
                        compact: true, swatchHeight: 150, titleLineLimit: nil,
                        titleSizeGroup: titles, action: {}
                    ) {
                        CardStyleSwatch(style: .borderless)
                    }
                    .environment(\.dynamicTypeSize, textSize)
                    .frame(width: width)
                    return UIHostingController(rootView: card)
                        .sizeThatFits(in: CGSize(width: width, height: 2_000)).height
                }
                for height in heights {
                    XCTAssertEqual(height, heights[0], accuracy: 0.5, "\(width) / \(textSize)")
                    XCTAssertGreaterThan(height, 150)
                    XCTAssertLessThan(height, 1_000)
                }
            }
        }
    }
}

@MainActor
final class MediaFolderCardLayoutTests: XCTestCase {
    func testFallbackNamesDoNotExpandCardsWithHiddenCaptions() {
        for style in [CardStyle.framed, .borderless] {
            for width in [CGFloat(86), 126, 220] {
                let short = MediaItem(id: "short", title: "Films", kind: .movie)
                let long = MediaItem(
                    id: "folder", title: "A very long folder name that wraps across several lines", kind: .folder
                )
                XCTAssertEqual(
                    height(MediaFolderCardLabel(item: long), width: width, style: style, captionsHidden: true),
                    height(PosterCardView(item: short, enablesAsyncArtworkFallback: false, action: {}),
                           width: width, style: style, captionsHidden: true),
                    accuracy: 0.5
                )
            }
        }
    }

    func testMixedFolderAndMediaCardsKeepIdenticalHeights() {
        for style in [CardStyle.framed, .borderless] {
            for width in [CGFloat(126), 220] {
                let plain = MediaItem(id: "d:Movies", title: "Movies", kind: .folder)
                let long = MediaItem(
                    id: "d:long", title: "A very long folder title that should never add extra lines",
                    kind: .folder, productionYear: 2020
                )
                let movie = MediaItem(id: "movie:film", title: "Film", kind: .movie, productionYear: 2020)
                let expected = height(
                    PosterCardView(item: movie, enablesAsyncArtworkFallback: false, action: {}),
                    width: width, style: style
                )
                for folder in [plain, long] {
                    XCTAssertEqual(
                        height(MediaFolderCardLabel(item: folder), width: width, style: style),
                        expected, accuracy: 0.5
                    )
                }
            }
        }
    }

    private func height<Content: View>(
        _ content: Content, width: CGFloat, style: CardStyle, captionsHidden: Bool = false
    ) -> CGFloat {
        let view = content
            .environment(\.plozzCardStyle, style)
            .environment(\.plozzCardCaptionsHidden, captionsHidden)
            .frame(width: width, alignment: .topLeading)
        return UIHostingController(rootView: view)
            .sizeThatFits(in: CGSize(width: width, height: 1_000))
            .height
    }
}
#endif

#if os(tvOS)
@MainActor
final class HomeCaptionTypographyTests: XCTestCase {
    func testMarqueeKeepsItsFullLineHeightUnderACompressedProposal() {
        let title = Text(verbatim: "A long title that must scroll rather than shrink")
        for textSize in [DynamicTypeSize.large, .xxxLarge] {
            let metrics = PlozzMetrics(density: .standard, dynamicTypeSize: textSize)
            let font = Font.system(size: metrics.cardTitleFontSize, weight: .semibold)
            let expected = measuredHeight(
                title.font(font).lineLimit(1).fixedSize(horizontal: false, vertical: true),
                height: 1_000
            )
            for focused in [false, true] {
                let actual = measuredHeight(
                    PlozzMarqueeText(
                        text: title, font: font, color: .white, inset: 0, isFocused: focused
                    )
                    .minimumScaleFactor(0.25),
                    height: 8
                )
                XCTAssertEqual(actual, expected, accuracy: 0.5, "\(textSize), focused: \(focused)")
            }
        }
    }

    func testFeaturedFallbackAndMetadataKeepTheirScaledLinesUnderCompression() {
        let text = Text(verbatim: "Long visible text that occupies all available caption lines")
        for role in [FeaturedCardCaptionText.Role.title, .metadata] {
            var heights: [CGFloat] = []
            var pointSizes: [CGFloat] = []
            for textSize in [DynamicTypeSize.large, .xxxLarge] {
                let traits = UITraitCollection(preferredContentSizeCategory: textSize.plozzContentSizeCategory)
                let size = UIFont.preferredFont(
                    forTextStyle: role == .title ? .title2 : .subheadline, compatibleWith: traits
                ).pointSize
                pointSizes.append(size)
                let expected = measuredHeight(
                    text.font(.system(size: size, weight: role == .title ? .bold : .medium))
                        .lineLimit(role == .title ? 3 : 2)
                        .fixedSize(horizontal: false, vertical: true),
                    height: 1_000
                )
                let actual = measuredHeight(
                    FeaturedCardCaptionText(text: text, role: role)
                        .environment(\.dynamicTypeSize, textSize)
                        .minimumScaleFactor(0.25),
                    height: 8
                )
                XCTAssertEqual(actual, expected, accuracy: 0.5)
                heights.append(actual)
            }
            if #available(tvOS 27, *) { XCTAssertGreaterThan(pointSizes[1], pointSizes[0]) }
            if pointSizes[1] == pointSizes[0] { XCTAssertEqual(heights[1], heights[0]) }
            else { XCTAssertGreaterThan(heights[1], heights[0]) }
        }
    }

    func testRailHeadingKeepsItsScaledHeightUnderCompression() {
        let title = Text(verbatim: "Recently added movies")
        for textSize in [DynamicTypeSize.large, .xxxLarge] {
            let metrics = PlozzMetrics(density: .standard, dynamicTypeSize: textSize)
            let expected = measuredHeight(
                title.font(PlozzRailTitle.font(sectionHeaderFontSize: metrics.sectionHeaderFontSize))
                    .fixedSize(horizontal: false, vertical: true),
                height: 1_000
            )
            let actual = measuredHeight(
                MediaRowHeader(title: title, leadingInset: 0)
                    .environment(\.plozzMetrics, metrics)
                    .minimumScaleFactor(0.25),
                height: 8
            )
            XCTAssertEqual(actual, expected, accuracy: 0.5)
        }
    }

    private func measuredHeight<Content: View>(_ content: Content, height: CGFloat) -> CGFloat {
        UIHostingController(rootView: content)
            .sizeThatFits(in: CGSize(width: 240, height: height)).height
    }
}
#endif

final class PosterCardPresentationTests: XCTestCase {
    func testHiddenSuppressesOnlyWatchMarks() {
        for kind in [MediaItemKind.movie, .episode, .video, .series, .season] {
            for played in [false, true] {
                let state = MediaPlaybackIndicatorState(MediaItem(id: "item", title: "Item", kind: kind, isPlayed: played))
                XCTAssertNil(MediaPlaybackIndicatorPresentation.status(
                    for: state, hidesStatus: false, indicator: .hidden, showsEpisodeCount: true, seerConnected: false
                ))
            }
        }
        let series = MediaPlaybackIndicatorState(MediaItem(
            id: "series", title: "Series", kind: .series,
            resumePosition: 120, playedPercentage: 0.4, unwatchedEpisodeCount: 3
        ))
        XCTAssertEqual(MediaPlaybackIndicatorPresentation.status(
            for: series, hidesStatus: false, indicator: .hidden, showsEpisodeCount: true, seerConnected: false
        ), .episodeCount(3))
        XCTAssertTrue(MediaPlaybackIndicatorPresentation.showsProgress(for: series))
        XCTAssertNil(MediaPlaybackIndicatorPresentation.status(
            for: series, hidesStatus: false, indicator: .hidden, showsEpisodeCount: false, seerConnected: false
        ))
        let external = MediaPlaybackIndicatorState(MediaItem(
            id: "external", title: "External", kind: .movie, locallyValidatedPlayableSource: false
        ))
        XCTAssertEqual(MediaPlaybackIndicatorPresentation.status(
            for: external, hidesStatus: false, indicator: .hidden, showsEpisodeCount: true, seerConnected: true
        ), MediaPlaybackIndicatorPresentation.status(
            for: external, hidesStatus: false, indicator: .unwatched, showsEpisodeCount: true, seerConnected: true
        ))
        for watched in [false, true] {
            XCTAssertFalse(NativePosterIndicators.episode(
                isWatched: watched, hasProgress: false, isVisible: true, style: .hidden, badgeSize: 24, flagSize: 24
            ).hasContent(indicator: .hidden, showsEpisodeCount: true, seerConnected: false))
        }
    }

    func testProgressFallsBackToResumePositionWhenPercentageIsMissing() {
        for kind in [MediaItemKind.movie, .episode] {
            var item = MediaItem(id: "resume", title: "Resume", kind: kind, runtime: 3600, resumePosition: 900)
            let resumed = MediaPlaybackIndicatorState(item)
            XCTAssertEqual(resumed.playedPercentage, 0.25)
            XCTAssertTrue(MediaPlaybackIndicatorPresentation.showsProgress(for: resumed))

            item.playedPercentage = 0.4
            XCTAssertEqual(MediaPlaybackIndicatorState(item).playedPercentage, 0.4)
            item.playedPercentage = nil
            item.resumePosition = 0
            XCTAssertFalse(MediaPlaybackIndicatorPresentation.showsProgress(for: MediaPlaybackIndicatorState(item)))
            item.resumePosition = 3600
            XCTAssertFalse(MediaPlaybackIndicatorPresentation.showsProgress(for: MediaPlaybackIndicatorState(item)))
        }
    }

    #if os(tvOS)
    @MainActor
    func testNativeContainerArtworkFitsLandscapeAndSquareEdges() throws {
        let coordinator = NativeTVPoster<EmptyView>.Coordinator(focus: PlozzCardFocus().projectedValue, action: {})
        let outputSize = CGSize(width: 160, height: 240)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        for sourceSize in [CGSize(width: 400, height: 225), CGSize(width: 300, height: 300)] {
            let source = UIGraphicsImageRenderer(size: sourceSize, format: format).image { context in
                UIColor.blue.setFill()
                context.fill(CGRect(origin: .zero, size: sourceSize))
                UIColor.red.setFill()
                context.fill(CGRect(x: 0, y: 0, width: sourceSize.width * 0.15, height: sourceSize.height))
                UIColor.green.setFill()
                context.fill(CGRect(x: sourceSize.width * 0.85, y: 0, width: sourceSize.width * 0.15, height: sourceSize.height))
            }
            let prepared = try XCTUnwrap(coordinator.prepare(source, treatment: .fitted, size: outputSize, scale: 1))
            XCTAssertTrue(prepared === coordinator.prepare(source, treatment: .fitted, size: outputSize, scale: 1))
            let image = try XCTUnwrap(prepared.cgImage)
            var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
            try pixels.withUnsafeMutableBytes {
                let context = try XCTUnwrap(CGContext(
                    data: $0.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(image, in: CGRect(origin: .zero, size: outputSize))
            }
            let left = (120 * image.width + 12) * 4
            let right = (120 * image.width + 148) * 4
            XCTAssertGreaterThan(pixels[left], 200)
            XCTAssertLessThan(pixels[left + 1], 30)
            XCTAssertGreaterThan(pixels[right + 1], 200)
            XCTAssertLessThan(pixels[right], 30)
            let margin = (10 * image.width + 80) * 4
            XCTAssertLessThan(Int(pixels[margin]) + Int(pixels[margin + 1]) + Int(pixels[margin + 2]), 30)
        }
    }
    #endif

    func testContainerCoversAcceptTheirAuthoredShapeWithoutRelaxingMediaPosters() {
        for kind: MediaItemKind in [.collection, .playlist, .folder] {
            XCTAssertTrue(PosterCardPresentation.preservesContainerArtwork(for: kind))
        }

        for kind: MediaItemKind in [.movie, .series, .season, .episode, .video] {
            XCTAssertFalse(PosterCardPresentation.preservesContainerArtwork(for: kind))
        }
    }

    func testCollectionCoversFillWhilePlaylistAndFolderCoversStillFit() {
        XCTAssertFalse(PosterCardPresentation.fitsContainerArtwork(for: .collection))
        for kind: MediaItemKind in [.playlist, .folder] {
            XCTAssertTrue(PosterCardPresentation.fitsContainerArtwork(for: kind))
        }
    }

    func testMissingLibraryArtworkUsesNeutralMediaInsteadOfPlaybackSymbol() {
        for status in [
            MediaAvailabilityStatus.unknown, .pending, .processing,
            .partiallyAvailable, .available,
        ] {
            let item = MediaItem(
                id: "metadata", title: "Not in Library", kind: .movie,
                availability: status, locallyValidatedPlayableSource: false
            )
            XCTAssertEqual(MediaArtworkPlaceholder.Symbol(for: item), .media)
        }
        XCTAssertEqual(MediaArtworkPlaceholder.Symbol.media.rawValue, "rectangle.dashed")
    }

    func testLibraryItemsWithMissingArtworkKeepTheirPlaybackSymbol() {
        for kind in [MediaItemKind.movie, .series, .season, .episode] {
            let item = MediaItem(id: "library-item", title: "In Library", kind: kind)
            XCTAssertEqual(MediaArtworkPlaceholder.Symbol(for: item), .playback)
        }
    }

    func testSchedulePlaceholdersNeverSuggestPlaybackEvenAfterTheirAirDate() {
        for date in [Date(timeIntervalSince1970: 0), Date.distantFuture] {
            let item = MediaItem(
                id: "scheduled", title: "Scheduled Episode", kind: .episode,
                scheduledAirDate: date
            )
            XCTAssertEqual(MediaArtworkPlaceholder.Symbol(for: item), .media)
        }
    }

    func testFolderUsesDedicatedArtworkWithoutPlaybackChrome() {
        let folder = MediaItem(id: "d:Classics", title: "Classics", kind: .folder)
        XCTAssertEqual(MediaArtworkPlaceholder.Symbol(for: folder), .folder)
        XCTAssertTrue(PosterCardPresentation.usesFolderArtwork(for: .folder))
        XCTAssertFalse(PosterCardPresentation.showsWatchStatus(for: .folder))
        XCTAssertFalse(PosterCardPresentation.showsPlaybackIndicators(for: .folder))
        XCTAssertEqual(PosterCardPresentation.folderIconSize(for: .poster), 48)
        XCTAssertEqual(PosterCardPresentation.folderIconOpacity(isFocused: false), 0.4)
        XCTAssertLessThan(
            PosterCardPresentation.folderIconOpacity(isFocused: true),
            0.6,
            "focused folder glyph stays subdued like a library-type watermark"
        )
    }

    func testPlayableMediaKeepsNormalPosterAndPlaybackChrome() {
        for kind in [MediaItemKind.movie, .series, .episode, .video] {
            XCTAssertFalse(PosterCardPresentation.usesFolderArtwork(for: kind))
            XCTAssertTrue(PosterCardPresentation.showsWatchStatus(for: kind))
            XCTAssertTrue(PosterCardPresentation.showsPlaybackIndicators(for: kind))
        }
    }

    func testNavigationContainersNeverShowPlaybackStatus() {
        for kind: MediaItemKind in [.folder, .collection, .playlist] {
            XCTAssertFalse(PosterCardPresentation.showsWatchStatus(for: kind))
            XCTAssertFalse(PosterCardPresentation.showsPlaybackIndicators(for: kind))
            for played in [false, true] {
                let state = MediaPlaybackIndicatorState(MediaItem(
                    id: "container", title: "Container", kind: kind,
                    resumePosition: 20, playedPercentage: 0.3, unwatchedEpisodeCount: 12, isPlayed: played
                ))
                XCTAssertFalse(MediaPlaybackIndicatorPresentation.showsProgress(for: state))
                for indicator in WatchStatusIndicator.allCases {
                    XCTAssertNil(MediaPlaybackIndicatorPresentation.status(
                        for: state, hidesStatus: false, indicator: indicator, showsEpisodeCount: true,
                        seerConnected: false
                    ))
                }
            }
        }
    }

    func testZeroRemainingEpisodesNeverFallsBackToAnUnwatchedFlag() {
        for kind: MediaItemKind in [.series, .season] {
            for count in [nil, 0, 12] as [Int?] {
                let state = MediaPlaybackIndicatorState(MediaItem(
                    id: "series", title: "Series", kind: kind, unwatchedEpisodeCount: count
                ))
                XCTAssertEqual(
                    MediaPlaybackIndicatorPresentation.showsUnwatchedFlag(for: state, hidesStatus: false),
                    count != 0
                )
            }
        }
    }

    func testAnAdmittedRewatchStillShowsProgressBelowOnePercent() {
        let item = MediaItem(
            id: "rewatch",
            title: "How To Train Your Dragon",
            kind: .movie,
            resumePosition: 60,
            playedPercentage: 0.0076,
            isPlayed: true
        )

        XCTAssertTrue(
            MediaPlaybackIndicatorPresentation.showsProgress(for: MediaPlaybackIndicatorState(item)),
            "The shared time threshold must not add a one-percent floor"
        )
    }

    func testBriefPlaybackKeepsTheUnstartedPresentationAndExistingWatchedHistory() {
        for kind in [MediaItemKind.movie, .episode, .video] {
            for played in [false, true] {
                let untouched = MediaItem(id: "item", title: "Title", kind: kind, runtime: 3600, isPlayed: played)
                var brief = untouched
                brief.resumePosition = 2
                brief.playedPercentage = 2.0 / 3600
                let state = MediaPlaybackIndicatorState(brief)
                XCTAssertEqual(state, MediaPlaybackIndicatorState(untouched))
                XCTAssertFalse(MediaPlaybackIndicatorPresentation.showsProgress(for: state))
                XCTAssertEqual(
                    MediaPlaybackIndicatorPresentation.showsUnwatchedFlag(for: state, hidesStatus: false),
                    !played
                )
                XCTAssertEqual(
                    MediaPlaybackIndicatorPresentation.showsWatchedBadge(for: state, hidesStatus: false),
                    played
                )
                XCTAssertEqual(brief.resumePosition, 2)
            }
        }
    }

    /// The upper bound stays: something watched through keeps its resume point
    /// cleared and reports a full percentage, and should wear the watched mark
    /// rather than a bar pinned at the end.
    func testAFullyWatchedTitleKeepsItsWatchedMarkInsteadOfAFullBar() {
        let item = MediaItem(
            id: "seen",
            title: "Finished",
            kind: .movie,
            playedPercentage: 1,
            isPlayed: true
        )

        XCTAssertFalse(MediaPlaybackIndicatorPresentation.showsProgress(for: MediaPlaybackIndicatorState(item)))
        XCTAssertTrue(
            MediaPlaybackIndicatorPresentation.showsWatchedBadge(
                for: MediaPlaybackIndicatorState(item),
                hidesStatus: false
            )
        )
    }

    /// A container has no resume point of its own — it reports the fraction of its
    /// episodes watched — so an untouched one must not gain a bar at zero.
    func testAnUntouchedContainerShowsNoProgress() {
        let item = MediaItem(
            id: "series",
            title: "Untouched",
            kind: .series,
            playedPercentage: 0
        )

        XCTAssertFalse(MediaPlaybackIndicatorPresentation.showsProgress(for: MediaPlaybackIndicatorState(item)))
    }

    func testEpisodeCountsAreExactAndOnlyForVisibleOwnedContainers() {
        for kind in [MediaItemKind.series, .season, .episode, .movie] {
            for count in [nil, -1, 0, 1, 8, 999, 12_345] as [Int?] {
                var item = MediaItem(id: "item", title: "Item", kind: kind, playedPercentage: 0.3, unwatchedEpisodeCount: count)
                let expected = (kind == .series || kind == .season) && (count ?? 0) > 0 ? count : nil
                XCTAssertEqual(MediaPlaybackIndicatorPresentation.episodeCount(
                    for: MediaPlaybackIndicatorState(item), enabled: true, hidesStatus: false), expected)
                XCTAssertNil(MediaPlaybackIndicatorPresentation.episodeCount(
                    for: MediaPlaybackIndicatorState(item), enabled: false, hidesStatus: false))
                XCTAssertNil(MediaPlaybackIndicatorPresentation.episodeCount(
                    for: MediaPlaybackIndicatorState(item), enabled: true, hidesStatus: true))
                item.availability = .unknown
                XCTAssertNil(MediaPlaybackIndicatorPresentation.episodeCount(
                    for: MediaPlaybackIndicatorState(item), enabled: true, hidesStatus: false))
            }
        }
    }

    func testHostedEnvironmentCarriesIndependentEpisodeCountPreference() {
        var source = EnvironmentValues()
        source.plozzShowsUnwatchedEpisodeCount = true
        source.plozzWatchStatusIndicator = .watched
        var hosted = EnvironmentValues()
        hosted.copyHostedPresentation(from: source, isEnabled: source.isEnabled)
        XCTAssertTrue(hosted.plozzShowsUnwatchedEpisodeCount)
        XCTAssertEqual(hosted.plozzWatchStatusIndicator, .watched)
        source.plozzShowsUnwatchedEpisodeCount = false
        hosted.copyHostedPresentation(from: source, isEnabled: source.isEnabled)
        XCTAssertFalse(hosted.plozzShowsUnwatchedEpisodeCount)
    }

    func testHostedEnvironmentCarriesEveryWatchIndicatorColor() {
        var source = EnvironmentValues()
        var hosted = EnvironmentValues()
        for color in WatchIndicatorColor.allCases {
            source.plozzWatchIndicatorColor = color
            hosted.copyHostedPresentation(from: source, isEnabled: source.isEnabled)
            XCTAssertEqual(hosted.plozzWatchIndicatorColor, color)
        }
    }

    func testHostedEnvironmentCarriesIndependentEpisodeCountStyle() {
        var source = EnvironmentValues()
        var hosted = EnvironmentValues()
        for indicator in WatchStatusIndicator.allCases {
            source.plozzWatchStatusIndicator = indicator
            for style in EpisodeCountBadgeStyle.allCases {
                source.plozzEpisodeCountBadgeStyle = style
                hosted.copyHostedPresentation(from: source, isEnabled: source.isEnabled)
                XCTAssertEqual(hosted.plozzWatchStatusIndicator, indicator)
                XCTAssertEqual(hosted.plozzEpisodeCountBadgeStyle, style)
            }
        }
    }

    func testProgressTakesPriorityOverWatchedBadge() {
        let item = MediaItem(
            id: "movie",
            title: "Movie",
            kind: .movie,
            playedPercentage: 0.5,
            isPlayed: true
        )

        XCTAssertTrue(MediaPlaybackIndicatorPresentation.showsProgress(for: MediaPlaybackIndicatorState(item)))
        XCTAssertFalse(
            MediaPlaybackIndicatorPresentation.showsWatchedBadge(
                for: MediaPlaybackIndicatorState(item),
                hidesStatus: false
            )
        )
    }

    func testUnwatchedFlagOnlyShowsBeforeMeaningfulPlaybackStarts() {
        let untouched = MediaItem(id: "new", title: "New", kind: .episode)
        let started = MediaItem(
            id: "started",
            title: "Started",
            kind: .episode,
            resumePosition: 60
        )

        XCTAssertTrue(
            MediaPlaybackIndicatorPresentation.showsUnwatchedFlag(
                for: MediaPlaybackIndicatorState(untouched),
                hidesStatus: false
            )
        )
        XCTAssertFalse(
            MediaPlaybackIndicatorPresentation.showsUnwatchedFlag(
                for: MediaPlaybackIndicatorState(started),
                hidesStatus: false
            )
        )
    }
    // MARK: - Series-artwork title (Continue Watching)

    /// A card that draws the show's name over its artwork must never reach for an
    /// episode's own title to do it. When the series name is missing and spoiler
    /// text is hidden, the episode title is exactly the string being protected —
    /// and this mode would print it in the largest type on the card.
    func testSeriesArtworkNeverDrawsAnEpisodeTitleWhileTextIsHidden() {
        XCTAssertEqual(
            PosterCardPresentation.seriesArtworkTitleSource(
                kind: .episode,
                hasSeriesTitle: false,
                hidesText: true
            ),
            .maskedEpisode
        )
    }

    func testSeriesArtworkPrefersTheSeriesTitleWhenKnown() {
        for hidesText in [false, true] {
            XCTAssertEqual(
                PosterCardPresentation.seriesArtworkTitleSource(
                    kind: .episode,
                    hasSeriesTitle: true,
                    hidesText: hidesText
                ),
                .seriesTitle,
                "the series name is spoiler-safe either way (hidesText: \(hidesText))"
            )
        }
    }

    /// With protection off there is nothing to protect, so a nameless episode may
    /// fall back to its own title rather than showing a bare "Episode 5".
    func testSeriesArtworkFallsBackToTheOwnTitleWhenNothingIsHidden() {
        XCTAssertEqual(
            PosterCardPresentation.seriesArtworkTitleSource(
                kind: .episode,
                hasSeriesTitle: false,
                hidesText: false
            ),
            .ownTitle
        )
    }

    /// A movie or series IS the show, so its own title is the right one.
    func testSeriesArtworkUsesTheOwnTitleForNonEpisodes() {
        for kind in [MediaItemKind.movie, .series, .season] {
            XCTAssertEqual(
                PosterCardPresentation.seriesArtworkTitleSource(
                    kind: kind,
                    hasSeriesTitle: false,
                    hidesText: true
                ),
                .ownTitle,
                "kind: \(kind)"
            )
        }
    }
}
#endif

/// Which artwork already has the show's name printed on it.
///
/// A poster is designed to be seen alone, so it is designed to name itself.
/// Laying our own wordmark over one prints the title twice — which is what the
/// "Let's go KAIKIGUMI" and "Black Cat and a Witch" cards were doing, because
/// those series have no untitled wide art and the poster is all there is.
final class TitleBearingArtworkTests: XCTestCase {

    private func url(_ s: String) -> URL { URL(string: s)! }

    /// An episode's *series poster* names the show, so a card that falls back to
    /// it must not name it again.
    func testSeriesPosterCountsAsTitleBearing() {
        let episode = MediaItem(
            id: "e", title: "Episode 7", kind: .episode,
            seriesPosterURL: url("https://example.test/series-poster.jpg")
        )
        XCTAssertTrue(
            PosterCardPresentation.titleBearingArtwork(for: episode)
                .contains(.remote(url("https://example.test/series-poster.jpg")))
        )
    }

    /// A backdrop is not key art and is left alone — this is the common case, and
    /// the one that must keep its logo.
    func testBackdropIsNotTitleBearing() {
        let episode = MediaItem(
            id: "e", title: "Episode 7", kind: .episode,
            seriesPosterURL: url("https://example.test/series-poster.jpg"),
            backdropURL: url("https://example.test/backdrop.jpg"),
            fallbackArtworkURL: url("https://example.test/series-backdrop.jpg")
        )
        let titled = PosterCardPresentation.titleBearingArtwork(for: episode)
        XCTAssertFalse(titled.contains(.remote(url("https://example.test/backdrop.jpg"))))
        XCTAssertFalse(titled.contains(.remote(url("https://example.test/series-backdrop.jpg"))))
    }

    /// A movie or series *is* the show, so its own poster is the one that names it.
    func testOwnPosterCountsForAMovie() {
        let movie = MediaItem(
            id: "m", title: "A Movie", kind: .movie,
            posterURL: url("https://example.test/poster.jpg")
        )
        XCTAssertTrue(
            PosterCardPresentation.titleBearingArtwork(for: movie)
                .contains(.remote(url("https://example.test/poster.jpg")))
        )
    }

    /// An episode's OWN poster is its still, not the show's key art, so it names
    /// nothing and must not suppress the logo.
    func testEpisodeOwnPosterIsNotTreatedAsKeyArt() {
        let episode = MediaItem(
            id: "e", title: "Episode 7", kind: .episode,
            posterURL: url("https://example.test/episode-still.jpg")
        )
        XCTAssertFalse(
            PosterCardPresentation.titleBearingArtwork(for: episode)
                .contains(.remote(url("https://example.test/episode-still.jpg")))
        )
    }

    /// An item with no artwork at all suppresses nothing.
    func testNoArtworkSuppressesNothing() {
        let bare = MediaItem(id: "x", title: "Bare", kind: .series)
        XCTAssertTrue(PosterCardPresentation.titleBearingArtwork(for: bare).isEmpty)
    }
}

/// The blanket "an anime's backdrop is titled" rule was tried and reverted, and
/// these pin the revert so it is not re-derived from the same reasoning. Whether
/// a backdrop has the title burned into it is a fact about the pixels, and the
/// genre/id test that stood in for it was wrong in both directions at once.
final class AnimeBackdropKeepsItsLogoTests: XCTestCase {

    private func url(_ s: String) -> URL { URL(string: s)! }

    private func animeEpisode() -> MediaItem {
        MediaItem(
            id: "e", title: "Episode 7", kind: .episode,
            genres: ["Anime"],
            fallbackArtworkURL: url("https://example.test/series-backdrop.jpg")
        )
    }

    /// The false-positive half of the reverted rule. "Arcane" carries an anime
    /// label but has an ordinary textless backdrop, and the rule took its logo
    /// away — a card the viewer had no complaint about before.
    func testAnimeLabelledBackdropIsNotTreatedAsTitled() {
        XCTAssertFalse(
            PosterCardPresentation.titleBearingArtwork(for: animeEpisode())
                .contains(.remote(url("https://example.test/series-backdrop.jpg")))
        )
    }

    /// Recognised-by-provider-id was the wider half of the same test, and is
    /// equally not evidence about the picture.
    func testAnimeProviderIDBackdropIsNotTreatedAsTitled() {
        let byID = MediaItem(
            id: "e", title: "Episode 7", kind: .episode,
            fallbackArtworkURL: url("https://example.test/b.jpg"),
            providerIDs: ["AniList": "12345"]
        )
        XCTAssertFalse(
            PosterCardPresentation.titleBearingArtwork(for: byID)
                .contains(.remote(url("https://example.test/b.jpg")))
        )
    }

    /// Live action was never affected, and still isn't — the rule that survives
    /// is about slots, and a backdrop slot is a backdrop slot either way.
    func testLiveActionBackdropIsUnaffected() {
        let liveAction = MediaItem(
            id: "e", title: "Episode 7", kind: .episode,
            genres: ["Drama"],
            fallbackArtworkURL: url("https://example.test/series-backdrop.jpg")
        )
        XCTAssertFalse(
            PosterCardPresentation.titleBearingArtwork(for: liveAction)
                .contains(.remote(url("https://example.test/series-backdrop.jpg")))
        )
    }

    /// What does survive: an anime's *poster* still names itself, exactly as a
    /// live-action one does. The slot rule is unchanged by the revert.
    func testAnimePosterIsStillTitleBearing() {
        let withPoster = MediaItem(
            id: "e", title: "Episode 7", kind: .episode,
            genres: ["Anime"],
            seriesPosterURL: url("https://example.test/series-poster.jpg")
        )
        XCTAssertTrue(
            PosterCardPresentation.titleBearingArtwork(for: withPoster)
                .contains(.remote(url("https://example.test/series-poster.jpg")))
        )
    }
}

/// Continue Watching draws the show's logo over the show's picture, so it wants a
/// picture with no lettering in it. Since no metadata field says whether a given
/// backdrop has words baked in, the card asks for art that is textless by
/// construction instead of guessing — these pin how that answer is used.
final class TextlessBackdropPreferenceTests: XCTestCase {

    private func url(_ s: String) -> URL { URL(string: s)! }

    private var ladder: [ArtworkReference] {
        [
            .remote(url("https://server.test/backdrop.jpg")),
            .remote(url("https://server.test/poster.jpg")),
        ]
    }

    /// No answer yet is the common case on a cold launch, and must cost nothing:
    /// the card falls back to exactly the ladder it had before.
    func testNoTextlessAnswerLeavesTheLadderUntouched() {
        XCTAssertEqual(PosterCardPresentation.preferringTextless(nil, over: ladder), ladder)
    }

    /// The clean picture leads, and the server's art stays behind it — "textless"
    /// describes the URL we resolved, not a promise that it loads, and a blank
    /// card is worse than a doubled title.
    func testTextlessLeadsButServerArtIsKeptAsBackup() {
        let clean = url("https://tmdb.test/textless.jpg")
        let ordered = PosterCardPresentation.preferringTextless(clean, over: ladder)
        XCTAssertEqual(ordered.first, .remote(clean))
        XCTAssertEqual(ordered.count, ladder.count + 1)
        for reference in ladder {
            XCTAssertTrue(ordered.contains(reference), "dropped \(reference)")
        }
    }

    /// The resolved backdrop is sometimes the very picture the server was already
    /// serving. Naming it twice would make the retry loop try it twice before
    /// moving on, turning one dead URL into two wasted passes.
    func testAnAnswerAlreadyInTheLadderIsNotListedTwice() {
        let shared = url("https://server.test/backdrop.jpg")
        let ordered = PosterCardPresentation.preferringTextless(shared, over: ladder)
        XCTAssertEqual(ordered.first, .remote(shared))
        XCTAssertEqual(ordered.count, ladder.count)
        XCTAssertEqual(ordered.filter { $0 == .remote(shared) }.count, 1)
    }
}

/// Continue Watching is one card per show, so the store has to answer per show.
@MainActor
final class TextlessBackdropStoreKeyTests: XCTestCase {

    /// Keying an episode by its own id would ask the router once per episode for
    /// one answer that belongs to the series — and would miss the cache every
    /// time the viewer advanced an episode.
    func testEpisodesAreKeyedByTheirSeries() {
        let first = MediaItem(id: "ep1", title: "E1", kind: .episode, seriesID: "show")
        let second = MediaItem(id: "ep2", title: "E2", kind: .episode, seriesID: "show")
        XCTAssertEqual(TextlessBackdropStore.key(for: first), TextlessBackdropStore.key(for: second))
        var differentSeries = first
        differentSeries.seriesID = "other-show"
        XCTAssertNotEqual(TextlessBackdropStore.key(for: first), TextlessBackdropStore.key(for: differentSeries))
    }

    /// An episode with no series id still has to key to something stable.
    func testAnOrphanEpisodeFallsBackToItsOwnID() {
        let orphan = MediaItem(id: "ep1", title: "E1", kind: .episode)
        var another = orphan
        another.id = "ep2"
        XCTAssertNotEqual(TextlessBackdropStore.key(for: orphan), TextlessBackdropStore.key(for: another))
    }

    /// A movie or series already *is* the show, so it keys to itself.
    func testAMovieKeysToItself() {
        let movie = MediaItem(id: "m1", title: "Movie", kind: .movie)
        var another = movie
        another.id = "m2"
        XCTAssertNotEqual(TextlessBackdropStore.key(for: movie), TextlessBackdropStore.key(for: another))
    }

    /// Nothing is published until the picture behind it is decoded, so a store
    /// that has not been warmed answers nil rather than a URL a card would have
    /// to wait on.
    func testAnUnwarmedStoreAnswersNothing() {
        let store = TextlessBackdropStore()
        XCTAssertNil(store.backdrop(for: MediaItem(id: "m1", title: "Movie", kind: .movie)))
    }
}

/// When no textless art exists anywhere, the picture we are left with is the
/// server's promotional key art — which is where burned-in titles live.
@MainActor
final class TextlessBackdropSuppressionTests: XCTestCase {

    private func anime() -> MediaItem {
        MediaItem(id: "s1", title: "Some Anime", kind: .series, genres: ["Anime"])
    }

    private func liveAction() -> MediaItem {
        MediaItem(id: "s2", title: "Some Drama", kind: .series, genres: ["Drama"])
    }

    /// The whole point of the tri-state. "Haven't heard back" must never license
    /// taking a logo away — that is indistinguishable from a slow network, and
    /// acting on it is how a card loses a logo it should have kept.
    func testAnUnansweredShowKeepsItsLogo() {
        let store = TextlessBackdropStore()
        XCTAssertFalse(store.suppressesLogo(for: anime()))
    }

    /// Live action is out of scope whatever its artwork situation, so the mass
    /// logo loss from the reverted genre rule cannot recur through this path.
    func testLiveActionKeepsItsLogoEvenWithNoTextlessArt() {
        let store = TextlessBackdropStore()
        store.recordForTesting(.none, for: liveAction())
        XCTAssertFalse(store.suppressesLogo(for: liveAction()))
    }

    /// A show with clean art keeps its logo — this is the condition that protects
    /// Arcane, which the genre test alone got wrong.
    func testAnimeWithTextlessArtKeepsItsLogo() {
        let store = TextlessBackdropStore()
        store.recordForTesting(.available(URL(string: "https://tmdb.test/clean.jpg")!), for: anime())
        XCTAssertFalse(store.suppressesLogo(for: anime()))
    }

    /// Both conditions together: the narrow case the row actually has.
    func testAnimeWithNoTextlessArtAnywhereDropsItsLogo() {
        let store = TextlessBackdropStore()
        store.recordForTesting(.none, for: anime())
        XCTAssertTrue(store.suppressesLogo(for: anime()))
    }

    /// The answer is derived, never memoized. An outcome only moves from unknown
    /// to conclusive and never back, so this cannot oscillate — and memoizing it
    /// would freeze a first-encounter guess, which is what left a newly seen show
    /// showing a doubled title for the whole session.
    func testALateAnswerIsAdoptedRatherThanFrozenOut() {
        let store = TextlessBackdropStore()
        XCTAssertFalse(store.suppressesLogo(for: anime()), "nothing known yet")
        store.recordForTesting(.none, for: anime())
        XCTAssertTrue(
            store.suppressesLogo(for: anime()),
            "the conclusive answer must be used the moment it exists"
        )
    }
}

/// The whole value of persisting these answers is that they are present on the
/// FIRST frame. Without it the row's first screenful renders before the router
/// can reply, paints the server's titled art, memoizes "keep the logo", and then
/// holds that for the session — correcting only when scrolling far enough tears
/// the card down and rebuilds it, which is what made the fault look like it was
/// fixing itself at random.
@MainActor
final class TextlessBackdropIndexTests: XCTestCase {

    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("textless-index-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func anime(_ id: String) -> MediaItem {
        MediaItem(id: id, title: "Anime \(id)", kind: .series, genres: ["Anime"])
    }

    /// A conclusive miss survives a relaunch, so the second launch suppresses the
    /// logo on its first frame instead of a scroll later.
    func testAConclusiveMissIsKnownOnTheNextLaunchsFirstFrame() async throws {
        let index = TextlessBackdropIndex(directory: directory)
        let first = TextlessBackdropStore(store: index)
        first.recordForTesting(.none, for: anime("s1"))
        try await index.flushForTesting()

        let relaunched = TextlessBackdropStore(store: TextlessBackdropIndex(directory: directory))
        XCTAssertTrue(
            relaunched.suppressesLogo(for: anime("s1")),
            "the answer must be readable synchronously, before any async work can run"
        )
    }

    /// The URL survives too, so the card leads with clean art from frame one
    /// rather than painting the server's titled art and pinning it.
    func testAResolvedBackdropIsKnownOnTheNextLaunchsFirstFrame() async throws {
        let url = URL(string: "https://tmdb.test/clean.jpg")!
        let index = TextlessBackdropIndex(directory: directory)
        let first = TextlessBackdropStore(store: index)
        first.recordForTesting(.available(url), for: anime("s2"))
        try await index.flushForTesting()

        let relaunched = TextlessBackdropStore(store: TextlessBackdropIndex(directory: directory))
        XCTAssertEqual(relaunched.backdrop(for: anime("s2")), url)
        XCTAssertFalse(relaunched.suppressesLogo(for: anime("s2")))
    }

    /// Nothing on disk is still "not answered", never a conclusive miss — the
    /// distinction the whole design rests on.
    func testAnEmptyIndexAnswersUnknownRatherThanNone() {
        let store = TextlessBackdropStore(store: TextlessBackdropIndex(directory: directory))
        XCTAssertNil(store.backdrop(for: anime("s3")))
        XCTAssertFalse(store.suppressesLogo(for: anime("s3")))
    }

    /// A corrupt file must degrade to "unknown" and re-resolve, not crash and not
    /// be read as a miss that silently strips logos.
    func testACorruptIndexIsTreatedAsUnknown() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data("not json".utf8).write(to: directory.appendingPathComponent("index.json"))
        let store = TextlessBackdropStore(store: TextlessBackdropIndex(directory: directory))
        XCTAssertFalse(store.suppressesLogo(for: anime("s4")))
    }

    func testBlockedDiskWriteKeepsMainActorResponsiveAndCoalescesNewerAnswers() async throws {
        let writer = BackdropIndexWriterProbe(blockFirst: true)
        defer { writer.release.signal() }
        let index = TextlessBackdropIndex(directory: directory, writeData: writer.write)
        index.save(.none, for: "first")
        await fulfillment(of: [writer.started], timeout: 3)
        let newest = URL(string: "https://fixture.invalid/newest.jpg")!
        for value in 0..<100 {
            index.save(.none, for: "show-\(value)")
        }
        index.save(.available(newest), for: "first")
        XCTAssertEqual(index.load()["first"], .available(newest))
        writer.release.signal()
        try await index.flushForTesting()

        XCTAssertFalse(writer.snapshot.wroteOnMainThread)
        XCTAssertFalse(writer.snapshot.timedOut, "The main actor must run while the writer is blocked.")
        XCTAssertEqual(writer.snapshot.writes, 2, "Keep one in-flight write and coalesce the pending changes.")
        let relaunched = TextlessBackdropIndex(directory: directory)
        XCTAssertEqual(relaunched.load()["first"], .available(newest))
        XCTAssertEqual(relaunched.load().count, 101)
    }

    func testWriteFailureKeepsAnswersAndRetriesOnlyWhenRequested() async throws {
        let writer = BackdropIndexWriterProbe(failFirst: true)
        let index = TextlessBackdropIndex(directory: directory, writeData: writer.write)
        index.save(.none, for: "saved")
        do {
            try await index.flushForTesting()
            XCTFail("A failed write must be reported.")
        } catch {
            XCTAssertEqual((error as NSError).code, CocoaError.fileWriteNoPermission.rawValue)
        }
        XCTAssertEqual(writer.snapshot.writes, 1)
        XCTAssertEqual(index.load()["saved"], TextlessBackdropStore.Outcome.none)
        try await index.flushForTesting()
        XCTAssertEqual(writer.snapshot.writes, 2)
        XCTAssertEqual(TextlessBackdropIndex(directory: directory).load()["saved"], TextlessBackdropStore.Outcome.none)
    }

    func testAsynchronousPersistenceRetainsTheEntryBudget() async throws {
        let index = TextlessBackdropIndex(directory: directory)
        for value in 0..<500 { index.save(.none, for: "show-\(value)") }
        try await index.flushForTesting()
        XCTAssertEqual(index.load().count, 400)
        XCTAssertEqual(TextlessBackdropIndex(directory: directory).load().count, 400)
    }
}

private final class BackdropIndexWriterProbe: @unchecked Sendable {
    struct State {
        var writes = 0
        var wroteOnMainThread = false
        var timedOut = false
    }
    let started = XCTestExpectation(description: "Background index writer started")
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var state = State()
    private let blockFirst: Bool
    private let failFirst: Bool

    init(blockFirst: Bool = false, failFirst: Bool = false) {
        self.blockFirst = blockFirst
        self.failFirst = failFirst
    }

    var snapshot: State { lock.withLock { state } }

    func write(_ data: Data, to url: URL) throws {
        let first = lock.withLock {
            state.writes += 1
            state.wroteOnMainThread = state.wroteOnMainThread || Thread.isMainThread
            return state.writes == 1
        }
        if first && failFirst { throw CocoaError(.fileWriteNoPermission) }
        if first && blockFirst {
            started.fulfill()
            let timedOut = release.wait(timeout: .now() + 5) == .timedOut
            lock.withLock { state.timedOut = timedOut }
        }
        try data.write(to: url, options: .atomic)
    }
}

/// A card must know which picture to draw before it draws one. Textless art is
/// this feature's primary source and the server's art is its fallback, so
/// painting the server's first and correcting later has the relationship
/// backwards — and left a newly seen show visibly wrong until a scroll happened
/// to rebuild the card.
@MainActor
final class TextlessAnswerReadinessTests: XCTestCase {

    private func directory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func show() -> MediaItem {
        MediaItem(id: "s1", title: "Anime", kind: .series, genres: ["Anime"])
    }

    /// A show nobody has looked up yet is not ready, so the card waits rather than
    /// committing to art it may be about to replace.
    func testAnUnknownShowIsNotReady() {
        let store = TextlessBackdropStore(store: TextlessBackdropIndex(directory: directory()))
        XCTAssertFalse(store.hasAnswer(for: show()))
    }

    /// "There is none" is an answer. The card can proceed straight to the
    /// server's art, which is exactly what the fallback is for.
    func testAConclusiveMissCountsAsAnAnswer() {
        let store = TextlessBackdropStore(store: TextlessBackdropIndex(directory: directory()))
        store.recordForTesting(.none, for: show())
        XCTAssertTrue(store.hasAnswer(for: show()))
    }

    /// The path that has to cost nothing: on every launch after a show's first
    /// appearance the answer is read back from disk synchronously, so the card is
    /// ready on its first frame and never shows a placeholder at all.
    func testAPreviouslyAnsweredShowIsReadyOnTheFirstFrame() async throws {
        let directory = directory()
        let index = TextlessBackdropIndex(directory: directory)
        let first = TextlessBackdropStore(store: index)
        first.recordForTesting(.available(URL(string: "https://tmdb.test/clean.jpg")!), for: show())
        try await index.flushForTesting()

        let relaunched = TextlessBackdropStore(store: TextlessBackdropIndex(directory: directory))
        XCTAssertTrue(
            relaunched.hasAnswer(for: show()),
            "the answer must be readable before any async work can run"
        )
    }

    /// A card waiting on a show is woken when the answer lands. Without this the
    /// answer reaches a dictionary no view is watching, and the card goes on
    /// drawing what it chose before the answer existed.
    func testAWaitingCardIsWokenWhenTheAnswerArrives() async {
        let store = TextlessBackdropStore(store: TextlessBackdropIndex(directory: directory()))
        let waiting = Task { await store.answerSettled(for: show()) }
        // Let the waiter register before the answer lands.
        await Task.yield()
        store.recordForTesting(.none, for: show())
        await waiting.value
        XCTAssertTrue(store.hasAnswer(for: show()))
    }

    /// Already-answered shows must not suspend at all, or every card on a warm
    /// launch would wait a turn for nothing.
    func testAnAlreadyAnsweredShowDoesNotSuspend() async {
        let store = TextlessBackdropStore(store: TextlessBackdropIndex(directory: directory()))
        store.recordForTesting(.none, for: show())
        await store.answerSettled(for: show())
    }
}
