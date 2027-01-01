#if os(tvOS) || os(iOS)
import UIKit

@MainActor
public protocol HorizontalNavigationInputOwning: UIFocusEnvironment {
    var ownsHorizontalNavigationInput: Bool { get }
}
#endif
