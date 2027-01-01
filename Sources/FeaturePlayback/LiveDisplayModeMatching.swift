#if canImport(AVFoundation)
#if os(tvOS)
import AVKit
#endif
import UIKit

@MainActor
enum LiveDisplayModeMatching {
    static func isEnabled() -> Bool {
        #if os(tvOS)
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first,
              window.responds(to: Selector(("avDisplayManager"))) else { return true }
        return window.avDisplayManager.isDisplayCriteriaMatchingEnabled
        #else
        return true
        #endif
    }
}
#endif
