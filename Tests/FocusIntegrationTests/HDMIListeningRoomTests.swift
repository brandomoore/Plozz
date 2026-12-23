import AVFoundation
import CoreModels
@testable import FeatureSettings
import Metal
import XCTest

@MainActor
final class HDMIListeningRoomTests: XCTestCase {
    func testDomeCompositesOverTheThemeAndSeparatesHeightFromSurround() async throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let pipeline = try await SpatialStageView.Renderer.makePipeline(device: device)
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let width = 788, height = 584
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
        )
        descriptor.usage = .renderTarget
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].storeAction = .store

        func render(_ motion: SpatialStageMotion, light: Bool) async throws -> [UInt32] {
            var uniforms = motion.uniforms(size: CGSize(width: width, height: height), opaque: false, isLight: light)
            let command = try XCTUnwrap(queue.makeCommandBuffer())
            let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: pass))
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SpatialStageMotion.Uniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            let completed = expectation(description: "Rendered speaker dome")
            command.addCompletedHandler { _ in completed.fulfill() }
            command.commit()
            await fulfillment(of: [completed], timeout: 5)
            XCTAssertEqual(command.status, .completed)
            var pixels = [UInt32](repeating: 0, count: width * height)
            texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            return pixels
        }

        for channel in [SpeakerChannel.surroundRight, .heightRearRight] {
            var darkGlass: UInt32?
            for light in [false, true] {
                let state = SpatialStageState(layout: .fiveOneFour, activeChannel: channel, audioLevel: 1, mode: .fullScreenTest)
                var motion = SpatialStageMotion(state)
                motion.update(state, dt: 0, still: true)
                let pixels = try await render(motion, light: light)
                XCTAssertEqual(pixels[30 * width + 30], 0, "No rectangular background behind the dome")
                let glass = pixels[height / 2 * width + width / 2]
                if light {
                    XCTAssertGreaterThan(glass & 255, try XCTUnwrap(darkGlass) & 255)
                } else {
                    darkGlass = glass
                }
                let bright = pixels.indices.filter { pixels[$0] >> 24 > 240 && pixels[$0] & 255 > 190 }
                let right = bright.filter { $0 % width > width / 2 + 50 }
                XCTAssertGreaterThan(right.count, 50)
                let spill = right.filter { ($0 / width < height / 2) != (channel == .heightRearRight) }
                XCTAssertTrue(spill.isEmpty, "\(channel), light theme: \(light), \(spill.count) bright pixels on the other level: \(spill.prefix(3))")
            }
        }

        // Hold level constant and measure red minus blue inside the center
        // speaker's glass edge, not its white highlight or the surrounding halo.
        let ensemble = SpatialStageState(layout: .fiveOneFour, activeChannel: nil, audioLevel: 1,
                                         mode: .fullScreenTest, channelLevels: .init(repeating: 1))
        var motion = SpatialStageMotion(ensemble)
        motion.update(ensemble, dt: 0, still: true)
        var tints: [Int] = []
        for _ in 0..<8 {
            let pixels = try await render(motion, light: false)
            let pixel = pixels[292 * width + width / 2 + 8]
            tints.append(Int((pixel >> 16) & 255) - Int(pixel & 255))
            for _ in 0..<60 { motion.update(ensemble, dt: 1 / 60, still: false) }
        }
        XCTAssertGreaterThan(try XCTUnwrap(tints.max()) - XCTUnwrap(tints.min()), 40, "\(tints)")
    }

    func testOrbAccentsFollowIndividualChannelsEvenAtFullBrightness() {
        let size = CGSize(width: 788, height: 584)
        var state = SpatialStageState(layout: .fiveOneFour, activeChannel: nil, audioLevel: 1,
                                      mode: .fullScreenTest, channelLevels: .init(repeating: 0.4))
        var motion = SpatialStageMotion(state)
        for _ in 0..<60 { motion.update(state, dt: 1 / 60, still: false) }
        state.channelLevels?[8] = 1
        for _ in 0..<5 { motion.update(state, dt: 1 / 60, still: false) }
        let accent = motion.uniforms(size: size, opaque: false)
        XCTAssertEqual(accent.heights.x, accent.heights.y)
        XCTAssertGreaterThan(accent.pulseHeights.x, accent.pulseHeights.y + 0.3)
        XCTAssertEqual(accent.pulseA.x, accent.pulseHeights.y)
        for _ in 0..<60 { motion.update(state, dt: 1 / 60, still: false) }
        XCTAssertLessThan(motion.uniforms(size: size, opaque: false).pulseHeights.x, accent.pulseHeights.x)
        motion.update(state, dt: 1 / 60, still: true)
        XCTAssertEqual(motion.uniforms(size: size, opaque: false).pulseHeights, .zero)
    }

    func testSoloOrbFollowsItsOwnNotesWithoutLightingOtherChannels() {
        let size = CGSize(width: 788, height: 584)
        var state = SpatialStageState(layout: .fiveOneFour, activeChannel: .center, audioLevel: 0.7,
                                      mode: .fullScreenTest, channelLevels: .init(repeating: 0.2))
        var motion = SpatialStageMotion(state)
        for _ in 0..<30 { motion.update(state, dt: 1 / 60, still: false) }
        let quiet = motion.uniforms(size: size, opaque: false)
        state.channelLevels?[1] = 0.8
        motion.update(state, dt: 0.05, still: false)
        let note = motion.uniforms(size: size, opaque: false)
        XCTAssertGreaterThan(note.pulseA.y, quiet.pulseA.y)
        XCTAssertEqual(note.pulseA.x, 0)
        XCTAssertEqual(note.pulseHeights, .zero)
        XCTAssertEqual(note.heights, .zero)
        XCTAssertEqual(note.front.w, 0)
    }

    func testNoteTravelsBothWaysOnItsOwnRingWithoutLightingOtherSpeakers() {
        let size = CGSize(width: 788, height: 584)
        var state = SpatialStageState(layout: .fiveOneFour, activeChannel: .center, audioLevel: 1,
                                      mode: .fullScreenTest, channelLevels: .zero)
        var motion = SpatialStageMotion(state)
        state.channelLevels?[1] = 1
        motion.update(state, dt: 1 / 60, still: false)
        let onset = motion.uniforms(size: size, opaque: false)
        XCTAssertGreaterThan(onset.lowerRibbon[0], 0)
        XCTAssertEqual(onset.lowerRibbon[6], 0)
        state.channelLevels = .zero
        for _ in 0..<12 { motion.update(state, dt: 1 / 60, still: false) }
        let trail = motion.uniforms(size: size, opaque: false)
        XCTAssertGreaterThan(trail.lowerRibbon[6], 0)
        XCTAssertEqual(trail.lowerRibbon[58], trail.lowerRibbon[6], accuracy: 0.001)
        XCTAssertEqual(trail.upperRibbon, .zero)
        XCTAssertEqual(trail.channelA.x, 0)
        XCTAssertEqual(trail.channelA.z, 0)
        motion.update(state, dt: 0, still: true)
        XCTAssertEqual(motion.uniforms(size: size, opaque: false).lowerRibbon, .zero)
    }

    func testBundledSamplesMatchSpeakerCuesAndEnvelopes() throws {
        let samples = HDMIAudioFormat.allCases.map(HDMIAudioSample.encoded) + [.lpcm, .height, .dtsHDHighBitRate]
        for sample in samples {
            let audio = try XCTUnwrap(sample.url(in: .main), sample.name)
            let levels = try XCTUnwrap(Bundle.main.url(forResource: sample.assetName, withExtension: "rms", subdirectory: "HDMITests"))
            let envelope = try Data(contentsOf: levels)
            let frames = Int(sample.duration * 50)
            let stride = sample == .height ? 13 : 9
            XCTAssertEqual(envelope.count, frames * stride)
            guard envelope.count == frames * stride else { continue }
            XCTAssertNil(sample.solo(at: 3.99))
            XCTAssertEqual(sample.solo(at: 4), .frontLeft)
            XCTAssertEqual(sample.solo(at: 10), .surroundRight)
            XCTAssertEqual(sample.solo(at: sample.duration - 5), .subwoofer)
            XCTAssertNil(sample.solo(at: sample.duration - 4))
            for (i, channel) in sample.layout.speakers.enumerated() {
                let start = 200 + i * 100
                let cue = SpatialStageState(layout: sample.layout, activeChannel: channel, audioLevel: 1, mode: .fullScreenTest)
                let peaks = (1..<stride).map { column in
                    (start..<(start + 100)).map { envelope[$0 * stride + column] }.max() ?? 0
                }
                let index = try XCTUnwrap(peaks.indices.max { peaks[$0] < peaks[$1] })
                XCTAssertGreaterThan(peaks[index], 80)
                XCTAssertEqual(cue.illumination[index], 1, "\(sample.name) \(channel)")
                for first in [0, frames - 200] {
                    XCTAssertTrue((first..<(first + 200)).contains { envelope[$0 * stride + index + 1] > 0 },
                                  "\(sample.name) \(channel) missing in ensemble at frame \(first)")
                }
            }
            if sample == .lpcm {
                let reference = try AVAudioPlayer(contentsOf: audio)
                XCTAssertEqual(reference.numberOfChannels, 8)
                XCTAssertEqual(reference.duration, sample.duration, accuracy: 0.05)
            }
            if sample == .lpcm || sample == .dtsHDHighBitRate {
                XCTAssertEqual(sample.layout, .sevenOne)
                XCTAssertEqual(sample.solo(at: 12), .rearRight)
                XCTAssertEqual(sample.solo(at: 14), .rearLeft)
            } else {
                XCTAssertEqual(sample.solo(at: 12), .surroundLeft)
                XCTAssertFalse(sample.layout.speakers.contains(.rearRight))
            }
        }
    }

    func testEnsembleLightsAllPresentChannelsButIdleDoesNot() {
        for layout in [ChannelLayout.fiveOne, .sevenOne, .fiveOneFour] {
            var state = SpatialStageState(layout: layout, activeChannel: nil, audioLevel: 0.7, mode: .fullScreenTest)
            XCTAssertEqual(state.illumination, .zero)
            state.channelLevels = SIMD16<Float>(repeating: 0.2)
            state.channelLevels?[2] = 0.8
            let lights = state.illumination
            XCTAssertLessThan(lights[0], lights[2])
            for i in 0..<8 {
                XCTAssertEqual(lights[i] > 0, layout == .sevenOne || (i != 5 && i != 6))
            }
            for i in 8...11 { XCTAssertEqual(lights[i] > 0, layout == .fiveOneFour) }
        }
    }

    func testSilentChannelsStayDarkAndColorDriftStopsWithTheMusic() {
        func state(_ level: Float) -> SpatialStageState {
            SpatialStageState(layout: .fiveOneFour, activeChannel: .frontLeft,
                              audioLevel: level, mode: .fullScreenTest)
        }
        var group = SpatialStageState(layout: .fiveOneFour, activeChannel: nil, audioLevel: 0.7,
                                      mode: .fullScreenTest, channelLevels: .zero)
        group.channelLevels?[8] = 0.6
        XCTAssertGreaterThan(group.illumination[8], 0)
        XCTAssertEqual(group.illumination[9], 0)
        XCTAssertEqual(state(0).illumination, .zero)

        let size = CGSize(width: 788, height: 584)
        var motion = SpatialStageMotion(state(0))
        motion.update(state(0), dt: 0.1, still: false)
        XCTAssertEqual(motion.uniforms(size: size, opaque: false).viewport.z, 0)
        motion.update(state(0.8), dt: 0.1, still: false)
        let playing = motion.uniforms(size: size, opaque: false)
        XCTAssertGreaterThan(playing.viewport.z, 0)
        motion.update(state(0.8), dt: 0.1, still: true)
        XCTAssertEqual(motion.uniforms(size: size, opaque: false).viewport.z, playing.viewport.z)
        for _ in 0..<20 { motion.update(state(0), dt: 0.1, still: false) }
        let quiet = motion.uniforms(size: size, opaque: false)
        XCTAssertEqual(quiet.light.w, 0)
        motion.update(state(0), dt: 0.1, still: false)
        XCTAssertEqual(motion.uniforms(size: size, opaque: false).viewport.z, quiet.viewport.z)
    }

    func testHeightCuesSendDTSHDAndLightOnlyTheirOwnLens() {
        let sample = HDMIAudioSample.height
        XCTAssertEqual(sample.passthroughFormat, .dtsHD)
        XCTAssertNil(HDMIAudioSample.lpcm.passthroughFormat)
        let order: [SpeakerChannel] = [.heightFrontLeft, .heightFrontRight, .heightRearRight, .heightRearLeft]
        for (i, channel) in order.enumerated() {
            XCTAssertEqual(sample.solo(at: 14 + Double(i * 2)), channel)
            let state = SpatialStageState(layout: sample.layout, activeChannel: channel, audioLevel: 1, mode: .fullScreenTest)
            var motion = SpatialStageMotion(state)
            motion.update(state, dt: 0, still: true)
            let output = motion.uniforms(size: CGSize(width: 1920, height: 1080), opaque: false)
            XCTAssertEqual(output.channelA, .zero)
            XCTAssertEqual(output.channelB, .zero)
            XCTAssertGreaterThan(output.overhead.y, 0)
            var expected = SIMD4<Float>.zero
            expected[[0, 1, 3, 2][i]] = 1
            XCTAssertEqual(output.heights, expected)
        }
        XCTAssertEqual(sample.solo(at: 22), .subwoofer)
    }

    func testOnlyReflectionsTravelBetweenRearSocketsAndBassHasNoRimLight() {
        func state(_ channel: SpeakerChannel) -> SpatialStageState {
            SpatialStageState(layout: .sevenOne, activeChannel: channel, audioLevel: 0.8, mode: .fullScreenTest)
        }
        let size = CGSize(width: 1920, height: 1080)
        var motion = SpatialStageMotion(state(.rearRight))
        motion.update(state(.rearRight), dt: 1, still: true)
        motion.update(state(.rearLeft), dt: 0.23, still: false)
        let pan = motion.uniforms(size: size, opaque: false)
        XCTAssertGreaterThan(pan.light.x, 2.9)
        XCTAssertGreaterThan(pan.light.z, 0)
        XCTAssertGreaterThan(pan.channelB.y, pan.channelB.z)
        XCTAssertEqual(pan.channelA, .zero)
        motion.update(state(.subwoofer), dt: 0.1, still: true)
        let bass = motion.uniforms(size: size, opaque: false)
        XCTAssertEqual(bass.light.y, 0)
        XCTAssertEqual(bass.effects.y, 1)
        XCTAssertEqual(bass.channelB, SIMD4<Float>(0, 0, 0, 1))
        XCTAssertNil(state(.subwoofer).angle(for: .subwoofer))
    }

    func testSilentFallbackAndEarlyCompletionNeverOfferEnablement() async throws {
        for outcome in [Outcome.unavailable, .short, .finished] {
            let test = HDMIListeningTest(.encoded(.eac3))
            let player = StubPlayer(outcome)
            test.start { player }
            await fulfillment(of: [player.stopped], timeout: 3)
            switch outcome {
            case .unavailable: XCTAssertEqual(test.phase, .failed(.unavailable))
            case .short: XCTAssertEqual(test.phase, .failed(.interrupted))
            case .finished: XCTAssertEqual(test.phase, .review)
            }
        }
    }

    private enum Outcome { case unavailable, short, finished }

    private final class StubPlayer: HDMIAudioTestPlaying {
        let stopped = XCTestExpectation(description: "Player stopped")
        let outcome: Outcome

        init(_ outcome: Outcome) { self.outcome = outcome }

        func play(_ sample: HDMIAudioSample, progress: @escaping @MainActor (TimeInterval) -> Void) async throws {
            if outcome == .unavailable { throw HDMIAudioTestError.unavailable }
            progress(outcome == .short ? 1 : sample.duration)
        }

        func stop() { stopped.fulfill() }
    }
}
