import CoreModels
import SwiftUI

private struct SavedGuideRefreshKey: EnvironmentKey {
    static let defaultValue: (any SavedGuideRefreshControlling)? = nil
}

public extension EnvironmentValues {
    var savedGuideRefresh: (any SavedGuideRefreshControlling)? {
        get { self[SavedGuideRefreshKey.self] }
        set { self[SavedGuideRefreshKey.self] = newValue }
    }
}
