import AppKit
@testable import AppShellMac
import CoreModels
import FeatureAuthCore
import SwiftUI
import Synchronization
import XCTest

@MainActor
final class MacPosterFadeTests: XCTestCase {
    func testColdPosterFadesOverPlaceholderAndWarmRevisitPaintsImmediately() async throws {
        try await checkReveal(reduceMotion: false)
    }

    func testReducedMotionSkipsIntermediateFrames() async throws {
        try await checkReveal(reduceMotion: true)
    }

    func testUnavailableBackdropFallsBackToTitledPosterWithoutReplayingOnRevisit() async throws {
        let bytes = try XCTUnwrap(ImageRenderer(content: Color.white.frame(width: 80, height: 120))
            .nsImage?.tiffRepresentation)
        let server = try LoopbackHTTPServer { request in
            guard request.target == "/poster" else { return .init(status: 404) }
            return .init(headers: ["Content-Type": "image/tiff"], body: bytes)
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let session = try makeSession(base)
        defer { session.library?.deactivate() }
        let item = MediaItem(id: "movie", title: "Midnight Sun", kind: .movie,
                             posterURL: base.appendingPathComponent("poster"), backdropURL: base.appendingPathComponent("missing"))
        let card = MacResumeCardFace(item: item, style: .logoAndArtwork, details: .detailed, showsCaption: false)
            .frame(width: 240).environment(session)
        let host = NSHostingView(rootView: card)
        let window = makeWindow()
        window.setContentSize(host.fittingSize)
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        func showsUndimmedPoster(_ view: NSView) throws -> Bool {
            let frame = try capture(view)
            let color = try XCTUnwrap(frame.colorAt(x: frame.pixelsWide / 5, y: frame.pixelsHigh / 5)?.usingColorSpace(.sRGB))
            return color.brightnessComponent > 0.96 && color.alphaComponent > 0.96
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while try !showsUndimmedPoster(host) {
            guard ContinuousClock.now < deadline else { return XCTFail("Titled fallback remained blank or dimmed") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let revisit = NSHostingView(rootView: card)
        window.contentView = revisit
        XCTAssertTrue(try showsUndimmedPoster(revisit))
        let requests = await server.requests.map(\.target).filter { $0 == "/missing" || $0 == "/poster" }
        XCTAssertEqual(requests, ["/missing", "/poster"])
    }

    private func checkReveal(reduceMotion: Bool) async throws {
        let bytes = try XCTUnwrap(ImageRenderer(content: Color.white
            .frame(width: 80, height: 120)).nsImage?.tiffRepresentation)
        let gate = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish() }
        let requested = expectation(description: "Cold poster requested")
        let server = try LoopbackHTTPServer { request in
            guard request.target == "/poster" else { return .init(status: 404) }
            requested.fulfill()
            for await _ in gate.stream { break }
            return .init(headers: ["Content-Type": "image/tiff"], body: bytes)
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let session = try makeSession(base)
        defer { session.library?.deactivate() }
        let url = base.appendingPathComponent("poster")
        let poster = MacArtwork(url: url, fadeIn: true) { image in
            if let image { image.resizable() } else { Color.black }
        }
        .frame(width: 80, height: 120)
        .background(.red)
        .environment(session)
        .environment(\._accessibilityReduceMotion, reduceMotion)
        let window = makeWindow()
        defer { window.close() }
        let host = NSHostingView(rootView: poster)
        window.contentView = host
        window.orderFront(nil)
        await fulfillment(of: [requested], timeout: 5)
        let before = try synchronousPixel(host)
        XCTAssertLessThan(before.brightnessComponent, 0.04)
        gate.continuation.finish()

        var intermediate = false
        let deadline = ContinuousClock.now + .seconds(5)
        while true {
            let frame = try capture(host)
            let pixel = try center(frame)
            guard abs(pixel.redComponent - pixel.greenComponent) < 0.05 else {
                return XCTFail("Page flashed through the poster")
            }
            if pixel.brightnessComponent > 0.96 { break }
            if !intermediate, pixel.brightnessComponent > 0.04 {
                intermediate = true
                let shot = XCTAttachment(data: try XCTUnwrap(frame.representation(using: .png, properties: [:])),
                                         uniformTypeIdentifier: "public.png")
                shot.name = "Poster-intermediate"
                shot.lifetime = .keepAlways
                add(shot)
            }
            guard ContinuousClock.now < deadline else { return XCTFail("Poster never reached full opacity") }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(intermediate, !reduceMotion)

        let revisit = NSHostingView(rootView: poster)
        window.contentView = revisit
        let first = try synchronousPixel(revisit)
        XCTAssertGreaterThan(min(first.redComponent, first.greenComponent, first.blueComponent), 0.95,
                             "Warm first frame was blank")
        await Task.yield()
        let warm = try synchronousPixel(revisit)
        XCTAssertGreaterThan(min(warm.redComponent, warm.greenComponent, warm.blueComponent), 0.95,
                             "A decoded poster replayed its fade")
        let count = await server.requests.filter { $0.target == "/poster" }.count
        XCTAssertEqual(count, 1)
    }

    func testChangingProtectionAndProfileClearsOldArtAndOnlyShowsTitleOnFailure() async throws {
        let bytes = try XCTUnwrap(ImageRenderer(content: Color.white.frame(width: 80, height: 120))
            .nsImage?.tiffRepresentation)
        let requests = Mutex(0)
        let gate = AsyncStream.makeStream(of: Void.self)
        let replacement = AsyncStream.makeStream(of: Void.self)
        defer { gate.continuation.finish(); replacement.continuation.finish() }
        let requested = expectation(description: "Protected replacement requested")
        let switched = expectation(description: "New profile loads its own copy")
        let server = try LoopbackHTTPServer { request in
            guard request.target == "/logo" else { return .init(status: 404) }
            switch requests.withLock({ $0 += 1; return $0 }) {
            case 1:
                return .init(headers: ["Content-Type": "image/tiff"], body: bytes)
            case 2:
                requested.fulfill()
                for await _ in gate.stream { break }
                return .init(headers: ["Content-Type": "image/tiff"], body: bytes)
            default:
                switched.fulfill()
                for await _ in replacement.stream { break }
                return .init(status: 404)
            }
        }
        addTeardownBlock { await server.stop() }
        let base = try await server.start()
        let session = try makeSession(base)
        let library = try XCTUnwrap(session.library)
        defer { session.library?.deactivate() }
        let url = base.appendingPathComponent("logo")
        _ = try await library.artwork.image(url: url, maxPixels: 560, library: library)
        let window = makeWindow()
        defer { window.close() }
        func logo(_ url: URL?, blurred: Bool) -> some View {
            MacArtwork(url: url, blurred: blurred, fadeIn: true) { image, unavailable in
                if let image { image.resizable() }
                else if unavailable { Color(red: 0, green: 1, blue: 0) }
                else { Color.black }
            }
            .frame(width: 80, height: 120)
            .environment(session)
        }
        let host = NSHostingView(rootView: logo(nil, blurred: false))
        window.contentView = host
        window.orderFront(nil)
        XCTAssertGreaterThan(try synchronousPixel(host).greenComponent, 0.5)
        host.rootView = logo(url, blurred: false)
        XCTAssertGreaterThan(try synchronousPixel(host).redComponent, 0.95)
        host.rootView = logo(url, blurred: true)
        await fulfillment(of: [requested], timeout: 5)
        XCTAssertLessThan(try synchronousPixel(host).brightnessComponent, 0.04)
        session.addProfile(named: "Second viewer")
        await fulfillment(of: [switched], timeout: 5)
        XCTAssertFalse(library.active)
        gate.continuation.finish()
        let pending = try synchronousPixel(host)
        XCTAssertLessThan(pending.brightnessComponent, 0.04)
        replacement.continuation.finish()
        let deadline = ContinuousClock.now + .seconds(5)
        while true {
            let pixel = try synchronousPixel(host)
            if pixel.greenComponent > 0.5 {
                XCTAssertGreaterThan(pixel.greenComponent - pixel.redComponent, 0.25, "A cancelled load revealed old artwork")
                break
            }
            XCTAssertLessThan(pixel.brightnessComponent, 0.04)
            guard ContinuousClock.now < deadline else { return XCTFail("Failed logo did not yield to the title") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makeSession(_ base: URL) throws -> MacSession {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        session.choosingServer = true
        let server = MediaServer(id: "fixture", name: "Fixture", baseURL: base, provider: .jellyfin)
        try session.connect(UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        return session
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 80, height: 120),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    private func synchronousPixel(_ host: NSView) throws -> NSColor {
        try center(capture(host))
    }

    private func capture(_ host: NSView) throws -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded()
        host.window?.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    private func center(_ bitmap: NSBitmapImageRep) throws -> NSColor {
        try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    }
}
