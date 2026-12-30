#if canImport(SwiftUI)
import SwiftUI
import CoreModels

private struct PlozzNavigationStyleKey: EnvironmentKey {
    static let defaultValue: NavigationStyle = .default
}

public extension EnvironmentValues {
    var plozzNavigationStyle: NavigationStyle {
        get { self[PlozzNavigationStyleKey.self] }
        set { self[PlozzNavigationStyleKey.self] = newValue }
    }
}
#endif
