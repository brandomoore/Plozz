#if canImport(UIKit)
import CoreModels
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import CoreUI

@MainActor
final class ExtendedArtworkBitmapTests: XCTestCase {
    func testSquareFolderCoverRoundsImageCornersWithoutPaintingThePosterGaps() throws {
        let source = fixture(size: CGSize(width: 120, height: 120))
        let renderer = ImageRenderer(content:
            FolderCoverImage(Image(uiImage: source), cornerRadius: 12)
                .frame(width: 120, height: 180)
        )
        renderer.scale = 1
        let result = try pixels(XCTUnwrap(renderer.uiImage))
        for y in [4, 175] {
            XCTAssertEqual(result[(y * 120 + 60) * 4 + 3], 0)
        }
        for y in [30, 149] {
            XCTAssertEqual(result[y * 120 * 4 + 3], 0)
            XCTAssertEqual(result[(y * 120 + 60) * 4 + 3], 255)
        }
        let original = try pixels(source)
        let inset = 30 * 120 * 4
        let middle = (60 * 120 * 4)..<(61 * 120 * 4)
        XCTAssertEqual(result[(inset + middle.lowerBound)..<(inset + middle.upperBound)], original[middle])
    }

    func testContinueWatchingPreviewsCenterArtworkAndOptionalCaptions() throws {
        for style in ContinueWatchingArtworkStyle.allCases {
            for details in ContinueWatchingPlaybackDetails.allCases {
                for scheme in [ColorScheme.light, .dark] {
                    for size in [CGSize(width: 120, height: 128), CGSize(width: 240, height: 200)] {
                        for captions in [false, true] {
                            let renderer = ImageRenderer(content:
                                ContinueWatchingArtworkSwatch(
                                    style: style, playbackDetails: details, showsCaptions: captions
                                )
                                .frame(width: size.width, height: size.height)
                                .environment(\.colorScheme, scheme)
                                .background(scheme == .dark ? Color.black : .white)
                            )
                            renderer.scale = 1
                            let image = try XCTUnwrap(renderer.uiImage)
                            if captions, scheme == .dark {
                                let attachment = XCTAttachment(image: image)
                                attachment.name = "Artwork preview \(style) \(details) \(Int(size.width))"
                                attachment.lifetime = .keepAlways
                                add(attachment)
                            }
                            let rgba = try pixels(image)
                            let visible = stride(from: 0, to: rgba.count, by: 4).filter { index in
                                rgba[index..<(index + 3)].contains {
                                    scheme == .dark ? $0 > 8 : $0 < 247
                                }
                            }
                            let bounds = try pixelBounds(visible, width: Int(size.width))
                            XCTAssertEqual(bounds.midX, size.width / 2, accuracy: 1)
                            XCTAssertEqual(bounds.midY, size.height / 2, accuracy: 1,
                                           "Only visible content should determine the preview's vertical center.")
                            let rows = Set(visible.map { $0 / (4 * Int(size.width)) }).sorted()
                            let separateRegions = 1 + zip(rows, rows.dropFirst()).filter { $1 - $0 > 1 }.count
                            XCTAssertEqual(separateRegions, captions ? 3 : 1,
                                           "\(style) / \(details) must show the artwork and only the enabled caption lines.")
                        }
                    }
                }
            }
        }
    }

    func testContinueWatchingPreviewAddsTextOnlyForTheOverlaidLogo() throws {
        for style in ContinueWatchingArtworkStyle.allCases {
            let renderer = ImageRenderer(content:
                ContinueWatchingArtworkSwatch(style: style, playbackDetails: .progressOnly, showsCaptions: false)
                    .frame(width: 320, height: 360)
                    .environment(\.colorScheme, .dark)
                    .background(.black)
            )
            renderer.scale = 2
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            let image = try XCTUnwrap(renderer.uiImage?.cgImage)
            try VNImageRequestHandler(cgImage: image).perform([request])
            let words = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            XCTAssertEqual(words, style == .logoAndArtwork ? ["LOGO"] : [], "\(style)")
        }
    }

    func testPreviewFiguresKeepThePosterProportionsInAnyFrame() {
        let silhouette = ContinueWatchingPreview<EmptyView>.PreviewPortraitSilhouette()
        for frame in [
            CGRect(x: 0, y: 0, width: 78, height: 84),
            CGRect(x: 0, y: 0, width: 180, height: 80),
            CGRect(x: 20, y: 30, width: 40, height: 180)
        ] {
            let bounds = silhouette.path(in: frame).boundingRect
            XCTAssertEqual(bounds.width / bounds.height, 13.0 / 14.0, accuracy: 0.0001)
            XCTAssertEqual(bounds.midX, frame.midX, accuracy: 0.0001)
            XCTAssertEqual(bounds.midY, frame.midY, accuracy: 0.0001)
        }
    }

    func testArtworkPreviewsUseTheLargestSharedScaleAndMatchingChrome() throws {
        for size in [CGSize(width: 120, height: 128), CGSize(width: 240, height: 200)] {
            for details in ContinueWatchingPlaybackDetails.allCases {
                var measurements: [(width: CGFloat, height: CGFloat, leading: CGFloat, bottom: CGFloat)] = []
                for style in ContinueWatchingArtworkStyle.allCases {
                    let renderer = ImageRenderer(content:
                        ContinueWatchingArtworkSwatch(style: style, playbackDetails: details, showsCaptions: false)
                            .frame(width: size.width, height: size.height)
                            .environment(\.colorScheme, .dark)
                            .background(.black)
                    )
                    renderer.scale = 2
                    let image = try XCTUnwrap(renderer.uiImage)
                    let rgba = try pixels(image)
                    let pixelWidth = Int(size.width * 2)
                    let offsets = stride(from: 0, to: rgba.count, by: 4)
                    let artwork = try pixelBounds(offsets.filter {
                        rgba[$0..<($0 + 3)].contains { $0 > 8 }
                    }, width: pixelWidth)
                    let chromeOffsets = offsets.filter { index in
                        let channels = rgba[index..<(index + 3)]
                        return index / (pixelWidth * 4) > Int(size.height)
                            && channels.allSatisfy { $0 > 200 }
                            && Int(channels.max()!) - Int(channels.min()!) < 10
                    }
                    if chromeOffsets.isEmpty {
                        let attachment = XCTAttachment(image: image)
                        attachment.name = "Missing chrome \(style) \(details) \(Int(size.width))"
                        attachment.lifetime = .keepAlways
                        add(attachment)
                        XCTFail("No white playback chrome found for \(style) / \(details) at \(size).")
                    }
                    let chrome = try pixelBounds(chromeOffsets, width: pixelWidth)
                    let actualSize = PlozzMetrics.standard.artworkSize(
                        for: style.layout.cardStyle, showsSeriesArtwork: style.showsSeriesArtwork, playbackDetails: details
                    )
                    let artworkScale = ContinueWatchingArtworkStyle.allCases.reduce(CGFloat.infinity) { scale, option in
                        let reference = PlozzMetrics.standard.artworkSize(
                            for: option.layout.cardStyle, showsSeriesArtwork: option.showsSeriesArtwork,
                            playbackDetails: details
                        )
                        return min(scale, min(size.width / reference.width, size.height / reference.height))
                    }
                    XCTAssertEqual(artwork.width / 2, actualSize.width * artworkScale, accuracy: 1,
                                   "\(style) must use the largest shared scale without changing the card's proportions.")
                    XCTAssertEqual(artwork.height / 2, actualSize.height * artworkScale, accuracy: 1)
                    XCTAssertEqual(artwork.midX / 2, size.width / 2, accuracy: 1)
                    XCTAssertEqual(artwork.midY / 2, size.height / 2, accuracy: 1)
                    measurements.append((
                        chrome.width / 2, chrome.height / 2,
                        (chrome.minX - artwork.minX) / 2, (artwork.maxY - chrome.maxY) / 2
                    ))
                }
                let reference = try XCTUnwrap(measurements.first)
                for measurement in measurements.dropFirst() {
                    if details == .detailed {
                        XCTAssertEqual(measurement.width, reference.width, accuracy: 1)
                    }
                    XCTAssertEqual(measurement.height, reference.height, accuracy: 1)
                    XCTAssertEqual(measurement.leading, reference.leading, accuracy: 1)
                    XCTAssertEqual(measurement.bottom, reference.bottom, accuracy: 1)
                }
            }
        }
    }

    private func pixelBounds(_ offsets: [Int], width: Int) throws -> CGRect {
        let columns = offsets.map { ($0 / 4) % width }
        let rows = offsets.map { $0 / (4 * width) }
        let minX = try XCTUnwrap(columns.min())
        let minY = try XCTUnwrap(rows.min())
        let maxX = try XCTUnwrap(columns.max())
        let maxY = try XCTUnwrap(rows.max())
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    func testSharedCardProgressRendersAtTheUnchangedDetailedHeight() throws {
        let item = MediaItem(id: "progress", title: "Movie", kind: .movie, runtime: 3600, resumePosition: 1800)
        for metrics in [PlozzMetrics.standard, .touch(density: .standard)] {
            let renderer = ImageRenderer(content:
                MediaCardPlaybackIndicators(
                    item: item, hidesStatus: true, badgeInset: 0,
                    progressHeight: metrics.progressBarHeight, progressBottomInset: 20
                )
                .environment(\.plozzMetrics, metrics)
                .plozzChromeFocused(true)
                .frame(width: 200, height: 100)
                .background(.black)
            )
            renderer.scale = 1
            let rgba = try pixels(XCTUnwrap(renderer.uiImage))
            let brightRows = (0..<100).filter { row in
                (0..<3).allSatisfy { rgba[(row * 200 + 50) * 4 + $0] > 150 }
            }
            XCTAssertEqual(brightRows.count, Int(metrics.resumeChipBarHeight))
        }
    }

    func testPortraitResumeChromeKeepsEvenLandscapeOuterInsets() throws {
        let item = MediaItem(id: "resume", title: "Movie", kind: .movie, runtime: 3600, resumePosition: 900)
        for metrics in [PlozzMetrics.standard, .touch(density: .standard)] {
            for width in [132, 300] {
                var bottomInsets: [Int] = []
                var leadingInsets: [Int] = []
                for portrait in [false, true] {
                    let height: CGFloat = portrait ? 660 : 300
                    let renderer = ImageRenderer(content:
                        ResumeChipOverlay(item: item, compactHorizontalLayout: portrait)
                            .environment(\.plozzMetrics, metrics)
                            .frame(width: CGFloat(width), height: height)
                            .background(.black)
                    )
                    renderer.scale = 1
                    let image = try XCTUnwrap(renderer.uiImage)
                    let rgba = try pixels(image)
                    let brightPixels = stride(from: 0, to: rgba.count, by: 4).filter {
                        rgba[$0] > 150 && rgba[$0 + 1] > 150 && rgba[$0 + 2] > 150
                    }
                    let lastBrightPixel = try XCTUnwrap(brightPixels.last)
                    bottomInsets.append(Int(height) - 1 - lastBrightPixel / (width * 4))
                    leadingInsets.append(try XCTUnwrap(brightPixels.map { ($0 / 4) % width }.min()))
                }
                XCTAssertEqual(bottomInsets[0], bottomInsets[1],
                               "The portrait controls must retain their existing bottom position.")
                XCTAssertEqual(leadingInsets[0], leadingInsets[1],
                               "Compact spacing must not pull the portrait play icon toward the edge.")
                XCTAssertGreaterThanOrEqual(leadingInsets[1], Int(metrics.resumeChipInset),
                                            "The symbol's internal bearings are additional to the outer inset.")
            }
        }
    }

    func testPortraitBitmapPreservesPosterPixelsAboveItsReflectedExtension() throws {
        let source = fixture(size: CGSize(width: 200, height: 300))
        let size = CGSize(width: 220, height: 330)
        let actual = try XCTUnwrap(ExtendedArtworkBitmap.render(
            image: source, size: size, scale: 1, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
            minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare,
            progressivelyBlursReflection: true
        ))
        let original = try pixels(source)
        let rendered = try pixels(actual)
        let pictureBytes = 200 * 296 * 4
        let fitted = (0..<296).flatMap { row in
            Array(rendered[(row * 220 + 10) * 4..<(row * 220 + 210) * 4])
        }
        let error = zip(original.prefix(pictureBytes), fitted).reduce(0.0) {
            $0 + abs(Double($1.0) - Double($1.1))
        } / Double(pictureBytes)
        XCTAssertLessThanOrEqual(error, 0.8, "The poster, including its footer, must not be cropped or darkened.")
        XCTAssertEqual(actual.size.height, size.height, accuracy: 1)
        XCTAssertGreaterThan(rendered.count, original.count)

        let reference = ImageRenderer(content:
            ExtendedArtworkFill(
                image: Image(uiImage: source), artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
                minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare,
                progressivelyBlursReflection: true
            )
                .frame(width: size.width, height: size.height).clipped()
        )
        reference.scale = 1
        reference.isOpaque = true
        let referencePixels = try pixels(XCTUnwrap(reference.uiImage))
        XCTAssertEqual(rendered.count, referencePixels.count)
        let differences = zip(rendered, referencePixels).map { abs(Int($0) - Int($1)) }
        let centerDifferences = (0..<296).flatMap { row in
            differences[(row * 220 + 10) * 4..<(row * 220 + 210) * 4]
        }
        XCTAssertLessThanOrEqual(try XCTUnwrap(centerDifferences.max()), 1,
                                "The sharp poster must remain identical across renderers.")
        var sideDifferences: [Int] = []
        for row in 0..<296 {
            let start = row * 220 * 4
            sideDifferences.append(contentsOf: differences[start..<(start + 40)])
            sideDifferences.append(contentsOf: differences[(start + 840)..<(start + 880)])
        }
        XCTAssertLessThanOrEqual(Double(sideDifferences.reduce(0, +)) / Double(sideDifferences.count), 0.8)
        let reflectionDifferences = differences.dropFirst(220 * 300 * 4)
        let reflectionMean = Double(reflectionDifferences.reduce(0, +)) / Double(reflectionDifferences.count)
        if reflectionMean > 0.8 {
            for (name, image) in [("native-reflection", actual), ("swiftui-reflection", try XCTUnwrap(reference.uiImage))] {
                let attachment = XCTAttachment(image: image)
                attachment.name = name
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
        // Blurred pixels vary slightly between the CGContext and UIImage paths.
        // Apply the existing bitmap mean-error budget to the reflection alone.
        XCTAssertLessThanOrEqual(reflectionMean, 0.8)
    }

    func testPortraitSideBandsMirrorBothEdgesInsideTheNormalPosterFootprint() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let source = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 300), format: format).image { context in
            for x in 0..<200 {
                UIColor(red: CGFloat(x) / 200, green: 0.5, blue: CGFloat(199 - x) / 200, alpha: 1).setFill()
                context.fill(CGRect(x: x, y: 0, width: 1, height: 300))
            }
        }
        let size = CGSize(width: 220, height: 330)
        for scale: CGFloat in [1, 2] {
            let image = try XCTUnwrap(ExtendedArtworkBitmap.render(
                image: source, size: size, scale: scale, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
                minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare
            ))
            XCTAssertEqual(image.size, size)
            let data = try pixels(image)
            let width = Int(size.width * scale)
            let inset = Int(10 * scale)
            let overlap = Int(scale) // One point behind the original covers subpixel focus seams.
            for x in 0..<inset {
                for channel in 0..<4 {
                    func value(_ column: Int) -> Double { Double(data[(Int(100 * scale) * width + column) * 4 + channel]) }
                    XCTAssertEqual(value(x), value(inset * 2 - 1 - x + overlap), accuracy: 1)
                    XCTAssertEqual(value(width - 1 - x), value(width - inset * 2 + x - overlap), accuracy: 1)
                }
            }
        }
    }

    func testLargePosterKeepsItsOriginalCenterWhenReflectionsUseDisplayResolution() throws {
        let source = fixture(size: CGSize(width: 800, height: 1200))
        let size = CGSize(width: 220, height: 330)
        let actual = try XCTUnwrap(ExtendedArtworkBitmap.render(
            image: source, size: size, scale: 1, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
            minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare,
            progressivelyBlursReflection: true
        ))
        let reference = ImageRenderer(content:
            ExtendedArtworkFill(
                image: Image(uiImage: source), artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
                minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare,
                progressivelyBlursReflection: true
            )
            .frame(width: size.width, height: size.height)
        )
        reference.scale = 1
        reference.isOpaque = true
        let expected = try pixels(XCTUnwrap(reference.uiImage))
        let result = try pixels(actual)
        XCTAssertEqual(actual.size, size)
        for row in 0..<296 {
            let center = (row * 220 + 10) * 4..<(row * 220 + 210) * 4
            let difference = zip(expected[center], result[center]).map { abs(Int($0) - Int($1)) }.max()
            XCTAssertLessThanOrEqual(try XCTUnwrap(difference), 1, "Only reflections may use the fitted source.")
        }
    }

    func testNonstandardPosterRatiosReflectTheVisibleEdges() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        for sourceWidth in [180, 200, 216] {
            let source = UIGraphicsImageRenderer(
                size: CGSize(width: sourceWidth, height: 300), format: format
            ).image { context in
                for x in 0..<sourceWidth {
                    UIColor(red: CGFloat(x) / CGFloat(sourceWidth), green: 0.5,
                            blue: CGFloat(sourceWidth - 1 - x) / CGFloat(sourceWidth), alpha: 1).setFill()
                    context.fill(CGRect(x: x, y: 0, width: 1, height: 300))
                }
            }
            for scale: CGFloat in [1, 2] {
                let size = CGSize(width: 220, height: 330)
                let reference = ImageRenderer(content:
                    ExtendedArtworkFill(
                        image: Image(uiImage: source), artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
                        minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare
                    )
                    .frame(width: size.width, height: size.height)
                )
                reference.scale = scale
                reference.isOpaque = true
                let native = try XCTUnwrap(ExtendedArtworkBitmap.render(
                    image: source, size: size, scale: scale, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
                    minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare
                ))
                for (name, image) in [("SwiftUI", try XCTUnwrap(reference.uiImage)), ("native", native)] {
                    let data = try pixels(image)
                    let width = try XCTUnwrap(image.cgImage).width
                    let inset = Int(10 * scale)
                    let overlap = Int(scale)
                    let row = Int(100 * scale)
                    for x in 0..<inset {
                        func red(_ column: Int) -> Double { Double(data[(row * width + column) * 4]) }
                        XCTAssertEqual(red(x), red(inset * 2 - 1 - x + overlap), accuracy: 2,
                                       "Left crop must meet its reflection: \(sourceWidth), \(scale), \(name), \(x)")
                        XCTAssertEqual(red(width - 1 - x), red(width - inset * 2 + x - overlap), accuracy: 2,
                                       "Right crop must meet its reflection: \(sourceWidth), \(scale), \(name), \(x)")
                    }
                }
            }
        }
    }

    func testFractionalPortraitRasterHasNoUnfilledOuterColumns() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let source = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 900), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 900))
        }
        for width: CGFloat in [220, 221.25, 280.7] {
            for scale: CGFloat in [1, 2] {
                let size = CGSize(width: width, height: width * 1.5)
                let prepared = try XCTUnwrap(ExtendedArtworkBitmap.render(
                    image: source, size: size, scale: scale, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
                    minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare,
                    progressivelyBlursReflection: true
                ))
                var images = [prepared]
                #if os(tvOS)
                images.append(try XCTUnwrap(NativePosterArtworkBitmap.image(
                    source: prepared, size: size, scale: scale, backgroundColor: .darkGray, clipsToArtwork: false
                )))
                #endif
                for image in images {
                    let data = try pixels(image)
                    let pixelWidth = try XCTUnwrap(image.cgImage).width
                    let row = Int(100 * scale)
                    for column in 0..<pixelWidth {
                        XCTAssertGreaterThanOrEqual(data[(row * pixelWidth + column) * 4], 254,
                                                   "No dark edge at rest: \(width), \(scale), \(column)")
                        XCTAssertEqual(data[(row * pixelWidth + column) * 4 + 3], 255,
                                       "No transparent edge at rest: \(width), \(scale), \(column)")
                    }
                }
            }
        }
    }

    func testPortraitSideJoinsStaySolidAtFractionalWidthsAndFocusScales() throws {
        for width: CGFloat in [132, 224, 280] {
            for focusScale: CGFloat in [1, 1.08] {
                let size = CGSize(width: width, height: width * 1.5)
                let renderer = ImageRenderer(content:
                    ExtendedArtworkFill(
                        picture: Color.white, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
                        minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare,
                        progressivelyBlursReflection: true
                    )
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(focusScale)
                    .frame(width: size.width * focusScale, height: size.height * focusScale)
                    .background(.black)
                )
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage)
                let data = try pixels(image)
                let pixelWidth = try XCTUnwrap(image.cgImage).width
                let row = Int(size.height * focusScale)
                for column in 2..<(pixelWidth - 2) {
                    XCTAssertGreaterThanOrEqual(data[(row * pixelWidth + column) * 4], 254,
                                                "A side join must not expose a dark seam at \(width), \(focusScale).")
                }
            }
        }
    }

    func testReflectionLosesDetailGraduallyInsteadOfBlurringTheOriginalPoster() throws {
        let source = fixture(size: CGSize(width: 200, height: 300))
        let size = CGSize(width: 220, height: 330)
        let sharp = try pixels(XCTUnwrap(ExtendedArtworkBitmap.render(
            image: source, size: size, scale: 1, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
            minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare
        )))
        let soft = try pixels(XCTUnwrap(ExtendedArtworkBitmap.render(
            image: source, size: size, scale: 1, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
            minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare,
            progressivelyBlursReflection: true
        )))
        for row in 0..<296 {
            let center = (row * 220 + 10) * 4..<(row * 220 + 210) * 4
            XCTAssertEqual(Array(soft[center]), Array(sharp[center]))
        }
        func edge(_ data: [UInt8], row: Int) -> Double {
            Double((50..<110).map { x in
                abs(Int(data[(row * 220 + x + 1) * 4]) - Int(data[(row * 220 + x) * 4]))
            }.max() ?? 0)
        }
        let ratios = [301, 312, 326].map { edge(soft, row: $0) / max(1, edge(sharp, row: $0)) }
        XCTAssertGreaterThan(ratios[0], 0.8, "The join should start clear: \(ratios)")
        XCTAssertLessThan(ratios[1], ratios[0] * 0.8, "The middle should be softer: \(ratios)")
        XCTAssertLessThan(ratios[2], ratios[1] * 0.6, "The bottom should be softest: \(ratios)")
    }

    func testPortraitSideBlurIncreasesOutwardWithoutTouchingThePoster() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let source = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 300), format: format).image { context in
            for row in 0..<300 {
                (row % 8 < 4 ? UIColor.white : .black).setFill()
                context.fill(CGRect(x: 0, y: row, width: 200, height: 1))
            }
        }
        let size = CGSize(width: 220, height: 330)
        let sharpImage = try XCTUnwrap(ExtendedArtworkBitmap.render(
            image: source, size: size, scale: 2, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
            minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare
        ))
        let blurredImage = try XCTUnwrap(ExtendedArtworkBitmap.render(
            image: source, size: size, scale: 2, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
            minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare,
            progressivelyBlursReflection: true
        ))
        let sharp = try pixels(sharpImage), soft = try pixels(blurredImage)
        for row in 0..<592 {
            let center = (row * 440 + 20) * 4..<(row * 440 + 420) * 4
            XCTAssertEqual(Array(soft[center]), Array(sharp[center]), "The original poster must remain sharp.")
        }
        func detail(_ data: [UInt8], column: Int) -> Double {
            let values = (160..<176).map { Double(data[($0 * 440 + column) * 4]) }
            return (values.max() ?? 0) - (values.min() ?? 0)
        }
        for columns in [[19, 10, 0], [420, 429, 439]] {
            let contrast = columns.map { detail(soft, column: $0) / max(1, detail(sharp, column: $0)) }
            XCTAssertGreaterThan(contrast[0], 0.95, "The side join starts sharp: \(contrast)")
            XCTAssertLessThan(contrast[1], contrast[0] * 0.9, "The middle gradually softens: \(contrast)")
            XCTAssertLessThan(contrast[2], contrast[1] * 0.6, "Only the outer edge reaches medium blur: \(contrast)")
        }
        let attachment = XCTAttachment(image: blurredImage)
        attachment.name = "Progressive horizontal reflection"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testBitmapCacheSeparatesArtworkAspectAndCrop() throws {
        let source = fixture(size: CGSize(width: 200, height: 300))
        let size = CGSize(width: 200, height: 360)
        let portrait = try XCTUnwrap(ExtendedArtworkBitmap.render(
            image: source, size: size, scale: 1, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0
        ))
        let repeated = try XCTUnwrap(ExtendedArtworkBitmap.render(
            image: source, size: size, scale: 1, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0
        ))
        let differentAspect = try XCTUnwrap(ExtendedArtworkBitmap.render(
            image: source, size: size, scale: 1, artworkAspectRatio: 16.0 / 9.0, sideCrop: 0
        ))
        let differentCrop = try XCTUnwrap(ExtendedArtworkBitmap.render(
            image: source, size: size, scale: 1, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0.1
        ))
        XCTAssertTrue(portrait === repeated)
        XCTAssertFalse(portrait === differentAspect)
        XCTAssertFalse(portrait === differentCrop)
        let blurred = try XCTUnwrap(ExtendedArtworkBitmap.render(
            image: source, size: size, scale: 1, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
            progressivelyBlursReflection: true
        ))
        XCTAssertFalse(portrait === blurred, "Reduced-effects and blurred reflections must not share cached pixels.")
    }

    func testRecreatedCardsReuseThePreparedBitmap() throws {
        let source = fixture(size: CGSize(width: 640, height: 360))
        let size = CGSize(width: 320, height: 230)
        let first = try XCTUnwrap(ExtendedArtworkBitmap.render(image: source, size: size, scale: 1))
        let reused = try XCTUnwrap(ExtendedArtworkBitmap.render(image: source, size: size, scale: 1))
        XCTAssertTrue(first === reused)
    }

    func testPortraitCacheSeparatesReservedPlaybackSpaceAndReusesItsSideReflections() throws {
        let source = fixture(size: CGSize(width: 200, height: 300))
        let size = CGSize(width: 220, height: 330)
        let ordinary = try XCTUnwrap(ExtendedArtworkBitmap.render(
            image: source, size: size, scale: 1, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0
        ))
        let detailed = try XCTUnwrap(ExtendedArtworkBitmap.render(
            image: source, size: size, scale: 1, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
            minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare
        ))
        let repeated = try XCTUnwrap(ExtendedArtworkBitmap.render(
            image: source, size: size, scale: 1, artworkAspectRatio: 2.0 / 3.0, sideCrop: 0,
            minimumReflectionShare: PlozzTheme.Metrics.continueWatchingPortraitReflectionShare
        ))
        XCTAssertFalse(ordinary === detailed)
        XCTAssertTrue(detailed === repeated)
    }

    func testBitmapReuseIsScopedToSourceSizeAndScale() throws {
        let source = fixture(size: CGSize(width: 640, height: 360))
        let size = CGSize(width: 320, height: 230)
        let first = try XCTUnwrap(ExtendedArtworkBitmap.render(image: source, size: size, scale: 1))
        let otherSource = fixture(size: CGSize(width: 360, height: 640))
        let changedSource = try XCTUnwrap(ExtendedArtworkBitmap.render(image: otherSource, size: size, scale: 1))
        let changedSize = try XCTUnwrap(ExtendedArtworkBitmap.render(
            image: source, size: CGSize(width: 400, height: 280), scale: 1
        ))
        let changedScale = try XCTUnwrap(ExtendedArtworkBitmap.render(image: source, size: size, scale: 2))
        XCTAssertFalse(first === changedSource)
        XCTAssertFalse(first === changedSize)
        XCTAssertFalse(first === changedScale)
        XCTAssertEqual(changedSize.size, CGSize(width: 400, height: 280))
        XCTAssertEqual(changedScale.scale, 2)
        XCTAssertEqual(changedScale.cgImage?.width, 640)
    }

    func testReusingRendererDoesNotChangeAPreviouslyReturnedBitmap() throws {
        let first = try XCTUnwrap(ExtendedArtworkBitmap.render(
            image: fixture(size: CGSize(width: 640, height: 360)),
            size: CGSize(width: 320, height: 230), scale: 1
        ))
        let expected = try pixels(first)
        _ = try XCTUnwrap(ExtendedArtworkBitmap.render(
            image: fixture(size: CGSize(width: 360, height: 640)),
            size: CGSize(width: 400, height: 280), scale: 2
        ))
        XCTAssertEqual(try pixels(first), expected)
    }

    func testBitmapMatchesTheExistingReflectionAndCrop() async throws {
        for sourceSize in [CGSize(width: 640, height: 360), CGSize(width: 360, height: 640), CGSize(width: 640, height: 320)] {
            let source = fixture(size: sourceSize)
            for size in [CGSize(width: 320, height: 180), CGSize(width: 320, height: 230)] {
                for scale in [CGFloat(1), 2] {
                    let reference = ImageRenderer(content:
                        ExtendedArtworkFill(image: Image(uiImage: source))
                            .frame(width: size.width, height: size.height)
                            .clipped()
                    )
                    reference.scale = scale
                    reference.isOpaque = true
                    let expected = try XCTUnwrap(reference.uiImage)
                    let actual = try XCTUnwrap(ExtendedArtworkBitmap.render(image: source, size: size, scale: scale))
                    XCTAssertEqual(actual.size, expected.size)
                    let expectedPixels = try pixels(expected)
                    let actualPixels = try pixels(actual)
                    XCTAssertEqual(actualPixels.count, expectedPixels.count)
                    guard actualPixels.count == expectedPixels.count else { continue }
                    let error = zip(actualPixels, expectedPixels).reduce(0.0) {
                        $0 + abs(Double($1.0) - Double($1.1))
                    } / Double(actualPixels.count)
                    XCTAssertLessThanOrEqual(error, 0.8, "source=\(sourceSize) target=\(size) scale=\(scale)")
                    #if os(tvOS) && DEBUG
                    let renderer = NativeTVPoster<EmptyView>.Presentation()
                    var environment = EnvironmentValues()
                    environment.displayScale = scale
                    let before = NativePosterArtworkBitmap.compositionCounts.main
                    var rendered: UIImage?
                    _ = renderer.presentationImage(
                        source, treatment: .extended, size: size, indicators: nil, artworkBackground: .init(),
                        environment: environment, onReady: { rendered = $0 }
                    )
                    let deadline = ContinuousClock.now + .seconds(5)
                    while rendered == nil, ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(5))
                    }
                    renderer.cancelPresentation()
                    if sourceSize == CGSize(width: 640, height: 360) {
                        XCTAssertEqual(before, NativePosterArtworkBitmap.compositionCounts.main)
                    }
                    let nativePixels = try pixels(XCTUnwrap(rendered))
                    let referencePixels = try pixels(XCTUnwrap(NativePosterArtworkBitmap.image(
                        source: actual, size: size, scale: scale, backgroundColor: .darkGray,
                        clipsToArtwork: LegacyTVFocusShape.needsExplicitCorners
                    )))
                    XCTAssertEqual(referencePixels.count, nativePixels.count)
                    let difference = zip(nativePixels, referencePixels).reduce(0.0) {
                        $0 + abs(Double($1.0) - Double($1.1))
                    } / Double(nativePixels.count)
                    XCTAssertLessThanOrEqual(difference, 0.8, "source=\(sourceSize) target=\(size) scale=\(scale)")
                    #endif
                }
            }
        }
    }

    private func fixture(size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            UIColor.white.setFill()
            renderer.fill(CGRect(origin: .zero, size: size))
            for index in 0..<24 {
                UIColor(
                    red: CGFloat(index) / 24, green: CGFloat(23 - index) / 24,
                    blue: 0.4, alpha: 1
                ).setFill()
                renderer.fill(CGRect(x: 0, y: CGFloat(index) * size.height / 24,
                                     width: size.width, height: size.height / 24))
            }
            UIColor.blue.setFill()
            renderer.fill(CGRect(x: size.width * 0.35, y: 0,
                                 width: size.width * 0.1, height: size.height))
        }
    }

    private func pixels(_ image: UIImage) throws -> [UInt8] {
        let image = try XCTUnwrap(image.cgImage)
        var result = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try result.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return result
    }
}
#endif
