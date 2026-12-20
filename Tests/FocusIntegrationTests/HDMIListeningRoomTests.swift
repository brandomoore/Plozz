import AVFoundation
import CoreModels
@testable import FeatureSettings
import XCTest

@MainActor
final class HDMIListeningRoomTests: XCTestCase {
    func testBundledSamplesMatchSpeakerCuesAndEnvelopes() throws {
        let samples = HDMIAudioFormat.allCases.map(HDMIAudioSample.encoded) + [.lpcm]
        for sample in samples {
            let audio = try XCTUnwrap(sample.url(in: .main), sample.name)
            let levels = try XCTUnwrap(Bundle.main.url(forResource: sample.assetName, withExtension: "rms", subdirectory: "HDMITests"))
            let envelope = try Data(contentsOf: levels)
            let frames = Int(sample.duration * 50)
            XCTAssertEqual(envelope.count, frames * 9)
            guard envelope.count == frames * 9 else { continue }
            XCTAssertNil(sample.solo(at: 3.99))
            XCTAssertEqual(sample.solo(at: 4), .frontLeft)
            XCTAssertEqual(sample.solo(at: 10), .surroundRight)
            XCTAssertEqual(sample.solo(at: sample.duration - 5), .subwoofer)
            XCTAssertNil(sample.solo(at: sample.duration - 4))
            for (i, channel) in sample.layout.speakers.enumerated() {
                let start = 200 + i * 100
                let cue = SpatialStageState(layout: sample.layout, activeChannel: channel, audioLevel: 1, mode: .fullScreenTest)
                let peaks = (1...8).map { column in
                    (start..<(start + 100)).map { envelope[$0 * 9 + column] }.max() ?? 0
                }
                let index = try XCTUnwrap(peaks.indices.max { peaks[$0] < peaks[$1] })
                XCTAssertGreaterThan(peaks[index], 80)
                XCTAssertEqual(cue.illumination[index], 1, "\(sample.name) \(channel)")
                for first in [0, frames - 200] {
                    XCTAssertTrue((first..<(first + 200)).contains { envelope[$0 * 9 + index + 1] > 0 },
                                  "\(sample.name) \(channel) missing in ensemble at frame \(first)")
                }
            }
            if sample == .lpcm {
                let reference = try AVAudioPlayer(contentsOf: audio)
                XCTAssertEqual(reference.numberOfChannels, 8)
                XCTAssertEqual(reference.duration, sample.duration, accuracy: 0.05)
                XCTAssertEqual(sample.solo(at: 12), .rearRight)
                XCTAssertEqual(sample.solo(at: 14), .rearLeft)
            } else {
                XCTAssertEqual(sample.solo(at: 12), .surroundLeft)
                XCTAssertFalse(sample.layout.speakers.contains(.rearRight))
            }
        }
    }

    func testEnsembleLightsAllPresentChannelsButIdleDoesNot() {
        for layout in [ChannelLayout.fiveOne, .sevenOne] {
            var state = SpatialStageState(layout: layout, activeChannel: nil, audioLevel: 0.7, mode: .fullScreenTest)
            XCTAssertEqual(state.illumination, .zero)
            state.ensemble = SIMD8<Float>(0.2, 0.6, 0.8, 0.5, 0.4, 0.3, 0.2, 0.7)
            let lights = state.illumination
            XCTAssertLessThan(lights[0], lights[2])
            for i in 0..<8 {
                XCTAssertEqual(lights[i] > 0, layout == .sevenOne || (i != 5 && i != 6))
            }
        }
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
