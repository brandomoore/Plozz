#if canImport(AVFoundation)
import CoreModels
import XCTest

@testable import FeaturePlayback

final class EngineFailurePolicyTests: XCTestCase {

    private func decide(
        tokenMatches: Bool = true,
        hasRequest: Bool = true,
        isNetworkFile: Bool = false,
        isTranscoding: Bool = false,
        hasExternalAudio: Bool = false,
        currentEngineKind: PlaybackEngineKind = .native,
        alternateEngineKind: PlaybackEngineKind? = .plozzigen,
        resume: TimeInterval = 0,
        state: inout EngineFallbackState
    ) -> EngineFailureAction {
        EngineFailurePolicy.decide(
            tokenMatches: tokenMatches,
            hasRequest: hasRequest,
            isNetworkFile: isNetworkFile,
            isTranscoding: isTranscoding,
            hasExternalAudio: hasExternalAudio,
            currentEngineKind: currentEngineKind,
            alternateEngineKind: alternateEngineKind,
            resume: resume,
            state: &state
        )
    }

    // MARK: Guard-rail short-circuits (evaluated before any fallback fires)

    func testStaleCallbackIsIgnoredWithoutTouchingGuards() {
        var state = EngineFallbackState()
        let action = decide(tokenMatches: false, state: &state)
        XCTAssertEqual(action, .ignoreStale)
        XCTAssertEqual(state, EngineFallbackState())
    }

    func testNoRequestFailsFast() {
        var state = EngineFallbackState()
        let action = decide(hasRequest: false, state: &state)
        XCTAssertEqual(action, .failNoRequest)
        XCTAssertEqual(state, EngineFallbackState())
    }

    func testKnownNonCodecFailureDoesNotSwapEnginesOrConvert() {
        for kind in [PlaybackEngineKind.native, .plozzigen] {
            var state = EngineFallbackState()
            let action = EngineFailurePolicy.decide(
                tokenMatches: true, hasRequest: true, isNetworkFile: false,
                isTranscoding: false, hasExternalAudio: false, currentEngineKind: kind,
                alternateEngineKind: kind == .native ? .plozzigen : .native, resume: 125,
                allowsCompatibilityFallback: false, state: &state
            )
            XCTAssertEqual(action, .exhausted)
            XCTAssertEqual(state, EngineFallbackState())
        }
    }

    // MARK: Network-file fresh-retry (Plozzigen only, once)

    func testMediaServicesResetRebuildsTheSameEngineOnceWithoutUsingCompatibilityFallbacks() {
        for kind in [PlaybackEngineKind.native, .plozzigen] {
            for transcoding in [false, true] {
                var state = EngineFallbackState()
                func reset(tokenMatches: Bool = true, hasRequest: Bool = true) -> EngineFailureAction {
                    EngineFailurePolicy.decide(
                        tokenMatches: tokenMatches, hasRequest: hasRequest,
                        isNetworkFile: kind == .plozzigen, isTranscoding: transcoding,
                        hasExternalAudio: true, currentEngineKind: kind,
                        alternateEngineKind: kind == .native ? .plozzigen : .native,
                        resume: 0.5, allowsCompatibilityFallback: false,
                        mediaServicesReset: true, state: &state
                    )
                }
                XCTAssertEqual(reset(tokenMatches: false), .ignoreStale)
                XCTAssertEqual(reset(hasRequest: false), .failNoRequest)
                XCTAssertEqual(state, .init())
                XCTAssertEqual(reset(), .retryMediaServices(kind: kind, resume: 0.5))
                XCTAssertEqual(reset(), .exhausted)
                XCTAssertEqual(state, .init(hasRetriedMediaServices: true))
            }
        }
    }

    func testAResetDoesNotConsumeLaterGenuineCompatibilityRecovery() {
        var state = EngineFallbackState(hasRetriedMediaServices: true)
        XCTAssertEqual(decide(resume: 42, state: &state), .swapAlternate(kind: .plozzigen, resume: 42))
    }

    func testNetworkFileOnPlozzigenRetriesFreshOnce() {
        var state = EngineFallbackState()
        let first = decide(
            isNetworkFile: true, currentEngineKind: .plozzigen,
            alternateEngineKind: .native, resume: 42, state: &state
        )
        XCTAssertEqual(first, .retryFreshNetworkFile(resume: 42))
        XCTAssertTrue(state.hasRetriedNetworkFileEngine)

        let second = decide(
            isNetworkFile: true, currentEngineKind: .plozzigen,
            alternateEngineKind: .native, resume: 42, state: &state
        )
        XCTAssertEqual(second, .exhausted)
    }

    func testNetworkFileNeverSwapsToNativeEngine() {
        var state = EngineFallbackState()
        state.hasRetriedNetworkFileEngine = true
        let action = decide(
            isNetworkFile: true, currentEngineKind: .plozzigen,
            alternateEngineKind: .native, resume: 10, state: &state
        )
        XCTAssertEqual(action, .exhausted)
        XCTAssertFalse(state.hasTriedAlternateEngine)
    }

    // MARK: Alternate-engine swap (once, native → Plozzigen)

    func testDirectPlayFailureSwapsToAlternateOnce() {
        var state = EngineFallbackState()
        let first = decide(currentEngineKind: .native, alternateEngineKind: .plozzigen, resume: 30, state: &state)
        XCTAssertEqual(first, .swapAlternate(kind: .plozzigen, resume: 30))
        XCTAssertTrue(state.hasTriedAlternateEngine)

        let second = decide(currentEngineKind: .plozzigen, alternateEngineKind: .native, resume: 30, state: &state)
        XCTAssertEqual(second, .forceServerTranscode(resume: 30))
    }

    func testAdaptiveSourceSkipsNativeSwap() {
        var state = EngineFallbackState()
        let action = decide(hasExternalAudio: true, currentEngineKind: .plozzigen,
                            alternateEngineKind: .native, resume: 5, state: &state)
        XCTAssertEqual(action, .forceServerTranscode(resume: 5))
        XCTAssertFalse(state.hasTriedAlternateEngine)
    }

    func testNoAlternateEngineFallsThroughToTranscode() {
        var state = EngineFallbackState()
        let action = decide(currentEngineKind: .native, alternateEngineKind: nil, resume: 7, state: &state)
        XCTAssertEqual(action, .forceServerTranscode(resume: 7))
        XCTAssertFalse(state.hasTriedAlternateEngine)
    }

    // MARK: Server-transcode fallback (once; resume>1 → resume, else nil)

    func testTranscodeResumeCarriesPositionOnlyWhenPastOneSecond() {
        var past = EngineFallbackState()
        past.hasTriedAlternateEngine = true
        let withResume = decide(alternateEngineKind: nil, resume: 12, state: &past)
        XCTAssertEqual(withResume, .forceServerTranscode(resume: 12))

        var atStart = EngineFallbackState()
        atStart.hasTriedAlternateEngine = true
        let noResume = decide(alternateEngineKind: nil, resume: 0.5, state: &atStart)
        XCTAssertEqual(noResume, .forceServerTranscode(resume: nil))
    }

    func testTranscodeFiresAtMostOnce() {
        var state = EngineFallbackState()
        state.hasTriedAlternateEngine = true
        let first = decide(alternateEngineKind: nil, resume: 20, state: &state)
        XCTAssertEqual(first, .forceServerTranscode(resume: 20))
        XCTAssertTrue(state.hasAttemptedTranscodeFallback)

        let second = decide(alternateEngineKind: nil, resume: 20, state: &state)
        XCTAssertEqual(second, .exhausted)
    }

    func testAlreadyTranscodingIsImmediatelyExhausted() {
        var state = EngineFallbackState()
        let action = decide(isTranscoding: true, alternateEngineKind: nil, resume: 5, state: &state)
        XCTAssertEqual(action, .exhausted)
        XCTAssertFalse(state.hasAttemptedTranscodeFallback)
    }

    // MARK: Full chain walked in sequence (native direct → swap → transcode → exhausted)

    func testFullFallbackChainWalksEachStepExactlyOnce() {
        var state = EngineFallbackState()

        let step1 = decide(currentEngineKind: .native, alternateEngineKind: .plozzigen, resume: 60, state: &state)
        XCTAssertEqual(step1, .swapAlternate(kind: .plozzigen, resume: 60))

        let step2 = decide(currentEngineKind: .plozzigen, alternateEngineKind: .native, resume: 60, state: &state)
        XCTAssertEqual(step2, .forceServerTranscode(resume: 60))

        let step3 = decide(isTranscoding: true, currentEngineKind: .native, alternateEngineKind: .plozzigen, resume: 60, state: &state)
        XCTAssertEqual(step3, .exhausted)

        XCTAssertEqual(
            state,
            EngineFallbackState(
                hasTriedAlternateEngine: true,
                hasRetriedNetworkFileEngine: false,
                hasAttemptedTranscodeFallback: true
            )
        )
    }

    func testNativeResourceUnavailableStillWalksTheBoundedFallbackChain() {
        let failure = NativePlaybackFailure.classify(URLError(.resourceUnavailable) as NSError)
        var state = EngineFallbackState()
        let native = EngineFailurePolicy.decide(
            tokenMatches: true, hasRequest: true, isNetworkFile: false,
            isTranscoding: false, hasExternalAudio: false, currentEngineKind: .native,
            alternateEngineKind: .plozzigen, resume: 60,
            allowsCompatibilityFallback: failure.allowsCodecFallback, state: &state
        )
        XCTAssertEqual(native, .swapAlternate(kind: .plozzigen, resume: 60))
        let alternate = EngineFailurePolicy.decide(
            tokenMatches: true, hasRequest: true, isNetworkFile: false,
            isTranscoding: false, hasExternalAudio: false, currentEngineKind: .plozzigen,
            alternateEngineKind: .native, resume: 60,
            allowsCompatibilityFallback: failure.allowsCodecFallback, state: &state
        )
        XCTAssertEqual(alternate, .forceServerTranscode(resume: 60))
        let converted = EngineFailurePolicy.decide(
            tokenMatches: true, hasRequest: true, isNetworkFile: false,
            isTranscoding: true, hasExternalAudio: false, currentEngineKind: .native,
            alternateEngineKind: .plozzigen, resume: 60,
            allowsCompatibilityFallback: failure.allowsCodecFallback, state: &state
        )
        XCTAssertEqual(converted, .exhausted)
        XCTAssertEqual(state, .init(
            hasTriedAlternateEngine: true, hasRetriedNetworkFileEngine: false,
            hasAttemptedTranscodeFallback: true
        ))
    }
}
#endif
