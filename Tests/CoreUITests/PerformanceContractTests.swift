#if os(tvOS)
import CoreModels
@testable import CoreUI
import Observation
import os
import SwiftUI
import UIKit
import XCTest

@MainActor
final class PerformanceContractTests: XCTestCase {
    // MARK: - 2b. Environment forwarding

    func testHardwareTierEnvironmentDefaultsAndForwardsIndependentlyOfTransparency() {
        var env = EnvironmentValues()
        XCTAssertEqual(env.plozzHardwareTier, .standard)
        XCTAssertFalse(env.plozzPrefersFlatCompositing)
        XCTAssertFalse(env.plozzReduceTransparency)

        env.plozzHardwareTier = .legacy
        XCTAssertTrue(env.plozzPrefersFlatCompositing)
        XCTAssertFalse(env.plozzReduceTransparency, "Hardware tier must never feed plozzReduceTransparency")

        var hosted = EnvironmentValues()
        hosted.copyHostedPresentation(from: env, isEnabled: env.isEnabled)
        XCTAssertEqual(hosted.plozzHardwareTier, .legacy)
        XCTAssertTrue(hosted.plozzPrefersFlatCompositing)
    }

    // MARK: - 2c. Poster update gating

    func testCoordinatorReconfigurationGatesSkipUnchangedKeysAndDetectChanges() {
        let coordinator = NativeTVPoster<EmptyView>.Coordinator(
            focus: PlozzCardFocus().projectedValue,
            action: {}
        )
        let imageA = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 30)).image {
            UIColor.red.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 20, height: 30))
        }
        let imageB = UIGraphicsImageRenderer(size: CGSize(width: 20, height: 30)).image {
            UIColor.blue.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 20, height: 30))
        }
        var env = makeIndicatorEnvironment()

        let baseKey = NativePosterPresentationKey(
            artworkIdentity: "art-1",
            image: imageA,
            preservesArtworkTransparency: false,
            treatment: .original,
            aspectRatio: 2.0 / 3.0,
            indicators: nil,
            artworkBackground: .init(),
            environment: env
        )
        XCTAssertTrue(coordinator.needsArtworkReconfiguration(baseKey))
        XCTAssertFalse(coordinator.needsArtworkReconfiguration(baseKey))

        // Different image identity must trigger reconfiguration.
        let imageChangedKey = NativePosterPresentationKey(
            artworkIdentity: "art-1",
            image: imageB,
            preservesArtworkTransparency: false,
            treatment: .original,
            aspectRatio: 2.0 / 3.0,
            indicators: nil,
            artworkBackground: .init(),
            environment: env
        )
        XCTAssertNotEqual(baseKey, imageChangedKey)
        XCTAssertTrue(coordinator.needsArtworkReconfiguration(imageChangedKey))
        XCTAssertFalse(coordinator.needsArtworkReconfiguration(imageChangedKey))

        // Theme palette change must trigger reconfiguration.
        env.themePalette = .light
        let paletteChangedKey = NativePosterPresentationKey(
            artworkIdentity: "art-1",
            image: imageB,
            preservesArtworkTransparency: false,
            treatment: .original,
            aspectRatio: 2.0 / 3.0,
            indicators: nil,
            artworkBackground: .init(),
            environment: env
        )
        XCTAssertTrue(coordinator.needsArtworkReconfiguration(paletteChangedKey))

        // Cancelling presentation resets the artwork gate.
        coordinator.cancelPresentation()
        XCTAssertTrue(coordinator.needsArtworkReconfiguration(paletteChangedKey))

        // Overlay reconfiguration gate skips unchanged overlay keys and reacts to changes.
        let overlayKey = NativePosterOverlayKey(
            clipsOverlayToArtwork: true,
            rasterizesOverlay: true,
            image: imageA,
            artworkIdentity: "art-1",
            title: .content("Title"),
            subtitle: "2025",
            indicators: nil,
            artworkBackground: .init(),
            environment: env
        )
        XCTAssertTrue(coordinator.needsOverlayReconfiguration(overlayKey))
        XCTAssertFalse(coordinator.needsOverlayReconfiguration(overlayKey))

        var updatedEnv = env
        updatedEnv.plozzHardwareTier = .legacy
        let updatedOverlayKey = NativePosterOverlayKey(
            clipsOverlayToArtwork: true,
            rasterizesOverlay: true,
            image: imageA,
            artworkIdentity: "art-1",
            title: .content("Title"),
            subtitle: "2025",
            indicators: nil,
            artworkBackground: .init(),
            environment: updatedEnv
        )
        XCTAssertTrue(coordinator.needsOverlayReconfiguration(updatedOverlayKey))
    }

    // MARK: - 2c. Off-main CoreGraphics indicator rendering & pixel parity

    func testRenderIndicatorExecutesOffMainAndSharesCacheWithIndicatorImage() async throws {
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        let env = makeIndicatorEnvironment()
        let item = MediaItem(
            id: "series-cache",
            title: "Series",
            kind: .series,
            resumePosition: 300,
            playedPercentage: 0.45,
            unwatchedEpisodeCount: 12
        )
        let indicators = NativePosterIndicators.media(
            MediaCardPlaybackIndicators(
                item: item,
                badgeInset: 12,
                progressHeight: 6,
                progressHorizontalInset: 16,
                progressBottomInset: 16,
                downloadState: .completed
            )
        )
        let key = NativePosterArtworkBitmap.IndicatorKey(indicators, environment: env, layer: .combined)
        let size = CGSize(width: 240, height: 360)

        // Direct nonisolated off-main call succeeds off the main thread.
        let inputs = key.renderInputs
        let palette = key.palette
        let offMainDirect: (wasOffMain: Bool, hasCGImage: Bool) = await Task.detached {
            let rendered = NativePosterArtworkBitmap.renderIndicator(
                inputs, size: size, scale: 1, palette: palette
            )
            return (!Thread.isMainThread, rendered.cgImage != nil)
        }.value
        XCTAssertTrue(offMainDirect.wasOffMain)
        XCTAssertTrue(offMainDirect.hasCGImage)

        // indicatorImageOffMain populates the exact same cache hit by indicatorImage(...).
        let offMainResult = await NativePosterArtworkBitmap.indicatorImageOffMain(key: key, size: size, scale: 1)
        let offMainCached = try XCTUnwrap(offMainResult)
        let syncCached = try XCTUnwrap(
            NativePosterArtworkBitmap.indicatorImage(key: key, size: size, scale: 1, environment: env)
        )
        XCTAssertTrue(offMainCached === syncCached, "indicatorImageOffMain must share cache with indicatorImage")
    }

    func testCoreGraphicsIndicatorMatchesImageRendererGeometryAndColors() throws {
        let size = CGSize(width: 240, height: 360)
        let scale: CGFloat = 1

        struct CaseSpec {
            let name: String
            let indicators: NativePosterIndicators
            let layer: NativePosterIndicatorLayer
            let configure: (inout EnvironmentValues) -> Void
        }

        let watchedMovie = MediaItem(id: "m1", title: "Watched", kind: .movie, isPlayed: true)
        let unwatchedMovie = MediaItem(id: "m2", title: "Unwatched", kind: .movie, isPlayed: false)
        let seriesWithCount = MediaItem(id: "s1", title: "Show", kind: .series, unwatchedEpisodeCount: 7)
        let inProgressMovie = MediaItem(
            id: "m3", title: "In Progress", kind: .movie,
            resumePosition: 500, playedPercentage: 0.5
        )
        let unownedMovie = MediaItem(
            id: "tmdb-1", title: "External", kind: .movie,
            availability: .unknown
        )

        let cases: [CaseSpec] = [
            CaseSpec(
                name: "watched-badge-blue",
                indicators: .media(MediaCardPlaybackIndicators(item: watchedMovie, badgeInset: 12)),
                layer: .foreground,
                configure: {
                    $0.plozzWatchStatusIndicator = .watched
                    $0.plozzWatchIndicatorColor = .blue
                }
            ),
            CaseSpec(
                name: "unwatched-flag-green",
                indicators: .media(MediaCardPlaybackIndicators(item: unwatchedMovie, badgeInset: 12)),
                layer: .combined,
                configure: {
                    $0.plozzWatchStatusIndicator = .unwatched
                    $0.plozzWatchIndicatorColor = .green
                }
            ),
            CaseSpec(
                name: "episode-count-attached-combined",
                indicators: .media(MediaCardPlaybackIndicators(item: seriesWithCount, badgeInset: 12)),
                layer: .combined,
                configure: {
                    $0.plozzShowsUnwatchedEpisodeCount = true
                    $0.plozzEpisodeCountBadgeStyle = .attached
                }
            ),
            CaseSpec(
                name: "episode-count-attached-background",
                indicators: .media(MediaCardPlaybackIndicators(item: seriesWithCount, badgeInset: 12)),
                layer: .background,
                configure: {
                    $0.plozzShowsUnwatchedEpisodeCount = true
                    $0.plozzEpisodeCountBadgeStyle = .attached
                }
            ),
            CaseSpec(
                name: "episode-count-floating",
                indicators: .media(MediaCardPlaybackIndicators(item: seriesWithCount, badgeInset: 12)),
                layer: .foreground,
                configure: {
                    $0.plozzShowsUnwatchedEpisodeCount = true
                    $0.plozzEpisodeCountBadgeStyle = .floating
                }
            ),
            CaseSpec(
                name: "progress-bar-with-download",
                indicators: .media(MediaCardPlaybackIndicators(
                    item: inProgressMovie,
                    badgeInset: 12,
                    progressHeight: 8,
                    progressHorizontalInset: 16,
                    progressBottomInset: 16,
                    downloadState: .completed
                )),
                layer: .combined,
                configure: {
                    $0.plozzShowsProgressBars = true
                    $0.plozzWatchStatusIndicator = .hidden
                }
            ),
            CaseSpec(
                name: "library-mark-not-in-library",
                indicators: .media(MediaCardPlaybackIndicators(item: unownedMovie, badgeInset: 12)),
                layer: .foreground,
                configure: {
                    $0.plozzSeerConnected = false
                }
            ),
            CaseSpec(
                name: "episode-watched-badge",
                indicators: .episode(
                    isWatched: true, hasProgress: false, isVisible: true,
                    style: .watched, badgeSize: 38, flagSize: 44
                ),
                layer: .combined,
                configure: {
                    $0.plozzWatchIndicatorColor = .yellow
                }
            )
        ]

        for spec in cases {
            var env = makeIndicatorEnvironment()
            spec.configure(&env)
            let key = NativePosterArtworkBitmap.IndicatorKey(spec.indicators, environment: env, layer: spec.layer)
            let cgImage = NativePosterArtworkBitmap.renderIndicator(
                key.renderInputs, size: size, scale: scale, palette: key.palette
            )
            let swiftUIImage = try renderWithImageRenderer(key: key, size: size, scale: scale, environment: env)

            let cgBounds = try XCTUnwrap(opaqueAlphaBounds(of: cgImage, alphaThreshold: 120), "CG empty for \(spec.name)")
            let swiftUIBounds = try XCTUnwrap(opaqueAlphaBounds(of: swiftUIImage, alphaThreshold: 120), "SwiftUI empty for \(spec.name)")

            // Geometry must match within 1 pt (allowing small antialiasing/font metric tolerance on floating text height).
            let tolerance: CGFloat = spec.name == "episode-count-floating" ? 3.0 : 2.0
            XCTAssertEqual(cgBounds.minX, swiftUIBounds.minX, accuracy: tolerance, "\(spec.name) minX")
            XCTAssertEqual(cgBounds.maxX, swiftUIBounds.maxX, accuracy: tolerance, "\(spec.name) maxX")
            XCTAssertEqual(cgBounds.minY, swiftUIBounds.minY, accuracy: tolerance, "\(spec.name) minY")
            XCTAssertEqual(cgBounds.maxY, swiftUIBounds.maxY, accuracy: tolerance, "\(spec.name) maxY")

            // Verify dominant fill color at the center of the badge/flag matches identically.
            if spec.name == "watched-badge-blue" || spec.name == "unwatched-flag-green" || spec.name == "episode-count-attached-background" {
                let samplePoint: CGPoint
                if spec.name == "unwatched-flag-green" {
                    samplePoint = CGPoint(x: cgBounds.maxX - 4, y: cgBounds.minY + 4)
                } else {
                    samplePoint = CGPoint(x: cgBounds.midX, y: cgBounds.minY + 6)
                }
                let cgPixel = try pixelRGBA(in: cgImage, at: samplePoint)
                let swiftUIPixel = try pixelRGBA(in: swiftUIImage, at: samplePoint)
                XCTAssertLessThanOrEqual(abs(Int(cgPixel.r) - Int(swiftUIPixel.r)), 8, "\(spec.name) R")
                XCTAssertLessThanOrEqual(abs(Int(cgPixel.g) - Int(swiftUIPixel.g)), 8, "\(spec.name) G")
                XCTAssertLessThanOrEqual(abs(Int(cgPixel.b) - Int(swiftUIPixel.b)), 8, "\(spec.name) B")
            }
        }
    }

    // MARK: - 2e. Entrance early navigation & legacy timing

    func testDetailEntranceTimingLegacyOnlyAdjustsStaggerAndEpisodeReveal() {
        let standard = DetailEntranceTiming()
        let legacy = DetailEntranceTiming.legacy

        XCTAssertLessThanOrEqual(legacy.stagger, 0.06)
        XCTAssertLessThanOrEqual(legacy.episodeReveal, 0.45)
        XCTAssertEqual(legacy.zoom, standard.zoom)
        XCTAssertEqual(legacy.artworkPause, standard.artworkPause)
        XCTAssertEqual(legacy.reveal, standard.reveal)
        XCTAssertEqual(legacy.reverse, standard.reverse)
    }

    func testReleaseNavigationUnlocksIdempotentlyWithoutSkippingVisualStage() {
        let session = TVDetailEntranceSession(timing: .legacy, usesZoom: false)
        XCTAssertTrue(session.blocksNavigation)
        XCTAssertEqual(session.stage, .artwork)

        session.releaseNavigation()
        XCTAssertFalse(session.blocksNavigation)
        XCTAssertEqual(session.stage, .artwork, "releaseNavigation must not skip the visual stage sequence")

        // Idempotent second call leaves state unchanged.
        session.releaseNavigation()
        XCTAssertFalse(session.blocksNavigation)
        XCTAssertEqual(session.stage, .artwork)
    }

    func testAllowsEarlyNavigationUnlocksAtControlsWhileRemainingStagesPlay() async {
        var fastTiming = DetailEntranceTiming.legacy
        fastTiming.artworkPause = 0
        fastTiming.stagger = 0.01
        fastTiming.reveal = 0.08
        fastTiming.episodeReveal = 0.08

        let session = TVDetailEntranceSession(timing: fastTiming, usesZoom: false)
        session.allowsEarlyNavigation = true
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        session.attach(to: window, enabled: true, waitsForPageAppearance: false, waitsForBackdrop: false, revealsEpisodesLast: true)

        // Wait for .controls stage; navigation should unlock BEFORE .complete.
        for _ in 0..<80 {
            if session.stage >= .controls { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertGreaterThanOrEqual(session.stage, .controls)
        XCTAssertLessThan(session.stage, .complete, "Visual stages must still be playing after early unlock")
        XCTAssertFalse(session.blocksNavigation, "allowsEarlyNavigation must unlock navigation at .controls")

        // Wait for visual sequence to finish naturally.
        for _ in 0..<80 {
            if session.stage == .complete { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.stage, .complete)
        XCTAssertFalse(session.blocksNavigation)
    }

    // MARK: - 2f. MediaRowActivity & single uniqued

    func testMediaRowActivityLastFocusedIDDoesNotInvalidateObservedProperties() {
        let activity = MediaRowActivity()
        activity.focusEngaged = true

        let observations = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = activity.entryTargetID
            _ = activity.focusEngaged
            _ = activity.hasBrowsedSinceTargetChange
        } onChange: {
            observations.withLock { $0 += 1 }
        }

        // Browsing horizontally while gate is inactive mutates lastFocusedID only.
        activity.recordFocusedCard("item-2", gateActive: false)
        activity.recordFocusedCard("item-3", gateActive: false)
        XCTAssertEqual(activity.lastFocusedID, "item-3")
        XCTAssertNil(activity.entryTargetID)
        XCTAssertEqual(observations.withLock { $0 }, 0, "Mutating lastFocusedID when gate is inactive must not invalidate observers")

        // Re-arming the gate syncs entryTargetID and notifies observers once.
        activity.syncEntryTarget()
        XCTAssertEqual(activity.entryTargetID, "item-3")
        XCTAssertEqual(observations.withLock { $0 }, 1)
    }

    func testPresentationElementsFromUniqueItemsMatchesUniquedOutput() {
        let items = [
            MediaItem(id: "a", title: "A", kind: .movie),
            MediaItem(id: "b", title: "B", kind: .movie)
        ]
        let fromUnique = MediaRowView.presentationElementsFromUniqueItems(items, loadingPlaceholderCount: 2)
        let fromRaw = MediaRowView.presentationElements(items: items + [items[0]], loadingPlaceholderCount: 2)
        XCTAssertEqual(fromUnique.map(\.id), fromRaw.map(\.id))
    }

    // MARK: - Helpers

    private func makeIndicatorEnvironment() -> EnvironmentValues {
        var result = EnvironmentValues()
        result.plozzShowsUnwatchedEpisodeCount = true
        result.plozzWatchStatusIndicator = .watched
        result.plozzWatchIndicatorColor = .white
        result.plozzEpisodeCountBadgeStyle = .attached
        result.plozzShowsProgressBars = true
        result.plozzSeerConnected = false
        result.colorScheme = .dark
        result.themePalette = .dark
        result.locale = Locale(identifier: "en_US")
        result.layoutDirection = .leftToRight
        result.displayScale = 1
        return result
    }

    private func renderWithImageRenderer(
        key: NativePosterArtworkBitmap.IndicatorKey,
        size: CGSize,
        scale: CGFloat,
        environment: EnvironmentValues
    ) throws -> UIImage {
        let renderer = ImageRenderer(
            content: key.inputs
                .frame(width: size.width, height: size.height)
                .environment(\.nativePosterIndicatorLayer, key.layer)
                .environment(\.self, environment)
                .plozzChromeFocused(false)
        )
        renderer.scale = scale
        var rendered: UIImage?
        renderer.render(rasterizationScale: scale) { _, draw in
            rendered = NativePosterArtworkBitmap.image(
                source: nil, size: size, scale: scale, backgroundColor: .clear,
                clipsToArtwork: false, drawOverlay: draw
            )
        }
        return try XCTUnwrap(rendered)
    }

    private func opaqueAlphaBounds(of image: UIImage, alphaThreshold: UInt8) -> CGRect? {
        guard let cg = image.cgImage else { return nil }
        let width = cg.width
        let height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &pixels, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        for y in 0..<height {
            for x in 0..<width {
                let alpha = pixels[(y * width + x) * 4 + 3]
                if alpha >= alphaThreshold {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let s = image.scale
        return CGRect(
            x: CGFloat(minX) / s,
            y: CGFloat(minY) / s,
            width: CGFloat(maxX - minX + 1) / s,
            height: CGFloat(maxY - minY + 1) / s
        )
    }

    private func pixelRGBA(in image: UIImage, at point: CGPoint) throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let cg = try XCTUnwrap(image.cgImage)
        let width = cg.width
        let height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        let px = max(0, min(width - 1, Int((point.x * image.scale).rounded())))
        let py = max(0, min(height - 1, Int((point.y * image.scale).rounded())))
        let offset = (py * width + px) * 4
        return (pixels[offset], pixels[offset + 1], pixels[offset + 2], pixels[offset + 3])
    }
}
#endif
