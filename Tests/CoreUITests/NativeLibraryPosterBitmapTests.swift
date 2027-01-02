#if os(tvOS)
import CoreModels
import SwiftUI
import UIKit
import XCTest
@testable import CoreUI
@testable import TestSupportPerformance

@MainActor
final class NativeLibraryPosterBitmapTests: XCTestCase {
    private typealias Bitmap = NativeLibraryPosterBitmap
    private let size = CGSize(width: 260, height: 390)

    func testBackgroundPostersMatchTheMainActorRenderForEveryMark() async throws {
        let states: [(name: String, item: MediaItem, renders: Int, change: (inout EnvironmentValues) -> Void)] = [
            ("none", movie(), 0, { _ in }),
            ("watched", movie(played: true), 0, { _ in }),
            ("hidden status", movie(), 0, { $0.plozzWatchStatusIndicator = .hidden }),
            ("floating count", series, 0, { $0.plozzEpisodeCountBadgeStyle = .floating }),
            ("attached count", series, 1, { $0.plozzEpisodeCountBadgeStyle = .attached }),
            ("unwatched", movie(), 1, { $0.plozzWatchStatusIndicator = .unwatched }),
            ("in progress", movie(progress: 0.4), 1, { _ in }),
            ("progress hidden", movie(progress: 0.4), 0, { $0.plozzShowsProgressBars = false }),
            ("folder", MediaItem(id: "folder", title: "Folder", kind: .folder), 1, { _ in })
        ]
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            for state in states {
                var environment = environment(direction)
                state.change(&environment)
                for hasArtwork in [true, false] {
                    let label = "\(state.name), \(direction), artwork=\(hasArtwork)"
                    purge()
                    let expected = try render(state.item, hasArtwork: hasArtwork, environment: environment)
                    purge()
                    let source = hasArtwork ? artwork() : nil
                    let before = Bitmap.mainIndicatorRenders
                    let result = await Bitmap.composite(
                        source: source, key: key(source, state.item, environment), environment: environment
                    )
                    let image = try XCTUnwrap(result?.cgImage, label)
                    XCTAssertEqual(try rgba(image), expected, label)
                    XCTAssertEqual(Bitmap.mainIndicatorRenders - before, hasArtwork ? state.renders : 1, label)
                }
            }
        }
    }

    func testPerformanceUncachedLibraryPosters() async throws {
        try PerformanceProbe.requireEnabled()
        let environment = environment(.leftToRight)
        let items = [movie(), movie(played: true), movie(progress: 0.4)]
        let sources = (0..<60).map { _ in artwork() }
        try await PerformanceProbe.measure(self, scenario: "library-poster-composition") {
            purge()
            let before = Bitmap.mainIndicatorRenders
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            var posters = 0
            for (index, source) in sources.enumerated() {
                let key = key(source, items[index % items.count], environment)
                if await Bitmap.composite(source: source, key: key, environment: environment) != nil { posters += 1 }
            }
            XCTAssertEqual(posters, sources.count)
            return [
                "posters": posters, "mainIndicatorRenders": Bitmap.mainIndicatorRenders - before,
                "mainThreadMicroseconds": Int(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1_000
            ]
        }
    }

    private var series: MediaItem {
        MediaItem(id: "series", title: "Series", kind: .series, unwatchedEpisodeCount: 12)
    }

    private func movie(played: Bool = false, progress: Double? = nil) -> MediaItem {
        MediaItem(id: "movie", title: "Movie", kind: .movie, resumePosition: progress.map { $0 * 6_000 },
                  playedPercentage: progress, isPlayed: played)
    }

    private func environment(_ direction: LayoutDirection) -> EnvironmentValues {
        var result = EnvironmentValues()
        result.plozzWatchStatusIndicator = .watched
        result.plozzShowsUnwatchedEpisodeCount = true
        result.colorScheme = .dark
        result.themePalette = .dark
        result.layoutDirection = direction
        return result
    }

    private func key(_ source: UIImage?, _ item: MediaItem, _ environment: EnvironmentValues) -> Bitmap.Key {
        .init(image: source, presentation: .init(item: item, spoilerSettings: .default, environment: environment),
              size: size, scale: 2)
    }

    private func render(_ item: MediaItem, hasArtwork: Bool, environment: EnvironmentValues) throws -> [UInt8] {
        let source = hasArtwork ? artwork() : nil
        return try rgba(XCTUnwrap(Bitmap.image(
            source: source, key: key(source, item, environment), environment: environment
        )?.cgImage))
    }

    private func artwork() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 300, height: 450)).image { context in
            for band in 0..<45 {
                UIColor(hue: CGFloat(band) / 45, saturation: 0.7, brightness: 0.8, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: band * 10, width: 300, height: 10))
            }
        }
    }

    private func rgba(_ bitmap: CGImage) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: bitmap.width * bitmap.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: bitmap.width, height: bitmap.height, bitsPerComponent: 8,
            bytesPerRow: bitmap.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(bitmap, in: CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
        return pixels
    }

    private func purge() {
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }
}
#endif
