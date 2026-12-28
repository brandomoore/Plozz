#if canImport(SwiftUI)
import Foundation
#if os(tvOS)
import AVKit
import UIKit
#endif

/// tvOS Match Content for the key window's display.
enum DisplayContentMatching {
    /// Unknown counts as on, so a veil still covers a switch nothing has ruled out.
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
