import Foundation

package enum UpNextLookup<Item> {
    case pending
    case resolved(Item?)

    package var item: Item? {
        guard case let .resolved(item) = self else { return nil }
        return item
    }

    package var reservesPrompt: Bool {
        if case .resolved(nil) = self { return false }
        return true
    }
}

package enum UpNextWindow {
    case outside, preparing, offering

    package init(position: TimeInterval, duration: TimeInterval, creditsStart: TimeInterval?, lead: TimeInterval) {
        let end = duration.isFinite && duration > 0 ? duration : .infinity
        guard position > 0, position < end else {
            self = .outside
            return
        }
        let start = min(creditsStart ?? end, end - lead)
        if position >= start {
            self = .offering
        } else {
            self = position >= start - lead ? .preparing : .outside
        }
    }
}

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
