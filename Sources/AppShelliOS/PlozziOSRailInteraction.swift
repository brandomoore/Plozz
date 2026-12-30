#if os(iOS)
import SwiftUI
import CoreModels

enum PlozziOSRailInteraction {
    case openDetail
    case play
}

private struct PlozziOSRailPlayKey: EnvironmentKey {
    static let defaultValue: ((MediaItem) -> Void)? = nil
}

extension EnvironmentValues {
    var plozziOSRailPlay: ((MediaItem) -> Void)? {
        get { self[PlozziOSRailPlayKey.self] }
        set { self[PlozziOSRailPlayKey.self] = newValue }
    }
}

extension View {
    func plozziOSRailPlay(_ play: ((MediaItem) -> Void)?) -> some View {
        environment(\.plozziOSRailPlay, play)
    }
}

extension MediaItem {
    var isPlayableNow: Bool {
        guard !TitleClassifier.isNotOwnedForBadge(self),
              !isUpcomingUnaired else { return false }
        switch kind {
        case .movie, .episode, .video, .series: return true
        default: return false
        }
    }
}
#endif
