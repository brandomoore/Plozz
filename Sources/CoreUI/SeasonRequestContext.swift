#if canImport(SwiftUI)
import SwiftUI

private struct SeasonRequestContextKey: EnvironmentKey {
    static let defaultValue = ""
}

extension EnvironmentValues {
    public var seasonRequestContextID: String {
        get { self[SeasonRequestContextKey.self] }
        set { self[SeasonRequestContextKey.self] = newValue }
    }
}
#endif
