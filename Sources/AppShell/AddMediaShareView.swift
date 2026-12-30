#if canImport(SwiftUI)
import CoreUI
import FeatureShareOnboarding
import Foundation
import SwiftUI

struct AddMediaShareView: View {
    let isPageReady: Bool
    let onBack: () -> Void
    let onSMBConfigured: (ShareDraft) -> Void
    let onWebDAVConfigured: (WebDAVShareConfiguration) -> Void
    var onMediaShareConfigured: (MediaShareOnboardingResult) -> Void = { _ in }

    var body: some View {
        UnifiedAddShareView(
            isPageReady: isPageReady,
            onBack: onBack,
            onSMBConfigured: onSMBConfigured,
            onWebDAVConfigured: onWebDAVConfigured,
            onMediaShareConfigured: onMediaShareConfigured
        )
    }
}
#endif
