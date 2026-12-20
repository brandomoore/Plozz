#if os(iOS)
import CoreModels
import CoreText
@testable import CoreUI
import FeatureLiveTVCore
import FeatureHomeCore
@testable import SeerService
@testable import FeatureSettings
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import AppShelliOS
@testable import FeatureLiveTV
@testable import FeaturePlayback

@MainActor
final class MobileHomeAndMultiviewPresentationTests: XCTestCase {
    func testInPlayerGuideAlignsItsHeaderWithoutPaintingOverThePlayerSurface() async throws {
        let model = LiveTVPrototypeModel(now: Date(), channels: Array(LiveTVPrototypeModel().channels.prefix(4)))
        let imports = LiveTVPrototypeImportModel()
        try await withWindow { window, host in
            host.safeAreaRegions = []
            for (width, height, typeSize) in [
                (CGFloat(844), CGFloat(280), DynamicTypeSize.large),
                (1194, 380, .large), (844, 320, .xxxLarge)
            ] {
                window.frame.size = CGSize(width: width, height: height)
                var standaloneHeaderY: [Bool: CGFloat] = [:]
                for embedded in [false, true] {
                    for reducedTransparency in [false, true] {
                        host.rootView = AnyView(
                            LiveGuideLayoutFixture(model: model, imports: imports, embedded: embedded)
                                .environment(\.themePalette, reducedTransparency ? .light : .dark)
                                .environment(\.colorScheme, .dark)
                                .environment(\.plozzReduceTransparency, reducedTransparency)
                                .environment(\.gradientBackgroundsEnabled, false)
                                .environment(\.dynamicTypeSize, typeSize)
                        )
                        try await settle(window)
                        let image = snapshot(
                            window,
                            name: "live-guide-\(Int(width))-\(typeSize)-embedded-\(embedded)-opaque-\(reducedTransparency)"
                        )
                        let header = try textFrame(
                            typeSize == .xxxLarge ? "Chan" : "Channels", observations: text(image), size: image.size
                        )
                        let pixels = try rgbaPixels(image)
                        let imageWidth = try XCTUnwrap(image.cgImage).width
                        let sampleX = Int((header.minX - 4) * image.scale)
                        let columns = Int(header.minX * image.scale)..<Int(header.maxX * image.scale)
                        // OCR locates the label; pixel ink, not Vision's approximate box, measures its inset.
                        let inkRows = (Int((header.minY - 4) * image.scale)..<Int((header.maxY + 4) * image.scale))
                            .filter { row in
                                let reference = (row * imageWidth + sampleX) * 4
                                return columns.contains { column in
                                    let offset = (row * imageWidth + column) * 4
                                    return (0..<3).contains {
                                        abs(Int(pixels[offset + $0]) - Int(pixels[reference + $0])) > 40
                                    }
                                }
                            }
                        let headerTop = CGFloat(try XCTUnwrap(inkRows.first)) / image.scale
                        XCTAssertLessThan(header.minX, width * 0.15, "The guide must start at the card's leading edge.")
                        if embedded {
                            XCTAssertEqual(
                                try XCTUnwrap(standaloneHeaderY[reducedTransparency]) - headerTop, PrototypeLayout.guideInset,
                                accuracy: 1 / image.scale, "Only the redundant standalone top inset should be removed."
                            )
                            XCTAssertLessThan(
                                headerTop - LiveGuideLayoutFixture.inset,
                                UIFontMetrics(forTextStyle: .caption1).scaledValue(
                                    for: PrototypeLayout.rulerHeight,
                                    compatibleWith: UITraitCollection(
                                        preferredContentSizeCategory: typeSize == .xxxLarge ? .extraExtraExtraLarge : .large
                                    )
                                ) / 2,
                                "The embedded ruler must not retain the standalone guide's top inset."
                            )
                        } else {
                            standaloneHeaderY[reducedTransparency] = headerTop
                        }
                        let referenceOffset = (Int(height / 2 * image.scale) * imageWidth + Int(4 * image.scale)) * 4
                        let backdrop = Array(pixels[referenceOffset..<(referenceOffset + 3)])
                        XCTAssertGreaterThan(backdrop[0], 200)
                        XCTAssertLessThan(backdrop[1], 100)
                        if embedded {
                            let gridX = Int((width - LiveGuideLayoutFixture.inset - 2) * image.scale)
                            let gridY = Int(height / 2 * image.scale)
                            let gridOffset = (gridY * imageWidth + gridX) * 4
                            for (component, expected) in backdrop.enumerated() {
                                XCTAssertEqual(Double(pixels[gridOffset + component]), Double(expected), accuracy: 3,
                                               "The embedded grid must not add the standalone guide's background.")
                            }
                        }
                    }
                }
            }
        }
    }

    func testArtworkPresetGroupsFitPhoneTabletAndAccessibleLayouts() async throws {
        let app = PlozziOSAppModel()
        let original = app.settings.cardStyle.artwork
        defer { app.settings.cardStyle.artwork = original }
        app.settings.cardStyle.artwork = .default
        try await withWindow { window, host in
            for (width, typeSize) in [
                (CGFloat(320), DynamicTypeSize.large), (390, .large), (768, .large),
                (1024, .large), (320, .accessibility3)
            ] {
                window.frame.size = CGSize(width: width, height: typeSize.isAccessibilitySize ? 2600 : 1100)
                host.rootView = AnyView(
                    NavigationStack {
                        PlozziOSArtworkSettingsView(
                            appModel: app, cardStyle: app.settings.cardStyle, canManageProviders: true
                        )
                    }
                    .environment(\.themePalette, .dark)
                    .environment(\.colorScheme, .dark)
                    .environment(\.horizontalSizeClass, width < 600 ? .compact : .regular)
                    .environment(\.dynamicTypeSize, typeSize)
                )
                try await settle(window)
                let image = snapshot(window, name: "artwork-preset-groups-\(Int(width))-\(typeSize)")
                let observations = try text(image, maximumCandidates: 1)
                let copy = observations.map(\.candidate.string).joined(separator: " ")
                    .replacingOccurrences(of: "- ", with: "")
                for word in ["Choose", "posters", "backgrounds", "logos", "Recommended", "library", "metadata", "Customize"] {
                    XCTAssertTrue(copy.localizedCaseInsensitiveContains(word), copy)
                }
                let heading = try textFrame("Choose", observations: observations, size: image.size)
                let first = try textFrame(
                    typeSize.isAccessibilitySize ? "Recom" : "Recommended",
                    observations: observations, size: image.size
                )
                let last = try textFrame("providers", observations: observations, size: image.size)
                let customize = try textFrame("Customize", observations: observations, size: image.size)
                XCTAssertLessThan(heading.maxY, first.minY)
                XCTAssertGreaterThan(customize.minY - last.maxY, 24)
            }
        }
    }

    func testArtworkScopeNamesAndValuesFitPhoneTabletAndAccessibleLayouts() async throws {
        let app = PlozziOSAppModel()
        let original = app.settings.cardStyle.artwork
        defer { app.settings.cardStyle.artwork = original }
        app.settings.cardStyle.artwork = .default
        app.settings.cardStyle.artwork.setOverride(.online, for: .home)
        try await withWindow { window, host in
            for (width, typeSize, direction) in [
                (CGFloat(320), DynamicTypeSize.large, LayoutDirection.leftToRight), (390, .large, .leftToRight),
                (768, .large, .leftToRight), (1024, .large, .leftToRight),
                (320, .accessibility3, .leftToRight), (390, .large, .rightToLeft)
            ] {
                window.frame.size = CGSize(width: width, height: typeSize.isAccessibilitySize ? 2400 : 1500)
                host.rootView = AnyView(
                    NavigationStack {
                        ArtworkCustomizationView(cards: app.settings.cardStyle)
                    }
                    .environment(\.themePalette, .dark)
                    .environment(\.colorScheme, .dark)
                    .environment(\.horizontalSizeClass, width < 600 ? .compact : .regular)
                    .environment(\.dynamicTypeSize, typeSize)
                    .environment(\.layoutDirection, direction)
                )
                try await settle(window)
                let image = snapshot(window, name: "artwork-scopes-\(Int(width))-\(typeSize)-\(direction)")
                let observations = try text(image, maximumCandidates: 1)
                let copy = observations.map(\.candidate.string).joined(separator: " ")
                for word in ["Showcase", "hero", "Other", "Home", "rows", "Library", "Metadata", "providers"] {
                    XCTAssertTrue(copy.contains(word), copy)
                    let rect = try textFrame(word, observations: observations, size: image.size)
                    XCTAssertGreaterThan(rect.minX, 0)
                    XCTAssertLessThan(rect.maxX, image.size.width)
                }
                XCTAssertTrue(copy.uppercased().contains("LIBRARIES"), copy)
                XCTAssertFalse(copy.contains("Recommended hero"), copy)
                XCTAssertFalse(copy.contains("…"), copy)
            }
        }
    }

    func testCustomizationPagesUseSolidThemeBackgroundsEvenWithGradientsEnabled() async throws {
        let app = PlozziOSAppModel()
        try await withWindow { window, host in
            for palette in [ThemePalette.dark, .light, .pureBlack] {
                for width in [CGFloat(390), CGFloat(768)] {
                    for artwork in [true, false] {
                        window.frame.size = CGSize(width: width, height: 900)
                        window.overrideUserInterfaceStyle = palette.isLight ? .light : .dark
                        host.rootView = AnyView(
                            NavigationStack {
                                Group {
                                    if artwork {
                                        ArtworkCustomizationView(cards: app.settings.cardStyle)
                                    } else {
                                        CardCaptionCustomizationView(cards: app.settings.cardStyle)
                                    }
                                }
                            }
                            .background(Color(uiColor: .magenta))
                            .environment(\.themePalette, palette)
                            .environment(\.colorScheme, palette.isLight ? .light : .dark)
                            .environment(\.gradientBackgroundsEnabled, true)
                            .environment(\.horizontalSizeClass, width < 600 ? .compact : .regular)
                        )
                        try await settle(window)
                        let image = snapshot(
                            window, name: "customization-surface-\(Int(width))-\(palette.isLight)-\(artwork)"
                        )
                        let cg = try XCTUnwrap(image.cgImage)
                        let bytes = try rgbaPixels(image)
                        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
                        XCTAssertTrue(UIColor(palette.settingsBackground).getRed(
                            &red, green: &green, blue: &blue, alpha: &alpha
                        ))
                        for y: CGFloat in [100, 320, 600] {
                            let index = (Int(y * image.scale) * cg.width + Int(4 * image.scale)) * 4
                            for (channel, expected) in [red, green, blue, alpha].enumerated() {
                                XCTAssertEqual(
                                    CGFloat(bytes[index + channel]) / 255, expected, accuracy: 0.015,
                                    "The page and navigation margins must stay opaque and uniform, not show an ambient gradient."
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    func testMobilePosterTitlesFitMoreTextAndScaleWithDynamicType() async throws {
        let artwork = try await posterArtwork()
        let title = "The Long Journey Home"
        let regular = PlozzMetrics.touch(density: .standard)
        XCTAssertEqual(regular.posterTitleFontSize, 13)
        XCTAssertEqual(regular.posterSubtitleFontSize, 12)
        let newFont = UIFont.systemFont(ofSize: regular.posterTitleFontSize, weight: .semibold)
        let oldFont = UIFont.systemFont(ofSize: regular.cardTitleFontSize, weight: .semibold)
        let newWidth = (title as NSString).size(withAttributes: [.font: newFont]).width
        let oldWidth = (title as NSString).size(withAttributes: [.font: oldFont]).width
        let availableWidth = ceil((newWidth + oldWidth) / 2)
        XCTAssertLessThan(newWidth, availableWidth)
        XCTAssertGreaterThan(oldWidth, availableWidth, "The same slot would truncate with the previous typography.")
        try await withWindow { window, host in
            for width in [CGFloat(390), 768] {
                for style in [CardStyle.borderless, .framed] {
                    var regularHeight: CGFloat = 0
                    for typeSize in [DynamicTypeSize.large, .accessibility3] {
                        let metrics = PlozzMetrics.touch(density: .standard, dynamicTypeSize: typeSize)
                        let name = typeSize.isAccessibilitySize ? "Journey" : title
                        let inset = metrics.posterCaptionInset
                            + (style == .borderless ? metrics.borderlessCardSideMargin : metrics.cardInset)
                        let cardWidth = typeSize.isAccessibilitySize ? min(width - 64, 260) : availableWidth + 2 * inset
                        window.frame.size = CGSize(width: width, height: 850)
                        host.rootView = AnyView(
                            PosterCardView(
                                item: MediaItem(id: "poster-type", title: name, kind: .movie, posterURL: artwork),
                                enablesAsyncArtworkFallback: false, action: {}
                            )
                            .frame(width: cardWidth)
                            .padding(22)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(Color.black)
                            .environment(\.plozzMetrics, metrics)
                            .environment(\.dynamicTypeSize, typeSize)
                            .environment(\.plozzCardStyle, style)
                            .environment(\.plozzCardCaptionSettings, .default)
                            .environment(\.themePalette, .dark)
                        )
                        try await settle(window)
                        let image = snapshot(window, name: "poster-type-\(Int(width))-\(style)-\(typeSize)")
                        let frame = try textFrame(name, observations: text(image), size: image.size)
                        XCTAssertLessThanOrEqual(frame.maxX, 22 + cardWidth)
                        if typeSize.isAccessibilitySize {
                            XCTAssertGreaterThan(frame.height, regularHeight * 1.5)
                            XCTAssertGreaterThan(metrics.posterSubtitleFontSize, regular.posterSubtitleFontSize)
                        } else {
                            regularHeight = frame.height
                        }
                    }
                }
            }
        }
    }

    func testEpisodePlaceholderNamesStayReadableUnderSpoilerAndUpcomingTreatments() async throws {
        try await withWindow { window, host in
            for mode in [SpoilerSettings.Mode.blur, .placeholder] {
                for upcoming in [false, true] {
                    var episode = MediaItem(
                        id: "episode-placeholder", title: "Secret Ending", kind: .episode, episodeNumber: 5
                    )
                    if upcoming { episode.scheduledAirDate = Date().addingTimeInterval(86_400) }
                    window.frame.size = CGSize(width: 768, height: 600)
                    host.rootView = AnyView(
                        EpisodeColumnCard(
                            item: episode, spoilerSettings: SpoilerSettings(isEnabled: true, mode: mode),
                            action: {}
                        )
                        .padding(22)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(Color.black)
                        .environment(\.themePalette, .dark)
                        .environment(\.plozzMetrics, .standard)
                        .environment(\.plozzCardCaptionsHidden, true)
                    )
                    try await waitForArtworkFallbackTitles(["Episode 5"], in: window)
                    let image = snapshot(window, name: "episode-placeholder-\(mode)-\(upcoming)")
                    let observations = try text(image)
                    _ = try textFrame("Episode 5", observations: observations, size: image.size)
                    XCTAssertFalse(observations.contains { $0.candidate.string.contains("Secret") })
                }
            }
        }
    }

    func testRejectedArtworkAndSpoilerPlaceholdersKeepSafeNames() async throws {
        let rejected = try await posterArtwork(size: CGSize(width: 450, height: 100))
        // Wide container artwork is valid; only media posters reject this aspect ratio.
        let folder = MediaItem(id: "missing-folder", title: "Family", kind: .folder)
        let movie = MediaItem(id: "rejected-movie", title: "Films", kind: .movie, posterURL: rejected)
        let episode = MediaItem(id: "hidden-episode", title: "Secret Ending", kind: .episode, episodeNumber: 5)
        try await withWindow { window, host in
            for mode in [SpoilerSettings.Mode.blur, .placeholder] {
                window.frame.size = CGSize(width: 390, height: 850)
                host.rootView = AnyView(
                    VStack(spacing: 20) {
                        HStack(spacing: 10) {
                            ForEach([folder, movie]) { item in
                                PosterCardView(item: item, enablesAsyncArtworkFallback: false, action: {})
                                    .frame(width: 140)
                            }
                        }
                        PosterCardView(
                            item: episode, style: .landscape,
                            spoilerSettings: SpoilerSettings(isEnabled: true, mode: mode),
                            enablesAsyncArtworkFallback: false, action: {}
                        )
                        .frame(width: 280)
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(Color.black)
                    .environment(\.themePalette, .dark)
                    .environment(\.plozzCardStyle, .borderless)
                    .environment(\.plozzCardCaptionsHidden, true)
                    .environment(\.plozzMetrics, .touch(density: .standard))
                )
                try await waitForArtworkFallbackTitles(["Films", "Episode 5"], in: window)
                let image = snapshot(window, name: "rejected-and-spoiler-placeholders-\(mode)")
                let observations = try text(image)
                for name in ["Family", "Films", "Episode 5"] {
                    _ = try textFrame(name, observations: observations, size: image.size)
                }
                XCTAssertFalse(observations.contains { $0.candidate.string.contains("Secret") })
            }
        }
    }

    func testArtlessCardsKeepNamesWhenLabelsAreHidden() async throws {
        let artwork = try await posterArtwork()
        let items = [
            MediaItem(id: "folder", title: "Family", kind: .folder),
            MediaItem(id: "movie", title: "Films", kind: .movie),
            MediaItem(id: "artwork", title: "Cover", kind: .movie, posterURL: artwork)
        ]
        try await withWindow { window, host in
            for width in [CGFloat(320), 390, 768, 1024] {
                for style in [CardStyle.borderless, .framed] {
                    for hidden in [true, false] {
                        let cardWidth = min(160, (width - 64) / 3)
                        window.frame.size = CGSize(width: width, height: 600)
                        host.rootView = AnyView(
                            HStack(alignment: .top, spacing: 10) {
                                ForEach(items) { item in
                                    PosterCardView(item: item, enablesAsyncArtworkFallback: false, action: {})
                                        .frame(width: cardWidth)
                                }
                            }
                            .padding(22)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(Color.black)
                            .environment(\.themePalette, .dark)
                            .environment(\.plozzCardStyle, style)
                            .environment(\.plozzCardCaptionsHidden, hidden)
                            .environment(\.plozzMetrics, .touch(density: .standard))
                        )
                        try await settle(window)
                        let image = snapshot(window, name: "placeholder-names-\(Int(width))-\(style)-\(hidden)")
                        let observations = try text(image)
                        let artCenter = 22 + 2 * (cardWidth + 10) + cardWidth / 2
                        let art = try XCTUnwrap(posterRuns(image, axis: .vertical, at: artCenter).first)
                        for name in ["Family", "Films"] {
                            let label = try textFrame(name, observations: observations, size: image.size)
                            if hidden {
                                XCTAssertGreaterThan(label.minY, CGFloat(art.lowerBound))
                                XCTAssertLessThan(label.maxY, CGFloat(art.upperBound),
                                                  "Fallback names belong inside the unchanged artwork slot.")
                            } else {
                                XCTAssertGreaterThan(label.minY, CGFloat(art.upperBound),
                                                     "Visible captions must not be repeated inside placeholders.")
                            }
                        }
                        XCTAssertEqual(observations.contains { $0.candidate.string.contains("Cover") }, !hidden)
                    }
                }
            }
        }
    }

    func testPosterAndContinueWatchingRenderMatchingTwelvePointCorners() async throws {
        let artwork = try await posterArtwork()
        let item = MediaItem(
            id: "matching-corners", title: "Movie Title", kind: .movie,
            runtime: 1800, posterURL: artwork, backdropURL: artwork
        )
        try await withWindow { window, host in
            for width in [CGFloat(320), 390, 768, 1024] {
                let base = PlozzMetrics.touch(density: .standard)
                let posters = PlozziOSHomeRailLayout<EmptyView>.posterMetrics(
                    in: width, inset: width < 600 ? 22 : 36,
                    metrics: base, cardStyle: .borderless
                )
                window.frame.size = CGSize(width: width, height: 900)
                host.rootView = AnyView(
                    VStack(alignment: .leading, spacing: 32) {
                        PosterCardView(item: item, style: .poster, action: {})
                            .frame(width: posters.posterWidth)
                            .environment(\.plozzMetrics, posters)
                        PosterCardView(item: item, style: .landscape, showsResumeChip: true, action: {})
                            .frame(width: base.continueWatchingWidth)
                            .environment(\.plozzMetrics, base)
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(red: 0.8, green: 0.12, blue: 0.48))
                            .frame(width: 100, height: 64)
                            .plozzMediaEdge(cornerRadius: 12)
                    }
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Color.black)
                    .environment(\.themePalette, .dark)
                    .environment(\.plozzCardStyle, .borderless)
                    .environment(\.plozzCardCaptionsHidden, true)
                )
                try await settle(window)
                for _ in 0..<15 {
                    if try posterRuns(snapshot(window), axis: .vertical, at: 64).filter({ $0.count > 40 }).count == 3 {
                        break
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
                let image = snapshot(window, name: "matching-media-corners-\(Int(width))")
                let artworkRows = try posterRuns(image, axis: .vertical, at: 64).filter { $0.count > 40 }
                XCTAssertEqual(artworkRows.count, 3, "Both loaded cards and the reference must render.")
                guard artworkRows.count == 3 else { continue }
                var profiles: [[Int]] = []
                for row in artworkRows {
                    let straightEdge = try XCTUnwrap(posterRuns(image, at: CGFloat(row.lowerBound + 20)).first)
                    let profile = try [1, 2, 4, 6].map { offset in
                        let edge = try XCTUnwrap(posterRuns(image, at: CGFloat(row.lowerBound + offset)).first)
                        return edge.lowerBound - straightEdge.lowerBound
                    }
                    profiles.append(profile)
                }
                for profile in profiles.prefix(2) {
                    for (actual, reference) in zip(profile, profiles[2]) {
                        XCTAssertEqual(Double(actual), Double(reference), accuracy: 1,
                                       "The visible artwork must use 12pt, not the framed card's outer radius.")
                    }
                }
            }
        }
    }

    func testMobileCaptionsStayCloseToTheArtworkLeadingEdge() async throws {
        let artwork = try await posterArtwork()
        let item = MediaItem(
            id: "caption-leading-edge", title: "Movie", kind: .movie,
            posterURL: artwork, backdropURL: artwork
        )
        try await withWindow { window, host in
            for width in [CGFloat(320), 390, 768, 1024] {
                for cardStyle in [CardStyle.borderless, .framed] {
                    for shape in [PosterCardView.Style.poster, .landscape] {
                        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                            let metrics = PlozzMetrics.touch(density: .standard)
                            let slot = shape == .poster ? min(200, width / 2) :
                                metrics.cardSlotWidth(for: .landscape, cardStyle: cardStyle)
                            window.frame.size = CGSize(width: width, height: 600)
                            host.rootView = AnyView(
                                PosterCardView(
                                    item: item, style: shape, enablesAsyncArtworkFallback: false, action: {}
                                )
                                .frame(width: slot)
                                .padding(22)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .background(Color.black)
                                .environment(\.themePalette, .dark)
                                .environment(\.plozzCardStyle, cardStyle)
                                .environment(\.plozzCardCaptionsHidden, false)
                                .environment(\.plozzMetrics, metrics)
                                .environment(\.layoutDirection, direction)
                            )
                            try await settle(window)
                            let image = snapshot(
                                window, name: "caption-leading-\(Int(width))-\(cardStyle)-\(shape)-\(direction)"
                            )
                            let center = direction == .leftToRight ? 22 + slot / 2 : width - 22 - slot / 2
                            let rows = try XCTUnwrap(posterRuns(image, axis: .vertical, at: center).first)
                            let columns = try XCTUnwrap(posterRuns(
                                image, at: CGFloat(rows.lowerBound + rows.count / 2)
                            ).first)
                            let caption = try brightTextBounds(
                                image, from: CGFloat(rows.upperBound + 1), to: CGFloat(rows.upperBound + 64)
                            )
                            let inset = direction == .leftToRight ?
                                caption.minX - CGFloat(columns.lowerBound) :
                                CGFloat(columns.upperBound) - caption.maxX
                            XCTAssertEqual(inset, 4, accuracy: 2,
                                           "Caption ink must follow the 4pt leading inset, including RTL.")
                        }
                    }
                }
            }
        }
    }

    func testInlineEpisodeProtectionChangesTheRenderedStillAndCaption() async throws {
        try await checkEpisodeProtection(inHero: false)
    }

    func testEpisodeAndUpNextSkipACachedResizedStillInPlaceholderMode() async throws {
        let size = CGSize(width: 160, height: 90)
        let still = try await posterArtwork(size: size, striped: true)
        let alias = try await posterArtwork(size: size, striped: true,
                                            url: still.appending(queryItems: [.init(name: "maxWidth", value: "320")]))
        let show = try await posterArtwork(size: size)
        let item = MediaItem(id: UUID().uuidString, title: "Next", kind: .episode, posterURL: still,
                             seriesPosterURL: show, fallbackArtworkURL: alias, allowsTitleBasedMetadataMatching: false)
        let spoilers = SpoilerSettings(isEnabled: true, mode: .placeholder)
        let policy = ArtworkPresentationPolicy(area: .episodes, settings: .init(preference: .library))
        let next = UpNextInfo(item: item, showName: Text("Show"), metaLine: nil, thumbnailURLs: [],
                              blurThumbnail: false, spoilerSettings: spoilers)
        try await withWindow { window, host in
            host.safeAreaRegions = []
            window.frame.size = CGSize(width: 320, height: 90)
            host.rootView = AnyView(HStack(spacing: 0) {
                PlozziOSEpisodeStill(item: item, spoilers: spoilers) { Color.black }.frame(width: size.width)
                next.thumbnail(policy: policy) { Color.black }.frame(width: size.width)
            }.environment(\.plozzArtworkSettings, policy.settings))
            window.layoutIfNeeded()
            let image = snapshot(window, name: "Episode and Up Next - protected first frame")
            let pixels = try rgbaPixels(image)
            let width = try XCTUnwrap(image.cgImage).width
            for x in [80, 240] {
                let index = (Int(45 * image.scale) * width + Int(CGFloat(x) * image.scale)) * 4
                XCTAssertGreaterThan(Int(pixels[index]) - Int(pixels[index + 1]), 100, "Expected the show artwork at x=\(x)")
            }
        }
    }

    func testUpcomingInlineEpisodeReleaseStaysReadableWithAndWithoutSpoilers() async throws {
        let app = PlozziOSAppModel()
        let original = app.settings.spoilers.settings
        defer { app.settings.spoilers.settings = original }
        let episode = MediaItem(
            id: "upcoming:fixture:s2e7", title: "The Hidden Room", kind: .episode,
            seasonNumber: 2, episodeNumber: 7,
            backdropURL: try await posterArtwork(size: CGSize(width: 320, height: 180), striped: true),
            scheduledAirDate: try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: Date()))
        )
        try await withWindow { window, host in
            host.safeAreaRegions = []
            window.frame.size = CGSize(width: 390, height: 300)
            for (enabled, mode, captions) in [
                (false, SpoilerSettings.Mode.blur, CardCaptionPreference.show),
                (true, .blur, .show), (true, .placeholder, .hide)
            ] {
                app.settings.spoilers.settings = .init(isEnabled: enabled, mode: mode)
                host.rootView = AnyView(
                    PlozziOSInlineEpisodeEntry(episode: episode, episodes: [episode], onPlay: { _, _ in })
                        .padding(16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(Color.black)
                        .environment(app)
                        .environment(\.colorScheme, .dark)
                        .environment(\.horizontalSizeClass, .compact)
                        .environment(\.plozzCardCaptionSettings, .init(preference: captions))
                )
                try await settle(window)
                let image = snapshot(window, name: "episode-release-\(enabled)-\(mode)")
                let labels = try text(image).map(\.candidate.string).joined(separator: " ")
                XCTAssertTrue(labels.contains("Releases tomorrow"), labels)
                XCTAssertEqual(labels.contains("The Hidden Room"), !enabled, labels)
                if enabled { XCTAssertTrue(labels.contains("Episode 7"), labels) }
                // Sample only the backdrop, above the release badge and inside the card edge.
                let pixels = try rgbaPixels(image)
                let width = try XCTUnwrap(image.cgImage).width
                let row = Int(39 * image.scale) * width
                let green = (45..<130).map { Int(pixels[(row + Int(CGFloat($0) * image.scale)) * 4 + 1]) }
                let contrast = try XCTUnwrap(green.max()) - XCTUnwrap(green.min())
                XCTAssertGreaterThan(contrast, 5, "The show's stripes must remain distinct, not blurred or absent")
                XCTAssertLessThan(contrast, 25, "Upcoming artwork must be dim even with spoilers off")
            }
        }
    }

    func testEpisodeInfoProtectionChangesTheRenderedStillAndSynopsis() async throws {
        try await checkEpisodeProtection(inHero: true)
    }

    private func checkEpisodeProtection(inHero: Bool) async throws {
        let app = PlozziOSAppModel()
        let original = app.settings.spoilers.settings
        defer { app.settings.spoilers.settings = original }
        let size = CGSize(width: 320, height: 180)
        let still = try await posterArtwork(size: size, striped: true)
        var episode = MediaItem(id: "spoiler-fixture", title: "The Hidden Room", kind: .episode,
                                episodeNumber: 4, posterURL: still)
        episode.parentTitle = "Fixture Show"
        episode.overview = "Someone finds the key"
        episode.seriesPosterURL = try await posterArtwork(size: size)
        var started = episode
        started.playedPercentage = 0.5
        var watched = episode
        watched.isPlayed = true
        let blur = SpoilerSettings(isEnabled: true, mode: .blur)
        let placeholder = SpoilerSettings(isEnabled: true, mode: .placeholder)
        try await withWindow { window, host in
            host.safeAreaRegions = []
            window.frame.size = CGSize(width: 390, height: 620)
            for (item, settings, hidesText, hidesStill) in [
                (episode, .default, false, false), (episode, blur, true, true),
                (episode, placeholder, true, true), (started, placeholder, true, false),
                (watched, blur, false, false), (episode, .default, false, false)
            ] {
                app.settings.spoilers.settings = settings
                let presentation = HeroPresentation(item: item, artworkStyle: .compactPortrait, surface: .detail)
                host.rootView = AnyView(
                    Group {
                        if inHero {
                            PlozziOSDetailHeroForeground(
                                item: item, rootItem: item, playableItem: item, sources: [],
                                selectedSourceAccountID: nil, versions: [], selectedVersionID: nil,
                                onSelectSource: { _ in }, onSelectVersion: { _ in },
                                presentation: presentation, fallbackPresentation: presentation, style: .compactPortrait,
                                actionHandler: app.mediaItemActionHandler, onPlay: { _, _ in }, presentsEpisodeStill: true
                            )
                        } else {
                            PlozziOSInlineEpisodeEntry(episode: item, episodes: [item], onPlay: { _, _ in })
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Color.black)
                    .environment(app)
                    .environment(\.plozzCardCaptionSettings, .init(preference: .show))
                    .environment(\.plozzCardStyle, .borderless)
                    .environment(\.horizontalSizeClass, .compact)
                )
                try await settle(window)
                let image = snapshot(window, name: "episode-protected-\(settings.isEnabled)-\(settings.mode)")
                let labels = try text(image).map(\.candidate.string).joined(separator: " ")
                XCTAssertEqual(labels.contains("The Hidden Room"), !hidesText, labels)
                XCTAssertEqual(labels.contains("finds the key"), !hidesText, labels)
                if hidesText { XCTAssertTrue(labels.contains("Episode 4"), labels) }
                let pixels = try rgbaPixels(image)
                let width = try XCTUnwrap(image.cgImage).width
                let start = Int(80 * image.scale) * width
                let band = (100..<200).map { (start + Int(CGFloat($0) * image.scale)) * 4 }
                let green = band.map { Int(pixels[$0 + 1]) }
                let contrast = try XCTUnwrap(green.max()) - XCTUnwrap(green.min())
                if hidesStill {
                    XCTAssertLessThan(contrast, 30, "The stripes of the real episode still must not be legible")
                    if settings.mode == .blur {
                        XCTAssertGreaterThan(try XCTUnwrap(green.min()), 60, "Blurred still, not an empty slot")
                    }
                } else {
                    XCTAssertGreaterThan(contrast, 100, "The unprotected control must show the real still")
                }
                let seriesColor = band.filter { Int(pixels[$0]) - Int(pixels[$0 + 1]) > 80 }
                XCTAssertEqual(seriesColor.count > band.count / 2, hidesStill && settings.mode == .placeholder)
            }
        }
    }

    func testDetailEpisodeLabelsHonorPresetsAndOverrides() async throws {
        let app = PlozziOSAppModel()
        let artwork = try await posterArtwork()
        let episode = MediaItem(
            id: "episode-label-fixture", title: "The Hidden Room", kind: .episode,
            episodeNumber: 4, posterURL: artwork
        )
        try await withWindow { window, host in
            for width in [CGFloat(390), 768] {
                for style in [CardStyle.borderless, .framed] {
                    for (preference, override, visible) in [
                        (CardCaptionPreference.recommended, CardCaptionOverride.automatic, true),
                        (.show, .automatic, true), (.hide, .automatic, false),
                        (.hide, .show, true), (.show, .hide, false),
                    ] {
                        var settings = CardCaptionSettings(preference: preference)
                        settings.setOverride(override, for: .episodes)
                        window.frame.size = CGSize(width: width, height: 600)
                        host.rootView = AnyView(
                            PlozziOSInlineEpisodeEntry(episode: episode, episodes: [episode], onPlay: { _, _ in })
                                .padding(22)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .background(Color.black)
                                .environment(app)
                                .environment(\.plozzCardCaptionSettings, settings)
                                .environment(\.horizontalSizeClass, width < 600 ? .compact : .regular)
                                .environment(\.plozzCardStyle, style)
                                .environment(\.plozzMetrics, .touch(density: .standard))
                                .environment(\.themePalette, .dark)
                        )
                        try await settle(window)
                        let image = snapshot(
                            window, name: "detail-episode-labels-\(Int(width))-\(style)-\(preference)-\(override)")
                        let observations = try text(image)
                        XCTAssertEqual(
                            observations.contains { $0.candidate.string.contains("The Hidden Room") }, visible)
                        XCTAssertEqual(observations.contains { $0.candidate.string.contains("EPISODE 4") }, visible)
                        guard visible else { continue }
                        let title = try textFrame("The Hidden Room", observations: observations, size: image.size)
                        let number = try textFrame("EPISODE 4", observations: observations, size: image.size)
                        let artworkRows = try XCTUnwrap(posterRuns(image, axis: .vertical, at: 100).first)
                        let artworkBottom = artworkRows.upperBound
                        let artworkLeft = try XCTUnwrap(posterRuns(
                            image, at: CGFloat(artworkRows.lowerBound + artworkRows.count / 2)
                        ).first).lowerBound
                        let titleInk = try brightTextBounds(
                            image, from: title.minY - 3, to: title.maxY + 3
                        )
                        XCTAssertEqual(titleInk.minX - CGFloat(artworkLeft), 4, accuracy: 2)
                        XCTAssertGreaterThan(
                            number.minY, CGFloat(artworkBottom), "The identity must remain below the thumbnail.")
                        XCTAssertGreaterThan(title.minY, number.maxY)
                    }
                }
            }
        }
    }

    func testRequestSheetPaintsThePosterFromSeerrSeasonDetails() async throws {
        let path = "/\(UUID()).png"
        let poster = try XCTUnwrap(URL(string: "https://image.tmdb.org/t/p/w500\(path)"))
        _ = try await posterArtwork(url: poster, twoTone: true)
        let details = try JSONDecoder().decode(SeerMediaDetails.self, from: Data("""
        {"seasons":[{"seasonNumber":1,"posterPath":"\(path)"},{"seasonNumber":2,"posterPath":"\(path)"},
                    {"seasonNumber":3,"posterPath":null}],
         "mediaInfo":{"seasons":[{"seasonNumber":1,"status":5}]}}
        """.utf8))
        let availability = SeerMapper.requestAvailability(from: details)
        try await withWindow { window, host in
            window.frame.size = CGSize(width: 390, height: 844)
            host.rootView = AnyView(PlozziOSSeasonRequestSheet(
                series: MediaItem(id: "show", title: "Test Series", kind: .series),
                availability: availability, isRequesting: false, isRefreshing: false,
                refreshFailed: false, actingName: nil, onRefresh: {}, onRequest: { _ in }
            ))
            let deadline = ContinuousClock.now + .seconds(5)
            while ContinuousClock.now < deadline {
                if try posterRuns(snapshot(window), axis: .vertical, at: 44).contains(where: { $0.count > 40 }) { break }
                try await Task.sleep(for: .milliseconds(50))
            }

            let image = snapshot(window, name: "season-request-posters")
            let labels = try text(image)
            let cg = try XCTUnwrap(image.cgImage)
            let bytes = try rgbaPixels(image)
            func pixel(_ frame: CGRect, leading: CGFloat) -> (r: Int, g: Int, b: Int) {
                let i = (Int(frame.midY * image.scale) * cg.width + Int((frame.minX - leading) * image.scale)) * 4
                return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
            }
            let available = try textFrame("Season 1", observations: labels, size: image.size)
            let missing = try textFrame("Season 2", observations: labels, size: image.size)
            let noArt = try textFrame("Season 3", observations: labels, size: image.size)
            let full = pixel(available, leading: 48)
            let dim = pixel(missing, leading: 48)
            XCTAssertGreaterThan(full.r - full.g, 90)
            XCTAssertLessThan(abs(dim.r - dim.g) + abs(dim.g - dim.b), 12)
            let white = pixel(missing, leading: 22).r
            let background = pixel(missing, leading: 6).r
            XCTAssertGreaterThan(white - dim.r, 10)
            XCTAssertEqual(Double(white - background) / Double(255 - background), 0.25, accuracy: 0.03)
            // Look for repeated dashes along the poster's straight leading edge.
            let edgeTransitions = (53 * Int(image.scale)...62 * Int(image.scale)).map { offset in
                let x = Int(missing.minX * image.scale) - offset
                let centerY = Int(missing.midY * image.scale)
                let radius = Int(12 * image.scale)
                let ink = (centerY - radius...centerY + radius).map { y in
                    Int(bytes[(y * cg.width + x) * 4]) > dim.r + 20
                }
                return zip(ink, ink.dropFirst()).filter { $0 != $1 }.count
            }
            XCTAssertGreaterThanOrEqual(edgeTransitions.max() ?? 0, 4)
            XCTAssertLessThan(abs(pixel(noArt, leading: 22).r - pixel(noArt, leading: 48).r), 24)
        }
    }

    func testMissingEpisodeUsesItsOwnDimmedStillAndHonorsSpoilerMode() async throws {
        let still = try await posterArtwork(size: CGSize(width: 160, height: 90), twoTone: true)
        let app = PlozziOSAppModel()
        let original = app.settings.spoilers.settings
        defer { app.settings.spoilers.settings = original }
        let series = MediaItem(id: "show", title: "Test Series", kind: .series, providerIDs: ["Tmdb": "1"])
        try await withWindow { window, host in
            host.safeAreaRegions = []
            window.frame.size = CGSize(width: 320, height: 240)
            for (url, protection) in [(still as URL?, nil as SpoilerSettings.Mode?),
                                      (still, .blur), (still, .placeholder), (nil, nil)] {
                app.settings.spoilers.settings = .init(isEnabled: protection != nil, mode: protection ?? .blur)
                let roster = SeasonEpisodeRoster(seriesTMDbID: 1, seasonNumber: 1, episodes: [
                    .init(id: 1, seasonNumber: 1, episodeNumber: 1, title: "Pilot", airDate: .distantPast, stillURL: url)
                ])
                let row = try XCTUnwrap(SeasonEpisodeList(
                    series: series, seasonNumber: 1, libraryEpisodes: [], roster: roster
                ).rows.first)
                host.rootView = AnyView(PlozziOSSeasonEpisodeRow(
                    row: row, selectedEpisodeIDs: [], preparingEpisodeIDs: [], isBusy: false, onDownload: nil
                ).frame(maxHeight: .infinity).background(.black).environment(app))
                try await settle(window)
                let image = snapshot(window)
                let bytes = try rgbaPixels(image)
                let width = try XCTUnwrap(image.cgImage).width
                func rgb(_ x: Int) -> [Int] {
                    let offset = (Int(image.size.height * image.scale / 2) * width + Int(CGFloat(x) * image.scale)) * 4
                    return bytes[offset..<offset + 3].map(Int.init)
                }
                if url == nil || protection == .placeholder {
                    XCTAssertEqual(rgb(60), [0, 0, 0], "Without displayable artwork the outline stays empty.")
                } else {
                    let left = rgb(20)
                    XCTAssertEqual(left[0], left[1], accuracy: 3)
                    XCTAssertEqual(left[1], left[2], accuracy: 3)
                    XCTAssertEqual(rgb(65)[0], 64, accuracy: 5, "The white half should be at 25% opacity.")
                    let boundaryContrast = rgb(42)[0] - rgb(38)[0]
                    if protection == .blur {
                        XCTAssertLessThan(boundaryContrast, 20, "Spoiler blur must soften the boundary.")
                    } else {
                        XCTAssertGreaterThan(boundaryContrast, 25, "The unprotected still should retain its detail.")
                    }
                }
            }
        }
    }

    func testManageSeasonsEpisodeArtworkMatchesInlineScopeWithoutChangingSeasonCovers() async throws {
        let app = PlozziOSAppModel()
        let artwork = try XCTUnwrap(URL(string: "https://example.invalid/episode-scope-\(UUID()).png"))
        let episode = MediaItem(
            id: UUID().uuidString, title: "Episode", kind: .episode,
            isPlayed: true, posterURL: artwork
        )
        let season = MediaItem(
            id: UUID().uuidString, title: "Season", kind: .season, posterURL: artwork
        )
        // Distinct cached policy winners exercise the production renderers without provider requests.
        for preference in [ArtworkPreference.library, .online] {
            let policy = ArtworkPresentationPolicy(settings: .init(preference: preference))
            let color = preference == .online
                ? UIColor(red: 0.12, green: 0.8, blue: 0.48, alpha: 1)
                : UIColor(red: 0.8, green: 0.12, blue: 0.48, alpha: 1)
            for (item, placement, variant, size) in [
                (episode, ArtworkPlacement.episodeThumbnail, ArtworkImageVariant.landscapeCard,
                 CGSize(width: 160, height: 90)),
                (season, .poster, .posterCard, CGSize(width: 60, height: 90))
            ] {
                let image = UIGraphicsImageRenderer(size: size).image { context in
                    color.setFill()
                    context.fill(CGRect(origin: .zero, size: size))
                }
                let key = ArtworkResolveKey.make(
                    references: item.artworkReferences(for: placement), variant: variant,
                    maxAspectRatio: nil, pinIdentity: item.stablePresentationID,
                    providerPolicyIdentity: policy.identity
                )
                ArtworkSeedMemo.store(image, reference: .remote(artwork), for: key)
                if placement == .episodeThumbnail {
                    let inline = EpisodeArtworkSource(item: item, spoilerSettings: .default, policy: policy.forArea(.episodes))
                    ArtworkSeedMemo.store(image, reference: .remote(artwork), for: inline.requestIdentity)
                }
            }
        }
        let surfaces: [(name: String, view: AnyView, area: ArtworkArea)] = [
            ("inline", AnyView(PlozziOSInlineEpisodeRail(
                episodes: [episode], isLoading: false, onPlay: { _, _ in }
            )), .episodes),
            ("manage-episode", AnyView(PlozziOSDownloadThumbnail(item: episode, style: .episode)), .episodes),
            ("manage-season", AnyView(PlozziOSDownloadThumbnail(item: season, style: .season)), .details)
        ]
        try await withWindow { window, host in
            window.frame.size = CGSize(width: 390, height: 400)
            for surface in surfaces {
                for episodePreference in [ArtworkOverride.online, .library] {
                    let detailPreference: ArtworkOverride = episodePreference == .online ? .library : .online
                    var settings = ArtworkSettings()
                    settings.setOverride(detailPreference, for: .details)
                    settings.setOverride(episodePreference, for: .episodes)
                    settings.setOverride(detailPreference, for: .downloads)
                    host.rootView = AnyView(
                        surface.view
                            .padding(22)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(Color.black)
                            .tint(.white)
                            .environment(app)
                            .environment(\.plozzArtworkArea, .details)
                            .environment(\.plozzArtworkSettings, settings)
                            .environment(\.plozzArtworkProviders, .default)
                            .environment(\.horizontalSizeClass, .compact)
                            .environment(\.plozzCardStyle, .borderless)
                            .environment(\.plozzMetrics, .touch(density: .standard))
                            .environment(\.themePalette, .dark)
                    )
                    try await settle(window)
                    let bytes = try rgbaPixels(snapshot(
                        window, name: "episode-artwork-scope-\(surface.name)-\(episodePreference)"
                    ))
                    var libraryPixels = 0
                    var onlinePixels = 0
                    for index in stride(from: 0, to: bytes.count, by: 4) {
                        guard bytes[index + 2] > 70 else { continue }
                        if bytes[index] > 150 && bytes[index + 1] < 70 { libraryPixels += 1 }
                        if bytes[index + 1] > 150 && bytes[index] < 70 { onlinePixels += 1 }
                    }
                    let prefersOnline = settings.prefersOnlineArtwork(in: surface.area)
                    let selectedPixels = prefersOnline ? onlinePixels : libraryPixels
                    let otherPixels = prefersOnline ? libraryPixels : onlinePixels
                    XCTAssertGreaterThan(selectedPixels, 100, "\(surface.name) must render its \(surface.area) artwork.")
                    XCTAssertGreaterThan(
                        selectedPixels, otherPixels * 10,
                        "\(surface.name) must follow \(surface.area), not the opposing artwork choice."
                    )
                }
            }
        }
    }

    func testLibraryCardsRespectHomeOverridesWithoutChangingDirectoryLabels() async throws {
        let artwork = try await posterArtwork()
        let library = AggregatedLibrary(
            accountID: "caption-fixture", accountName: "Viewer", serverName: "Media Server",
            providerKind: .plex,
            library: MediaLibrary(id: "movies", title: "Movies", kind: .movie, imageURL: artwork)
        )
        try await withWindow { window, host in
            window.frame.size = CGSize(width: 390, height: 700)
            for homeCard in [true, false] {
                for style in CardStyle.allCases {
                    var captionBottoms: [CardCaptionPreference: CGFloat] = [:]
                    for preset in [CardCaptionPreference.show, .hide, .recommended] {
                        let captions = CardCaptionSettings(
                            preference: preset,
                            overrides: [.home: preset == .hide, .browse: preset == .hide, .homeLibraries: preset != .hide]
                        )
                        host.rootView = AnyView(
                            VStack(alignment: .leading, spacing: 8) {
                                Group {
                                    if homeCard {
                                        PlozziOSHomeLibraryCard(
                                            library: library, artworkSource: nil, width: 260
                                        )
                                    } else {
                                        PlozziOSLibraryCard(library: library.library)
                                    }
                                }
                                .frame(width: 260)
                                Text("After card")
                            }
                            .padding(22)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(Color.black)
                            .environment(\.themePalette, .dark)
                            .environment(\.colorScheme, .dark)
                            .environment(\.plozzCardStyle, style)
                            .environment(\.plozzCardCaptionSettings, captions)
                            .environment(\.plozzMetrics, .touch(density: .standard))
                        )
                        try await settle(window)
                        let image = snapshot(window, name: "library-labels-\(homeCard)-\(style)-\(preset)")
                        let observations = try text(image)
                        let copy = observations.map(\.candidate.string).joined(separator: " ")
                        XCTAssertEqual(copy.contains("Movies"), preset != .hide, copy)
                        XCTAssertEqual(copy.contains("Media Server"), homeCard && preset != .hide, copy)
                        captionBottoms[preset] = try textFrame(
                            "After card", observations: observations, size: image.size
                        ).minY
                    }
                    XCTAssertLessThan(try XCTUnwrap(captionBottoms[.hide]),
                                      try XCTUnwrap(captionBottoms[.show]) - 20)
                    XCTAssertEqual(try XCTUnwrap(captionBottoms[.show]),
                                   try XCTUnwrap(captionBottoms[.recommended]), accuracy: 1)
                }
            }
        }
    }

    func testLibraryNameAndServerShareOneCaptionColumn() async throws {
        let artwork = try await posterArtwork()
        let library = AggregatedLibrary(
            accountID: "caption-fixture", accountName: "Viewer", serverName: "Media Server",
            providerKind: .plex,
            library: MediaLibrary(id: "movies", title: "Movies", kind: .movie, imageURL: artwork)
        )
        try await withWindow { window, host in
            let configurations: [(CGFloat, DynamicTypeSize)] = [
                (320, .large), (390, .large), (768, .large), (1024, .large),
                (320, .accessibility3)
            ]
            for (width, typeSize) in configurations {
                for style in [CardStyle.borderless, .framed] {
                    let metrics = PlozzMetrics.touch(density: .standard, dynamicTypeSize: typeSize)
                    window.frame.size = CGSize(width: width, height: 600)
                    host.rootView = AnyView(
                        PlozziOSHomeLibraryCard(
                            library: library, artworkSource: nil,
                            width: typeSize.isAccessibilitySize ? width - 64 : (width < 600 ? 220 : 260)
                        )
                        .padding(22)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(Color.black)
                        .environment(\.themePalette, .dark)
                        .environment(\.plozzCardStyle, style)
                        .environment(\.plozzMetrics, metrics)
                        .environment(\.dynamicTypeSize, typeSize)
                    )
                    try await settle(window)
                    let image = snapshot(window, name: "library-caption-\(Int(width))-\(style)-\(typeSize)")
                    // Keep small captions at native resolution even in wide tablet screenshots.
                    let crop = try XCTUnwrap(image.cgImage?.cropping(to: CGRect(
                        x: 0, y: 0, width: min(width, 360) * image.scale, height: image.size.height * image.scale
                    )))
                    let captionImage = UIImage(cgImage: crop, scale: image.scale, orientation: .up)
                    let observations = try text(captionImage)
                    let title = try textFrame("Movies", observations: observations, size: captionImage.size)
                    // Long server names may truncate; their leading edge must still align.
                    let server = try textFrame("Media", observations: observations, size: captionImage.size)
                    XCTAssertEqual(title.minX, server.minX, accuracy: 3,
                                   "The server name must align with the library name, not the provider icon.")
                    XCTAssertGreaterThan(server.minY, title.maxY)
                    // OCR ink bounds need 2pt of tolerance around large system-font leading.
                    XCTAssertLessThan(server.minY - title.maxY, typeSize.isAccessibilitySize ? 18 : 10)
                    let artworkRows = try XCTUnwrap(posterRuns(image, axis: .vertical, at: 100).first)
                    let artworkBottom = artworkRows.upperBound
                    let artworkMiddle = CGFloat(artworkRows.lowerBound + artworkRows.count / 2)
                    let artworkLeft = try XCTUnwrap(posterRuns(image, at: artworkMiddle).first).lowerBound
                    let pixels = try rgbaPixels(image)
                    let cg = try XCTUnwrap(image.cgImage)
                    var badgeLeft = cg.width
                    for y in Int(CGFloat(artworkBottom + 1) * image.scale)..<cg.height {
                        for x in 0..<min(cg.width, Int(title.minX * image.scale)) {
                            let index = (y * cg.width + x) * 4
                            if pixels[index] > 20 && Int(pixels[index]) > Int(pixels[index + 2]) + 15
                                && pixels[index + 1] > 15 && Int(pixels[index + 1]) > Int(pixels[index + 2]) + 10 {
                                badgeLeft = min(badgeLeft, x)
                            }
                        }
                    }
                    XCTAssertLessThan(badgeLeft, cg.width, "The Plex provider badge must be rendered.")
                    XCTAssertEqual(CGFloat(badgeLeft) / image.scale, CGFloat(artworkLeft), accuracy: 2,
                                   "The provider badge must align with the thumbnail's leading edge.")
                    XCTAssertGreaterThan(title.minY, CGFloat(artworkBottom))
                    XCTAssertLessThan(title.minY - CGFloat(artworkBottom), typeSize.isAccessibilitySize ? 20 : 12,
                                      "The badge must not add an extra artwork-to-title gap.")
                }
            }
        }
    }

    func testCardSettingsAndPerViewPageAcrossPhoneAndTabletWidths() async throws {
        let app = PlozziOSAppModel()
        let original = app.settings.cardStyle.captions
        defer { app.settings.cardStyle.captions = original }
        app.settings.cardStyle.captions = .default
        try await withWindow { window, host in
            let configurations: [(CGFloat, DynamicTypeSize)] = [
                (320, .large), (390, .large), (768, .large), (1024, .large),
                (320, .accessibility3)
            ]
            for (width, typeSize) in configurations {
                for page in [false, true] {
                    window.frame.size = CGSize(width: width, height: typeSize.isAccessibilitySize ? 2200 : 1100)
                    host.rootView = AnyView(
                        NavigationStack {
                            Group {
                                if page {
                                    CardCaptionCustomizationView(cards: app.settings.cardStyle)
                                } else {
                                    CardAppearanceControls(
                                        cards: app.settings.cardStyle,
                                        watchIndicator: app.settings.watchIndicator
                                    )
                                }
                            }
                        }
                        .environment(\.themePalette, .dark)
                        .environment(\.colorScheme, .dark)
                        .environment(\.horizontalSizeClass, width < 600 ? .compact : .regular)
                        .environment(\.dynamicTypeSize, typeSize)
                        .environment(\.plozzMetrics, .touch(density: .standard))
                    )
                    try await settle(window)
                    let image = snapshot(
                        window, name: "card-settings-\(Int(width))-\(page)-\(typeSize)"
                    )
                    let observations = try text(image, maximumCandidates: 1)
                    let copy = observations.map(\.candidate.string).joined(separator: " ")
                    if page {
                        XCTAssertTrue(copy.uppercased().contains("BROWSE"), copy)
                        if typeSize.isAccessibilitySize {
                            let label = try textFrame("Mixed", observations: observations, size: image.size)
                            XCTAssertGreaterThan(label.minX, 0)
                            XCTAssertLessThan(label.maxX, image.size.width)
                        }
                    } else {
                        // Native labels may wrap at compact widths; both words
                        // must remain complete rather than truncated.
                        XCTAssertTrue(copy.contains("Customize") && copy.contains("by view"), copy)
                    }
                    if page {
                        XCTAssertTrue(copy.contains("Mixed"), copy)
                        XCTAssertTrue(copy.contains("On"), copy)
                        XCTAssertFalse(copy.contains("Main setting"), copy)
                        XCTAssertFalse(copy.contains("Custom"), copy)
                        XCTAssertFalse(copy.contains("App default"), copy)
                        XCTAssertFalse(copy.contains("Use default"), copy)
                        XCTAssertFalse(copy.contains("No labels"), copy)
                    }
                    if !page {
                        XCTAssertTrue(copy.contains("App default"), copy)
                        XCTAssertTrue(copy.contains("Show labels everywhere"), copy)
                        XCTAssertTrue(copy.contains("Hide labels everywhere"), copy)
                        XCTAssertFalse(copy.contains("Showcase"), copy)
                        XCTAssertFalse(copy.contains("Plozz chooses"), copy)
                        XCTAssertFalse(copy.contains("override this choice"), copy)
                    }
                }
            }
        }
    }

    func testWatchedPostersAndSharedLabelsAcrossScreenSizes() async throws {
        let app = PlozziOSAppModel()
        let original = app.settings.cardStyle.captions
        defer { app.settings.cardStyle.captions = original }
        let artwork = try await posterArtwork()
        let items = (0..<12).map {
            MediaItem(id: "watched-\($0)", title: "Movie Title", kind: .movie, isPlayed: true, posterURL: artwork)
        }
        try await withWindow { window, host in
            for width in [CGFloat(320), 375, 390, 440, 768, 1024] {
                for labels in [false, true] {
                    app.settings.cardStyle.captions = CardCaptionSettings(showsLabels: labels)
                    window.frame.size = CGSize(width: width, height: 850)
                    host.rootView = AnyView(
                        ScrollView {
                            PlozziOSHomeMediaRail(
                                title: Text("Recently added"), items: items, style: .poster, appModel: app
                            )
                        }
                        .environment(app)
                        .environment(\.horizontalSizeClass, width < 600 ? .compact : .regular)
                        .environment(\.plozzCardStyle, .borderless)
                        .environment(\.plozzWatchStatusIndicator, .watched)
                        .environment(\.plozzMetrics, .touch(density: .standard))
                        .environment(\.themePalette, .dark)
                    )
                    try await settle(window)
                    let image = snapshot(window, name: "watched-labels-\(Int(width))-\(labels)")
                    let observations = try text(image)
                    XCTAssertEqual(
                        observations.contains { $0.candidate.string.contains("Movie Title") }, labels
                    )
                    let cg = try XCTUnwrap(image.cgImage)
                    let pixels = try rgbaPixels(image)
                    var badgeMinX = cg.width
                    var badgeMaxX = -1
                    // Isolate the white check badge below the heading, inside the first poster.
                    let inset: CGFloat = width < 600 ? 22 : 36
                    let metrics = PlozziOSHomeRailLayout<EmptyView>.posterMetrics(
                        in: width, inset: inset,
                        metrics: .touch(density: .standard), cardStyle: .borderless
                    )
                    let poster = try XCTUnwrap(posterRuns(image, axis: .vertical, at: inset + 40).first)
                    let startX = Int(inset * image.scale)
                    let endX = Int((inset + metrics.posterWidth) * image.scale)
                    let startY = Int(CGFloat(poster.lowerBound) * image.scale)
                    let endY = Int(CGFloat(poster.lowerBound + 50) * image.scale)
                    for y in startY..<min(cg.height, endY) {
                        for x in startX..<min(endX, cg.width) {
                            let index = (y * cg.width + x) * 4
                            if pixels[index] > 220 && pixels[index + 1] > 220 && pixels[index + 2] > 220 {
                                badgeMinX = min(badgeMinX, x)
                                badgeMaxX = max(badgeMaxX, x)
                            }
                        }
                    }
                    XCTAssertEqual(CGFloat(badgeMaxX - badgeMinX + 1) / image.scale, 21, accuracy: 2)
                }
            }
        }
    }

    func testHomeCaptionDefaultPreservesExplicitProfileChoices() throws {
        let suite = "MobileHomeCaptions.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let primary = HeroSettingsStore(defaults: defaults)
        let other = HeroSettingsStore(defaults: defaults, namespace: "other")
        XCTAssertFalse(primary.load().showsCardCaptions)
        XCTAssertFalse(other.load().showsCardCaptions)
        var settings = other.load()
        settings.showsCardCaptions = true
        other.save(settings)
        XCTAssertTrue(HeroSettingsStore(defaults: defaults, namespace: "other").load().showsCardCaptions)
        XCTAssertFalse(HeroSettingsStore(defaults: defaults).load().showsCardCaptions)
        XCTAssertFalse(try JSONDecoder().decode(HeroSettings.self, from: Data("{}".utf8)).showsCardCaptions)
    }

    func testHomePostersShowTwoBelow375ThenThreeAndAPeekAndGrowOnTablets() async throws {
        let app = PlozziOSAppModel()
        let original = app.settings.cardStyle.captions
        defer { app.settings.cardStyle.captions = original }
        app.settings.cardStyle.captions = .default
        let artwork = try await posterArtwork()
        let items = (0..<12).map { MediaItem(id: "poster-\($0)", title: "Title \($0)", kind: .movie, posterURL: artwork) }
        for style in [CardStyle.borderless, .framed] {
            try await withWindow { window, host in
                host.safeAreaRegions = []
                // Reuse the same hierarchy while resizing, including iPad split widths.
                for width in [CGFloat(320), 374, 375, 390, 402, 440, 507, 768, 1024, 1366] {
                    window.frame.size = CGSize(width: width, height: 1024)
                    let sizeClass: UserInterfaceSizeClass = width < 600 ? .compact : .regular
                    host.rootView = AnyView(
                        ScrollView {
                            PlozziOSHomeMediaRail(title: Text("Recently added"), items: items, style: .poster, appModel: app)
                        }
                        .frame(width: width)
                        .environment(app)
                        .environment(\.horizontalSizeClass, sizeClass)
                        .environment(\.plozzCardStyle, style)
                        .environment(\.plozzMetrics, .touch(density: .standard))
                        .environment(\.themePalette, .dark)
                    )
                    try await settle(window)
                    let rail = try XCTUnwrap(scrollViews(window).first { $0.contentSize.width > $0.bounds.width + 10 })
                    let y = rail.convert(.zero, to: window).y + rail.bounds.height / 2
                    // Lazy cards publish their cached artwork asynchronously after layout.
                    let deadline = Date().addingTimeInterval(4)
                    while Date() < deadline {
                        let runs = try posterRuns(snapshot(window), at: y)
                        if runs.last?.upperBound == Int(width) { break }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    let image = snapshot(window, name: "home-\(Int(width))-\(style)")
                    let runs = try posterRuns(image, at: y)
                    let full = Array(runs.dropLast())
                    let peek = try XCTUnwrap(runs.last)
                    let expected = width < 375 ? 2 : 3
                    XCTAssertGreaterThanOrEqual(full.count, width < 600 ? expected : 4)
                    if width < 600 { XCTAssertEqual(full.count, expected) }
                    let first = try XCTUnwrap(full.first)
                    XCTAssertEqual(CGFloat(first.lowerBound), PlozziOSPageLayout.horizontalInset(for: sizeClass), accuracy: 2,
                                   "The first poster artwork must share the heading's leading keyline.")
                    XCTAssertLessThan(first.count, 210, "Wide windows add columns instead of oversized posters.")
                    for run in full { XCTAssertEqual(run.count, first.count, accuracy: 1) }
                    XCTAssertEqual(CGFloat(peek.count), CGFloat(first.count) / 4, accuracy: 1.5)
                    XCTAssertEqual(peek.upperBound, Int(width), "The next poster must peek at the physical rail edge.")
                }
            }
        }
    }

    func testRelatedAndCastMatchHomePosterWidthsAndPeek() async throws {
        let app = PlozziOSAppModel()
        let original = app.settings.cardStyle.captions
        defer { app.settings.cardStyle.captions = original }
        app.settings.cardStyle.captions = CardCaptionSettings(showsLabels: false)
        let artwork = try await posterArtwork(size: CGSize(width: 6, height: 9))
        let request = URLRequest(url: artwork)
        let response = try XCTUnwrap(ArtworkSession.shared.configuration.urlCache?.cachedResponse(for: request))
        // Cast uses the system AsyncImage, not ArtworkImageCache. Give it the
        // same pixels without depending on the system URL cache or a network.
        let headshot = try XCTUnwrap(URL(string: "data:image/png;base64,\(response.data.base64EncodedString())"))
        let items = (0..<12).map {
            MediaItem(id: "detail-size-\($0)", title: "Title \($0)", kind: .movie, posterURL: artwork)
        }
        let entries = items.map {
            RelatedEntry(related: RelatedTitle(title: $0.title, kind: .movie, source: .tmdb), libraryItem: $0)
        }
        let people = (0..<12).map {
            MediaPerson(id: "person-\($0)", name: "Person \($0)", kind: $0 == 0 ? "Director" : "Actor", imageURL: headshot)
        }
        for style in [CardStyle.borderless, .framed] {
            for width: CGFloat in [390, 440, 834] {
                try await withWindow { window, host in
                    host.safeAreaRegions = []
                    let sizeClass: UserInterfaceSizeClass = width < 600 ? .compact : .regular
                    let inset = PlozziOSPageLayout.horizontalInset(for: sizeClass)
                    window.frame.size = CGSize(width: width, height: 1400)
                    host.rootView = AnyView(
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                PlozziOSHomeMediaRail(title: Text("Home"), items: items, style: .poster, appModel: app)
                                PlozziOSRelatedSection(entries: entries, inset: inset, onSelect: { _, _ in })
                                PlozziOSCastSection(people: people, sourceAccountID: nil)
                            }
                        }
                        .frame(width: width)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .environment(app)
                        .environment(\.horizontalSizeClass, sizeClass)
                        .environment(\.plozzCardStyle, style)
                        .environment(\.plozzCardCaptionSettings, app.settings.cardStyle.captions)
                        .environment(\.plozzMetrics, .touch(density: .standard))
                        .environment(\.mediaPersonSourceNavigator, { _, _ in })
                        .environment(\.themePalette, .dark)
                    )
                    try await settle(window)
                    let deadline = ContinuousClock.now + .seconds(5)
                    while ContinuousClock.now < deadline {
                        let frame = snapshot(window)
                        let rows = try posterRuns(frame, axis: .vertical, at: inset + 45)
                        // The three leading images can be ready while the last
                        // visible AsyncImage is still drawing its gray placeholder.
                        if rows.count == 3, try rows.allSatisfy({ row in
                            try posterRuns(frame, at: CGFloat(row.lowerBound + row.count / 2)).last?.upperBound == Int(width)
                        }) { break }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    let image = snapshot(window, name: "home-related-cast-sizing-\(Int(width))-\(style)")
                    let rows = try posterRuns(image, axis: .vertical, at: inset + 45)
                    XCTAssertEqual(rows.count, 3, "All three production rails must paint their artwork.")
                    guard rows.count == 3 else { return }
                    let home = try posterRuns(image, at: CGFloat(rows[0].lowerBound + rows[0].count / 2))
                    let first = try XCTUnwrap(home.first)
                    XCTAssertEqual(CGFloat(first.lowerBound), inset, accuracy: 2)
                    if width < 600 { XCTAssertEqual(home.count, 4, "Three complete posters and one partial poster.") }
                    for card in home.dropLast() {
                        XCTAssertEqual(card.count, first.count, accuracy: 1, "The leading posters must be complete.")
                    }
                    let peek = try XCTUnwrap(home.last)
                    XCTAssertEqual(CGFloat(peek.count), CGFloat(first.count) / 4, accuracy: 1.5)
                    XCTAssertEqual(home.last?.upperBound, Int(width))
                    for row in rows.dropFirst() {
                        let cards = try posterRuns(image, at: CGFloat(row.lowerBound + row.count / 2))
                        XCTAssertEqual(cards.count, home.count)
                        for (actual, expected) in zip(cards, home) {
                            XCTAssertEqual(actual.lowerBound, expected.lowerBound, accuracy: 2)
                            XCTAssertEqual(actual.upperBound, expected.upperBound, accuracy: 2)
                        }
                        XCTAssertEqual(cards.first?.count ?? 0, first.count, accuracy: 2)
                    }
                }
            }
        }
    }

    func testCastCaptionsMatchPosterTypographyAtStandardAndAccessibleSizes() async throws {
        let artwork = try await posterArtwork()
        try await withWindow { window, host in
            host.safeAreaRegions = []
            window.frame.size = CGSize(width: 834, height: 1400)
            for typeSize in [DynamicTypeSize.large, .accessibility3] {
                let metrics = PlozzMetrics.touch(density: .standard, dynamicTypeSize: typeSize)
                var posterFrames: [CGRect] = []
                for isCast in [false, true] {
                    host.rootView = AnyView(
                        VStack(alignment: .leading) {
                            if isCast {
                                PlozziOSCastSection(
                                    people: [MediaPerson(id: "cast-type", name: "Sam", role: "2026", kind: "Actor")],
                                    sourceAccountID: nil
                                )
                            } else {
                                PosterCardView(
                                    item: MediaItem(
                                        id: "poster-type", title: "Sam", kind: .movie,
                                        productionYear: 2026, posterURL: artwork
                                    ),
                                    enablesAsyncArtworkFallback: false, action: {}
                                )
                                .frame(width: metrics.cardSlotWidth(for: .poster, cardStyle: .borderless))
                                .padding(22)
                            }
                        }
                        .frame(width: 834)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .background(Color.black)
                        .environment(\.horizontalSizeClass, .regular)
                        .environment(\.plozzMetrics, metrics)
                        .environment(\.dynamicTypeSize, typeSize)
                        .environment(\.plozzCardStyle, .borderless)
                        .environment(\.plozzCardCaptionSettings, CardCaptionSettings(showsLabels: true))
                        .environment(\.mediaPersonSourceNavigator, { _, _ in })
                        .environment(\.themePalette, .dark)
                        .environment(\.locale, Locale(identifier: "en"))
                    )
                    try await settle(window)
                    let image = snapshot(window, name: "cast-poster-typography-\(isCast)-\(typeSize)")
                    let observations = try text(image)
                    let frames = try ["Sam", "2026"].map {
                        let label = try textFrame($0, observations: observations, size: image.size)
                        return try brightTextBounds(
                            image, from: max(0, label.minY - 3), to: label.maxY + 3, minimumBrightness: 70
                        )
                    }
                    if isCast {
                        for (actual, expected) in zip(frames, posterFrames) {
                            XCTAssertEqual(actual.width, expected.width, accuracy: 1.5)
                            XCTAssertEqual(actual.height, expected.height, accuracy: 1.5)
                        }
                    } else {
                        posterFrames = frames
                    }
                }
            }
        }
    }

    func testHomeCaptionPreferenceAndSkeletonMatchWithoutChangingTypography() async throws {
        let app = PlozziOSAppModel()
        let original = app.settings.cardStyle.captions
        defer { app.settings.cardStyle.captions = original }
        let artwork = try await posterArtwork()
        let items = (0..<8).map { MediaItem(id: "caption-\($0)", title: "Title", kind: .movie, posterURL: artwork) }
        for style in [CardStyle.borderless, .framed] {
            try await withWindow { window, host in
                window.frame.size = CGSize(width: 390, height: 844)
                for captions in [false, true, false] {
                    app.settings.cardStyle.captions = CardCaptionSettings(showsLabels: captions)
                    host.rootView = AnyView(
                        ScrollView {
                            VStack {
                                PlozziOSHomeMediaRail(title: Text("Loaded"), items: items, style: .poster, appModel: app)
                                PlozziOSHomeSkeletonRail(title: Text("Loading"), style: .poster, showsCaption: captions)
                            }
                        }
                        .environment(app)
                        .environment(\.horizontalSizeClass, .compact)
                        .environment(\.plozzCardStyle, style)
                        .environment(\.plozzMetrics, .touch(density: .standard))
                        .environment(\.themePalette, .dark)
                    )
                    try await settle(window)
                    // Hidden captions still show a name inside unloaded artwork.
                    for _ in 0..<20 {
                        if try !posterRuns(snapshot(window), axis: .vertical, at: 64).isEmpty { break }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    XCTAssertFalse(try posterRuns(snapshot(window), axis: .vertical, at: 64).isEmpty)
                    let rails = scrollViews(window).filter { $0.contentSize.width > $0.bounds.width + 10 }
                    XCTAssertEqual(rails.count, 2)
                    XCTAssertEqual(rails[0].bounds.height, rails[1].bounds.height, accuracy: 1,
                                   "Poster loading slots must match both visible and hidden caption geometry.")
                    let observations = try text(snapshot(window, name: "home-captions-\(captions)-\(style)"))
                    XCTAssertEqual(observations.contains { $0.candidate.string.contains("Title") }, captions)
                }
            }
        }
        for density in UIDensity.allCases {
            let base = PlozzMetrics.touch(density: density)
            let small = PlozziOSHomeRailLayout<EmptyView>.posterMetrics(in: 390, inset: 22, metrics: base, cardStyle: .borderless)
            XCTAssertEqual(small.landscapeHeight / small.landscapeWidth,
                           base.landscapeHeight / base.landscapeWidth, accuracy: 0.001)
            XCTAssertEqual(small.continueWatchingWidth, base.continueWatchingWidth)
            XCTAssertEqual(small.cardTitleFontSize, base.cardTitleFontSize)
        }
        let small = PlozziOSHomeRailLayout<EmptyView>.posterMetrics(
            in: 390, inset: 22, metrics: .touch(density: .compact), cardStyle: .borderless)
        let large = PlozziOSHomeRailLayout<EmptyView>.posterMetrics(
            in: 390, inset: 22, metrics: .touch(density: .extraLarge), cardStyle: .borderless)
        XCTAssertLessThan(small.posterWidth, large.posterWidth, "The profile's display-size choice remains effective.")
    }

    func testContinueWatchingCaptionsAndSkeletonHonorGlobalAndHomeChoices() async throws {
        let providerStore = MetadataProviderSettingsStore()
        let originalProviders = providerStore.load()
        providerStore.save(.init(orderMode: .custom, disabledOrder: MetadataSourceAttribution.all.map(\.id)))
        defer { providerStore.save(originalProviders) }
        let app = PlozziOSAppModel()
        let original = app.settings.cardStyle.captions
        let originalArtwork = app.settings.cardStyle.artwork
        app.settings.cardStyle.artwork = .init(preference: .library)
        defer {
            app.settings.cardStyle.captions = original
            app.settings.cardStyle.artwork = originalArtwork
        }
        let artwork = try await posterArtwork()
        let items = (0..<8).map {
            MediaItem(id: "series-caption-\($0)", title: "Moonrise", kind: .movie,
                      backdropURL: artwork)
        }
        try await withWindow { window, host in
            for style in [CardStyle.borderless, .framed] {
                window.frame.size = CGSize(width: 390, height: 1000)
                var artworkOnlyHeight: CGFloat?
                for (preference, override, visible) in [
                    (CardCaptionPreference.recommended, CardCaptionOverride.automatic, false),
                    (.show, .automatic, true), (.hide, .automatic, false),
                    (.recommended, .show, true), (.show, .hide, false), (.hide, .show, true)
                ] {
                    var settings = CardCaptionSettings(preference: preference)
                    settings.setOverride(override, for: .home)
                    app.settings.cardStyle.captions = settings
                    host.rootView = AnyView(
                        ScrollView {
                            VStack {
                                PlozziOSHomeMediaRail(
                                    title: Text("Loaded"), items: items, style: .landscape,
                                    appModel: app, showsSeriesArtwork: true
                                )
                                PlozziOSHomeSkeletonRail(
                                    title: Text("Loading"), style: .landscape,
                                    showsCaption: settings.showsLabels(in: .home, hasArtworkTitle: true),
                                    showsSeriesArtwork: true
                                )
                            }
                        }
                        .environment(app)
                        .environment(\.horizontalSizeClass, .compact)
                        .environment(\.plozzCardStyle, style)
                        .environment(\.plozzMetrics, .touch(density: .standard))
                        .environment(\.themePalette, .dark)
                    )
                    try await settle(window)
                    let rails = scrollViews(window).filter { $0.contentSize.width > $0.bounds.width + 10 }
                    XCTAssertEqual(rails.count, 2)
                    guard rails.count == 2 else { continue }
                    XCTAssertEqual(rails[0].bounds.height, rails[1].bounds.height, accuracy: 1)
                    if let artworkOnlyHeight {
                        XCTAssertEqual(rails[0].bounds.height > artworkOnlyHeight + 10, visible)
                    } else {
                        artworkOnlyHeight = rails[0].bounds.height
                    }
                    let image = snapshot(window, name: "continue-watching-labels-\(style)-\(preference)-\(override)")
                    let observations = try text(image, maximumCandidates: 1)
                    let matching = observations.filter { $0.candidate.string.localizedCaseInsensitiveContains("Moonrise") }
                    XCTAssertGreaterThanOrEqual(matching.count, visible ? 2 : 1,
                                                "Explicit labels must contain the title, not an empty year qualifier.")
                }
            }
        }
    }

    func testLibraryRelatedAndExtrasShareHomeHeadingAndArtworkSpacing() async throws {
        let app = PlozziOSAppModel()
        let original = app.settings.cardStyle.captions
        defer { app.settings.cardStyle.captions = original }
        app.settings.cardStyle.captions = CardCaptionSettings(showsLabels: false)
        let artwork = try await posterArtwork()
        let backdrop = try await posterArtwork(size: CGSize(width: 640, height: 360))
        let items = (0..<8).map {
            MediaItem(id: "shared-\($0)", title: "Title \($0)", kind: .movie, posterURL: artwork, backdropURL: backdrop)
        }
        let related = items.map {
            RelatedEntry(related: RelatedTitle(title: $0.title, kind: .movie, source: .tmdb), libraryItem: $0)
        }
        for cardStyle in [CardStyle.borderless, .framed] {
            try await withWindow { window, host in
                for width in [CGFloat(390), 768] {
                    for dynamicSize in [DynamicTypeSize.large, .accessibility2] {
                        let sizeClass: UserInterfaceSizeClass = width < 600 ? .compact : .regular
                        let inset = PlozziOSPageLayout.horizontalInset(for: sizeClass)
                        let metrics = PlozzMetrics.touch(density: .standard, dynamicTypeSize: dynamicSize)
                        let rows: [(String, AnyView)] = [
                            ("Popular", AnyView(PlozziOSLibraryRecommendationRow(
                                section: LibrarySection(id: "shared", title: "Popular", items: items),
                                spoilerSettings: .default, showsSeriesArtwork: false, onSelect: { _, _ in }
                            ))),
                            ("Related", AnyView(PlozziOSRelatedSection(entries: related, inset: inset, onSelect: { _, _ in }))),
                            ("Extras", AnyView(PlozziOSExtrasSection(
                                state: .loaded(items.map { MediaExtra(item: $0, kind: .trailer) }),
                                inset: inset, onSelect: { _ in }, onRetry: {}
                            )))
                        ]
                        for (title, row) in rows {
                            window.frame.size = CGSize(width: width, height: 1600)
                            host.rootView = AnyView(
                                PlozziOSHomeScrollView(heroActive: false) { EmptyView() } rows: {
                                    PlozziOSHomeMediaRail(title: Text("Featured"), items: items, style: .poster, appModel: app)
                                    row
                                }
                                .environment(app)
                                .environment(\.horizontalSizeClass, sizeClass)
                                .environment(\.dynamicTypeSize, dynamicSize)
                                .environment(\.plozzCardStyle, cardStyle)
                                .environment(\.plozzCardCaptionSettings, app.settings.cardStyle.captions)
                                .environment(\.plozzWatchStatusIndicator, .watched)
                                .environment(\.plozzMetrics, metrics)
                                .environment(\.themePalette, .dark)
                            )
                            try await settle(window)
                            let deadline = Date().addingTimeInterval(4)
                            while Date() < deadline {
                                if try posterRuns(snapshot(window), axis: .vertical, at: inset + 40).count == 2 { break }
                                try await Task.sleep(for: .milliseconds(100))
                            }
                            let image = snapshot(window, name: "shared-rhythm-\(title)-\(Int(width))-\(cardStyle)-\(dynamicSize)")
                            let artworkRows = try posterRuns(image, axis: .vertical, at: inset + 40)
                            XCTAssertEqual(artworkRows.count, 2)
                            guard artworkRows.count == 2 else { continue }
                            let first = artworkRows[0], second = artworkRows[1]
                            let heading = try brightTextBounds(image, from: CGFloat(first.upperBound), to: CGFloat(second.lowerBound))
                            let category: UIContentSizeCategory = dynamicSize.isAccessibilitySize ? .accessibilityLarge : .large
                            let descriptor = UIFontDescriptor.preferredFontDescriptor(
                                withTextStyle: .title3, compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
                                .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.semibold.rawValue]])
                            let font = UIFont(descriptor: descriptor, size: 0)
                            let line = CTLineCreateWithAttributedString(
                                NSAttributedString(string: title, attributes: [.font: font]) as CFAttributedString)
                            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                            XCTAssertEqual(heading.width, ink.width, accuracy: 1.5)
                            XCTAssertEqual(heading.height, ink.height, accuracy: 1.5)
                            XCTAssertEqual(heading.minX, inset + ink.minX, accuracy: 1.5)
                            XCTAssertEqual(CGFloat(second.lowerBound) - heading.maxY,
                                           10 + font.lineHeight - font.ascender + ink.minY, accuracy: 3,
                                           "Visible heading clearance accounts for the actual title's descenders.")
                            XCTAssertEqual(heading.minY - CGFloat(first.upperBound),
                                           32 + font.ascender - font.capHeight, accuracy: 3)
                            let cards = try posterRuns(image, at: CGFloat(second.lowerBound + second.count / 2))
                            XCTAssertGreaterThanOrEqual(cards.count, 2)
                            if cards.count >= 2 {
                                let peek = try XCTUnwrap(cards.last)
                                XCTAssertEqual(peek.upperBound, Int(width))
                                XCTAssertEqual(CGFloat(peek.count), CGFloat(cards[0].count) / 4, accuracy: 1.5)
                                XCTAssertEqual(CGFloat(cards[1].lowerBound - cards[0].upperBound),
                                               12 + (cardStyle == .framed ? 2 * metrics.cardInset : 0), accuracy: 1)
                            }
                        }
                    }
                }
            }
        }
    }

    func testHomeHeadingTypographyAndArtworkSpacingFollowTheSameRhythm() async throws {
        let app = PlozziOSAppModel()
        let original = app.settings.cardStyle.captions
        defer { app.settings.cardStyle.captions = original }
        app.settings.cardStyle.captions = CardCaptionSettings(showsLabels: false)
        let artwork = try await posterArtwork()
        let items = (0..<8).map { MediaItem(id: "rhythm-\($0)", title: "Title", kind: .movie, posterURL: artwork) }
        let sizes: [(DynamicTypeSize, UIContentSizeCategory)] = [(.large, .large), (.accessibility2, .accessibilityLarge)]
        for cardStyle in [CardStyle.borderless, .framed] {
            try await withWindow { window, host in
                for width in [CGFloat(390), 768] {
                    for (dynamicSize, category) in sizes {
                        window.frame.size = CGSize(width: width, height: 1400)
                        let sizeClass: UserInterfaceSizeClass = width < 600 ? .compact : .regular
                        let metrics = PlozzMetrics.touch(density: .standard, dynamicTypeSize: dynamicSize)
                        host.rootView = AnyView(
                            PlozziOSHomeScrollView(heroActive: false) { EmptyView() } rows: {
                                PlozziOSHomeMediaRail(title: Text("Featured"), items: items, style: .poster, appModel: app)
                                    .environment(\.mediaRowRefreshStatus, .init(
                                        isRefreshing: false, failure: nil, report: nil, onRetry: {}
                                    ))
                                PlozziOSHomeMediaRail(title: Text("Popular"), items: items, style: .poster, appModel: app)
                                PlozziOSHomeSkeletonRail(title: Text("Loading"), style: .poster)
                            }
                            .environment(app)
                            .environment(\.horizontalSizeClass, sizeClass)
                            .environment(\.dynamicTypeSize, dynamicSize)
                            .environment(\.plozzCardStyle, cardStyle)
                            .environment(\.plozzCardCaptionSettings, app.settings.cardStyle.captions)
                            .environment(\.plozzWatchStatusIndicator, .watched)
                            .environment(\.plozzMetrics, metrics)
                            .environment(\.themePalette, .dark)
                        )
                        try await settle(window)
                        let inset = PlozziOSPageLayout.horizontalInset(for: sizeClass)
                        let sampleX = inset + 40
                        let deadline = Date().addingTimeInterval(4)
                        while Date() < deadline {
                            if try posterRuns(snapshot(window), axis: .vertical, at: sampleX).count == 2 { break }
                            try await Task.sleep(for: .milliseconds(100))
                        }
                        let image = snapshot(window, name: "home-rhythm-\(Int(width))-\(cardStyle)-\(dynamicSize)")
                        let artworkRows = try posterRuns(image, axis: .vertical, at: sampleX)
                        XCTAssertEqual(artworkRows.count, 2)
                        let first = try XCTUnwrap(artworkRows.first)
                        let second = try XCTUnwrap(artworkRows.last)
                        let featured = try brightTextBounds(image, from: 0, to: CGFloat(first.lowerBound))
                        let popular = try brightTextBounds(image, from: CGFloat(first.upperBound), to: CGFloat(second.lowerBound))
                        let loading = try brightTextBounds(image, from: CGFloat(second.upperBound), to: image.size.height)
                        let descriptor = UIFontDescriptor.preferredFontDescriptor(
                            withTextStyle: .title3,
                            compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
                            .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.semibold.rawValue]])
                        let font = UIFont(descriptor: descriptor, size: 0)
                        for (title, frame) in [("Featured", featured), ("Popular", popular), ("Loading", loading)] {
                            let line = CTLineCreateWithAttributedString(
                                NSAttributedString(string: title, attributes: [.font: font]) as CFAttributedString)
                            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                            XCTAssertEqual(frame.width, ink.width, accuracy: 1.5,
                                           "Loaded and placeholder headings use the native 20pt semibold type scale.")
                            XCTAssertEqual(frame.height, ink.height, accuracy: 1.5)
                            XCTAssertEqual(frame.minX, inset + ink.minX, accuracy: 1.5)
                        }
                        XCTAssertEqual(CGFloat(first.lowerBound) - featured.maxY,
                                       10 + font.lineHeight - font.ascender, accuracy: 2,
                                       "Neither the refresh target nor scroll shadow clearance should push the artwork down.")
                        XCTAssertEqual(popular.minY - CGFloat(first.upperBound),
                                       32 + font.ascender - font.capHeight, accuracy: 3,
                                       "Section spacing is measured from visible artwork, not hidden scroll padding.")
                        let cards = try posterRuns(image, at: CGFloat(first.lowerBound + first.count / 2))
                        XCTAssertGreaterThanOrEqual(cards.count, 3)
                        XCTAssertEqual(CGFloat(cards[1].lowerBound - cards[0].upperBound),
                                       12 + (cardStyle == .framed ? 2 * metrics.cardInset : 0), accuracy: 1)
                    }
                }
            }
        }
    }

    func testMultiviewActionsStayInsideSafeAreasOnPhonesTabletsAndLargeText() async throws {
        let primary = LiveTVPlaybackPreparation()
        let channel = LiveTVPrototypeChannel(
            id: "touch-1", number: 1, name: "Channel 1", category: "Sports",
            symbol: "tv", accent: 0, source: .iptv, tagline: "",
            streamURL: URL(string: "https://example.invalid/touch-1.m3u8")!
        )
        let loaded = await primary.prepare(channel, isAuthorized: { true }, accept: { true })
        XCTAssertTrue(loaded)
        let coordinator = LiveTVMultiviewCoordinator(
            primary: primary, makePreparation: { LiveTVPlaybackPreparation() },
            reference: { _ in nil }, authorizes: { _, _ in true }, recordWatched: { _ in }
        )
        XCTAssertTrue(coordinator.begin())
        addTeardownBlock { await coordinator.close() }
        var measuredInsets: EdgeInsets?
        try await withWindow { window, host in
            for size in [
                CGSize(width: 320, height: 568), CGSize(width: 390, height: 844),
                CGSize(width: 440, height: 956), CGSize(width: 844, height: 390),
                CGSize(width: 507, height: 768), CGSize(width: 768, height: 1024),
                CGSize(width: 1366, height: 1024)
            ] {
                window.frame.size = size
                host.additionalSafeAreaInsets = size.width > size.height
                    ? UIEdgeInsets(top: 0, left: 59, bottom: 21, right: 59)
                    : UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)
                for textSize in [DynamicTypeSize.large, .accessibility2] {
                    coordinator.beginEditingLayout()
                    host.rootView = AnyView(
                        MultiviewTouchFixture(coordinator: coordinator, measured: { measuredInsets = $0 })
                            .environment(\.dynamicTypeSize, textSize)
                            .environment(\.themePalette, .dark)
                            .environment(\.locale, Locale(identifier: "en_US"))
                    )
                    try await waitForHostedLayout(window)
                    let image = snapshot(window, name: "multiview-\(Int(size.width))-\(Int(size.height))-\(textSize)")
                    let observations = try text(image)
                    let safe = window.bounds.inset(by: host.view.safeAreaInsets)
                    for label in textSize.isAccessibilitySize ? ["Watch", "Add"] : ["Watch", "Add", "Layout", "More"] {
                        let frame = try textFrame(label, observations: observations, size: size)
                        XCTAssertTrue(safe.insetBy(dx: -1, dy: -1).contains(frame), "\(label) must clear every system inset: \(frame), \(safe)")
                    }
                    let watch = try textFrame("Watch", observations: observations, size: size)
                    let add = try textFrame("Add", observations: observations, size: size)
                    XCTAssertLessThan(watch.maxY + 44, add.minY, "Header and toolbar must leave room for the pictures.")
                    let insets = try XCTUnwrap(measuredInsets)
                    let picture = LiveTVMultiviewGeometry.frame(
                        for: coordinator.primaryPaneID, panes: coordinator.panes.map(\.id), primary: coordinator.primaryPaneID,
                        layout: coordinator.layout, corner: coordinator.corner, insetSize: coordinator.insetSize,
                        expanded: nil, size: size, isEditing: true, editingInsets: insets)
                    XCTAssertGreaterThanOrEqual(picture.minY, watch.maxY + 8)
                    XCTAssertLessThanOrEqual(picture.maxY, add.minY - 8,
                                             "Editing pictures must not sit underneath the touch dock.")
                    if textSize.isAccessibilitySize,
                       let toolbar = scrollViews(window).first(where: { $0.contentSize.width > $0.bounds.width + 1 }) {
                        toolbar.setContentOffset(CGPoint(x: toolbar.contentSize.width - toolbar.bounds.width, y: 0), animated: false)
                        try await waitForHostedLayout(window)
                        let revealed = try text(snapshot(window, name: "multiview-large-text-trailing-\(Int(size.width))"))
                        for label in ["Layout", "More"] {
                            let frame = try textFrame(label, observations: revealed, size: size)
                            XCTAssertTrue(safe.contains(frame))
                        }
                    }
                }
            }
            await coordinator.add(LiveTVPrototypeChannel(
                id: "touch-2", number: 2, name: "Channel 2", category: "Sports",
                symbol: "tv", accent: 1, source: .iptv, tagline: "",
                streamURL: URL(string: "https://example.invalid/touch-2.m3u8")!
            ))?.value
            window.frame.size = CGSize(width: 390, height: 844)
            host.additionalSafeAreaInsets = UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)
            host.rootView = AnyView(MultiviewTouchFixture(coordinator: coordinator).environment(\.themePalette, .dark))
            try await waitForHostedLayout(window)
            var observations = try text(snapshot(window, name: "multiview-two-channel-editing"))
            _ = try textFrame("Audio", observations: observations, size: window.bounds.size)
            _ = try textFrame("Add", observations: observations, size: window.bounds.size)
            coordinator.finishEditingLayout()
            try await waitForHostedLayout(window)
            observations = try text(snapshot(window, name: "multiview-two-channel-watching"))
            _ = try textFrame("Edit layout", observations: observations, size: window.bounds.size)
            _ = try textFrame("Audio", observations: observations, size: window.bounds.size)
            coordinator.beginEditingLayout()
            window.frame.size = CGSize(width: 320, height: 568)
            for number in 3...4 {
                await coordinator.add(LiveTVPrototypeChannel(
                    id: "touch-\(number)", number: number, name: "Channel \(number)", category: "Sports",
                    symbol: "tv", accent: number, source: .iptv, tagline: "",
                    streamURL: URL(string: "https://example.invalid/touch-\(number).m3u8")!
                ))?.value
                try await waitForHostedLayout(window)
                observations = try text(snapshot(window, name: "multiview-\(number)-channels-small-phone"))
                for label in number == 3 ? ["Add", "Layout", "Audio", "More"] : ["Layout", "Audio", "More"] {
                    let frame = try textFrame(label, observations: observations, size: window.bounds.size)
                    XCTAssertTrue(window.bounds.inset(by: host.view.safeAreaInsets).contains(frame))
                }
            }
            XCTAssertEqual(coordinator.panes.first?.preparation.current?.id, primary.current?.id)
        }
    }

    private func withWindow(_ exercise: (UIWindow, UIHostingController<AnyView>) async throws -> Void) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        window.rootViewController = host
        window.overrideUserInterfaceStyle = .dark
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await exercise(window, host)
    }

    private func settle(_ window: UIWindow) async throws {
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(350))
        window.layoutIfNeeded()
    }

    private func waitForArtworkFallbackTitles(_ titles: [String], in window: UIWindow) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            try await settle(window)
            let labels = try text(snapshot(window)).map { $0.candidate.string }
            if titles.allSatisfy({ title in labels.contains { $0.contains(title) } }) { return }
        } while ContinuousClock.now < deadline
        XCTFail("The artwork fallback did not show \(titles).")
    }

    private func scrollViews(_ view: UIView) -> [UIScrollView] {
        ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
    }

    private func snapshot(_ window: UIWindow, name: String? = nil) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        if let name {
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        return image
    }

    private struct RecognizedLabel {
        let candidate: VNRecognizedText
        let region: CGRect
    }

    private func text(_ image: UIImage, maximumCandidates: Int = 5) throws -> [RecognizedLabel] {
        // Vision downsamples wide snapshots. Preserve native pixels for card and dock captions.
        let regions = [
            CGRect(origin: .zero, size: image.size),
            CGRect(x: 0, y: 0, width: min(640, image.size.width), height: min(420, image.size.height)),
            CGRect(x: max(0, (image.size.width - 640) / 2), y: max(0, image.size.height - 260),
                   width: min(640, image.size.width), height: min(260, image.size.height))
        ]
        return try regions.flatMap { region in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            let crop = try XCTUnwrap(image.cgImage?.cropping(to: region.applying(
                CGAffineTransform(scaleX: image.scale, y: image.scale))))
            try VNImageRequestHandler(cgImage: crop).perform([request])
            let normalized = CGRect(
                x: region.minX / image.size.width, y: 1 - region.maxY / image.size.height,
                width: region.width / image.size.width, height: region.height / image.size.height)
            return (request.results ?? []).flatMap { observation in
                observation.topCandidates(maximumCandidates).map { RecognizedLabel(candidate: $0, region: normalized) }
            }
        }
    }

    private func textFrame(_ label: String, observations: [RecognizedLabel], size: CGSize) throws -> CGRect {
        let match = try XCTUnwrap(observations.compactMap { observation -> (RecognizedLabel, Range<String.Index>)? in
            let candidate = observation.candidate
            guard let range = candidate.string.range(
                    of: "\\b\(NSRegularExpression.escapedPattern(for: label))\\b", options: .regularExpression)
            else { return nil }
            return (observation, range)
        }.first, "Missing untruncated action: \(label). Found \(observations.map { $0.candidate.string })")
        let local = try XCTUnwrap(match.0.candidate.boundingBox(for: match.1)).boundingBox
        let region = match.0.region
        let box = CGRect(x: region.minX + local.minX * region.width, y: region.minY + local.minY * region.height,
                         width: local.width * region.width, height: local.height * region.height)
        return CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height,
                      width: box.width * size.width, height: box.height * size.height)
    }

    private func posterRuns(_ image: UIImage, axis: Axis = .horizontal, at coordinate: CGFloat) throws -> [Range<Int>] {
        let cg = try XCTUnwrap(image.cgImage)
        let bytes = try rgbaPixels(image)
        var runs: [Range<Int>] = []
        var start: Int?
        let length = Int(axis == .horizontal ? image.size.width : image.size.height)
        for position in 0..<length {
            let x = axis == .horizontal ? CGFloat(position) : coordinate
            let y = axis == .horizontal ? coordinate : CGFloat(position)
            let offset = (Int(y * image.scale) * cg.width + Int(x * image.scale)) * 4
            let artwork = bytes[offset] > 150 && bytes[offset + 1] < 70 && bytes[offset + 2] > 70
            if artwork && start == nil { start = position }
            if !artwork, let begin = start { runs.append(begin..<position); start = nil }
        }
        if let start { runs.append(start..<length) }
        return runs.filter { $0.count > 3 }
    }

    private func brightTextBounds(
        _ image: UIImage, from top: CGFloat, to bottom: CGFloat, minimumBrightness: UInt8 = 220
    ) throws -> CGRect {
        let cg = try XCTUnwrap(image.cgImage)
        let bytes = try rgbaPixels(image)
        var left = cg.width, right = 0, upper = cg.height, lower = 0
        for y in Int(top * image.scale)..<min(cg.height, Int(bottom * image.scale)) {
            for x in 0..<cg.width {
                let index = (y * cg.width + x) * 4
                guard bytes[index] > minimumBrightness,
                      bytes[index + 1] > minimumBrightness,
                      bytes[index + 2] > minimumBrightness else { continue }
                left = min(left, x); right = max(right, x)
                upper = min(upper, y); lower = max(lower, y)
            }
        }
        XCTAssertGreaterThan(right, left, "A heading must actually render in its section.")
        return CGRect(x: CGFloat(left) / image.scale, y: CGFloat(upper) / image.scale,
                      width: CGFloat(right - left + 1) / image.scale, height: CGFloat(lower - upper + 1) / image.scale)
    }

    private func rgbaPixels(_ image: UIImage) throws -> [UInt8] {
        let cg = try XCTUnwrap(image.cgImage)
        var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        try bytes.withUnsafeMutableBytes {
            let context = try XCTUnwrap(CGContext(
                data: $0.baseAddress, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        }
        return bytes
    }

    private func posterArtwork(
        size: CGSize = CGSize(width: 300, height: 450), striped: Bool = false,
        url suppliedURL: URL? = nil, twoTone: Bool = false
    ) async throws -> URL {
        let url = try XCTUnwrap(suppliedURL ?? URL(string: "https://example.invalid/mobile-poster-\(UUID()).png"))
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor(red: 0.8, green: 0.12, blue: 0.48, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            if twoTone {
                UIColor.white.setFill()
                context.fill(CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height))
            }
            if striped {
                for x in stride(from: 0, to: Int(size.width), by: 8) {
                    (x.isMultiple(of: 16) ? UIColor.white : UIColor.black).setFill()
                    context.fill(CGRect(x: CGFloat(x), y: 0, width: 8, height: size.height))
                }
            }
        }
        let data = try XCTUnwrap(image.pngData())
        let cache = try XCTUnwrap(ArtworkSession.shared.configuration.urlCache)
        for variant in ArtworkImageVariant.allCases {
            let requestURL = variant.requestURL(for: url)
            let response = try XCTUnwrap(HTTPURLResponse(url: requestURL, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "image/png", "Cache-Control": "max-age=3600"]))
            cache.storeCachedResponse(CachedURLResponse(response: response, data: data), for: URLRequest(url: requestURL))
            let decoded = await ArtworkImageCache.shared.image(for: url, variant: variant)
            _ = try XCTUnwrap(decoded)
        }
        return url
    }
}

private struct LiveGuideLayoutFixture: View {
    static let inset: CGFloat = 16
    let model: LiveTVPrototypeModel
    let imports: LiveTVPrototypeImportModel
    let embedded: Bool

    var body: some View {
        Group {
            if embedded {
                LiveTVPlayerGuideOverlay(
                    model: model, imports: imports, playingChannelID: model.channels.first?.id ?? "",
                    libraryCatalog: nil, loadLibraryGuide: nil,
                    embedding: .init(back: {}, didTune: {}, focusesPlayingChannel: false), tune: { _ in }
                )
            } else {
                PrototypeBrowser(
                    model: model, imports: imports,
                    selectedID: .constant(nil), selectedRowID: .constant(nil),
                    railActive: .constant(false), focusedProgram: .constant(nil), hasFocus: .constant(false),
                    topRequest: 0, nowRequest: 0, guideOffset: .constant(0), timeAnchor: .constant(Date()),
                    timelineOffset: .constant(0), restoreFocusRequest: 0, isPresented: true,
                    isRestoringFocus: false, restoresPlaybackFocus: false, watchOrigin: nil,
                    focusRestored: { _ in }, tune: { _ in }, details: { _ in },
                    openControls: {}, openSources: {}, openGuideTime: {}, openToolbar: nil,
                    isLoading: false, loadFailed: false, reload: {}
                )
            }
        }
        .padding(Self.inset)
        .background(Color.red)
    }
}

private struct MultiviewTouchFixture: View {
    let coordinator: LiveTVMultiviewCoordinator
    var measured: (EdgeInsets) -> Void = { _ in }
    @State private var editingInsets: EdgeInsets?

    var body: some View {
        GeometryReader { geometry in
            let bounds = PrototypePreviewLayout(size: geometry.size, safeAreaInsets: geometry.safeAreaInsets).bounds
            LiveTVMultiviewOverlay(
                coordinator: coordinator, safeAreaInsets: geometry.safeAreaInsets,
                editingInsets: editingInsets,
                onEditingInsetsChange: { editingInsets = $0; measured($0) },
                exit: {}, returnToGuide: {}, addChannel: {}, replaceChannel: { _ in },
                toggleFavorite: {}
            )
            .frame(width: bounds.width, height: bounds.height)
            .position(x: bounds.midX, y: bounds.midY)
        }
        .background(ThemePalette.dark.backgroundBase.ignoresSafeArea())
    }
}
#endif
