#if os(tvOS)
import UIKit

@MainActor
public protocol HorizontalNavigationInputOwning: UIFocusEnvironment {
    var ownsHorizontalNavigationInput: Bool { get }
}
#endif
