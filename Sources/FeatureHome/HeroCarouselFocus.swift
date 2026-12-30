import CoreModels

public enum HeroFocusDirection: Sendable, Equatable {
    case left
    case right
}

public enum HeroFocusOutcome: Equatable, Sendable {
    case moveButton(Int)
    case advance(toItem: Int, keepButton: Int)
    case escape
    /// All hero buttons share one UIKit focus item, so the pinned sidebar's fallback cannot
    /// distinguish button moves from an unresolved Left press.
    case openPinnedSidebar
    case blocked
}

public enum HeroCarouselFocus {
    public static func resolve(
        direction: HeroFocusDirection,
        itemIndex: Int,
        itemCount: Int,
        focusedButton: Int,
        buttonCount: Int,
        navigationStyle: NavigationStyle
    ) -> HeroFocusOutcome {
        guard itemCount > 0, buttonCount > 0 else { return .blocked }
        let lastButton = buttonCount - 1

        switch direction {
        case .right:
            if focusedButton < lastButton {
                return .moveButton(focusedButton + 1)
            }
            guard itemCount > 1 else { return .blocked }
            let next = (itemIndex + 1) % itemCount
            return .advance(toItem: next, keepButton: focusedButton)

        case .left:
            if focusedButton > 0 {
                return .moveButton(focusedButton - 1)
            }
            if itemIndex == 0 {
                switch navigationStyle {
                case .sidebar:
                    return .escape
                case .rail:
                    return .openPinnedSidebar
                case .tabBar:
                    break
                }
                guard itemCount > 1 else { return .blocked }
                return .advance(toItem: itemCount - 1, keepButton: focusedButton)
            }
            return .advance(toItem: itemIndex - 1, keepButton: focusedButton)
        }
    }
}
