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
            XCTAssertEqual(envelope.count, Int(sample.duration * 50))
            XCTAssertNil(sample.solo(at: 3.99))
            XCTAssertEqual(sample.solo(at: 4), .frontLeft)
            XCTAssertEqual(sample.solo(at: 10), .surroundRight)
            XCTAssertEqual(sample.solo(at: sample.duration - 5), .subwoofer)
            XCTAssertNil(sample.solo(at: sample.duration - 4))
            for i in sample.layout.speakers.indices {
                let start = 200 + i * 100
                XCTAssertTrue(envelope[start..<(start + 100)].contains { $0 > 0 })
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

    func testRearPanCrossesBackAndBassHasNoRimLight() {
        func state(_ channel: SpeakerChannel) -> SpatialStageState {
            SpatialStageState(layout: .sevenOne, activeChannel: channel, audioLevel: 0.8, mode: .fullScreenTest)
        }
        let size = CGSize(width: 1920, height: 1080)
        var motion = SpatialStageMotion(state(.rearRight))
        motion.update(state(.rearRight), dt: 1, still: true)
        motion.update(state(.rearLeft), dt: 0.05, still: false)
        let pan = motion.uniforms(size: size, opaque: false)
        XCTAssertGreaterThan(pan.light.x, 2.9)
        XCTAssertGreaterThan(pan.light.z, 0)
        motion.update(state(.subwoofer), dt: 0.1, still: true)
        let bass = motion.uniforms(size: size, opaque: false)
        XCTAssertEqual(bass.light.y, 0)
        XCTAssertEqual(bass.effects.y, 1)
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
