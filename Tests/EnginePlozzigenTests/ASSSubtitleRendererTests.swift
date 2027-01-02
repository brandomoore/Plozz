import CoreGraphics
import CoreMedia
import CoreModels
import Foundation
import ImageIO
import Libass
import XCTest
@testable import EnginePlozzigen

final class ASSSubtitleRendererTests: XCTestCase {
    func testPictureClockUsesActualReorderedFrameDeadlinesAndRejectsOldSeekResults() {
        let clock = SubtitlePictureClock()
        for pts in [0.0, 0.125, 0.042, 0.083] {
            clock.record(source: pts, presentation: pts + 2, generation: 10)
        }
        XCTAssertEqual(clock.frame(at: 2.0419)?.source, 0)
        XCTAssertEqual(clock.frame(at: 2.042)?.source, 0.042)
        let target = SubtitlePictureClock.Frame(source: 0.125, presentation: 2.125)
        XCTAssertEqual(clock.nextPicture(after: 2.042, playingAt: 2.05, through: target), .init(source: 0.083, presentation: 2.083))
        XCTAssertEqual(clock.nextPicture(after: 2, playingAt: 2.13, through: target), target)
        XCTAssertEqual(clock.pictures(from: 2.078, through: 2.125).map(\.source), [0.042, 0.083, 0.125])
        clock.record(source: 81, presentation: 2, generation: 11)
        XCTAssertNil(clock.nextPicture(after: 2, playingAt: 2, through: target))
        clock.record(source: 0.16, presentation: 2.16, generation: 10)
        XCTAssertEqual(clock.frame(at: 2.16)?.source, 81)
        XCTAssertEqual(clock.pictures(from: 2.16, through: 2.36).map(\.source), [81])
        XCTAssertNil(clock.frame(at: 1.99))
        XCTAssertNil(clock.frame(at: 3))
    }

    func testLookaheadStopsAtTheLastEnqueuedPictureRatherThanSamplingPastIt() {
        let clock = SubtitlePictureClock()
        clock.record(source: 38.956, presentation: 38.956, generation: 1)
        clock.record(source: 39.122, presentation: 39.121958, generation: 1)
        XCTAssertEqual(clock.frame(at: 39.02)?.source, 38.956)
        XCTAssertEqual(clock.frame(at: 39.02, lookahead: 0.35)?.source, 39.122)
        XCTAssertEqual(clock.frame(at: 39.123, lookahead: 0.35)?.source, 39.122)
        XCTAssertNil(clock.frame(at: 39.5, lookahead: 0.35))
    }

    func testPrerollCanQueueTheOpeningBitmapWithoutShowingAFutureSeekTarget() {
        let clock = SubtitlePictureClock()
        clock.recordSoftware(.init(value: 0, timescale: 1000), generation: 1)
        clock.recordSoftware(.init(value: 42, timescale: 1000), generation: 1)
        XCTAssertTrue(clock.pictures(from: -0.25, through: -0.05).isEmpty)
        XCTAssertEqual(clock.pictures(from: -0.1, through: 0.1).map(\.source), [0, 0.042])
        clock.recordSoftware(.init(value: 4200, timescale: 1000), generation: 2)
        XCTAssertTrue(clock.pictures(from: 4.1, through: 4.3).isEmpty)
    }

    func testSoftwarePictureKeepsCueTimeButUsesTheVideoRenderersEvenDeadline() throws {
        let clock = SubtitlePictureClock()
        clock.setSoftwareRate(24_000.0 / 1001)
        clock.recordSoftware(.init(value: 0, timescale: 1000), generation: 1)
        clock.recordSoftware(.init(value: 42, timescale: 1000), generation: 1)
        let picture = try XCTUnwrap(clock.frame(at: 1001.0 / 24_000))
        XCTAssertEqual(picture.source, 0.042)
        XCTAssertEqual(picture.presentation, 1001.0 / 24_000, accuracy: 1e-10)
        XCTAssertEqual(clock.frame(at: 0.041)?.source, 0)
        for value: Int64 in [83, 125, 126, 184, 226] {
            clock.recordSoftware(.init(value: value, timescale: 1000), generation: 1)
        }
        let frames = clock.pictures(from: 0, through: 0.23)
        XCTAssertEqual(frames.map(\.source), [0, 0.042, 0.083, 0.125, 0.126, 0.184, 0.226])
        XCTAssertEqual(frames[3].presentation, 0.083 + 1001.0 / 24_000, accuracy: 1e-10)
        XCTAssertEqual(frames[4].presentation, 0.126)
        XCTAssertEqual(frames[5].presentation, 0.184)
        XCTAssertEqual(frames[6].presentation, 0.184 + 1001.0 / 24_000, accuracy: 1e-10)
    }

    func testSoftwareClockDoesNotRetainRoundingAcrossSeeksOrChangeFineTimebases() {
        let clock = SubtitlePictureClock()
        clock.setSoftwareRate(24)
        XCTAssertFalse(clock.recordSoftware(.invalid, generation: 1))
        XCTAssertTrue(clock.recordSoftware(.init(value: 0, timescale: 1000), generation: 1))
        XCTAssertFalse(clock.recordSoftware(.init(value: 42, timescale: 1000), generation: 2))
        XCTAssertFalse(clock.recordSoftware(.init(value: 4, timescale: 1000), generation: 1))
        clock.recordSoftware(.init(value: 7560, timescale: 90_000), generation: 2)
        XCTAssertNil(clock.frame(at: 0.0419))
        XCTAssertEqual(clock.frame(at: 0.0839)?.source, 0.042)
        XCTAssertEqual(clock.frame(at: 0.084)?.source, 0.084)
        clock.setSoftwareRate(27)
        clock.recordSoftware(.init(value: 126, timescale: 1000), generation: 2)
        XCTAssertEqual(clock.frame(at: 0.1259)?.source, 0.084)
    }

    func testMillisecondVideoRatesKeepExactRatesUnchangedAndRoundHalfFramesOnlyWhenEligible() throws {
        for fps: Int32 in [24, 25, 30, 48, 50, 60] {
            for divisor: Int64 in [1000, 1001] where divisor == 1000 || (fps != 25 && fps != 50) {
                let clock = SubtitlePictureClock()
                clock.setSoftwareRate(Double(fps * 1000) / Double(divisor))
                let half = CMTime(value: divisor, timescale: fps * 2000)
                let millis = Int64(ceil(half.seconds * 1000))
                clock.recordSoftware(.init(value: 0, timescale: 1000), generation: 1)
                clock.recordSoftware(.init(value: millis, timescale: 1000), generation: 1)
                let frame = try XCTUnwrap(clock.frame(at: half.seconds))
                XCTAssertEqual(frame.source, Double(millis) / 1000)
                XCTAssertEqual(frame.presentation, half.seconds, accuracy: 1e-10)
                if fps == 25 || fps == 50 {
                    clock.recordSoftware(.init(value: millis * 2 + 1, timescale: 1000), generation: 1)
                    XCTAssertEqual(clock.frame(at: half.seconds * 2), frame)
                }
            }
        }
    }

    func testPacketNormalizationKeepsSinglePacketsAndFlattensJoinedPacketsIdentically() {
        let packets = [
            "", "0,0,Default,,0,0,0,,{\\t(0,100,\\blur10)}花\\Nflower",
            "\n", "\n0,0,Default,,0,0,0,,One\n\n1,1,Default,,0,0,0,,Two\n"
        ]
        for packet in packets {
            var events: [ASSSubtitleEvent] = []
            ASSSubtitleEvent.appendPackets(packet, start: 2, end: 4, to: &events)
            XCTAssertEqual(events, packet.split(separator: "\n").map {
                ASSSubtitleEvent(packet: String($0), start: 2, end: 4)
            })
        }
    }

    func testDirectMaskCompositingMatchesCoreGraphicsPremultipliedLayers() throws {
        let width = 17, height = 5, stride = 24
        let length = stride * (height - 1) + width
        let mask = (0..<length).map { UInt8(($0 * 37) % 256) }
        let format = CGImageAlphaInfo.premultipliedLast.rawValue
        let reference = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: format
        ))
        let direct = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: format
        ))
        let output = try XCTUnwrap(direct.data?.assumingMemoryBound(to: UInt8.self))
        let provider = try XCTUnwrap(CGDataProvider(data: Data(mask) as CFData))
        let image = try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: stride,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        for color: UInt32 in [0xFF000000, 0x00FF007F, 0x3972C512, 0x123456FF] {
            reference.saveGState()
            reference.clip(to: rect, mask: image)
            reference.setFillColor(
                red: CGFloat(color >> 24) / 255, green: CGFloat((color >> 16) & 255) / 255,
                blue: CGFloat((color >> 8) & 255) / 255, alpha: CGFloat(255 - (color & 255)) / 255
            )
            reference.fill(rect)
            reference.restoreGState()
            mask.withUnsafeBufferPointer {
                plozz_ass_blend_bitmap(output, direct.bytesPerRow, $0.baseAddress, stride, width, height, color)
            }
        }
        let expected = try XCTUnwrap(reference.data?.assumingMemoryBound(to: UInt8.self))
        for i in 0..<(width * height * 4) {
            XCTAssertLessThanOrEqual(abs(Int(output[i]) - Int(expected[i])), 2, "RGBA byte \(i)")
        }
    }

    func testWideBlendMatchesSinglePixelsWithTransparentRunsAndUnpaddedLastRow() {
        let w = 27, h = 3, maskStride = 31, outStride = 117
        let mask: [UInt8] = (0..<(maskStride * (h - 1) + w)).map { i in
            i % maskStride < 8 ? 0 : UInt8(truncatingIfNeeded: i * 41)
        }
        var wide = (0..<(outStride * h)).map { UInt8(truncatingIfNeeded: $0 * 13) }
        var reference = wide
        for color: UInt32 in [0x193E8B00, 0x7DA36203, 0xCC226E83, 0xFF7700FE, 0x112233FF] {
            mask.withUnsafeBufferPointer { source in
                wide.withUnsafeMutableBufferPointer {
                    plozz_ass_blend_bitmap($0.baseAddress, outStride, source.baseAddress, maskStride, w, h, color)
                }
                reference.withUnsafeMutableBufferPointer { dst in
                    for y in 0..<h {
                        for x in 0..<w {
                            plozz_ass_blend_bitmap(dst.baseAddress! + y * outStride + x * 4, outStride,
                                                   source.baseAddress! + y * maskStride + x, maskStride, 1, 1, color)
                        }
                    }
                }
            }
            XCTAssertEqual(wide, reference)
        }
    }

    private static let header = """
    [Script Info]
    ScriptType: v4.00+
    PlayResX: 640
    PlayResY: 360
    ScaledBorderAndShadow: yes
    [V4+ Styles]
    Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
    Style: Default,Arial,32,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,0,0,7,0,0,0,1
    [Events]
    Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
    """

    private func document(_ id: String = "test") -> ASSSubtitleDocument {
        .init(identity: id, header: Self.header, fonts: [], size: .init(width: 640, height: 360))
    }

    func testOversizedHeaderDropsOnlyNonRenderingEventComments() throws {
        let payload = String(repeating: "x", count: 6 * 1_024 * 1_024)
        func header(_ value: String) throws -> String {
            try ASSSubtitleDocument(identity: "large", header: value, fonts: [], size: .zero).rendererHeader()
        }
        let retained = "\r\nDialogue: 0,0:00:00.00,0:00:02.00,Default,,0,0,0,,Comment: visible\r\n"
        XCTAssertEqual(try header(Self.header + "\r\nComment: \(payload)" + retained),
                       Self.header + retained)
        XCTAssertThrowsError(try header(Self.header + "\nDialogue: \(payload)"))
        XCTAssertThrowsError(try header("[Fonts]\nComment: \(payload)"))
    }

    func testVectorDrawingIsRasterizedAtAuthoredPositionAndRepeatedReadOrderKeepsLayers() async throws {
        let renderer = ASSSubtitleRasterizer()
        let events = [
            ASSSubtitleEvent(packet: #"0,0,Default,,0,0,0,,{\an7\pos(100,50)\p1\c&H0000FF&}m 0 0 l 100 0 100 40 0 40"#, start: 1, end: 3),
            ASSSubtitleEvent(packet: #"0,1,Default,,0,0,0,,{\an7\pos(125,60)\p1\c&H00FF00&}m 0 0 l 30 0 30 20 0 20"#, start: 1, end: 3)
        ]
        let result = try await renderer.render(document: document(), events: events, time: 1.5)
        let image = try XCTUnwrap(result.images.first)
        XCTAssertEqual(image.normalizedRect.minX, 100.0 / 640, accuracy: 0.01)
        XCTAssertEqual(image.normalizedRect.minY, 50.0 / 360, accuracy: 0.01)
        XCTAssertLessThan(image.cgImage.width, 128, "Libass's padded vector bitmap must remain near the 100px drawing width.")
        let red = try pixel(image.cgImage, x: 10, y: 10)
        XCTAssertGreaterThan(red[0], 240)
        XCTAssertLessThan(red[1], 15)
        let green = try pixel(image.cgImage, x: 35, y: 20)
        XCTAssertGreaterThan(green[1], 240)
        XCTAssertLessThan(green[0], 15)
        let unchanged = try await renderer.render(document: document(), events: events, time: 1.6)
        XCTAssertFalse(unchanged.changed)
        let ended = try await renderer.render(document: document(), events: events, time: 3.5)
        XCTAssertTrue(ended.changed)
        XCTAssertTrue(ended.images.isEmpty)
        let seekBack = try await renderer.render(document: document(), events: events, time: 1.5)
        XCTAssertFalse(seekBack.images.isEmpty)
    }

    func testAnimationChangesFramesAndTrackSwitchRetiresPreviousEvents() async throws {
        let renderer = ASSSubtitleRasterizer()
        let events = [ASSSubtitleEvent(
            packet: #"0,0,Default,,0,0,0,,{\an7\move(10,20,210,20)\p1}m 0 0 l 30 0 30 30 0 30"#,
            start: 0, end: 2
        )]
        let first = try await renderer.render(document: document(), events: events, time: 0.1)
        let second = try await renderer.render(document: document(), events: events, time: 1)
        XCTAssertTrue(second.changed)
        XCTAssertGreaterThan(try XCTUnwrap(second.images.first).normalizedRect.minX,
                             try XCTUnwrap(first.images.first).normalizedRect.minX + 0.1)
        let switched = try await renderer.render(document: document("other"), events: [], time: 1)
        XCTAssertTrue(switched.images.isEmpty)
    }

    func testStaticSignYieldsToLateJoinedAnimationAndReturnsAtItsEnd() async throws {
        let renderer = ASSSubtitleRasterizer()
        let sign = ASSSubtitleEvent(
            packet: #"0,0,Default,,0,0,0,,{\an7\pos(10,20)\p1}m 0 0 l 20 0 20 20 0 20"#, start: 0, end: 4)
        let moving = ASSSubtitleEvent(packet: [
            #"1,0,Default,,0,0,0,,{\an7\pos(50,20)\p1}m 0 0 l 20 0 20 20 0 20"#,
            #"2,0,Default,,0,0,0,,{\an7\ move(100,20,300,20)\p1}m 0 0 l 20 0 20 20 0 20"#
        ].joined(separator: "\n"), start: 1, end: 2)
        let first = try await renderer.render(document: document(), events: [sign], time: 1, snapshotRevision: 1)
        let events = [sign, moving]
        func width(_ time: Double) async throws -> Int {
            let frame = try await renderer.render(document: document(), events: events, time: time,
                                                  snapshotRevision: 2, needsBoundary: false)
            return try XCTUnwrap(frame.images.first).cgImage.width
        }
        let start = try await width(1)
        let middle = try await width(1.5)
        let end = try await width(2)
        XCTAssertGreaterThan(middle, start)
        XCTAssertGreaterThan(start, end)
        XCTAssertEqual(end, first.images.first?.cgImage.width)
        let rewind = try await width(1.96)
        XCTAssertGreaterThan(rewind, middle)
    }

    func testTimeDependentTagsAndScrollingEffectsNeverFreezeBetweenCueEdges() async throws {
        for packet in [
            #"0,0,Default,,0,0,0,,{\fad(1000,0)}Fade"#,
            #"0,0,Default,,0,0,0,,{\t(0,1000,\fscx200)}Transform"#,
            #"0,0,Default,,0,0,0,,{\K100}Karaoke"#,
            #"0,0,Default,,0,0,0,,{\kf100}Karaoke"#,
            "0,0,Default,,0,0,0,Banner;5;0,Scrolling"
        ] {
            let renderer = ASSSubtitleRasterizer()
            let events = [ASSSubtitleEvent(packet: packet, start: 0, end: 2)]
            for time in [0.1, 0.1, 0.3] {
                let frame = try await renderer.render(document: document(), events: events, time: time,
                                                      snapshotRevision: 1, needsBoundary: false)
                if time == 0.3 { XCTAssertFalse(frame.images.isEmpty, packet) }
            }
        }
    }

    func testLongScrollMatchesFullLayoutThroughClippingAndDirectionChanges() async throws {
        func pixels(_ image: CGImage) throws -> Data {
            let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return Data(bytes: try XCTUnwrap(context.data), count: image.height * context.bytesPerRow)
        }
        let text = String(repeating: "A long line of wrapped text with descenders. ", count: 300)
        for move in [#" \move(-90,210,730,210,100,900)"#, #"\move(600,300,0,40)"#] {
            let renderer = ASSSubtitleRasterizer(), reference = ASSSubtitleRasterizer()
            let packet = "0,0,Default,,0,0,0,,{\(move)}"
            let moving = [ASSSubtitleEvent(packet: packet + text, start: 0, end: 1)]
            let full = [ASSSubtitleEvent(packet: packet + "{comment}" + text, start: 0, end: 1)]
            for time in [0.0, 0.134, 0.499, 0.815, 0.765, 0.2, 1] {
                let actual = try await renderer.render(document: document(), events: moving, time: time)
                let expected = try await reference.render(document: document(), events: full, time: time)
                XCTAssertEqual(actual.changed, expected.changed)
                XCTAssertEqual(actual.images.map(\.normalizedRect), expected.images.map(\.normalizedRect))
                for (a, b) in zip(actual.images, expected.images) {
                    XCTAssertEqual(try pixels(a.cgImage), try pixels(b.cgImage), "Different pixels at \(time)")
                }
            }
        }
    }

    func testAuthoredSignsStartAndEndAtTheirMillisecondBoundaries() async throws {
        let renderer = ASSSubtitleRasterizer()
        let events = (0..<12).map { index in
            ASSSubtitleEvent(
                packet: "\(index),0,Default,,0,0,0,,{\\an7\\pos(100,50)\\p1}m 0 0 l 30 0 30 30 0 30",
                start: 1.03 + Double(index) * 0.5,
                end: 1.28 + Double(index) * 0.5
            )
        }

        var visible = false
        for event in events {
            for (time, expected) in [(event.start - 0.0002, false), (event.start, true),
                                     (event.end - 0.0002, true), (event.end, false)] {
                let frame = try await renderer.render(
                    document: document(), events: events, time: time, snapshotRevision: 1
                )
                if frame.changed { visible = !frame.images.isEmpty }
                XCTAssertEqual(visible, expected, "Authored sign at \(time)")
            }
        }
    }

    func testOutputSizedASSKeepsSourcePlacementAndRasterizesAtDisplayResolution() async throws {
        let source = CGSize(width: 640, height: 360)
        var doc = document()
        doc.storageSize = source
        doc.size = ASSSubtitleDocument.canvas(source: source, viewport: CGSize(width: 2796, height: 1290))
        let renderer = ASSSubtitleRasterizer()
        let frame = try await renderer.render(document: doc, events: [
            .init(packet: #"0,0,Default,,0,0,0,,{\an7\pos(160,90)\p1}m 0 0 l 160 0 160 90 0 90"#, start: 0, end: 1)
        ], time: 0.5)
        let image = try XCTUnwrap(frame.images.first)
        XCTAssertEqual(image.canvasSize, CGSize(width: 2293, height: 1290))
        XCTAssertEqual(image.normalizedRect.minX, 0.25, accuracy: 0.002)
        XCTAssertGreaterThan(image.cgImage.width, 570)
    }

    @MainActor
    func testLatePacketStillRendersItsOnePictureInsideReadAhead() async throws {
        let clock = SubtitlePictureClock()
        for i in 0...12 {
            clock.record(source: Double(i) / 25, presentation: 2 + Double(i) / 25, generation: 1)
        }
        let renderer = ASSSubtitleRenderer()
        var changes: [(Double, Bool)] = []
        renderer.onFrame = { [weak renderer] cues in
            if let time = renderer?.sampledDeadline { changes.append((time, !cues.isEmpty)) }
        }
        let first = ASSSubtitleEvent(packet: "0,0,Default,,0,0,0,,Opening", start: 0, end: 0.02)
        let future = ASSSubtitleEvent(packet: "2,0,Default,,0,0,0,,Next", start: 0.28, end: 0.31)
        renderer.update(document: document(), events: [first, future])
        func advance(to time: Double, playingAt now: Double = 2) throws {
            let target = try XCTUnwrap(clock.frame(at: time))
            renderer.tick(target.source, timing: .picture(clock, target, playingAt: now, offset: 0))
        }
        try advance(to: 2)
        try advance(to: 2.32)
        let deadline = ContinuousClock.now + .seconds(3)
        while renderer.sampledDeadline != 2.32 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(renderer.sampledDeadline, 2.32)
        changes.removeAll()
        let sign = ASSSubtitleEvent(packet: "1,0,Default,,0,0,0,,Sign", start: 0.07, end: 0.10)
        renderer.update(document: document(), events: [first, sign, future])
        try advance(to: 2.40, playingAt: 2.06)
        while renderer.sampledDeadline != 2.32 || changes.isEmpty {
            guard ContinuousClock.now < deadline else { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(changes.map(\.0), [2.04, 2.08, 2.12, 2 + 0.28, 2.32])
        XCTAssertEqual(changes.map(\.1), [false, true, false, true, false])
    }

    @MainActor
    func testCorrectionOfAPreparedSignClearsTheOldPixelsAtTheShorterEnd() async throws {
        let renderer = ASSSubtitleRenderer()
        let clock = SubtitlePictureClock()
        for time in [3.0, 3.04, 3.08] { clock.record(source: time, presentation: time, generation: 1) }
        let packet = "0,0,Default,,0,0,0,,Sign"
        renderer.update(document: document(), events: [.init(packet: packet, start: 3, end: 4)])
        let target = try XCTUnwrap(clock.frame(at: 3.08))
        var clear: Double?
        renderer.onFrame = { [weak renderer] cues in
            if cues.isEmpty { clear = renderer?.sampledDeadline }
        }
        renderer.tick(3.08, timing: .picture(clock, target, playingAt: 3, offset: 0))
        let deadline = ContinuousClock.now + .seconds(2)
        while renderer.sampledDeadline == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(renderer.sampledDeadline, 3)
        renderer.update(document: document(), events: [.init(packet: packet, start: 3, end: 3.03)])
        renderer.tick(3.08, timing: .picture(clock, target, playingAt: 3, offset: 0))
        while clear == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(clear, 3.04)
    }

    @MainActor
    func testPictureLockedASSDoesNotFlashBetweenFramesAndKeepsMuxedDeadlines() async throws {
        let renderer = ASSSubtitleRenderer()
        var frames: [Double] = []
        renderer.onFrame = { [weak renderer] _ in
            if let deadline = renderer?.sampledDeadline { frames.append(deadline) }
        }
        renderer.update(document: document(), events: [
            .init(packet: "0,0,Default,,0,0,0,,Between", start: 0.01, end: 0.02),
            .init(packet: "1,0,Default,,0,0,0,,One picture", start: 0.03, end: 0.06)
        ])
        let clock = SubtitlePictureClock()
        for time in [0.0, 0.042, 0.083] {
            clock.record(source: time, presentation: time + 2, generation: 1)
        }
        renderer.tick(0, timing: .picture(clock, try XCTUnwrap(clock.frame(at: 2)), playingAt: 2, offset: 0))
        renderer.tick(0.083, timing: .picture(clock, try XCTUnwrap(clock.frame(at: 2.083)), playingAt: 2, offset: 0))
        let end = ContinuousClock.now + .seconds(3)
        while !frames.contains(2.083), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(frames, [2.042, 2.083])
    }

    func testSeekThroughEmptyReadAheadRestoresIdenticalSign() async throws {
        let renderer = ASSSubtitleRasterizer()
        let events = [ASSSubtitleEvent(packet: "0,0,Default,,0,0,0,,Sign", start: 5, end: 7)]
        for time in [5.5, 0, 5.5] {
            let frame = try await renderer.render(document: document(), events: events, time: time,
                                                  snapshotRevision: 1, needsBoundary: false)
            XCTAssertTrue(frame.changed)
            XCTAssertEqual(frame.images.isEmpty, time == 0)
        }
    }

    func testRewindRecomputesNextBoundaryWithAnUnchangedPacketSnapshot() async throws {
        let renderer = ASSSubtitleRasterizer()
        let doc = document()
        let events = [ASSSubtitleEvent(packet: "0,0,Default,,0,0,0,,Sign", start: 2, end: 3)]
        let past = try await renderer.render(document: doc, events: events, time: 4, snapshotRevision: 1)
        XCTAssertNil(past.nextCueBoundary)
        let rewind = try await renderer.render(document: doc, events: events, time: 1.99, snapshotRevision: 1)
        XCTAssertEqual(rewind.nextCueBoundary, 2)
        let inside = try await renderer.render(document: doc, events: events, time: 2.02, snapshotRevision: 1)
        XCTAssertEqual(inside.nextCueBoundary, 3)
        let oneFrameBack = try await renderer.render(document: doc, events: events, time: 1.98, snapshotRevision: 1)
        XCTAssertEqual(oneFrameBack.nextCueBoundary, 2)
        XCTAssertTrue(oneFrameBack.images.isEmpty)
        let picture = try await renderer.render(document: doc, events: events, time: 2.01,
                                                snapshotRevision: 1, needsBoundary: false)
        XCTAssertFalse(picture.images.isEmpty)
        let fallback = try await renderer.render(document: doc, events: events, time: 2.03, snapshotRevision: 1)
        XCTAssertEqual(fallback.nextCueBoundary, 3)
    }

    func testSlowSteadyStateASSFramesMatchTheMediaTimeAtCompletion() async throws {
        let signs = (0..<4).map { index in
            ASSSubtitleEvent(
                packet: "\(index),0,Default,,0,0,0,,{\\an7\\pos(100,50)\\p1}m 0 0 l 30 0 30 30 0 30",
                start: 1.031 + Double(index) * 0.713, end: 1.344 + Double(index) * 0.713
            )
        }
        for hz in [24_000.0 / 1_001, 60.0] {
            for cost in [0.050, 0.100] {
                let rasterizer = ASSSubtitleRasterizer(), doc = document()
                var lead = ASSSubtitleRenderLead(), pacer = ASSSubtitleFramePacer()
                var available = 0.0, boundary: Double?, visible = false
                var transitions: [Double] = []
                for tick in 0..<Int(4.5 * hz) {
                    let now = Double(tick) / hz
                    lead.tick(now, uptime: now)
                    guard now >= available, pacer.admit(now, frameRate: 24, cueBoundary: boundary) else { continue }
                    let frame = try await rasterizer.render(document: doc, events: signs,
                                                           time: lead.time(for: now), snapshotRevision: 1)
                    available = now + cost
                    lead.complete(elapsed: cost)
                    pacer.complete(renderSeconds: cost)
                    boundary = frame.nextCueBoundary
                    if frame.changed, visible != !frame.images.isEmpty {
                        visible.toggle()
                        transitions.append(available)
                    }
                    let completion = (available * 1_000).rounded() / 1_000
                    XCTAssertEqual(visible, signs.contains { $0.start <= completion && completion < $0.end },
                                   "\(hz) Hz, \(cost)s render delivered stale or premature artwork at \(completion)")
                }
                let authored = signs.flatMap { [$0.start, $0.end] }
                XCTAssertEqual(transitions.count, authored.count)
                for (delivery, expected) in zip(transitions, authored) {
                    XCTAssertGreaterThanOrEqual(delivery - expected, -0.0005)
                    XCTAssertLessThanOrEqual(delivery - expected, cost / 0.7 + 1 / hz + 0.0005,
                                             "Do not retain a stale sign past the next available render slot.")
                }
            }
        }
    }

    @MainActor
    func testLocalASSDriverBoundaryTiming() async throws {
        guard ProcessInfo.processInfo.environment["PLOZZ_ASS_TIMING_PROBE"] == "1" else {
            throw XCTSkip("Opt-in wall-clock renderer delivery measurement, not physical display timing.")
        }
        let filmRate = 24_000.0 / 1_001
        for (frameRate, displayRate) in [(filmRate, 60.0), (filmRate, filmRate), (24.0, 24.0), (60.0, 60.0)] {
            let renderer = ASSSubtitleRenderer()
            defer { renderer.clear() }
            let events = (0..<12).map { index in
                ASSSubtitleEvent(
                    packet: "\(index),0,Default,,0,0,0,,{\\an7\\pos(100,50)\\p1}m 0 0 l 30 0 30 30 0 30",
                    start: 1.03 + Double(index) * 0.37,
                    end: 1.16 + Double(index) * 0.37
                )
            }
            let warmup = ASSSubtitleEvent(
                packet: #"100,0,Default,,0,0,0,,{\an7\pos(100,50)\p1}m 0 0 l 30 0 30 30 0 30"#,
                start: -1, end: 0
            )
            renderer.update(document: document(), events: [warmup] + events)
            var ready = false
            renderer.onFrame = { ready = !$0.isEmpty }
            renderer.tick(-0.5)
            var deadline = ContinuousClock.now + .seconds(10)
            while !ready, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(ready, "Warm the rasterizer before measuring steady-state delivery.")
            renderer.tick(0)
            deadline = ContinuousClock.now + .seconds(10)
            while ready, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertFalse(ready)
            let started = ProcessInfo.processInfo.systemUptime
            var changes: [(visible: Bool, time: Double)] = []
            var visible = false
            renderer.onFrame = { cues in
                let next = !cues.isEmpty
                if next != visible {
                    changes.append((next, ProcessInfo.processInfo.systemUptime - started))
                    visible = next
                }
            }
            var nextTick = started
            while ProcessInfo.processInfo.systemUptime - started < 6 {
                let now = ProcessInfo.processInfo.systemUptime
                renderer.tick(now - started, frameRate: frameRate)
                nextTick += 1.0 / displayRate
                let delay = max(0.001, nextTick - ProcessInfo.processInfo.systemUptime)
                try await Task.sleep(for: .seconds(delay))
            }
            let boundaries = events.flatMap { [(true, $0.start), (false, $0.end)] }
            XCTAssertEqual(changes.count, boundaries.count)
            guard changes.count == boundaries.count else {
                print("ASS_TIMING_INCOMPLETE fps=\(frameRate) displayHz=\(displayRate) changes=\(changes)")
                continue
            }
            for (change, boundary) in zip(changes, boundaries) {
                XCTAssertEqual(change.visible, boundary.0)
                print("ASS_TIMING fps=\(frameRate) displayHz=\(displayRate) visible=\(change.visible) boundary=\(boundary.1) deliveryMs=\((change.time - boundary.1) * 1_000)")
            }
        }
    }

    func testUnchangedASSReadAheadDoesNotReprocessPacketsButStillAdmitsFutureAndSeekedCues() async throws {
        let renderer = ASSSubtitleRasterizer()
        let early = ASSSubtitleEvent(
            packet: #"0,0,Default,,0,0,0,,{\an7\pos(20,20)\p1}m 0 0 l 30 0 30 30 0 30"#,
            start: 1, end: 3
        )
        let future = ASSSubtitleEvent(
            packet: #"1,0,Default,,0,0,0,,{\an7\pos(100,20)\p1}m 0 0 l 30 0 30 30 0 30"#,
            start: 15, end: 17
        )
        let snapshot = [early, future]
        let first = try await renderer.render(document: document(), events: snapshot, time: 1.5, snapshotRevision: 1)
        XCTAssertEqual(first.addedEvents, 1)
        XCTAssertFalse(first.images.isEmpty)

        let repeated = try await renderer.render(document: document(), events: snapshot, time: 1.6,
                                                 snapshotRevision: 1)
        XCTAssertEqual(repeated.addedEvents, 0)
        XCTAssertFalse(repeated.changed)

        let extended = try await renderer.render(document: document(), events: snapshot, time: 13.5,
                                                 snapshotRevision: 1)
        XCTAssertEqual(extended.addedEvents, 1, "A stable snapshot still admits events entering read-ahead.")
        let late = try await renderer.render(document: document(), events: snapshot, time: 15.5,
                                             snapshotRevision: 1)
        XCTAssertEqual(late.addedEvents, 0)
        XCTAssertFalse(late.images.isEmpty)

        let back = try await renderer.render(document: document(), events: snapshot, time: 1.5,
                                             snapshotRevision: 1)
        XCTAssertEqual(back.addedEvents, 1, "A backward seek must rebuild the previously admitted cue.")
        XCTAssertFalse(back.images.isEmpty)

        let next = ASSSubtitleEvent(
            packet: #"2,0,Default,,0,0,0,,{\an7\pos(160,20)\p1}m 0 0 l 30 0 30 30 0 30"#,
            start: 1, end: 3
        )
        let appended = try await renderer.render(document: document(), events: snapshot + [next], time: 1.6,
                                                 snapshotRevision: 2)
        XCTAssertEqual(appended.addedEvents, 1, "Cumulative updates should process only their new suffix.")
        XCTAssertFalse(appended.images.isEmpty)
    }

    func testPruningExpiredDenseEventsPreservesActiveLayerOrder() async throws {
        let renderer = ASSSubtitleRasterizer()
        let red = ASSSubtitleEvent(
            packet: #"0,0,Default,,0,0,0,,{\an7\pos(100,50)\p1\c&H0000FF&}m 0 0 l 30 0 30 30 0 30"#,
            start: 0, end: 10
        )
        let green = ASSSubtitleEvent(
            packet: #"1,0,Default,,0,0,0,,{\an7\pos(100,50)\p1\c&H00FF00&}m 0 0 l 30 0 30 30 0 30"#,
            start: 0, end: 10
        )
        let expired = (0..<1_001).map { index in
            ASSSubtitleEvent(packet: "\(index + 2),0,Default,,0,0,0,,", start: 0, end: 1)
        }
        let initial = try await renderer.render(document: document(), events: [red, green] + expired, time: 0.5)
        XCTAssertEqual(initial.addedEvents, 1_003)
        XCTAssertGreaterThan(try pixel(XCTUnwrap(initial.images.first).cgImage, x: 10, y: 10)[1], 240)

        let added = ASSSubtitleEvent(
            packet: #"1003,0,Default,,0,0,0,,{\an7\pos(200,50)\p1}m 0 0 l 30 0 30 30 0 30"#,
            start: 4, end: 10
        )
        let pruned = try await renderer.render(document: document(), events: [red, green] + expired + [added],
                                               time: 4.5)
        XCTAssertEqual(pruned.addedEvents, 1)
        XCTAssertGreaterThan(try pixel(XCTUnwrap(pruned.images.first).cgImage, x: 10, y: 10)[1], 240)
    }

    func testTopAndBottomDrawingsBecomeIndependentImagesWithoutChangingSourcePixels() async throws {
        let renderer = ASSSubtitleRasterizer()
        let frame = try await renderer.render(document: document(), events: [
            .init(packet: #"0,0,Default,,0,0,0,,{\an7\pos(100,20)\p1\c&H0000FF&}m 0 0 l 100 0 100 30 0 30"#,
                  start: 0, end: 2),
            .init(packet: #"1,0,Default,,0,0,0,,{\an7\pos(100,300)\p1\c&H00FF00&}m 0 0 l 100 0 100 30 0 30"#,
                  start: 0, end: 2)
        ], time: 1)
        XCTAssertEqual(frame.images.count, 2)
        let top = try XCTUnwrap(frame.images.first)
        let bottom = try XCTUnwrap(frame.images.last)
        XCTAssertEqual(top.controlAvoidance, .fixed)
        guard case .lowerRegion = bottom.controlAvoidance else { return XCTFail("Expected movable lower artwork") }
        XCTAssertEqual(top.normalizedRect.minY, 20.0 / 360, accuracy: 0.01)
        XCTAssertEqual(bottom.normalizedRect.minY, 300.0 / 360, accuracy: 0.01)
        XCTAssertGreaterThan(try pixel(top.cgImage, x: 10, y: 10)[0], 240)
        XCTAssertGreaterThan(try pixel(bottom.cgImage, x: 10, y: 10)[1], 240)
        XCTAssertLessThan(top.cgImage.height + bottom.cgImage.height, 150,
                          "Do not allocate or move the empty space between the regions")
    }

    func testJoinedEnginePacketsRenderTheSameLayersAfterActorNormalization() async throws {
        let packets = [
            #"0,0,Default,,0,0,0,,{\an7\pos(100,50)\p1\c&H0000FF&}m 0 0 l 100 0 100 40 0 40"#,
            #"0,1,Default,,0,0,0,,{\an7\pos(125,60)\p1\c&H00FF00&}m 0 0 l 30 0 30 20 0 20"#
        ]
        let renderer = ASSSubtitleRasterizer()
        let joined = try await renderer.render(document: document(), events: [
            .init(packet: packets.joined(separator: "\n"), start: 1, end: 3)
        ], time: 1.5)
        let image = try XCTUnwrap(joined.images.first)
        XCTAssertGreaterThan(try pixel(image.cgImage, x: 10, y: 10)[0], 240)
        XCTAssertGreaterThan(try pixel(image.cgImage, x: 35, y: 20)[1], 240)
        let repeated = try await renderer.render(document: document(), events: [
            .init(packet: packets.joined(separator: "\n"), start: 1, end: 3)
        ], time: 1.6)
        XCTAssertFalse(repeated.changed, "Replayed snapshots must not append duplicate layers")
    }

    func testPartiallyOffscreenDrawingClipsWithoutChangingItsCanvasPosition() async throws {
        let renderer = ASSSubtitleRasterizer()
        let frame = try await renderer.render(document: document(), events: [.init(
            packet: #"0,0,Default,,0,0,0,,{\an7\pos(-10,-5)\p1\c&H0000FF&}m 0 0 l 30 0 30 20 0 20"#,
            start: 0, end: 2
        )], time: 1)
        let image = try XCTUnwrap(frame.images.first)
        XCTAssertEqual(image.normalizedRect.minX, 0, accuracy: 0.001)
        XCTAssertEqual(image.normalizedRect.minY, 0, accuracy: 0.001)
        let color = try pixel(image.cgImage, x: 2, y: 2)
        XCTAssertGreaterThan(color[0], 240)
        XCTAssertLessThan(color[1], 15)
    }

    func testFramePacerMatchesVideoCadenceAndGivesExpensiveFramesBreathingRoom() {
        var paced = ASSSubtitleFramePacer()
        let normal = (0..<60).filter { paced.admit(Double($0) / 60, frameRate: 24_000 / 1_001) }
        XCTAssertTrue((23...25).contains(normal.count), "A 24 fps video must not trigger 60 libass renders per second")
        XCTAssertEqual(normal.first, 0)
        XCTAssertGreaterThan(normal.last ?? 0, 55)

        paced = ASSSubtitleFramePacer()
        let loaded = (0..<60).filter { tick in
            guard paced.admit(Double(tick) / 60, frameRate: 24_000 / 1_001) else { return false }
            paced.complete(renderSeconds: 0.08)
            return true
        }
        XCTAssertTrue((7...10).contains(loaded.count), "An over-budget renderer must yield CPU to video and audio")
        XCTAssertGreaterThan(loaded.last ?? 0, 50)
        XCTAssertTrue(paced.admit(1.5, frameRate: 24_000 / 1_001), "Forward seeks have no frame backlog")
        XCTAssertTrue(paced.admit(0.5, frameRate: 24_000 / 1_001), "Backward seeks draw immediately")

        paced = ASSSubtitleFramePacer()
        XCTAssertTrue(paced.admit(0, frameRate: nil))
        XCTAssertFalse(paced.admit(1.0 / 120, frameRate: .nan))
        XCTAssertTrue(paced.admit(1.0 / 60, frameRate: nil), "Unknown-rate sources retain full cadence")
        paced = ASSSubtitleFramePacer()
        XCTAssertTrue(paced.admit(0, frameRate: 1))
        XCTAssertTrue(paced.admit(1.0 / 24, frameRate: 1),
                      "Very low video rates must not delay an independent subtitle cue by a second")
    }

    func testRenderLeadOffsetsOnlyRunningPlaybackByRecentRenderingDelay() {
        var lead = ASSSubtitleRenderLead()
        lead.tick(1, uptime: 10)
        lead.tick(1.02, uptime: 10.02)
        XCTAssertEqual(lead.time(for: 1.02), 1.02, accuracy: 0.001)
        lead.complete(elapsed: 0.12)
        XCTAssertEqual(lead.time(for: 1.02), 1.14, accuracy: 0.001)
        lead.complete(elapsed: 0.04)
        XCTAssertEqual(lead.time(for: 1.02), 1.10, accuracy: 0.001)
        lead.tick(1.02, uptime: 10.04)
        XCTAssertEqual(lead.time(for: 1.02), 1.02, accuracy: 0.001, "Paused video must not show future subtitles")
        lead.tick(0.5, uptime: 10.06)
        XCTAssertEqual(lead.time(for: 0.5), 0.5, accuracy: 0.001, "Seeking backward must not lead the cue")
        lead.tick(0.52, uptime: 10.08)
        lead.complete(elapsed: 2)
        XCTAssertLessThanOrEqual(lead.time(for: 0.52), 0.72, "Latency spikes must not leap ahead of dialogue")
    }

    func testExpiringASSGlyphReplacesOldArtworkDespiteAnExpensiveFrame() async throws {
        let renderer = ASSSubtitleRasterizer()
        let events = [
            ASSSubtitleEvent(packet: #"0,0,Default,,0,0,0,,{\an7\pos(20,20)\p1}m 0 0 l 30 0 30 30 0 30"#,
                             start: 152.3, end: 152.55),
            ASSSubtitleEvent(packet: #"1,0,Default,,0,0,0,,{\an7\pos(120,20)\p1}m 0 0 l 30 0 30 30 0 30"#,
                             start: 152.8, end: 153.2)
        ]
        var pacer = ASSSubtitleFramePacer()
        XCTAssertTrue(pacer.admit(152.3, frameRate: 24))
        let first = try await renderer.render(document: document(), events: events, time: 152.3,
                                              snapshotRevision: 1)
        XCTAssertEqual(first.nextCueBoundary, 152.55)
        XCTAssertEqual(try XCTUnwrap(first.images.first).normalizedRect.minX, 20.0 / 640, accuracy: 0.01)
        pacer.complete(renderSeconds: 0.03)

        XCTAssertTrue(pacer.admit(152.38, frameRate: 24, cueBoundary: first.nextCueBoundary))
        let expensive = try await renderer.render(document: document(), events: events, time: 152.38,
                                                  snapshotRevision: 1)
        pacer.complete(renderSeconds: 0.2)
        XCTAssertFalse(pacer.admit(152.5, frameRate: 24, cueBoundary: expensive.nextCueBoundary),
                       "Animation still yields to video and audio before the glyph ends")
        XCTAssertTrue(pacer.admit(152.56, frameRate: 24, cueBoundary: expensive.nextCueBoundary),
                      "A cue boundary must not inherit the 250ms animation backoff")
        let cleared = try await renderer.render(document: document(), events: events, time: 152.56,
                                                snapshotRevision: 1)
        XCTAssertTrue(cleared.changed)
        XCTAssertTrue(cleared.images.isEmpty, "The old glyph must disappear even before another line arrives")
        XCTAssertEqual(cleared.nextCueBoundary, 152.8)
        pacer.complete(renderSeconds: 0.2)
        XCTAssertTrue(pacer.admit(152.81, frameRate: 24, cueBoundary: cleared.nextCueBoundary))
        let replacement = try await renderer.render(document: document(), events: events, time: 152.81,
                                                    snapshotRevision: 1)
        XCTAssertEqual(replacement.images.count, 1, "The expired glyph must not remain behind the new line")
        XCTAssertEqual(try XCTUnwrap(replacement.images.first).normalizedRect.minX,
                       120.0 / 640, accuracy: 0.01)
    }

    @MainActor
    func testScheduledArtworkUsesAuthoredReplacementAndClearDeadlines() async throws {
        let renderer = ASSSubtitleRenderer()
        var frames: [(Double, Bool)] = []
        renderer.onFrame = { [weak renderer] cues in
            if let time = renderer?.sampledTime { frames.append((time, cues.isEmpty)) }
        }
        renderer.update(document: document(), events: [
            .init(packet: #"0,0,Default,,0,0,0,,{\an7\pos(10,20)\p1}m 0 0 l 30 0 30 30 0 30"#,
                  start: 0, end: 1.01),
            .init(packet: #"1,0,Default,,0,0,0,,{\an7\pos(90,20)\p1}m 0 0 l 30 0 30 30 0 30"#,
                  start: 1.01, end: 1.51)
        ])
        for (index, time) in [0.8, 1.035, 1.528].enumerated() {
            renderer.tick(time, frameRate: 24, timing: .scheduled)
            let deadline = ContinuousClock.now + .seconds(3)
            while frames.count <= index && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        XCTAssertEqual(frames.map(\.0), [0.8, 1.01, 1.51])
        XCTAssertEqual(frames.map(\.1), [false, false, true])
        renderer.clear()
        XCTAssertNil(renderer.sampledTime)
    }

    @MainActor
    func testScheduledEdgeWithinOneMillisecondOfLastSampleIsNotLostWhenPaused() async throws {
        let renderer = ASSSubtitleRenderer()
        var frames: [Double] = []
        renderer.onFrame = { [weak renderer] _ in
            if let time = renderer?.sampledTime { frames.append(time) }
        }
        renderer.update(document: document(), events: [
            .init(packet: "0,0,Default,,0,0,0,,Sign", start: 0, end: 1)
        ])
        renderer.tick(0.9999, timing: .scheduled)
        renderer.tick(1, timing: .scheduled)
        let deadline = ContinuousClock.now + .seconds(2)
        while frames.count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(frames, [0.9999, 1])
    }

    @MainActor
    func testScheduledBurstDrainsThroughClearWithoutFurtherTicks() async throws {
        let renderer = ASSSubtitleRenderer()
        var frames: [(Double, Bool)] = []
        renderer.onFrame = { [weak renderer] cues in
            if let t = renderer?.sampledTime { frames.append((t, cues.isEmpty)) }
        }
        let packet = #"0,0,Default,,0,0,0,,{\an7\pos(10,20)\p1}m 0 0 l 30 0 30 30 0 30"#
        renderer.update(document: document(), events: [
            .init(packet: packet, start: 0, end: 1.04),
            .init(packet: packet, start: 1.08, end: 1.12)
        ])
        renderer.tick(1, frameRate: 25, timing: .scheduled)
        renderer.tick(1.16, frameRate: 25, timing: .scheduled)
        let deadline = ContinuousClock.now + .seconds(3)
        while frames.count < 4 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(frames.map(\.0), [1, 1.04, 1.08, 1.12])
        XCTAssertEqual(frames.map(\.1), [false, true, false, true])
        renderer.clear()
    }

    @MainActor
    func testDriverCoalescesBusyTicksToTheLatestAnimationTime() async throws {
        let renderer = ASSSubtitleRenderer()
        var positions: [CGFloat] = []
        renderer.onFrame = { cues in
            if case .image(let image)? = cues.first?.body { positions.append(image.normalizedRect.minX) }
        }
        renderer.update(document: document(), events: [.init(
            packet: #"0,0,Default,,0,0,0,,{\an7\move(10,20,210,20)\p1}m 0 0 l 30 0 30 30 0 30"#,
            start: 0, end: 2
        )])
        renderer.tick(0.1)
        renderer.tick(0.3)
        renderer.tick(0.5)
        renderer.tick(1)
        let deadline = ContinuousClock.now + .seconds(3)
        while positions.count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(positions.count, 2, "One in-flight render plus one latest timestamp, not a frame queue")
        XCTAssertEqual(try XCTUnwrap(positions.last), 110.0 / 640, accuracy: 0.01)
        renderer.clear()
    }

    @MainActor
    func testDriverClearsOffAndRejectsAnInFlightPreviousTrackFrame() async throws {
        let renderer = ASSSubtitleRenderer()
        var delivered: [SubtitleCue] = []
        renderer.onFrame = { delivered = $0 }
        let events = [ASSSubtitleEvent(
            packet: #"0,0,Default,,0,0,0,,{\an7\pos(20,20)\p1}m 0 0 l 60 0 60 30 0 30"#,
            start: 0, end: 2
        )]
        renderer.update(document: document(), events: events)
        renderer.tick(1)
        renderer.tick(1.5)
        renderer.clear()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(delivered.isEmpty)
        renderer.update(document: document("new"), events: events)
        renderer.tick(1)
        let deadline = ContinuousClock.now + .seconds(3)
        while delivered.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(delivered.contains(where: \.isImage))
        renderer.clear()
        XCTAssertTrue(delivered.isEmpty)
        renderer.tick(1.5)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(delivered.isEmpty)
    }

    /// Opt-in local reproduction. The copyrighted source and embedded fonts stay
    func testLocalASSReproduction() async throws {
        guard let path = ProcessInfo.processInfo.environment["PLOZZ_ASS_REPRO_JSON"] else {
            throw XCTSkip("Set PLOZZ_ASS_REPRO_JSON for an explicitly supplied local subtitle reproduction.")
        }
        struct Input: Decodable {
            struct Event: Decodable { let packet: String; let start: Double; let end: Double }
            struct Font: Decodable { let name: String; let path: String }
            let header: String
            let events: [Event]
            let fonts: [Font]
            let times: [Double]
            let output: String
        }
        let input = try JSONDecoder().decode(Input.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let document = ASSSubtitleDocument(
            identity: "local-reproduction", header: input.header,
            fonts: try input.fonts.map { .init(name: $0.name, data: try Data(contentsOf: URL(fileURLWithPath: $0.path))) },
            size: .init(width: 1920, height: 1080)
        )
        let renderer = ASSSubtitleRasterizer()
        let events = input.events.map { ASSSubtitleEvent(packet: $0.packet, start: $0.start, end: $0.end) }
        for time in input.times {
            let start = ContinuousClock.now
            let frame = try await renderer.render(document: document, events: events, time: time)
            guard !frame.images.isEmpty else {
                print("ASS reproduction time=\(time) no visible image changed=\(frame.changed)")
                continue
            }
            for (index, image) in frame.images.enumerated() {
                let url = URL(fileURLWithPath: input.output).appendingPathComponent("ass-\(time)-region-\(index).png")
                let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
                CGImageDestinationAddImage(destination, image.cgImage, nil)
                XCTAssertTrue(CGImageDestinationFinalize(destination))
                print("ASS reproduction time=\(time) raster=\(image.cgImage.width)x\(image.cgImage.height) rect=\(image.normalizedRect) elapsed=\(start.duration(to: .now))")
            }
        }
    }

    private func pixel(_ source: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let crop = try XCTUnwrap(source.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes {
            let context = try XCTUnwrap(CGContext(data: $0.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return bytes
    }
}
