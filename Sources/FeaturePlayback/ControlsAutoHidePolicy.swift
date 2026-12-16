import CoreUI
import CoreModels
import Foundation

/// Pure auto-hide decisions for the player transport (the control bar), extracted
/// from `PlayerInputViewController.scheduleAutoHide`. Only the async orchestration
/// (polling the engine for confirmed forward motion, the sleeps, the actual
/// `controlsVisible` mutation) stays in the controller; the decisions live
/// here so the semantics — which took many on-device iterations to settle — are
/// pinned by direct unit tests instead of only being reachable through a live
/// engine and view hierarchy.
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

    /// Grace after the load finishes (playhead confirmed advancing) before the
    /// transport may hide.
    static let postLoadGrace: TimeInterval = 1.0
    /// Floor for ordinary input, such as a reveal, skip, or control-bar focus move.
    static let minSinceInput: TimeInterval = PlaybackControlsInactivity.defaultGrace
    static let minAfterResume: TimeInterval = 2
    /// The same floor while the Info card is open. Longer because the card is
    /// something to READ — a synopsis, episode number, runtime and badges — rather
    /// than a row of buttons to act on, so the 4s that suits the transport cuts a
    /// viewer off mid-sentence.
    static let minSinceInputWithInfoCard: TimeInterval = 9.0
    static let minSinceInputWithEpisodes: TimeInterval = 15.0

    /// Resuming uses a shorter floor than navigating controls. Open cards keep
    /// their reading time, and buffering never consumes the post-load grace.
    static func hideDate(
        loadDoneAt: Date, inputAt: Date, afterResume: Bool = false,
        infoCardOpen: Bool = false, episodeBrowserOpen: Bool = false
    ) -> Date {
        let transportFloor = afterResume ? minAfterResume : minSinceInput
        let floor = episodeBrowserOpen ? minSinceInputWithEpisodes
            : (infoCardOpen ? minSinceInputWithInfoCard : transportFloor)
        return max(loadDoneAt.addingTimeInterval(postLoadGrace),
                   inputAt.addingTimeInterval(floor))
    }

    /// Where tvOS focus currently lives — mirrors the controller's private
    /// `FocusContext` so this stays a pure, dependency-free decision.
    enum Focus: Equatable { case surface, controlBar, skipButton, upNext }

    /// What the countdown should do when it finally fires.
    enum Outcome: Equatable {
        /// Mid-interaction — leave the transport up. Each of these states re-arms
        /// auto-hide when it ends (a scrub commit, a resume, or a menu-close
        /// activity bump), so the caller can safely end the task rather than loop.
        case stayVisible
        /// Hide in place (focus already on the scrub surface).
        case hide
        /// Idle in the control bar with no menu open — hand focus back to the
        /// scrub surface first so we never leave a focused-but-invisible bar,
        /// then hide.
        case returnFocusThenHide
        /// A focused Skip / Up Next affordance owns the screen; don't hide the
        /// transport out from under it.
        case keepForAffordance
    }

    /// Resolve the fire-time outcome. The interaction flags pin the transport
    /// while the viewer is mid-gesture, paused (the controls *are* the pause UI),
    /// or has an options menu open — regardless of where focus sits.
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

    /// Whether a Play/Pause reveals the transport and restarts the countdown from
    /// that input. It does from the scrub surface and the control bar, whether the
    /// remote's button arrived as a press or as a Now Playing command. A focused
    /// Skip button or Up Next card keeps the screen instead: Play/Pause toggles in
    /// place there and its countdown ring simply freezes with the video.
    static func playPauseRevealsTransport(focus: Focus) -> Bool {
        switch focus {
        case .surface, .controlBar: return true
        case .skipButton, .upNext: return false
        }
    }
}
