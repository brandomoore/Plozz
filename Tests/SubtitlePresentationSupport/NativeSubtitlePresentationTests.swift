import AVFoundation
import CoreModels
@testable import EnginePlozzigen
import Network
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import FeaturePlayback
@testable import CoreUI

@MainActor
final class NativeSubtitlePresentationTests: XCTestCase {
    #if os(tvOS)
    func testNativeAnimationFollowsDecodedPicturesAndReleasesThePlayerOnFallback() async throws {
        let item = AVPlayerItem(url: try fixtureURL("glow-hd.mp4"))
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        let window = try await mount(NativeVideoEngine(startsMuted: true), subtitles: LiveSubtitleModel())
        defer {
            player.replaceCurrentItem(with: nil)
            window.isHidden = true
            window.rootViewController = nil
        }
        let host = UIView(frame: window.bounds)
        window.addSubview(host)
        let video = AVPlayerLayer(player: player)
        video.frame = host.bounds
        host.layer.addSublayer(video)
        player.play()
        try await waitUntil { video.isReadyForDisplay && player.rate == 1 && item.timebase != nil }
        let presenter = TimedSubtitlePicture(item: item, timebase: try XCTUnwrap(item.timebase), host: host)
        let output = try XCTUnwrap(item.outputs.compactMap { $0 as? AVPlayerItemVideoOutput }.first)
        XCTAssertFalse(output.suppressesPlayerRendering)
        func advance() {
            let first = Int((item.currentTime().seconds * 30).rounded(.down))
            let pictures = (first...first + 4).map {
                SubtitlePicture(source: Double($0) / 30 + 2, presentation: Double($0) / 30)
            }
            presenter.present(pictures, in: host.bounds)
        }
        try await waitUntil { advance(); return presenter.isPresenting }
        let layer = try XCTUnwrap(host.layer.sublayers?.last as? AVSampleBufferDisplayLayer)
        XCTAssertTrue(layer.isReadyForDisplay)
        XCTAssertTrue(layer.controlTimebase === item.timebase)
        presenter.present([], in: host.bounds)
        XCTAssertTrue(layer.isHidden, "Missing source pictures must expose the native player, not a frozen frame.")
        presenter.detach()
        XCTAssertNil(layer.superlayer)
        XCTAssertFalse(item.outputs.contains(output))
        XCTAssertTrue(video.player === player)
    }
    #endif

    func testScheduledArtworkFollowsPausedVideoThroughReplacementResizeAndClear() async throws {
        let item = AVPlayerItem(url: try fixtureURL("glow-hd.mp4"))
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        let model = LiveSubtitleModel()
        let window = try await mount(NativeVideoEngine(startsMuted: true), subtitles: model)
        defer {
            player.replaceCurrentItem(with: nil)
            window.isHidden = true
            window.rootViewController = nil
        }
        let surface = ScheduledASSArtworkView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        surface.bitmapLayout = .init(style: .default, videoRect: nil, activePictureRect: nil,
                                     sourceAspectRatio: nil, controls: [])
        window.addSubview(surface)
        try await waitUntil { item.status == .readyToPlay && item.timebase != nil }
        let clock = try XCTUnwrap(item.timebase)
        let bitmap = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 20, height: 10)).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        }.cgImage)
        func sign(_ x: Double) -> SubtitleCue {
            .init(id: 1, start: 0, end: 10, body: .image(.init(
                cgImage: bitmap, normalizedRect: CGRect(x: x, y: 0.2, width: 0.2, height: 0.1),
                controlAvoidance: .fixed
            )))
        }
        surface.display([sign(0.1)], at: 0, clock: .player(item))
        let layer = try XCTUnwrap(surface.layer.sublayers?.compactMap { $0 as? AVSampleBufferDisplayLayer }.first)
        XCTAssertTrue(layer.controlTimebase === clock)
        func shows(_ left: Bool, _ right: Bool) -> Bool {
            guard let pixels = layer.sampleBufferRenderer.displayedPixelBuffer(),
                  CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return false }
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) else { return false }
            let row = CVPixelBufferGetHeight(pixels) / 4 * CVPixelBufferGetBytesPerRow(pixels)
            let width = CVPixelBufferGetWidth(pixels)
            return width == Int(surface.bounds.width * surface.traitCollection.displayScale)
                && (base[row + (width / 5) * 4 + 3] > 128) == left
                && (base[row + (width * 4 / 5) * 4 + 3] > 128) == right
        }
        try await waitUntil { shows(true, false) }
        surface.display([sign(0.7)], at: 0, clock: .player(item))
        surface.frame.size = CGSize(width: 480, height: 270)
        surface.layoutIfNeeded()
        try await waitUntil { shows(false, true) }
        surface.display([], at: 0, clock: .player(item))
        try await waitUntil { shows(false, false) }
        surface.display([sign(0.1)], at: 0, clock: .player(item))
        #if os(tvOS)
        surface.display([], at: 2, clock: .player(item))
        surface.display([sign(0.7)], at: 3, clock: .player(item))
        XCTAssertNil(surface.animatedPlayerItem, "Ordinary dialogue should not attach a video output.")
        surface.display([sign(0.4)], at: 0.04, clock: .player(item))
        surface.display([sign(0.7)], at: 0.08, clock: .player(item))
        XCTAssertTrue(surface.animatedPlayerItem === item)
        #endif
        surface.reset()
        #if os(tvOS)
        XCTAssertNil(surface.animatedPlayerItem)
        #endif
        XCTAssertNil(layer.superlayer)
        XCTAssertTrue(surface.layer.sublayers?.isEmpty ?? true)
    }

    func testLateArtworkReplacesBlankWhenPausedOneMediaTickBeforePicturePTS() async throws {
        let window = try await mount(NativeVideoEngine(startsMuted: true), subtitles: LiveSubtitleModel())
        defer { window.isHidden = true; window.rootViewController = nil }
        var clock: CMTimebase?
        XCTAssertEqual(CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(),
                                                       timebaseOut: &clock), noErr)
        let held = try XCTUnwrap(clock)
        let pts = CMTime(value: 1_756_710, timescale: 90_000)
        let tick = CMTime(value: 1, timescale: 90_000)
        XCTAssertEqual(CMTimebaseSetTime(held, time: pts - tick), noErr)
        let view = ScheduledASSArtworkView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        view.bitmapLayout = .init(style: .default, videoRect: nil, activePictureRect: nil,
                                  sourceAspectRatio: nil, controls: [])
        window.addSubview(view)
        view.display([], at: pts.seconds - 0.005, clock: .software(held))
        let layer = try XCTUnwrap(view.layer.sublayers?.compactMap { $0 as? AVSampleBufferDisplayLayer }.first)
        func painted() -> Bool? {
            guard let buffer = layer.sampleBufferRenderer.displayedPixelBuffer(),
                  CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            return CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self)[3] == 255
        }
        try await waitUntil { painted() == false }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { ctx in
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let sign = SubtitleImage(cgImage: try XCTUnwrap(image.cgImage),
                                 normalizedRect: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.display([.init(id: 1, start: 0, end: 30, body: .image(sign))], at: pts.seconds, clock: .software(held))
        try await waitUntil { painted() == true }
        view.display([], at: pts.seconds + 0.04, clock: .software(held))
        try await waitUntil { layer.sampleBufferRenderer.status == .rendering }
        XCTAssertEqual(painted(), true)
        XCTAssertEqual(CMTimebaseSetTime(held, time: pts + CMTime(value: 1, timescale: 24)), noErr)
        try await waitUntil { painted() == false }
    }

    func testScheduledASSFollowsThePictureAcrossPauseOffReselectionAndSeek() async throws {
        let engine = try PlozzigenVideoEngine()
        engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true))
        let model = LiveSubtitleModel()
        model.beginLiveFeed()
        engine.onSubtitleCues = { model.updateLiveCues($0) }
        let window = try await mount(engine, subtitles: model)
        defer { engine.onSubtitleCues = nil; engine.stop(); window.isHidden = true; window.rootViewController = nil }
        await engine.load(request: request(try fixtureURL("ass-sync.mkv"), tracks: []), startPosition: 0)
        try await waitUntil(timeout: 30) { engine.isPlaybackPositionReady && !engine.subtitleTracks.isEmpty }
        let track = try XCTUnwrap(engine.subtitleTracks.first { $0.codec == "ass" })
        engine.selectSubtitleTrack(track)
        engine.play()
        try await waitUntil { artwork(in: window) != nil && model.videoRect != nil }
        let view = try XCTUnwrap(artwork(in: window))
        func marker() -> Bool? {
            guard let layer = view.layer.sublayers?.compactMap({ $0 as? AVSampleBufferDisplayLayer }).first,
                  let pixels = layer.sampleBufferRenderer.displayedPixelBuffer(), let video = model.videoRect,
                  CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
                  CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return nil }
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self),
                  !view.bounds.isEmpty else { return nil }
            let x = Int((video.minX + video.width * 400 / 640) * CGFloat(CVPixelBufferGetWidth(pixels)) / view.bounds.width)
            let y = Int((video.minY + video.height * 150 / 360) * CGFloat(CVPixelBufferGetHeight(pixels)) / view.bounds.height)
            guard (0..<CVPixelBufferGetWidth(pixels)).contains(x), (0..<CVPixelBufferGetHeight(pixels)).contains(y) else { return nil }
            return base[y * CVPixelBufferGetBytesPerRow(pixels) + x * 4 + 3] > 200
        }
        for second in 2...4 {
            for (time, visible) in [(Double(second) + 0.2, true), (Double(second) + 0.7, false)] {
                try await waitUntil { engine.subtitlePresentationTime >= time }
                XCTAssertLessThan(engine.subtitlePresentationTime, time + 0.2)
                XCTAssertEqual(marker(), visible, "ASS at \(time)")
            }
        }
        try await waitUntil { engine.subtitlePresentationTime >= 5.2 }
        engine.pause()
        try await waitUntil { marker() == true }
        engine.selectSubtitleTrack(nil)
        try await waitUntil { marker() != true }
        engine.selectSubtitleTrack(track)
        try await waitUntil { marker() == true }
        XCTAssertTrue(engine.isPaused)
        await engine.seek(to: 3.75)
        try await waitUntil { abs(engine.subtitlePresentationTime - 3.75) < 0.1 && marker() != true }
        await engine.seek(to: 3.25)
        try await waitUntil { abs(engine.subtitlePresentationTime - 3.25) < 0.1 && marker() == true }
        XCTAssertTrue(engine.isPaused)
    }

    private func artwork(in view: UIView) -> ScheduledASSArtworkView? {
        if let view = view as? ScheduledASSArtworkView { return view }
        for child in view.subviews {
            if let found = artwork(in: child) { return found }
        }
        return nil
    }

    func testLocalMarkedASSAtPictureBoundaries() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["PLOZZ_MARKED_ASS"], let points = env["PLOZZ_MARKED_TIMES"] else {
            throw XCTSkip("Supply a private 23.976 fps marked clip and source picture times.")
        }
        let times = try points.split(separator: ",").map { try XCTUnwrap(Double($0)) }
        guard !times.isEmpty, times.allSatisfy({ $0.isFinite && (0...75).contains($0) }) else {
            return XCTFail("Use source picture times from a short marked clip.")
        }
        let engine = try PlozzigenVideoEngine()
        engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true))
        let model = LiveSubtitleModel()
        model.beginLiveFeed()
        engine.onSubtitleCues = { model.updateLiveCues($0) }
        let window = try await mount(engine, subtitles: model)
        defer { engine.onSubtitleCues = nil; engine.stop(); window.isHidden = true; window.rootViewController = nil }
        let source = PlaybackRequest(item: MediaItem(id: "marked", title: "Fixture", kind: .movie),
                                     streamURL: URL(fileURLWithPath: path))
        await engine.load(request: source, startPosition: 0)
        try await waitUntil(timeout: 30) { engine.isPlaybackPositionReady && !engine.subtitleTracks.isEmpty }
        engine.selectSubtitleTrack(try XCTUnwrap(engine.subtitleTracks.first { $0.codec == "ass" }))
        engine.play()
        try await waitUntil { engine.subtitlePresentationTime > 0.5 }
        engine.pause()
        let context = CIContext()
        for time in times {
            let frame = Int((time * 24_000 / 1001).rounded())
            await engine.seek(to: max(0, time - 0.005), kind: .exact)
            try await waitUntil { engine.isPlaybackPositionReady && model.videoRect != nil &&
                abs(engine.subtitlePresentationTime - time) < 0.002 }
            let view = try XCTUnwrap(artwork(in: window))
            func matchingPlane() -> CVPixelBuffer? {
                guard let layer = view.layer.sublayers?.compactMap({ $0 as? AVSampleBufferDisplayLayer }).first,
                      let pixels = layer.sampleBufferRenderer.displayedPixelBuffer(),
                      let video = model.videoRect, !view.bounds.isEmpty else { return nil }
                let sx = CGFloat(CVPixelBufferGetWidth(pixels)) / view.bounds.width
                let sy = CGFloat(CVPixelBufferGetHeight(pixels)) / view.bounds.height
                let x = Int((video.minX + video.width * CGFloat((frame % 28 + 1) * 64 + 24) / 1920) * sx)
                let y = Int((video.minY + video.height * 36 / 1080) * sy)
                guard (0..<CVPixelBufferGetWidth(pixels)).contains(x), (0..<CVPixelBufferGetHeight(pixels)).contains(y),
                      CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
                      CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return nil }
                defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
                guard let bytes = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) else { return nil }
                let i = y * CVPixelBufferGetBytesPerRow(pixels) + x * 4
                return bytes[i + 1] > 160 && bytes[i] < 80 && bytes[i + 2] < 80 ? pixels : nil
            }
            try await waitUntil(timeout: 3, detail: "Missing ASS at paused frame \(frame)") { matchingPlane() != nil }
            XCTAssertEqual(engine.subtitlePresentationTime, time, accuracy: 0.002)
            let rendered = CIImage(cvPixelBuffer: try XCTUnwrap(matchingPlane()))
            let image = try XCTUnwrap(context.createCGImage(rendered, from: rendered.extent))
            let evidence = XCTAttachment(image: UIImage(cgImage: image))
            evidence.name = "Subtitle plane frame \(frame)"
            evidence.lifetime = .keepAlways
            add(evidence)
        }
    }

    func testEmbeddedMP4CaptionsRecoverAfterOffAndPausedReselection() async throws {
        let engine = NativeVideoEngine(startsMuted: true)
        let model = LiveSubtitleModel()
        model.beginLiveFeed(permitsTimingOffsets: false)
        var cues: [SubtitleCue] = []
        engine.onSubtitleCues = { cues = $0; model.updateLiveCues($0) }
        let window = try await mount(engine, subtitles: model)
        defer { engine.stop(); window.isHidden = true }
        let track = MediaTrack(id: 2, kind: .subtitle, displayTitle: "English", language: "en", codec: "mov_text")
        await engine.load(request: request(try fixtureURL("embedded.mp4"), tracks: [track]), startPosition: 0)
        try await waitUntil(timeout: 30) { engine.underlyingPlayer?.currentItem?.status == .readyToPlay }
        engine.selectSubtitleTrack(track)
        try await waitUntil { cues.contains { $0.text == "Repeated" && $0.start == 9 } }
        engine.pause()
        await engine.seek(to: 6.5)
        try await waitUntil { model.primary.map(\.text) == ["Repeated"] }
        let item = try XCTUnwrap(engine.underlyingPlayer?.currentItem)
        for attempt in 1...3 {
            engine.selectSubtitleTrack(nil)
            try await waitUntil { cues.isEmpty && model.primary.isEmpty }
            engine.selectSubtitleTrack(track)
            try await waitUntil(detail: "Reselection \(attempt), time \(engine.currentTime), cue ranges \(cues.map { [$0.start, $0.end] })") {
                model.primary.map(\.text) == ["Repeated"]
            }
            XCTAssertTrue(engine.underlyingPlayer?.currentItem === item)
            XCTAssertTrue(engine.isPaused)
            XCTAssertEqual(engine.currentTime, 6.5, accuracy: 1.0 / 24)
            try assertOnlySuppressedOutput(engine)
        }
    }

    func testPerformanceASSStatic() async throws {
        try await measureASS(moving: false)
    }

    func testPerformanceASSMoving() async throws {
        try await measureASS(moving: true)
    }

    private func measureASS(moving: Bool) async throws {
        try PerformanceProbe.requireEnabled()
        let document = ASSSubtitleDocument(identity: "particles", header: """
        [Script Info]
        ScriptType: v4.00+
        PlayResX: 3840
        PlayResY: 2160
        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        """, fonts: [], size: CGSize(width: 3840, height: 2160))
        let events = (0..<256).map { i -> ASSSubtitleEvent in
            let x = 150 + i % 32 * 110, y = 100 + i / 32 * 260
            let position = moving ? "move(\(x),\(y),\(x + 90),\(y + 180))" : "pos(\(x),\(y))"
            let packet = "\(i),0,Default,,0,0,0,,{\\an7\\\(position)\\bord0\\shad0\\p1}m 0 8 l 8 0 16 8 8 16"
            return .init(packet: packet, start: 0, end: 3)
        }
        let renderer = ASSSubtitleRasterizer()
        let canvas = SubtitleSampleCanvas()
        let layout = SubtitleOverlayGeometry.BitmapLayout(style: .default, videoRect: nil, activePictureRect: nil,
                                                         sourceAspectRatio: nil, controls: [])
        try await PerformanceProbe.measure(self, scenario: moving ? "subtitle-ass-moving" : "subtitle-ass-static") {
            var samples: [Double] = []
            var changes = 0, pixels = 0
            for picture in 0...180 {
                let time = Double(picture) / 60
                let frame = try await renderer.render(document: document, events: events, time: time,
                                                      snapshotRevision: 1, needsBoundary: false)
                samples.append(frame.renderSeconds)
                if frame.changed {
                    changes += 1
                    XCTAssertEqual(frame.images.isEmpty, picture == 180)
                    for image in frame.images { pixels += image.cgImage.width * image.cgImage.height }
                    let rects = layout.frames(for: frame.images, in: CGRect(origin: .zero, size: document.size))
                    let sample = try await canvas.makeSample(images: frame.images, rects: rects,
                                                             size: document.size, scale: 1, time: time)
                    XCTAssertEqual(sample.presentationTimeStamp.seconds, time, accuracy: 0.000001)
                }
            }
            XCTAssertEqual(changes, moving ? 181 : 2)
            return ["pictures": samples.count, "drawings": events.count, "changes": changes,
                    "rasterPixels": pixels, "rasterP95Nanoseconds": Int(samples.sorted()[171] * 1_000_000_000)]
        }
    }

    func testPerformanceASSLongText() async throws {
        try PerformanceProbe.requireEnabled()
        guard let path = ProcessInfo.processInfo.environment["PLOZZ_ASS_LONG_TEXT"] else {
            throw XCTSkip("Select subtitle-ass-long-text in the performance lab.")
        }
        let source = try String(contentsOfFile: path, encoding: .utf8)
        let split = try XCTUnwrap(source.range(of: "Dialogue: 0,0:00:00.00,0:00:05.00,"))
        let document = ASSSubtitleDocument(identity: "long-text", header: String(source[..<split.lowerBound]),
                                           fonts: [], size: CGSize(width: 1920, height: 1080))
        let packet = "0,0," + source[split.upperBound...].trimmingCharacters(in: .newlines)
        let events = [ASSSubtitleEvent(packet: packet, start: 0, end: 5)]
        let layout = SubtitleOverlayGeometry.BitmapLayout(style: .default, videoRect: nil, activePictureRect: nil,
                                                         sourceAspectRatio: nil, controls: [])
        try await PerformanceProbe.measure(self, scenario: "subtitle-ass-long-text") {
            let renderer = ASSSubtitleRasterizer()
            let canvas = SubtitleSampleCanvas()
            var samples: [Double] = []
            var pixels = 0
            for picture in 0...300 {
                let time = Double(picture) / 60
                let frame = try await renderer.render(document: document, events: events, time: time,
                                                      snapshotRevision: 1, needsBoundary: false)
                XCTAssertTrue(frame.changed)
                XCTAssertEqual(frame.images.isEmpty, picture == 300)
                samples.append(frame.renderSeconds)
                for image in frame.images { pixels += image.cgImage.width * image.cgImage.height }
                let rects = layout.frames(for: frame.images, in: CGRect(origin: .zero, size: document.size))
                let sample = try await canvas.makeSample(images: frame.images, rects: rects,
                                                         size: document.size, scale: 1, time: time)
                XCTAssertEqual(sample.presentationTimeStamp.seconds, time, accuracy: 0.000001)
            }
            return ["changes": samples.count, "rasterPixels": pixels, "firstMicroseconds": Int(samples[0] * 1e6),
                    "rasterP95Microseconds": Int(samples.sorted()[285] * 1e6)]
        }
        try await verifyScrollSamples(document, packet: packet, layout: layout)
    }

    private func verifyScrollSamples(_ document: ASSSubtitleDocument, packet: String,
                                     layout: SubtitleOverlayGeometry.BitmapLayout) async throws {
        let renderer = ASSSubtitleRasterizer(), reference = ASSSubtitleRasterizer()
        let canvas = SubtitleSampleCanvas()
        let bounds = CGRect(origin: .zero, size: document.size)
        let width = Int(bounds.width), height = Int(bounds.height)
        let expected = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue))
        let bytes = try XCTUnwrap(expected.data)
        let events = [ASSSubtitleEvent(packet: packet, start: 0, end: 5)]
        var forcedFullLayout = packet
        let moveEnd = try XCTUnwrap(forcedFullLayout.firstIndex(of: "}"))
        forcedFullLayout.insert(contentsOf: "{}", at: forcedFullLayout.index(after: moveEnd))
        let control = [ASSSubtitleEvent(packet: forcedFullLayout, start: 0, end: 5)]
        for picture in 0...300 {
            let time = Double(picture) / 60
            let frame = try await renderer.render(document: document, events: events, time: time,
                                                  snapshotRevision: 1, needsBoundary: false)
            let full = try await reference.render(document: document, events: control, time: time,
                                                  snapshotRevision: 1, needsBoundary: false)
            XCTAssertTrue(full.changed && frame.changed)
            XCTAssertEqual(full.images.isEmpty, picture == 300)
            let sample = try await canvas.makeSample(images: frame.images, rects: layout.frames(for: frame.images, in: bounds),
                                                     size: bounds.size, scale: 1, time: time)
            let buffer = try XCTUnwrap(sample.imageBuffer)
            expected.clear(bounds)
            for image in full.images {
                let rect = image.normalizedRect
                expected.draw(image.cgImage, in: CGRect(x: (rect.minX * bounds.width).rounded(),
                    y: ((1 - rect.maxY) * bounds.height).rounded(), width: CGFloat(image.cgImage.width),
                    height: CGFloat(image.cgImage.height)))
            }
            guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
                return XCTFail("Cannot read picture \(picture)")
            }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let actual = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<height where memcmp(bytes + y * expected.bytesPerRow, actual + y * stride, width * 4) != 0 {
                return XCTFail("Subtitle sample differs at picture \(picture), row \(y)")
            }
        }
    }

    func testLocalASSAnimationFrameBudget() async throws {
        guard let path = ProcessInfo.processInfo.environment["PLOZZ_ASS_ANIMATION_REPRO"] else {
            throw XCTSkip("Requires the explicitly supplied private ASS animation fixture.")
        }
        struct Input: Decodable {
            struct Event: Decodable { let packet: String; let start: Double; let end: Double }
            struct Font: Decodable { let name: String; let path: String }
            let header: String
            let events: [Event]
            let fonts: [Font]
        }
        let url = path.hasPrefix("cache:")
            ? try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
                .appendingPathComponent(String(path.dropFirst("cache:".count)))
            : URL(fileURLWithPath: path)
        if path == "cache:ass-animation-fixture/input.json" {
            addTeardownBlock { try FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        }
        let input = try JSONDecoder().decode(Input.self, from: Data(contentsOf: url))
        let document = ASSSubtitleDocument(
            identity: "animation-repro", header: input.header,
            fonts: try input.fonts.map {
                let font = $0.path.hasPrefix("/") ? URL(fileURLWithPath: $0.path)
                    : url.deletingLastPathComponent().appendingPathComponent($0.path)
                return .init(name: $0.name, data: try Data(contentsOf: font))
            },
            size: .init(width: 1920, height: 1080)
        )
        let events = input.events.map { ASSSubtitleEvent(packet: $0.packet, start: $0.start, end: $0.end) }
        let rasterizer = ASSSubtitleRasterizer()
        for start in [5.0, 20, 40] {
            _ = try await rasterizer.render(document: document, events: events, time: start)
            var samples: [Double] = []
            for frame in 1...60 {
                let before = CACurrentMediaTime()
                _ = try await rasterizer.render(
                    document: document, events: events, time: start + Double(frame) / 60
                )
                samples.append((CACurrentMediaTime() - before) * 1_000)
            }
            samples.sort()
            print("ASS_ANIMATION start=\(start) meanMs=\(samples.reduce(0,+)/Double(samples.count)) p95Ms=\(samples[56])")
            XCTAssertLessThan(samples[56], 33.3, "Animated ASS must fit a 30fps frame budget")
        }
        if ProcessInfo.processInfo.environment["PLOZZ_ASS_REFERENCE_CADENCE"] == "1" {
            var lastChange = 0.0
            for frame in 0...2_850 {
                let time = Double(frame) / 30
                let result = try await rasterizer.render(document: document, events: events, time: time)
                if result.changed {
                    if time - lastChange > 0.1 {
                        print("ASS_REFERENCE_HOLD from=\(lastChange) to=\(time)")
                    }
                    lastChange = time
                }
            }
        }
    }

    func testRemoteASSStartupPreservesTracksOnABoundedLink() async throws {
        guard let path = ProcessInfo.processInfo.environment["PLOZZ_ASS_HTTP_REPRO"] else {
            throw XCTSkip("Requires an explicitly supplied local media fixture for HTTP startup reproduction.")
        }
        let mediaURL = path.hasPrefix("cache:")
            ? try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
                .appendingPathComponent(String(path.dropFirst("cache:".count)))
            : URL(fileURLWithPath: path)
        if path == "cache:apothecary-startup.mkv" {
            addTeardownBlock { try FileManager.default.removeItem(at: mediaURL) }
        }
        try await checkRemoteASS(mediaURL, bytesPerSecond: 512 * 1024, sustainedPlayback: false)
        try await checkRemoteASS(mediaURL, bytesPerSecond: 2_560 * 1024, sustainedPlayback: true)
    }

    private func checkRemoteASS(_ mediaURL: URL, bytesPerSecond: Int, sustainedPlayback: Bool) async throws {
        let server = try SubtitleFixtureServer(fileURL: mediaURL, bytesPerSecond: bytesPerSecond)
        let port = try await server.start()
        defer { server.stop() }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/media.mkv"))
        let engine = try PlozzigenVideoEngine()
        engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true))
        let subtitles = LiveSubtitleModel()
        subtitles.beginLiveFeed()
        var subtitleFrameTimes: [CFTimeInterval] = []
        engine.onSubtitleCues = {
            subtitles.updateLiveCues($0)
            if $0.contains(where: \.isImage) { subtitleFrameTimes.append(CACurrentMediaTime()) }
        }
        let window = try await mount(engine, subtitles: subtitles)
        defer { engine.stop(); window.isHidden = true; window.rootViewController = nil }
        var playback = request(url, tracks: [])
        playback.sourceMetadata = .init(
            container: "mkv", video: .init(codec: "av1", width: 1920, height: 1080),
            audio: .init(codec: "opus", channels: 2)
        )
        playback.preferredAudioLanguages = ["ja"]
        playback.preferredAudioTrackID = 1
        playback.audioTracks = [
            .init(id: 1, kind: .audio, displayTitle: "Japanese", language: "jpn", codec: "opus", channels: 2),
            .init(id: 2, kind: .audio, displayTitle: "English", language: "eng", codec: "eac3", channels: 2)
        ]
        playback.subtitleTracks = [
            .init(id: 3, kind: .subtitle, displayTitle: "Full", codec: "ass"),
            .init(id: 4, kind: .subtitle, displayTitle: "Signs", codec: "ass")
        ]
        let started = ContinuousClock.now
        let load = Task { await engine.load(request: playback, startPosition: 12) }
        let deadline = started + .seconds(35)
        while (!engine.isPlaybackPositionReady || engine.currentTime < 12.5), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        print("REMOTE_ASS_STARTUP bytesPerSecond=\(bytesPerSecond) elapsed=\(started.duration(to: .now)) bytes=\(server.transferredBytes) ready=\(engine.isPlaybackPositionReady)")
        guard engine.isPlaybackPositionReady else {
            load.cancel()
            engine.stop()
            await load.value
            return XCTFail("Remote startup exceeded the production fallback deadline")
        }
        await load.value
        XCTAssertLessThan(started.duration(to: .now), .seconds(30))
        XCTAssertEqual(engine.audioTracks.count, 2)
        XCTAssertEqual(engine.subtitleTracks.filter { $0.codec == "ass" }.count, 2)
        XCTAssertEqual(engine.currentAudioTrackID, 1)
        XCTAssertGreaterThanOrEqual(engine.currentTime, 12.5)
        guard sustainedPlayback else { return }
        engine.selectSubtitleTrack(try XCTUnwrap(engine.subtitleTracks.first { $0.id == 3 }))
        try await waitUntil(timeout: 15) { subtitles.primary.contains(where: \.isImage) }
        try await Task.sleep(for: .seconds(3))
        let playbackStart = engine.currentTime
        let droppedStart = engine.liveTelemetry?.droppedFrameCount
        let previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = previousIdleTimer }
        var frameRates: [Double] = []
        let cadence = SubtitleCadenceProbe()
        cadence.start()
        defer { cadence.stop() }
        subtitleFrameTimes = []
        let animationStart = CACurrentMediaTime()
        var lastWindowStart = animationStart
        for sample in 1...90 {
            try await Task.sleep(for: .seconds(1))
            guard window.windowScene?.activationState == .foregroundActive else {
                return XCTFail("Subtitle cadence reproduction interrupted: the test host left the foreground")
            }
            if let fps = engine.liveTelemetry?.observedFps { frameRates.append(fps) }
            if sample.isMultiple(of: 5) {
                let now = CACurrentMediaTime()
                let windowFrames = subtitleFrameTimes.filter { $0 >= lastWindowStart }
                let windowGaps = zip(windowFrames, windowFrames.dropFirst()).map { $1 - $0 }.sorted()
                print("ASS_WINDOW elapsed=\(sample) fps=\(Double(windowFrames.count)/(now-lastWindowStart)) maxGapMs=\((windowGaps.last ?? 0)*1000) videoTime=\(engine.currentTime)")
                lastWindowStart = now
            }
        }
        let meanFPS = frameRates.isEmpty ? 0 : frameRates.reduce(0, +) / Double(frameRates.count)
        print("REMOTE_ASS_PLAYBACK advance=\(engine.currentTime - playbackStart) meanFPS=\(meanFPS) droppedStart=\(String(describing: droppedStart)) droppedEnd=\(String(describing: engine.liveTelemetry?.droppedFrameCount))")
        XCTAssertGreaterThan(engine.currentTime - playbackStart, 85)
        XCTAssertGreaterThan(meanFPS, 20, "1080p/24 AV1 with authored ASS must remain playable after opening")
        let subtitleFPS = Double(subtitleFrameTimes.count) / (CACurrentMediaTime() - animationStart)
        let gaps = zip(subtitleFrameTimes, subtitleFrameTimes.dropFirst()).map { $1 - $0 }.sorted()
        print("ASS_PRESENTATION fps=\(subtitleFPS) p95GapMs=\(gaps.isEmpty ? 0 : gaps[Int(Double(gaps.count-1)*0.95)]*1000)")
        XCTAssertGreaterThan(subtitleFPS, 20, "Animated subtitle frames must reach the display loop, not just render quickly in isolation")
        let displayGaps = zip(cadence.times, cadence.times.dropFirst()).map { $1 - $0 }.sorted()
        let longHitches = displayGaps.filter { $0 > 0.1 }.count
        print("ASS_MAIN_CADENCE ticks=\(cadence.times.count) maxGapMs=\((displayGaps.last ?? 0)*1000) over100ms=\(longHitches)")
        XCTAssertEqual(longHitches, 0, "Growing subtitle snapshots must not freeze the main presentation thread")
        engine.pause()
        let pausedTime = engine.subtitlePresentationTime
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(engine.subtitlePresentationTime, pausedTime, accuracy: 0.01,
                       "The continuous subtitle clock must freeze with the actual video timebase")
        await engine.seek(to: 3)
        XCTAssertEqual(engine.subtitlePresentationTime, 3, accuracy: 0.15)
        engine.selectSubtitleTrack(nil)
        try await waitUntil { subtitles.primary.isEmpty }
    }

    func testLocalPictureRelativePGSStaysInsideMeasuredPicture() async throws {
        guard let path = ProcessInfo.processInfo.environment["PLOZZ_PICTURE_MEDIA_REPRO"] else {
            throw XCTSkip("Requires an explicitly supplied local HDR video with dialogue PGS.")
        }
        let engine = try PlozzigenVideoEngine()
        engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true))
        let model = LiveSubtitleModel()
        model.style.followsSystemStyle = false
        model.style.positionReference = .picture
        model.beginLiveFeed()
        engine.onSubtitleCues = { model.updateLiveCues($0) }
        let window = try await mount(engine, subtitles: model)
        defer { engine.stop(); window.isHidden = true; window.rootViewController = nil }
        let url = path.hasPrefix("cache:")
            ? try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
                .appendingPathComponent(String(path.dropFirst("cache:".count)))
            : URL(fileURLWithPath: path)
        let handle = try FileHandle(forReadingFrom: url)
        try handle.close()
        await engine.load(request: request(url, tracks: []), startPosition: 0)
        try await waitUntil(timeout: 30) { engine.isPlaybackPositionReady }
        let track = try XCTUnwrap(engine.subtitleTracks.first { $0.codec?.lowercased().contains("pgs") == true })
        engine.selectSubtitleTrack(track)
        try await waitUntil(timeout: 30) { model.primary.contains(where: \.isImage) && model.activePictureRect != nil }
        engine.pause()
        engine.onSubtitleCues = nil
        try await Task.sleep(for: .milliseconds(300))
        let picture = try XCTUnwrap(model.activePictureRect).intersection(window.bounds)
        let video = try XCTUnwrap(model.videoRect)
        let images = model.primary.compactMap { cue -> SubtitleImage? in
            guard case .image(let image) = cue.body else { return nil }
            return image
        }
        let offsets = SubtitleOverlayGeometry.pictureBitmapOffsets(
            images: images, style: model.style, video: video, reference: picture,
            bounds: window.bounds, controls: [], sourceAspectRatio: engine.videoAspectRatio.map { CGFloat($0) }
        )
        XCTAssertFalse(offsets.isEmpty, "Real dialogue PGS must use picture-relative placement.")
        for (index, offset) in offsets {
            let frame = SubtitleOverlayGeometry.bitmapRect(
                normalizedRect: images[index].normalizedRect, canvasSize: images[index].canvasSize,
                videoRect: video, sourceAspectRatio: engine.videoAspectRatio.map { CGFloat($0) }
            ).offsetBy(dx: 0, dy: offset)
            XCTAssertGreaterThanOrEqual(frame.minY, picture.minY - 1)
            XCTAssertLessThanOrEqual(frame.maxY, picture.maxY + 1)
        }
        func capture() -> UIImage {
            UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
        }
        func text(in image: UIImage) throws -> [(String, CGRect)] {
            let recognition = VNRecognizeTextRequest()
            recognition.recognitionLevel = .accurate
            recognition.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([recognition])
            return (recognition.results ?? []).compactMap { observation in
                guard let text = observation.topCandidates(1).first?.string else { return nil }
                let box = observation.boundingBox
                return (text, CGRect(
                    x: box.minX * window.bounds.width, y: (1 - box.maxY) * window.bounds.height,
                    width: box.width * window.bounds.width, height: box.height * window.bounds.height
                ))
            }
        }
        let visible = capture()
        let rendered = try text(in: visible)
        model.updateLiveCues([])
        try await Task.sleep(for: .milliseconds(300))
        let background = Set(try text(in: capture()).map(\.0))
        let captions = rendered.filter { !background.contains($0.0) }
        XCTAssertFalse(captions.isEmpty, "Actual painted PGS text must disappear when the subtitle overlay is cleared.")
        for (_, frame) in captions {
            XCTAssertGreaterThanOrEqual(frame.minY, picture.minY - 2)
            XCTAssertLessThanOrEqual(frame.maxY, picture.maxY + 2)
        }
        let attachment = XCTAttachment(image: visible)
        attachment.name = "Real HDR picture-relative PGS"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testLocalEmbeddedASSKeepsAuthoredGraphicsThroughSeekAndOff() async throws {
        guard let path = ProcessInfo.processInfo.environment["PLOZZ_ASS_MEDIA_REPRO"] else {
            throw XCTSkip("Requires an explicitly supplied local ASS media fixture.")
        }
        let engine = try PlozzigenVideoEngine()
        engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true))
        let model = LiveSubtitleModel()
        model.beginLiveFeed()
        var latest: [SubtitleCue] = []
        engine.onSubtitleCues = { latest = $0; model.updateLiveCues($0) }
        let controls = PlayerControlsModel()
        controls.title = "Subtitle region fixture"
        let window = try await mount(engine, subtitles: model, controls: controls)
        defer { engine.stop(); window.isHidden = true; window.rootViewController = nil }
        let mediaURL = path.hasPrefix("cache:")
            ? try XCTUnwrap(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
                .appendingPathComponent(String(path.dropFirst("cache:".count)))
            : URL(fileURLWithPath: path)
        let mediaHandle = try FileHandle(forReadingFrom: mediaURL)
        try mediaHandle.close()
        if path == "cache:apothecary-repro.mkv" {
            addTeardownBlock { try FileManager.default.removeItem(at: mediaURL) }
        }
        await engine.load(request: request(mediaURL, tracks: []), startPosition: 0)
        try await waitUntil(timeout: 30) { engine.isPlaybackPositionReady }
        let track = try XCTUnwrap(engine.subtitleTracks.first { $0.codec == "ass" })
        engine.selectSubtitleTrack(track)
        try await waitUntil(timeout: 30) { latest.contains(where: \.isImage) && model.primary.contains(where: \.isImage) }
        engine.pause()
        await engine.seek(to: 8)
        try await waitUntil(timeout: 30) {
            abs(engine.subtitlePresentationTime - 8) < 0.1
                && latest.contains(where: \.isImage) && model.primary.contains(where: \.isImage)
        }
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(latest.allSatisfy(\.isImage), "ASS drawings and glyph layers must never reach the plain text overlay.")
        let rendered = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: rendered)
        attachment.name = "Local ASS artwork at actual player position"
        attachment.lifetime = .keepAlways
        add(attachment)
        let regions = latest.compactMap { cue -> SubtitleImage? in
            guard case .image(let image) = cue.body else { return nil }
            return image
        }
        XCTAssertEqual(regions.count, 2, "The supplied opening has clearly separate top and bottom artwork")
        let top = try XCTUnwrap(regions.first { $0.controlAvoidance == .fixed })
        let bottom = try XCTUnwrap(regions.first {
            if case .lowerRegion = $0.controlAvoidance { return true }
            return false
        })
        controls.controlsVisible = true
        try await waitUntil { !controls.subtitleLayout.frames.isEmpty }
        let video = model.videoRect ?? window.bounds
        XCTAssertEqual(SubtitleOverlayGeometry.bitmapOffset(
            for: top, videoRect: video, controls: controls.subtitleLayout.frames, bounds: window.bounds
        ), 0)
        XCTAssertLessThan(SubtitleOverlayGeometry.bitmapOffset(
            for: bottom, videoRect: video, controls: controls.subtitleLayout.frames, bounds: window.bounds
        ), 0)
        var paintedControls: UIImage?
        let paintDeadline = ContinuousClock.now + .seconds(5)
        repeat {
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let recognition = VNRecognizeTextRequest()
            recognition.recognitionLevel = .accurate
            recognition.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([recognition])
            let text = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            if text.contains("Subtitle region fixture") { paintedControls = image; break }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < paintDeadline
        let raised = XCTAttachment(image: try XCTUnwrap(paintedControls, "Capture must show the actual controls, not just their reserved bounds"))
        raised.name = "Original upper artwork with independently raised lower artwork"
        raised.lifetime = .keepAlways
        add(raised)
        controls.controlsVisible = false
        try await waitUntil { controls.subtitleLayout.frames.isEmpty }
        let initialID = latest.first?.id
        await engine.seek(to: 3)
        try await waitUntil(timeout: 30) { latest.first?.id != initialID && latest.contains(where: \.isImage) }
        XCTAssertTrue(engine.isPaused)
        engine.selectSubtitleTrack(nil)
        try await waitUntil { latest.isEmpty && model.primary.isEmpty }
        engine.selectSubtitleTrack(track)
        try await waitUntil(timeout: 30) { latest.contains(where: \.isImage) }
        if let alternate = engine.subtitleTracks.first(where: { $0.codec == "ass" && $0.id != track.id }) {
            engine.selectSubtitleTrack(alternate)
            try await waitUntil(timeout: 30) { latest.contains(where: \.isImage) }
        }
        model.style.followsSystemStyle = true
        try await waitUntil {
            !latest.isEmpty && latest.allSatisfy { !$0.isImage }
        }
        XCTAssertFalse(latest.contains { $0.text?.hasPrefix("m ") == true },
                       "Explicit system-style fallback must not expose vector coordinates.")
        model.style.followsSystemStyle = false
        try await waitUntil(timeout: 30) { latest.contains(where: \.isImage) }
    }

    func testEngineMetricsAreJournaledWithoutOpeningPlaybackInfo() async throws {
        let tracing = HandoffDiagnostics.isEnabled
        HandoffDiagnostics.setEnabled(true)
        defer { HandoffDiagnostics.setEnabled(tracing) }
        let previous = Set(HandoffDiagnostics.persistentPlaybackLogText().components(separatedBy: .newlines))
        let engine = try PlozzigenVideoEngine()
        engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true))
        let model = LiveSubtitleModel()
        let window = try await mount(engine, subtitles: model)
        defer { engine.stop(); window.isHidden = true; window.rootViewController = nil }
        await engine.load(request: request(try fixtureURL("embedded.mp4"), tracks: []), startPosition: 0)
        let route = engine.liveSnapshot.route == .software ? "software" : "loopback"
        var line: String?
        try await waitUntil(timeout: 30) {
            line = HandoffDiagnostics.persistentPlaybackLogText().components(separatedBy: .newlines).last {
                !previous.contains($0) && $0.contains("playback PIPELINE") && $0.contains("route=\(route)")
            }
            return line != nil
        }
        let captured = try XCTUnwrap(line)
        XCTAssertTrue(captured.contains("sourceBytes="))
        XCTAssertTrue(captured.contains("muxBytes="))
        XCTAssertTrue(captured.contains("servedBytes="))
        XCTAssertTrue(captured.contains("audioID="))
        XCTAssertTrue(captured.contains("audioCodec=aac"))
    }

    func testPlozzigenVODReloadPreservesPauseAndDiagnosticsFollowTheNewItem() async throws {
        let server = try SubtitleFixtureServer(directory: fixtureDirectory())
        let port = try await server.start()
        defer { server.stop() }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/master.m3u8"))
        let engine = try PlozzigenVideoEngine()
        engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true))
        let model = LiveSubtitleModel()
        let window = try await mount(engine, subtitles: model)
        let sampler = PlaybackDiagnosticsSampler()
        defer { sampler.stop(); engine.stop(); window.isHidden = true; window.rootViewController = nil }
        await engine.load(request: request(url, tracks: []), startPosition: 0)
        try await waitUntil(timeout: 30) { engine.isPlaybackPositionReady }
        engine.pause()
        await engine.seek(to: 2.5)
        let previous = try XCTUnwrap(engine.nowPlayingPlayer?.currentItem)
        sampler.start(
            player: nil, playerProvider: { [weak engine] in engine?.nowPlayingPlayer },
            mode: .plozzigen, engineTelemetry: { [weak engine] in engine?.liveTelemetry },
            includesSystemMetrics: false
        )
        sampler.sampleTick()
        XCTAssertNotNil(sampler.latest?.bufferedSecondsAhead)
        XCTAssertNotNil(sampler.latest?.playbackState)
        XCTAssertNil(sampler.latest?.observedBitrate, "A loopback access log is not server-network throughput")
        try await engine.reloadAfterForeground()
        try await waitUntil(timeout: 30) { engine.isPlaybackPositionReady }
        XCTAssertTrue(engine.isPaused)
        XCTAssertEqual(engine.currentTime, 2.5, accuracy: 0.15)
        XCTAssertFalse(engine.nowPlayingPlayer?.currentItem === previous)
        sampler.sampleTick()
        XCTAssertEqual(try XCTUnwrap(sampler.latest?.positionSeconds), engine.nowPlayingPlayer?.currentTime().seconds ?? -1,
                       accuracy: 0.05)
        XCTAssertNotNil(sampler.latest?.bufferedSecondsAhead)
    }

    func testEmbeddedMP4CaptionsUseTheOwnedOverlayAcrossPauseAndBackwardSeek() async throws {
        let url = try fixtureURL("embedded.mp4")
        let engine = NativeVideoEngine(startsMuted: true)
        let model = LiveSubtitleModel()
        model.beginLiveFeed(permitsTimingOffsets: false)
        var cues: [SubtitleCue] = []
        engine.onSubtitleCues = { cues = $0; model.updateLiveCues($0) }
        let window = try await mount(engine, subtitles: model)
        defer { engine.stop(); window.isHidden = true }
        let track = MediaTrack(id: 2, kind: .subtitle, displayTitle: "English", language: "en", codec: "mov_text")
        await engine.load(request: request(url, tracks: [track]), startPosition: 0)
        try await waitUntil(timeout: 30) { engine.underlyingPlayer?.currentItem?.status == .readyToPlay }
        engine.selectSubtitleTrack(track)
        try await waitUntil { cues.contains { $0.text == "Repeated" && $0.start == 9 } }
        engine.pause()
        XCTAssertEqual(cues.active(at: 1.5).compactMap(\.text), ["Alpha"])
        XCTAssertEqual(cues.active(at: 2.5).compactMap(\.text), ["Bravo"])
        XCTAssertTrue(cues.active(at: 4).isEmpty)
        try assertOnlySuppressedOutput(engine)

        await engine.seek(to: 6.5)
        try await waitUntil {
            return model.primary.map(\.text) == ["Repeated"]
        }
        XCTAssertTrue(engine.isPaused)
        XCTAssertEqual(engine.underlyingPlayer?.rate, 0)
        XCTAssertEqual(engine.currentTime, 6.5, accuracy: 1.0 / 24)
        let originalStyle = model.style
        let originalCaption = try XCTUnwrap(captionFrames(in: window, relativeTo: window).first)
        model.style.followsSystemStyle = false
        model.style.fontScale = 1.4
        model.style.textColor = .yellow
        model.style.verticalPosition = 0.35
        try await waitUntil {
            window.layoutIfNeeded()
            guard let frame = self.captionFrames(in: window, relativeTo: window).first else { return false }
            return frame.height > originalCaption.height * 1.2
                && abs(frame.maxY - window.bounds.height * 0.65) <= 1
        }
        XCTAssertEqual(engine.currentTime, 6.5, accuracy: 1.0 / 24)
        XCTAssertEqual(model.primary.compactMap(\.text), ["Repeated"])
        try assertOnlySuppressedOutput(engine)
        let styled = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: styled)
        attachment.name = "Native embedded caption restyled while paused"
        attachment.lifetime = .keepAlways
        add(attachment)
        model.style = originalStyle
        await engine.seek(to: 0)
        try await waitUntil {
            return model.primary.isEmpty
        }
        engine.play()
        try await waitUntil {
            return model.primary.map(\.text) == ["Alpha"]
        }
        XCTAssertLessThanOrEqual(engine.subtitlePresentationTime, 1 + 1.0 / 24 + 0.02)
        engine.selectSubtitleTrack(nil)
        try await waitUntil { cues.isEmpty }
    }

    #if os(tvOS)
    func testDirectMP4SidecarsKeepSelectionStyleOffsetAndEmbeddedCaptionsWithoutWrappingVideo() async throws {
        let server = try SubtitleFixtureServer(directory: fixtureDirectory())
        let port = try await server.start()
        defer { server.stop() }
        let videoURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/embedded.mp4"))
        for (name, codec) in [("full.vtt", "webvtt"), ("sidecar.srt", "srt")] {
            let locator = try AuthenticatedHTTPPlaybackLocator(
                provider: .jellyfin, accountID: "fixture", credentialRevision: CredentialRevision(),
                itemID: "fixture", deliveryMode: .directFile, purpose: .subtitle,
                resource: try AuthenticatedHTTPResource(pathBase: .configuredBaseURL, path: name)
            )
            let resolver = SidecarResolver(
                locator: locator,
                url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/\(name)"))
            )
            let engine = NativeVideoEngine(authenticatedHTTPResolver: resolver, startsMuted: true)
            let embedded = MediaTrack(id: 2, kind: .subtitle, displayTitle: "Embedded", language: "en", codec: "mov_text")
            let sidecar = MediaTrack(
                id: 9, kind: .subtitle, displayTitle: "Sidecar", language: "en", codec: codec,
                deliverySource: .authenticatedHTTP(locator)
            )
            let playback = request(videoURL, tracks: [embedded, sidecar])
            let host = SidecarTrackHost(engine: engine, request: playback, resolver: resolver)
            engine.onSubtitleCues = { [model = host.subtitles] in model.updateLiveCues($0) }
            let window = try await mount(engine, subtitles: host.subtitles)
            defer {
                host.loader.cancelAll()
                engine.stop()
                window.isHidden = true
                window.rootViewController = nil
            }
            await engine.load(request: playback, startPosition: 0)
            let surface = try XCTUnwrap(engine.makeVideoOutputView() as? PlayerLayerView)
            var presentedItem: AVPlayerItem?
            try await waitUntil(timeout: 30) {
                guard surface.playerLayer.isReadyForDisplay, engine.currentTime > 0.1 else { return false }
                presentedItem = surface.playerLayer.player?.currentItem
                return presentedItem != nil
            }
            let item = try XCTUnwrap(presentedItem, "The direct MP4 must present frames before seeking (\(codec) sidecar)")
            XCTAssertIdentical(item, engine.underlyingPlayer?.currentItem)
            engine.pause()
            await engine.seek(to: 1.5)
            XCTAssertEqual((item.asset as? AVURLAsset)?.url, videoURL)
            XCTAssertTrue(resolver.resolutions.isEmpty, "Available sidecars must not change or delay the video asset")
            host.controller.loadTrackOptions()
            XCTAssertTrue(host.controls.subtitleOptions.contains { $0.id == sidecar.id })
            host.controller.selectSubtitleOption(id: PlayerTrackOption.offID)
            XCTAssertTrue(resolver.resolutions.isEmpty)
            host.controller.selectSubtitleOption(id: sidecar.id)
            try await waitUntil { host.subtitles.primary.compactMap(\.text) == ["Alpha"] }
            XCTAssertEqual(resolver.resolutions, [locator])
            XCTAssertTrue(engine.supportsSubtitleTimingAdjustments(for: sidecar))
            try assertOnlySuppressedOutput(engine)

            host.subtitles.offset = 1
            try await waitUntil { host.subtitles.primary.isEmpty }
            host.subtitles.offset = 0
            try await waitUntil { host.subtitles.primary.compactMap(\.text) == ["Alpha"] }
            let initialFrame = try XCTUnwrap(captionFrames(in: window, relativeTo: window).first)
            host.subtitles.style.followsSystemStyle = false
            host.subtitles.style.fontScale = 1.4
            host.subtitles.style.textColor = .yellow
            try await waitUntil {
                window.layoutIfNeeded()
                return self.captionFrames(in: window, relativeTo: window).first.map {
                    $0.height > initialFrame.height * 1.2
                } == true
            }
            XCTAssertEqual(engine.currentTime, 1.5, accuracy: 1.0 / 24)

            host.controller.selectSubtitleOption(id: embedded.id)
            await engine.seek(to: 0)
            try await waitUntil { host.subtitles.primary.isEmpty }
            engine.play()
            try await waitUntil { host.subtitles.primary.compactMap(\.text) == ["Alpha"] }
            XCTAssertTrue(host.subtitles.rendersPrimary, "Embedded captions still use native cue extraction")
            host.controller.selectSubtitleOption(id: PlayerTrackOption.offID)
            try await waitUntil { host.subtitles.primary.isEmpty }
            XCTAssertTrue(engine.underlyingPlayer?.currentItem === item)
            XCTAssertEqual((item.asset as? AVURLAsset)?.url, videoURL)
            XCTAssertTrue(item.appliesPerFrameHDRDisplayMetadata)
        }
    }
    #endif

    func testServerBurnInSuppressesNativeAndSidecarCopiesAcrossSeek() async throws {
        let server = try SubtitleFixtureServer(directory: fixtureDirectory())
        let port = try await server.start()
        defer { server.stop() }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/master.m3u8"))
        let locator = try AuthenticatedHTTPPlaybackLocator(
            provider: .jellyfin, accountID: "fixture", credentialRevision: CredentialRevision(),
            itemID: "fixture", deliveryMode: .directFile, purpose: .subtitle,
            resource: try AuthenticatedHTTPResource(pathBase: .configuredBaseURL, path: "full.vtt")
        )
        let resolver = SidecarResolver(
            locator: locator, url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/full.vtt"))
        )
        let engine = NativeVideoEngine(authenticatedHTTPResolver: resolver, startsMuted: true)
        let track = MediaTrack(
            id: 2, kind: .subtitle, displayTitle: "Full", language: "en", codec: "ass",
            deliverySource: .authenticatedHTTP(locator)
        )
        var playback = request(url, tracks: [track])
        playback.isTranscoding = true
        playback.burnedInSubtitleTrackID = track.id
        let host = SidecarTrackHost(engine: engine, request: playback, resolver: resolver)
        engine.onSubtitleCues = { [model = host.subtitles] in model.updateLiveCues($0) }
        let window = try await mount(engine, subtitles: host.subtitles, liveClock: true)
        defer {
            host.loader.cancelAll()
            engine.stop()
            window.isHidden = true
            window.rootViewController = nil
        }
        await engine.load(request: playback, startPosition: 0)
        host.controller.applyInitialSubtitleForNewLoad(for: playback)
        try await waitUntil { engine.currentTime > 0.1 }
        engine.pause()
        let item = try XCTUnwrap(engine.underlyingPlayer?.currentItem)
        let loadedGroup = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let group = try XCTUnwrap(loadedGroup)
        for position in [1.5, 7.5, 1.5] {
            await engine.seek(to: position)
            host.controller.selectSubtitleOption(id: track.id)
            window.layoutIfNeeded()
            XCTAssertNil(item.currentMediaSelection.selectedMediaOption(in: group))
            XCTAssertFalse(host.subtitles.rendersPrimary)
            XCTAssertTrue(host.subtitles.primary.isEmpty)
            XCTAssertTrue(captionFrames(in: window, relativeTo: window).isEmpty)
            XCTAssertTrue(resolver.resolutions.isEmpty, "A burned-in track must not load its text sidecar")
            XCTAssertEqual(host.controller.selectedSubtitleTrackID, track.id)
        }
    }

    func testNativeHLSOverlapsSameLanguageSwitchingPresentationStatesAndClearing() async throws {
        let server = try SubtitleFixtureServer(directory: fixtureDirectory())
        let port = try await server.start()
        defer { server.stop() }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/master.m3u8"))
        let engine = NativeVideoEngine(startsMuted: true)
        let model = LiveSubtitleModel()
        model.beginLiveFeed(permitsTimingOffsets: false)
        var cues: [SubtitleCue] = []
        var reselectionUpdates: [[SubtitleCue]]?
        var retiringOutput: AVPlayerItemLegibleOutput?
        let started = ContinuousClock.now
        var phase = "initial load"
        var cueHistory: [String] = []
        engine.onSubtitleCues = { [weak engine] in
            cues = $0
            model.updateLiveCues($0)
            let outputs = engine?.underlyingPlayer?.currentItem?.outputs
                .compactMap { $0 as? AVPlayerItemLegibleOutput } ?? []
            if retiringOutput == nil || outputs.first !== retiringOutput { reselectionUpdates?.append($0) }
            cueHistory.append(
                "\(started.duration(to: .now)) \(phase): time=\(engine?.subtitlePresentationTime ?? .nan), "
                    + "outputs=\(outputs.map { "\(ObjectIdentifier($0))/suppressed=\($0.suppressesPlayerRendering)" }), "
                    + "cues=\($0)"
            )
            if cueHistory.count > 32 { cueHistory.removeFirst() }
        }
        let window = try await mount(engine, subtitles: model, liveClock: true)
        defer { engine.stop(); window.isHidden = true }
        let full = MediaTrack(id: 2, kind: .subtitle, displayTitle: "Full", language: "en", codec: "webvtt")
        let alternate = MediaTrack(id: 3, kind: .subtitle, displayTitle: "Alternate", language: "en", codec: "webvtt")
        var playback = request(url, tracks: [full, alternate])
        playback.isTranscoding = true
        playback.streamingOptions = .init(quality: .hd720)
        await engine.load(request: playback, startPosition: 0)
        engine.selectSubtitleTrack(full)
        try await waitUntil { cues.contains { $0.text == "Repeated" && $0.start > 8 } }
        engine.pause()
        // The fixture's fMP4 edit maps the VTT cue at 1 second to 11/12 second on
        // AVFoundation's item timeline.
        let start = try XCTUnwrap(cues.first { $0.text == "Alpha" }?.start)
        XCTAssertEqual(start, 11.0 / 12, accuracy: 1.0 / 24)
        XCTAssertEqual(cues.active(at: start + 1.5).compactMap(\.text), ["Alpha", "Bravo"])
        XCTAssertEqual(cues.active(at: start + 2.5).compactMap(\.text), ["Bravo"])
        XCTAssertTrue(cues.active(at: start + 3).isEmpty)
        for offset in [-0.5, 0.0, 0.5, 10] {
            XCTAssertEqual(cues.active(at: start + 0.5 + offset, offset: offset).compactMap(\.text), ["Alpha"])
            XCTAssertTrue(cues.active(at: start + 3 + offset + 1.0 / 600, offset: offset).isEmpty)
        }
        try assertOnlySuppressedOutput(engine)
        let item = try XCTUnwrap(engine.underlyingPlayer?.currentItem)
        let loadedGroup = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let group = try XCTUnwrap(loadedGroup)

        phase = "engine selects Alternate"
        await engine.seek(to: 2.5)
        engine.selectSubtitleTrack(alternate)
        try await waitUntil(
            detail: "After selecting Alternate: visible=\(model.primary.compactMap(\.text)), "
                + "decoded=\(cues.compactMap(\.text)), time=\(engine.subtitlePresentationTime), "
                + "selected=\(String(describing: item.currentMediaSelection.selectedMediaOption(in: group)))"
        ) {
            return model.primary.map(\.text) == ["Alternate"]
        }
        XCTAssertTrue(engine.isPaused)
        XCTAssertFalse(cues.contains { $0.text == "Alpha" || $0.text == "Bravo" })
        XCTAssertEqual(engine.subtitlePresentationTime, 2.5, accuracy: 1.0 / 24)
        XCTAssertTrue(engine.underlyingPlayer?.currentItem === item)
        let alternateOption = try XCTUnwrap(item.currentMediaSelection.selectedMediaOption(in: group))
        phase = "engine selects Full"
        retiringOutput = try XCTUnwrap(item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.first)
        reselectionUpdates = []
        engine.selectSubtitleTrack(full)
        try await waitUntil(
            detail: "After reselecting Full: visible=\(model.primary.compactMap(\.text)), "
                + "decoded=\(cues.compactMap(\.text)), time=\(engine.subtitlePresentationTime), "
                + "selected=\(String(describing: item.currentMediaSelection.selectedMediaOption(in: group))), "
                + "suppressed=\(item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.map(\.suppressesPlayerRendering))"
        ) {
            return model.primary.compactMap(\.text) == ["Alpha", "Bravo"]
        }
        XCTAssertFalse(reselectionUpdates?.joined().contains { $0.text == "Alternate" } == true,
                       "Switching back to Full must not republish Alternate captions.")
        retiringOutput = nil
        reselectionUpdates = []
        for _ in 0..<3 {
            let previousOutput = try XCTUnwrap(item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.first)
            engine.selectSubtitleTrack(full)
            let selection = try XCTUnwrap(engine.defaultSubtitleSelectionTask)
            await selection.value
            XCTAssertTrue(item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.first === previousOutput,
                          "An unchanged rendition must retain its working extraction output.")
            XCTAssertEqual(model.primary.compactMap(\.text), ["Alpha", "Bravo"])
            XCTAssertTrue(reselectionUpdates?.isEmpty == true,
                          "Reselecting the current track must not clear or republish its paused captions.")
        }
        reselectionUpdates = nil
        for adoptionDelay in [0, 10, 100, 500] {
            phase = "prepare Full before \(adoptionDelay)ms adoption"
            engine.selectSubtitleTrack(full)
            try await waitUntil(
                detail: "\(phase): visible=\(model.primary.compactMap(\.text)), "
                    + "decoded=\(cues), time=\(engine.subtitlePresentationTime), "
                    + "paused=\(engine.isPaused), "
                    + "selected=\(String(describing: item.currentMediaSelection.selectedMediaOption(in: group))), "
                    + "history=\(cueHistory.joined(separator: "\n"))"
            ) {
                model.primary.compactMap(\.text) == ["Alpha", "Bravo"]
            }
            let fullOutput = try XCTUnwrap(item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.first)
            phase = "external Alternate \(adoptionDelay)ms"
            item.select(alternateOption, in: group)
            try await waitUntil { item.currentMediaSelection.selectedMediaOption(in: group) == alternateOption }
            if adoptionDelay > 0 {
                try await Task.sleep(for: .milliseconds(adoptionDelay))
            }
            phase = "adopt Alternate \(adoptionDelay)ms"
            engine.selectSubtitleTrack(alternate)
            let selection = try XCTUnwrap(engine.defaultSubtitleSelectionTask)
            await selection.value
            XCTAssertFalse(item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.first === fullOutput,
                           "A selection changed outside the engine must still fence the old rendition's output.")
            try await waitUntil(
                detail: "After adopting external Alternate (\(adoptionDelay)ms): visible=\(model.primary.compactMap(\.text)), "
                    + "decoded=\(cues), time=\(engine.subtitlePresentationTime), "
                    + "selected=\(String(describing: item.currentMediaSelection.selectedMediaOption(in: group))), "
                    + "history=\(cueHistory.joined(separator: "\n"))"
            ) { model.primary.compactMap(\.text) == ["Alternate"] }
            XCTAssertTrue(engine.isPaused)
            XCTAssertEqual(engine.subtitlePresentationTime, 2.5, accuracy: 1.0 / 24)
        }
        phase = "explicit Off"
        engine.selectSubtitleTrack(nil)
        try await waitUntil {
            item.currentMediaSelection.selectedMediaOption(in: group) == nil && cues.isEmpty
        }
        phase = "rapid Alternate then Full"
        engine.selectSubtitleTrack(alternate)
        engine.selectSubtitleTrack(full)
        try await waitUntil(
            detail: "The latest rapid track selection must win after explicit Off. "
                + "history=\(cueHistory.joined(separator: "\n"))"
        ) {
            model.primary.compactMap(\.text) == ["Alpha", "Bravo"]
        }
        XCTAssertTrue(engine.isPaused)
        XCTAssertEqual(engine.subtitlePresentationTime, 2.5, accuracy: 1.0 / 24)
        await engine.seek(to: 7.5)
        try await waitUntil {
            return model.primary.isEmpty
        }
        await engine.seek(to: 0)
        engine.play()
        try await waitUntil { model.primary.compactMap(\.text) == ["Alpha"] }
        XCTAssertLessThanOrEqual(engine.subtitlePresentationTime, start + 1.0 / 24 + 0.02,
                                 "Live captions must not wait for the 250ms status monitor")
        engine.selectSubtitleTrack(nil)
        try await waitUntil { cues.isEmpty }
    }

    func testNativeSDHSelectionUsesAccessibilityMetadataAmongSameLanguageTracks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: fixtureDirectory(), to: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let masterURL = directory.appendingPathComponent("master.m3u8")
        let master = try String(contentsOf: masterURL, encoding: .utf8)
            .replacingOccurrences(
                of: #"NAME="Alternate""#,
                with: #"NAME="Accessible",CHARACTERISTICS="public.accessibility.transcribes-spoken-dialog,public.accessibility.describes-music-and-sound""#
            )
        try master.write(to: masterURL, atomically: true, encoding: .utf8)
        let server = try SubtitleFixtureServer(directory: directory)
        let port = try await server.start()
        defer { server.stop() }
        let engine = NativeVideoEngine(startsMuted: true)
        let model = LiveSubtitleModel()
        model.beginLiveFeed(permitsTimingOffsets: false)
        var cues: [SubtitleCue] = []
        engine.onSubtitleCues = { cues = $0; model.updateLiveCues($0) }
        let window = try await mount(engine, subtitles: model, liveClock: true)
        defer { engine.stop(); window.isHidden = true }
        let regular = MediaTrack(id: 2, kind: .subtitle, displayTitle: "English", language: "en", codec: "webvtt")
        var sdh = regular
        sdh.id = 3
        sdh.isHearingImpaired = true
        let tracks = [regular, sdh]
        var playback = request(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/master.m3u8")), tracks: tracks)
        playback.isTranscoding = true
        playback.streamingOptions = .init(quality: .hd720)
        await engine.load(request: playback, startPosition: 0)
        let chosen = try XCTUnwrap(tracks.defaultSubtitleSelection(
            mode: .all, preferredLanguage: "en", hearingImpairedPreference: .preferSDH))
        engine.selectSubtitleTrack(chosen)
        try await waitUntil { cues.contains { $0.text == "Alternate" } }
        XCTAssertFalse(cues.contains { $0.text == "Alpha" })
        let item = try XCTUnwrap(engine.underlyingPlayer?.currentItem)
        let loadedGroup = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let group = try XCTUnwrap(loadedGroup)
        XCTAssertTrue(try XCTUnwrap(item.currentMediaSelection.selectedMediaOption(in: group))
            .hasMediaCharacteristic(.describesMusicAndSoundForAccessibility))
        engine.selectSubtitleTrack(regular)
        try await waitUntil { cues.contains { $0.text == "Alpha" } }
        XCTAssertFalse(try XCTUnwrap(item.currentMediaSelection.selectedMediaOption(in: group))
            .hasMediaCharacteristic(.describesMusicAndSoundForAccessibility))
    }

    func testPlozzigenRemoteHLSUsesTheSameOverlayAndPreservesSystemPresentationHandoff() async throws {
        let server = try SubtitleFixtureServer(directory: fixtureDirectory())
        let port = try await server.start()
        defer { server.stop() }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/master.m3u8"))
        let engine = try PlozzigenVideoEngine()
        engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true))
        let model = LiveSubtitleModel()
        model.beginLiveFeed(permitsTimingOffsets: false)
        var cues: [SubtitleCue] = []
        engine.onSubtitleCues = { cues = $0; model.updateLiveCues($0) }
        let window = try await mount(engine, subtitles: model, liveClock: true)
        defer { engine.stop(); window.isHidden = true }
        await engine.loadLive(url: url, httpHeaders: [:])
        try await waitUntil { engine.subtitleTracks.count == 2 }
        let full = try XCTUnwrap(engine.subtitleTracks.first)
        engine.selectSubtitleTrack(full)
        try await waitUntil { cues.contains { $0.text == "Alpha" } }
        engine.pause()
        XCTAssertFalse(engine.capabilities.contains(.dualSubtitleDecode),
                       "One native legible selection cannot promise dual embedded decoding")
        await engine.seek(to: 2.5)
        try await waitUntil {
            return model.primary.compactMap(\.text) == ["Alpha", "Bravo"]
        }
        let player = try XCTUnwrap(engine.nowPlayingPlayer)
        let item = try XCTUnwrap(player.currentItem)
        let loadedGroup = try await item.asset.loadMediaSelectionGroup(for: .legible)
        let group = try XCTUnwrap(loadedGroup)
        let selected = try XCTUnwrap(item.currentMediaSelection.selectedMediaOption(in: group))
        engine.setNativeSubtitlesActive(true)
        try await waitUntil {
            item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.allSatisfy { !$0.suppressesPlayerRendering }
                && item.currentMediaSelection.selectedMediaOption(in: group) == selected
        }
        XCTAssertTrue(cues.isEmpty, "System presentation must not double-draw the in-app overlay")
        item.select(nil, in: group)
        XCTAssertNil(item.currentMediaSelection.selectedMediaOption(in: group))
        engine.setNativeSubtitlesActive(false)
        try await waitUntil(
            timeout: 25,
            detail: "After restoring the overlay: visible=\(model.primary.compactMap(\.text)), "
                + "decoded=\(cues.compactMap(\.text)), "
                + "selected=\(String(describing: item.currentMediaSelection.selectedMediaOption(in: group))), "
                + "suppressed=\(item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.map(\.suppressesPlayerRendering))"
        ) {
            return model.primary.compactMap(\.text) == ["Alpha", "Bravo"]
                && item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.contains { $0.suppressesPlayerRendering }
        }
        XCTAssertTrue(engine.isPaused)
        XCTAssertEqual(item.currentMediaSelection.selectedMediaOption(in: group), selected)
        engine.selectSubtitleTrack(nil)
        try await waitUntil {
            item.currentMediaSelection.selectedMediaOption(in: group) == nil && cues.isEmpty
        }
        engine.setNativeSubtitlesActive(true)
        try await waitUntil {
            item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.contains { !$0.suppressesPlayerRendering }
                && item.currentMediaSelection.selectedMediaOption(in: group) == nil
        }
        engine.setNativeSubtitlesActive(false)
        try await waitUntil {
            item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.contains { $0.suppressesPlayerRendering }
                && item.currentMediaSelection.selectedMediaOption(in: group) == nil && cues.isEmpty
        }
    }

    #if DEBUG
    func testSidecarLinesRenderDuringUninterruptedPlaybackWithoutControls() async throws {
        for liveClock in [false, true] {
            let engine = NativeVideoEngine(startsMuted: true)
            let model = LiveSubtitleModel()
            model.style.followsSystemStyle = false
            model.loadPrimary(SubtitleCueParser.parse("""
            1
            00:00:01,000 --> 00:00:02,000
            First line

            2
            00:00:02,000 --> 00:00:03,000
            A longer second line
            with another row

            3
            00:00:03,500 --> 00:00:04,500
            Last line
            """))
            let controls = PlayerControlsModel()
            controls.controlsVisible = false
            let window = try await mount(engine, subtitles: model, liveClock: liveClock, controls: controls)
            defer { engine.stop(); window.isHidden = true; window.rootViewController = nil }
            await engine.load(request: request(try fixtureURL("embedded.mp4"), tracks: []), startPosition: 0)
            try await waitUntil { engine.underlyingPlayer?.currentItem?.status == .readyToPlay }
            engine.selectSubtitleTrack(nil)
            engine.play()
            for text in ["First line", "A longer second line\nwith another row", "Last line"] {
                try await waitUntil(timeout: 8, detail: "Expected \(text), liveClock=\(liveClock)") {
                    model.primary.first?.text == text && self.paintedCaptionTexts(in: window) == [text]
                }
                XCTAssertFalse(engine.isPaused)
                XCTAssertFalse(controls.controlsVisible)
                XCTAssertTrue(controls.subtitleLayout.frames.isEmpty)
            }
            try await waitUntil {
                engine.currentTime >= 4.5 && model.primary.isEmpty && self.paintedCaptionTexts(in: window).isEmpty
            }
        }
    }

    func testRevisedLiveCueBecomesVisibleWithoutPauseOrControlChanges() async throws {
        let engine = NativeVideoEngine(startsMuted: true)
        let model = LiveSubtitleModel()
        model.style.followsSystemStyle = false
        model.beginLiveFeed()
        model.updateLiveCues([.init(id: 1, start: 0, end: 60, body: .text(.init("")))])
        let controls = PlayerControlsModel()
        controls.controlsVisible = false
        let window = try await mount(engine, subtitles: model, controls: controls)
        defer { engine.stop(); window.isHidden = true; window.rootViewController = nil }
        await engine.load(request: request(try fixtureURL("embedded.mp4"), tracks: []), startPosition: 0)
        try await waitUntil { engine.underlyingPlayer?.currentItem?.status == .readyToPlay }
        engine.selectSubtitleTrack(nil)
        engine.play()
        try await waitUntil(detail: "time=\(engine.currentTime), paused=\(engine.isPaused), status=\(engine.status)") {
            engine.currentTime >= 1 && !engine.isPaused
        }
        XCTAssertTrue(paintedCaptionTexts(in: window).isEmpty)
        model.updateLiveCues([.init(id: 1, start: 0, end: 60, body: .text(.init("Now visible")))])
        try await waitUntil {
            model.primary.first?.text == "Now visible" && self.paintedCaptionTexts(in: window) == ["Now visible"]
        }
        XCTAssertFalse(engine.isPaused)
        XCTAssertFalse(controls.controlsVisible)
        XCTAssertTrue(controls.subtitleLayout.frames.isEmpty)
        let line = try XCTUnwrap(paintedCaptionLines(in: window).first)
        let builds = line.layoutBuildCountForTesting
        let draws = line.drawCountForTesting
        let time = engine.currentTime
        try await waitUntil { engine.currentTime >= time + 0.5 }
        XCTAssertEqual(line.layoutBuildCountForTesting, builds, "Clock ticks must not reshape an unchanged cue")
        XCTAssertEqual(line.drawCountForTesting, draws, "Clock ticks must not redraw an unchanged cue")
    }

    private func paintedCaptionTexts(in view: UIView) -> [String] {
        paintedCaptionLines(in: view).compactMap(\.drawnTextForTesting)
    }

    private func paintedCaptionLines(in view: UIView) -> [SubtitleLineView] {
        guard !view.isHidden, view.alpha > 0 else { return [] }
        if let line = view as? SubtitleLineView {
            guard line.bounds.width > 0, line.bounds.height > 0,
                  line.layer.contents != nil, line.drawnTextForTesting != nil else { return [] }
            return [line]
        }
        return view.subviews.flatMap { paintedCaptionLines(in: $0) }
    }
    #endif

    private func assertOnlySuppressedOutput(_ engine: NativeVideoEngine) throws {
        let item = try XCTUnwrap(engine.underlyingPlayer?.currentItem)
        let outputs = item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }
        XCTAssertEqual(outputs.count, 1)
        XCTAssertEqual(outputs.first?.suppressesPlayerRendering, true)
        XCTAssertTrue(
            item.textStyleRules?.isEmpty ?? true,
            "Owned captions must not bake Apple's final styling into the source cues"
        )
    }

    private func captionFrames(in view: UIView, relativeTo window: UIWindow) -> [CGRect] {
        if let line = view as? SubtitleLineView { return [line.convert(line.bounds, to: window)] }
        return view.subviews.flatMap { captionFrames(in: $0, relativeTo: window) }
    }

    private func request(_ url: URL, tracks: [MediaTrack]) -> PlaybackRequest {
        PlaybackRequest(
            item: MediaItem(id: "fixture", title: "Synthetic captions", kind: .movie, runtime: 12),
            streamURL: url, subtitleTracks: tracks
        )
    }

    private func fixtureDirectory() throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Fixtures", withExtension: nil))
    }

    private func fixtureURL(_ name: String) throws -> URL {
        let url = try fixtureDirectory().appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        return url
    }

    private func mount(
        _ engine: any VideoEngine, subtitles: LiveSubtitleModel, liveClock: Bool = false,
        controls sharedControls: PlayerControlsModel? = nil
    ) async throws -> UIWindow {
        try await waitUntil {
            UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        let controller: UIViewController
        let controls = sharedControls ?? PlayerControlsModel()
        subtitles.style.fontFamily = .system
        if liveClock {
            controller = UIViewController()
            controller.loadViewIfNeeded()
            let surface = engine.makeVideoOutputView()
            surface.frame = controller.view.bounds
            surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            controller.view.addSubview(surface)
            let overlay = UIHostingController(rootView:
                LiveSubtitleOverlay(model: subtitles, controls: controls)
                    .background(SubtitleDisplayClock(engine: engine, subtitles: subtitles))
            )
            overlay.safeAreaRegions = []
            overlay.view.backgroundColor = .clear
            overlay.view.frame = controller.view.bounds
            overlay.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            controller.addChild(overlay)
            controller.view.addSubview(overlay.view)
            overlay.didMove(toParent: controller)
        } else {
            let player = PlayerInputViewController(engine: engine, model: controls, actions: PlayerActions())
            player.loadViewIfNeeded()
            player.attachVideoSurface()
            player.attachSubtitleOverlay(subtitles)
            controller = player
        }
        if sharedControls != nil {
            let chrome = UIHostingController(rootView: PlayerControls(
                model: controls, palette: .dark, actions: .init(), onExitToSurface: {}
            ).transaction {
                $0.disablesAnimations = true
                $0.animation = nil
            })
            chrome.safeAreaRegions = []
            chrome.view.backgroundColor = .clear
            chrome.view.frame = controller.view.bounds
            chrome.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            controller.addChild(chrome)
            controller.view.addSubview(chrome.view)
            chrome.didMove(toParent: controller)
        }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func waitUntil(
        timeout: Double = 12, detail: @autoclosure () -> String = "",
        file: StaticString = #filePath, line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), "Native subtitle presentation did not settle. \(detail())", file: file, line: line)
    }
}

@MainActor
private final class SubtitleCadenceProbe: NSObject {
    private var link: CADisplayLink?
    private(set) var times: [CFTimeInterval] = []

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() { times.append(CACurrentMediaTime()) }
    func stop() { link?.invalidate(); link = nil }
}

@MainActor
private final class SidecarResolver: AuthenticatedHTTPResourceResolving {
    let locator: AuthenticatedHTTPPlaybackLocator
    let url: URL
    private(set) var resolutions: [AuthenticatedHTTPPlaybackLocator] = []

    init(locator: AuthenticatedHTTPPlaybackLocator, url: URL) {
        self.locator = locator
        self.url = url
    }

    func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL {
        resolutions.append(locator)
        guard locator == self.locator else { throw AppError.invalidResponse }
        return url
    }
}

@MainActor
private final class SidecarTrackHost: SubtitleTrackControllerHost, SubtitleOverlayLoaderHost {
    let engine: NativeVideoEngine
    let request: PlaybackRequest
    let resolver: SidecarResolver
    let subtitles = LiveSubtitleModel()
    let controls = PlayerControlsModel()
    lazy var controller = SubtitleTrackController(host: self)
    lazy var loader = SubtitleOverlayLoader(host: self)

    init(engine: NativeVideoEngine, request: PlaybackRequest, resolver: SidecarResolver) {
        self.engine = engine
        self.request = request
        self.resolver = resolver
    }

    var trackEngine: any VideoEngine { engine }
    var trackEngineKind: PlaybackEngineKind { .native }
    var trackRequest: PlaybackRequest? { request }
    var trackBehavior: SubtitleBehavior { .default }
    var trackControls: PlayerControlsModel { controls }
    var trackLiveSubtitles: LiveSubtitleModel { subtitles }
    var trackSubtitleOverlay: SubtitleOverlayLoader { loader }
    var trackStyle: SubtitleStyle { subtitles.style }
    var trackPlozzigenAvailable: Bool { false }
    var trackAppLocale: Locale { Locale(identifier: "en_US") }
    var trackAuthenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)? { resolver }
    func trackApplySubtitleStyle(_ style: SubtitleStyle) { subtitles.style = style }
    func trackRememberedSubtitle(for item: MediaItem) -> RememberedSubtitleSelection? { .off }
    func trackEffectiveSubtitleRule(for item: MediaItem) -> SubtitlePolicy.Rule { .init() }
    func trackRecordAudioSelection(_ track: MediaTrack, request: PlaybackRequest?) {}
    func trackSelectAudioTrack(_ track: MediaTrack) -> Bool {
        engine.selectAudioTrack(track)
        return true
    }
    func trackRecordSubtitleSelection(_ selection: RememberedSubtitleSelection?) {}
    func trackRefreshSubtitleDelayAvailability() {}
    func trackPlayResolvedForImageSubtitleSwap(_ request: PlaybackRequest, startPosition: TimeInterval) async {
        XCTFail("A text sidecar must not switch engines")
    }
    var primarySubtitleSelectionID: Int? { controller.selectedSubtitleTrackID }
    var secondarySubtitleSelectionID: Int? { controller.selectedSecondarySubtitleTrackID }
    func overlayResolveDeliveryURL(_ track: MediaTrack) async throws -> URL? {
        try await controller.resolveSubtitleDeliveryURL(track)
    }
    func overlayApplyPrimaryCues(_ stream: SubtitleCueStream?) { subtitles.loadPrimary(stream) }
    func overlayApplySecondaryCues(_ stream: SubtitleCueStream?) { subtitles.loadSecondary(stream) }
    func overlayDetectedLanguage(for id: Int) -> String? { "en" }
    func overlayRecordDetectedLanguage(_ language: String, for id: Int) {}
    func overlayReloadTrackOptions() {}
    func overlaySetSecondaryStatus(_ status: SecondarySubtitleStatus) { controls.secondarySubtitleStatus = status }
    #if DEBUG
    func overlaySetPrimaryDiagnostic(route: String, cues: Int?) {}
    #endif
}

final class SubtitleFixtureServer: @unchecked Sendable {
    private let listener: NWListener
    private let files: [String: Data]
    private let queue = DispatchQueue(label: "SubtitleFixtureServer")
    private var connections: [NWConnection] = []
    private var stopped = false
    private var sentBytes = 0
    private let bytesPerSecond: Int?
    var transferredBytes: Int { queue.sync { sentBytes } }

    init(directory: URL) throws {
        bytesPerSecond = nil
        files = try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey]
        ).filter {
            try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        }.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    init(fileURL: URL, bytesPerSecond: Int) throws {
        self.bytesPerSecond = bytesPerSecond
        files = ["media.mkv": try Data(contentsOf: fileURL, options: .mappedIfSafe)]
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    if let port = listener.port { continuation.resume(returning: port.rawValue) }
                    else { continuation.resume(throwing: URLError(.cannotConnectToHost)) }
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                connections.append(connection)
                connection.start(queue: queue)
                receive(connection, request: Data())
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
        queue.sync {
            stopped = true
            connections.forEach { $0.cancel() }
            connections.removeAll()
        }
    }

    private func receive(_ connection: NWConnection, request: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, complete, error in
            guard let self, let data, error == nil else { connection.cancel(); return }
            let request = request + data
            guard let header = String(data: request, encoding: .utf8), header.contains("\r\n\r\n") else {
                if complete || request.count > 16_384 { connection.cancel() }
                else { receive(connection, request: request) }
                return
            }
            let path = header.split(separator: " ").dropFirst().first ?? ""
            let name = path.split(separator: "/").last.map(String.init) ?? ""
            let body = files[name] ?? Data()
            var payloadRange = 0..<body.count
            var status = files[name] == nil ? "404 Not Found" : "200 OK"
            var contentRange = ""
            if files[name] != nil,
               let rangeLine = header.components(separatedBy: "\r\n").first(where: {
                   $0.lowercased().hasPrefix("range:")
               }) {
                let value = rangeLine.dropFirst("range:".count).trimmingCharacters(in: .whitespaces)
                if let range = byteRange(value, count: body.count) {
                    payloadRange = range
                    status = "206 Partial Content"
                    contentRange = "Content-Range: bytes \(range.lowerBound)-\(range.upperBound - 1)/\(body.count)\r\n"
                } else {
                    payloadRange = 0..<0
                    status = "416 Range Not Satisfiable"
                    contentRange = "Content-Range: bytes */\(body.count)\r\n"
                }
            }
            let type = name.hasSuffix(".m3u8") ? "application/vnd.apple.mpegurl"
                : name.hasSuffix(".vtt") ? "text/vtt"
                : name.hasSuffix(".srt") ? "application/x-subrip" : "video/mp4"
            let headers = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nAccept-Ranges: bytes\r\n\(contentRange)Content-Length: \(payloadRange.count)\r\nConnection: close\r\n\r\n"
            if bytesPerSecond != nil, !header.hasPrefix("HEAD ") {
                connection.send(content: Data(headers.utf8), completion: .contentProcessed { [weak self] error in
                    guard let self, error == nil else { connection.cancel(); return }
                    sendThrottled(connection, body: body, range: payloadRange)
                })
            } else {
                let response = Data(headers.utf8) + (header.hasPrefix("HEAD ") ? Data() : body.subdata(in: payloadRange))
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    private func sendThrottled(_ connection: NWConnection, body: Data, range: Range<Int>) {
        guard !stopped, !range.isEmpty, let bytesPerSecond else { connection.cancel(); return }
        let end = min(range.upperBound, range.lowerBound + 16_384)
        let count = end - range.lowerBound
        connection.send(content: body.subdata(in: range.lowerBound..<end), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { connection.cancel(); return }
            sentBytes += count
            queue.asyncAfter(deadline: .now() + Double(count) / Double(bytesPerSecond)) { [weak self] in
                self?.sendThrottled(connection, body: body, range: end..<range.upperBound)
            }
        })
    }

    private func byteRange(_ value: String, count: Int) -> Range<Int>? {
        guard count > 0, value.hasPrefix("bytes=") else { return nil }
        let bounds = value.dropFirst("bytes=".count).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard bounds.count == 2 else { return nil }
        if bounds[0].isEmpty {
            guard let suffix = Int(bounds[1]), suffix > 0 else { return nil }
            return max(0, count - min(suffix, count))..<count
        }
        guard let start = Int(bounds[0]), start >= 0, start < count else { return nil }
        let end: Int
        if bounds[1].isEmpty {
            end = count - 1
        } else {
            guard let requestedEnd = Int(bounds[1]), requestedEnd >= start else { return nil }
            end = min(requestedEnd, count - 1)
        }
        return start..<(end + 1)
    }
}
