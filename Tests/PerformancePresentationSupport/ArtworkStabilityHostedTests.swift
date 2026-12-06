import CoreModels
@testable import CoreUI
import Observation
import SwiftUI
import UIKit
import XCTest

@MainActor
final class ArtworkStabilityHostedTests: XCTestCase {
    func testCaptionFreePosterStaysBlankUntilArtworkLoadsOrFails() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        fixture.window.frame.size = CGSize(width: 480, height: 640)
        let size = CGSize(width: 160, height: 240)
        let data = try XCTUnwrap(UIGraphicsImageRenderer(size: size).image {
            UIColor.red.setFill()
            $0.fill(CGRect(origin: .zero, size: size))
        }.pngData())
        for succeeds in [true, false] {
            let (stream, release) = AsyncStream<Void>.makeStream()
            let gate = Task { for await _ in stream {} }
            defer { release.finish() }
            let server = try IPTVTestHTTPServer(beforeBodyChunk: { await gate.value }) { _ in
                .init(data: succeeds ? data : Data([0]), headers: ["Content-Type": "image/png"])
            }
            addTeardownBlock { await server.stop() }
            let url = try await server.start().appendingPathComponent("poster.png")
            let item = MediaItem(id: UUID().uuidString, title: "Orbit", kind: .movie, posterURL: url)
            let card = PosterCardView(item: item, enablesAsyncArtworkFallback: false, action: {})
                .frame(width: 260)
                .environment(\.plozzCardCaptionsHidden, true)
                .environment(\.plozzCardStyle, .borderless)
                .environment(\.plozzCardFocusStyle, .system)
                .environment(\.colorScheme, .dark)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
                .disabled(true)
            fixture.window.rootViewController = UIHostingController(rootView: card)
            fixture.window.makeKeyAndVisible()
            fixture.window.layoutIfNeeded()
            let deadline = ContinuousClock.now + .seconds(5)
            while await server.requestCount == 0, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            let requests = await server.requestCount
            XCTAssertGreaterThan(requests, 0, "Observe the actual suspended poster request.")
            let pending = try posterCenterColors(in: fixture.window)
            XCTAssertLessThan(pending.contrast, 8,
                              "The loading surface must contain neither a glyph nor a title.")
            release.finish()
            let settled = ContinuousClock.now + .seconds(8)
            var didSettle = false
            repeat {
                let colors = try posterCenterColors(in: fixture.window)
                didSettle = succeeds ? colors.red : colors.contrast > 60
                if !didSettle { try await Task.sleep(for: .milliseconds(40)) }
            } while !didSettle && ContinuousClock.now < settled
            if !didSettle {
                let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: fixture.window.bounds).image { _ in
                    fixture.window.drawHierarchy(in: fixture.window.bounds, afterScreenUpdates: true)
                })
                attachment.name = "unsettled-card-\(succeeds)"
                add(attachment)
                XCTFail("Unexpected artwork: \(try posterCenterColors(in: fixture.window)), success expected: \(succeeds)")
            }
            await server.stop()
        }
    }

    private func posterCenterColors(in window: UIWindow) throws -> (red: Bool, contrast: Int) {
        let size = CGSize(width: 100, height: 100)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            renderer.cgContext.translateBy(x: size.width / 2 - window.bounds.midX, y: size.height / 2 - window.bounds.midY)
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let cg = try XCTUnwrap(image.cgImage)
        var pixels = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: cg.width, height: cg.height, bitsPerComponent: 8,
                bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cg, in: CGRect(origin: .zero, size: size))
        }
        var low: UInt8 = 255, high: UInt8 = 0, red = true
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            low = min(low, pixels[offset])
            high = max(high, pixels[offset])
            red = red && pixels[offset] > 180 && pixels[offset + 1] < 50 && pixels[offset + 2] < 50
        }
        return (red, Int(high) - Int(low))
    }

    func testVisibleColdPosterFadesAndCachedRevisitPaintsImmediately() async throws {
        try await checkPosterHandoff(reduceMotion: false)
    }

    func testReduceMotionReplacesPlaceholderWithoutAnIntermediateFrame() async throws {
        try await checkPosterHandoff(reduceMotion: true)
    }

    private func checkPosterHandoff(reduceMotion: Bool) async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        let gate = OnlineGate()
        let model = fixture.model
        let underlayRemoved = expectation(description: "The placeholder leaves after the first poster fades in")
        let poster = FallbackAsyncImage(
            references: [.remote(fixture.second)], variant: .posterCard,
            artworkPolicy: .init(area: .home, settings: .init(preference: .online)),
            asyncFallbackURL: {
                await MainActor.run { model.lookups += 1 }
                return await gate.value()
            },
            onResolveReference: { model.selected = $0 }, pinIdentity: model.subject
        ) { image in
            image.resizable()
        } placeholder: { Color.black.onDisappear { underlayRemoved.fulfill() } }
            .showingPlaceholderWhileLoading(true)
            .revealingVisiblePoster()
            .frame(width: 100, height: 80)
            .background(Color.white)
            .environment(\._accessibilityReduceMotion, reduceMotion)
        func mount() {
            fixture.window.rootViewController = UIHostingController(rootView: poster)
            fixture.window.makeKeyAndVisible()
            fixture.window.layoutIfNeeded()
        }
        mount()
        try await waitUntil { model.lookups == 1 }
        let center = CGPoint(x: fixture.window.bounds.midX, y: fixture.window.bounds.midY)
        XCTAssertEqual(try renderedPosterPixel(in: fixture.window, at: center), [0, 0, 0, 255])
        await gate.finish(fixture.first)
        try await waitUntil { model.selected == .remote(fixture.first) }
        var pixels: [[UInt8]] = []
        let deadline = ContinuousClock.now + .seconds(1)
        repeat {
            pixels.append(try renderedPosterPixel(in: fixture.window, at: center))
            if pixels.last == [255, 0, 0, 255] { break }
            try await Task.sleep(for: .milliseconds(10))
        } while ContinuousClock.now < deadline
        XCTAssertEqual(pixels.last, [255, 0, 0, 255])
        XCTAssertTrue(pixels.allSatisfy { $0[1] < 5 && $0[2] < 5 }, "White page flashed behind the poster: \(pixels)")
        if reduceMotion {
            XCTAssertTrue(pixels.allSatisfy { $0[0] == 0 || $0[0] == 255 }, "Reduce Motion animated the poster: \(pixels)")
        } else {
            XCTAssertTrue(pixels.contains { (5...249).contains($0[0]) }, "No intermediate poster opacity: \(pixels)")
        }
        await fulfillment(of: [underlayRemoved], timeout: 1)

        fixture.window.rootViewController = nil
        mount()
        XCTAssertEqual(try renderedPosterPixel(in: fixture.window, at: center), [255, 0, 0, 255],
                       "Revisiting a decoded poster must not replay its fade.")
    }

    func testVisiblePosterRevealsDuringScrollingButRespectsReduceMotionAndClipping() async throws {
        final class MovingRail: UIScrollView {
            var moving = false
            override var isDecelerating: Bool { moving }
        }
        let fixture = try await Fixture()
        defer { fixture.close() }
        fixture.window.rootViewController = UIViewController()
        fixture.window.makeKeyAndVisible()
        let rail = MovingRail(frame: CGRect(x: 0, y: 0, width: 120, height: 80))
        let poster = UIView(frame: CGRect(x: 10, y: 10, width: 60, height: 60))
        fixture.window.addSubview(rail)
        rail.addSubview(poster)
        let key = PosterArtworkReveal.animationKey
        rail.moving = true
        rail.clipsToBounds = false
        PosterArtworkReveal.animate(poster, reduceMotion: true)
        XCTAssertNil(poster.layer.animation(forKey: key))
        PosterArtworkReveal.animate(poster, reduceMotion: false)
        XCTAssertNotNil(poster.layer.animation(forKey: key))
        poster.layer.removeAnimation(forKey: key)
        poster.frame.origin.x = 130
        PosterArtworkReveal.animate(poster, reduceMotion: false)
        XCTAssertNil(poster.layer.animation(forKey: key))
        rail.moving = false
        poster.frame.origin.x = 10
        PosterArtworkReveal.animate(poster, reduceMotion: false)
        XCTAssertNotNil(poster.layer.animation(forKey: key))
    }

    func testLateCandidatesCannotReplacePaintedArtwork() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        fixture.model.references = [.remote(fixture.first)]
        fixture.mount()
        try await waitUntil { fixture.model.selected == .remote(fixture.first) }
        fixture.model.references = [.remote(fixture.second), .remote(fixture.first)]
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(fixture.model.selected, .remote(fixture.first))
        XCTAssertEqual(fixture.model.distinctSelections, [.remote(fixture.first)])
        try fixture.assertRedImage()
    }

    func testPreferredSourceWaitsRatherThanPaintingCachedLibraryFallback() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        _ = await ArtworkImageCache.shared.image(for: fixture.first, variant: .landscapeCard)
        fixture.model.references = [.remote(fixture.first)]
        fixture.model.preference = .online
        let gate = OnlineGate()
        fixture.model.lookup = { await gate.value() }
        fixture.mount()
        try await waitUntil { fixture.model.lookups == 1 }
        XCTAssertNil(fixture.model.selected)
        await gate.finish(fixture.second)
        try await waitUntil { fixture.model.selected == .remote(fixture.second) }
        XCTAssertEqual(fixture.model.distinctSelections, [.remote(fixture.second)])
    }

    func testSubjectAndPreferenceChangesResolveAgain() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        fixture.model.references = [.remote(fixture.first)]
        let preferred = fixture.second
        fixture.model.lookup = { preferred }
        fixture.mount()
        try await waitUntil { fixture.model.selected == .remote(fixture.first) }
        fixture.model.preference = .online
        try await waitUntil { fixture.model.selected == .remote(fixture.second) }
        fixture.model.preference = .library
        fixture.model.subject = "another-title"
        fixture.model.references = [.remote(fixture.first)]
        try await waitUntil { fixture.model.selected == .remote(fixture.first) }
        try fixture.assertRedImage()
    }

    func testPerformanceFirstPaintAndLateMetadata() async throws {
        try PerformanceProbe.requireEnabled()
        try await PerformanceProbe.measure(self, scenario: "artwork-first-paint") {
            let fixture = try await Fixture()
            defer { fixture.close() }
            fixture.model.preference = .online
            fixture.model.references = [.remote(fixture.first)]
            let preferred = fixture.second
            fixture.model.lookup = {
                try? await Task.sleep(for: .milliseconds(150))
                return Task.isCancelled ? nil : preferred
            }
            let start = ContinuousClock.now
            fixture.mount()
            try await waitUntil { fixture.model.selected == .remote(preferred) }
            let firstPaint = start.duration(to: .now).components
            for index in 0..<12 {
                fixture.model.references = index.isMultiple(of: 2)
                    ? [.remote(fixture.first), .remote(preferred)]
                    : [.remote(preferred), .remote(fixture.first)]
                try await Task.sleep(for: .milliseconds(20))
            }
            return [
                "mountedImages": 1,
                "metadataUpdates": 12,
                "sourceLookups": fixture.model.lookups,
                "distinctSelections": fixture.model.distinctSelections.count,
                "firstPaintMicroseconds": Int(firstPaint.seconds * 1_000_000 + firstPaint.attoseconds / 1_000_000_000_000)
            ]
        }
    }

    private func waitUntil(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "Artwork did not reach the required state.", file: file, line: line)
    }

    private actor OnlineGate {
        private var result: URL?
        func value() async -> URL? {
            while result == nil, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(10))
            }
            return Task.isCancelled ? nil : result
        }
        func finish(_ url: URL) {
            result = url
        }
    }

    @MainActor @Observable
    final class Model {
        var references: [ArtworkReference] = []
        var preference = ArtworkPreference.library
        var subject = UUID().uuidString
        var lookup: (@Sendable () async -> URL?)?
        var selected: ArtworkReference?
        var distinctSelections: [ArtworkReference] = []
        var lookups = 0
    }

    private struct Artwork: View {
        let model: Model
        var body: some View {
            FallbackAsyncImage(
                references: model.references, variant: .landscapeCard,
                artworkPolicy: .init(area: .details, settings: .init(preference: model.preference)),
                asyncFallbackURL: model.lookup.map { lookup in
                    {
                        await MainActor.run { model.lookups += 1 }
                        return await lookup()
                    }
                },
                onResolveReference: { reference in
                    model.selected = reference
                    if let reference, model.distinctSelections.last != reference {
                        model.distinctSelections.append(reference)
                    }
                },
                pinIdentity: model.subject
            ) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.black
            }
            .frame(width: 160, height: 90)
        }
    }

    @MainActor
    private final class Fixture {
        let model = Model()
        let directory: URL
        let first: URL
        let second: URL
        let window: UIWindow
        let previous: UIWindow?
        var host: UIHostingController<Artwork>?

        init() async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
                  ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive })
            previous = scene.windows.first(where: \.isKeyWindow)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 160, height: 90)
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            first = directory.appendingPathComponent("first.png")
            second = directory.appendingPathComponent("second.png")
            for (url, color) in [(first, UIColor.red), (second, UIColor.blue)] {
                let image = UIGraphicsImageRenderer(size: CGSize(width: 160, height: 90)).image {
                    color.setFill()
                    $0.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
                }
                try XCTUnwrap(image.pngData()).write(to: url)
            }
        }

        func mount() {
            let host = UIHostingController(rootView: Artwork(model: model))
            self.host = host
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
        }

        func assertRedImage(file: StaticString = #filePath, line: UInt = #line) throws {
            window.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image {
                window.layer.render(in: $0.cgContext)
            }

            let rendered = try XCTUnwrap(image.cgImage)
            let center = try XCTUnwrap(rendered.cropping(to: CGRect(
                x: rendered.width / 2, y: rendered.height / 2, width: 1, height: 1
            )))
            var pixel = [UInt8](repeating: 0, count: 4)
            try pixel.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(
                    data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(center, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            XCTAssertGreaterThan(pixel[0], 200, file: file, line: line)
            XCTAssertLessThan(pixel[2], 30, file: file, line: line)
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            host = nil
            previous?.makeKeyAndVisible()
            do { try FileManager.default.removeItem(at: directory) }
            catch { XCTFail("Could not remove owned artwork fixture: \(error)") }
        }
    }
}

@MainActor
func renderedPosterPixel(in window: UIWindow, at point: CGPoint, afterScreenUpdates: Bool = true) throws -> [UInt8] {
    let image = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { output in
        output.cgContext.translateBy(x: -point.x, y: -point.y)
        XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: afterScreenUpdates))
    }
    let color = try XCTUnwrap(image.cgImage)
    var pixel = [UInt8](repeating: 0, count: 4)
    try pixel.withUnsafeMutableBytes { bytes in
        let context = try XCTUnwrap(CGContext(
            data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(color, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return pixel
}
