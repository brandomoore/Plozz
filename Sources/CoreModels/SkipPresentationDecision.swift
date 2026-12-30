import Foundation

package enum SkipPresentationDecision {
    package enum Action: Equatable {
        case tearDownIfPresenting
        case presentManual(stealFocus: Bool)
        case autoInstant
        case beginAutoDelay
        case fireAutoDelay
        case none
    }

    package static func action(
        skipMode: SkipIntrosMode,
        wasSeekEntered: Bool,
        presentingButton: Bool,
        focusIsSurface: Bool,
        isScrubbing: Bool,
        autoDelayDeadlineReached: Bool
    ) -> Action {
        // Up Next can fetch markers even with Skip off, so a seek into a marker must still
        // respect the off setting.
        if wasSeekEntered, skipMode != .off {
            guard !presentingButton, focusIsSurface, !isScrubbing else { return .none }
            return .presentManual(stealFocus: false)
        }

        switch skipMode {
        case .off:
            return presentingButton ? .tearDownIfPresenting : .none

        case .on:
            guard !presentingButton, focusIsSurface, !isScrubbing else { return .none }
            return .presentManual(stealFocus: true)

        case .autoInstant:
            return isScrubbing ? .none : .autoInstant

        case .autoDelay:
            if presentingButton {
                return (autoDelayDeadlineReached && !isScrubbing) ? .fireAutoDelay : .none
            }
            guard focusIsSurface, !isScrubbing else { return .none }
            return .beginAutoDelay
        }
    }
}
