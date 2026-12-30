#if canImport(SwiftUI)
import Foundation
#if os(tvOS)
import AVKit
import UIKit
#endif

enum DisplayContentMatching {
    @MainActor static var isEnabled: Bool {
        #if os(tvOS)
        displayManager?.isDisplayCriteriaMatchingEnabled ?? true
        #else
        false
        #endif
    }

    #if os(tvOS)
    @MainActor static var displayManager: AVDisplayManager? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.avDisplayManager
    }
    #endif
}
#endif
