#if os(tvOS)
import CoreModels
import CoreUI
import SharedRendering
import SwiftUI
import UIKit
import XCTest

@MainActor
final class HeroArrivalHostedTests: XCTestCase {
    private struct Row: View {
        let ratings: [ExternalRating]

        var body: some View {
            VStack { AdaptiveMediaMetadataRow(facts: [], ratings: ratings, badges: []) }
                .heroFactArrivals(ratings: ratings, familyGuidanceAge: nil, badges: [])
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .environment(\.colorScheme, .dark)
        }
    }

    func testScoresThatArriveLateFadeInAndFirstOnesDoNot() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 600, height: 120)
        defer { window.isHidden = true }
        let imdb = ExternalRating(source: .imdb, value: 7.9, scale: .outOfTen)

        func brightest() throws -> Int {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            }
            let source = try XCTUnwrap(image.cgImage)
            var bytes = [UInt8](repeating: 0, count: source.width * source.height)
            let context = try XCTUnwrap(CGContext(
                data: &bytes, width: source.width, height: source.height, bitsPerComponent: 8, bytesPerRow: source.width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
            return Int(bytes.max() ?? 0)
        }
        func levels(until finished: (Int) -> Bool) async throws -> [Int] {
            var result: [Int] = []
            let deadline = ContinuousClock.now + .seconds(4)
            repeat {
                result.append(try brightest())
                try await Task.sleep(for: .milliseconds(8))
            } while !finished(result.last ?? 0) && ContinuousClock.now < deadline
            return result
        }

        let host = UIHostingController(rootView: Row(ratings: [imdb]))
        window.rootViewController = host
        window.isHidden = false
        let first = try await levels { $0 > 200 }
        XCTAssertGreaterThan(first.last ?? 0, 200)
        XCTAssertFalse(first.contains { $0 > 30 && $0 < 180 }, "\(first)")

        host.rootView = Row(ratings: [])
        _ = try await levels { $0 < 10 }
        host.rootView = Row(ratings: [imdb])
        let late = try await levels { $0 > 200 }
        XCTAssertGreaterThan(late.last ?? 0, 200)
        XCTAssertTrue(late.contains { $0 > 30 && $0 < 180 }, "\(late)")
    }
}
#endif
