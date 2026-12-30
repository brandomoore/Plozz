import CoreUI
import CoreModels
import Foundation

enum ControlsAutoHidePolicy {
    struct BackGuard {
        private var deadline: ContinuousClock.Instant?

        mutating func arm(at now: ContinuousClock.Instant) {
            deadline = now.advanced(by: .milliseconds(500))
        }

        mutating func reset() {
            deadline = nil
        }

        mutating func consumeBack(at now: ContinuousClock.Instant) -> Bool {
            defer { reset() }
            return deadline.map { now < $0 } ?? false
        }
    }

    static let postLoadGrace: TimeInterval = 1.0
    static let minSinceInput: TimeInterval = PlaybackControlsInactivity.defaultGrace
    static let minSinceInputWithInfoCard: TimeInterval = 9.0
    static let minSinceInputWithEpisodes: TimeInterval = 15.0

    static func hideDate(
        loadDoneAt: Date?, inputAt: Date, delay: TimeInterval = minSinceInput,
        infoCardOpen: Bool = false, episodeBrowserOpen: Bool = false
    ) -> Date {
        let floor = episodeBrowserOpen ? minSinceInputWithEpisodes
            : (infoCardOpen ? max(minSinceInputWithInfoCard, delay) : delay)
        let deadline = inputAt.addingTimeInterval(floor)
        guard let loadDoneAt, floor > 0 else { return deadline }
        return max(loadDoneAt.addingTimeInterval(min(postLoadGrace, floor)), deadline)
    }

    enum Focus: Equatable { case surface, controlBar, skipButton, upNext }

    enum Outcome: Equatable {
        case stayVisible
        case hide
        case returnFocusThenHide
        case keepForAffordance
    }

    static func outcome(focus: Focus,
                        isScrubbing: Bool,
                        isPaused: Bool,
                        isPanelOpen: Bool,
                        mode: PlaybackControlsAutoHide = PlaybackSettings.default.controlsAutoHide) -> Outcome {
        if isScrubbing || isPanelOpen || !mode.allowsHiding(paused: isPaused) { return .stayVisible }
        switch focus {
        case .surface: return .hide
        case .controlBar: return .returnFocusThenHide
        case .skipButton, .upNext: return .keepForAffordance
        }
    }

    static func playPauseRevealsTransport(focus: Focus) -> Bool {
        switch focus {
        case .surface, .controlBar: return true
        case .skipButton, .upNext: return false
        }
    }
}
