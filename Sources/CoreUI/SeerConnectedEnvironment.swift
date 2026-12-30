#if canImport(SwiftUI)
import SwiftUI

private struct PlozzSeerConnectedKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

public extension EnvironmentValues {
    @Entry var plozzShowsLibraryStatusText = false

    var plozzSeerConnected: Bool {
        get { self[PlozzSeerConnectedKey.self] }
        set { self[PlozzSeerConnectedKey.self] = newValue }
    }
}
#endif
