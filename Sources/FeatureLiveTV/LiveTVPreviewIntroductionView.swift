import CoreModels
import CoreUI
import SwiftUI

struct LiveTVPreviewIntroductionPresentation: ViewModifier {
    let isPresented: Bool
    let choose: (LiveTVPreviewStyle) -> Void
    let onDismiss: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        #if os(tvOS)
        // Only an explicit action records a choice, not a scene-driven dismissal.
        content.plozzSheet(isPresented: .constant(isPresented && isEnabled), onDismiss: onDismiss) {
            LiveTVPreviewIntroductionView(choose: choose)
                .interactiveDismissDisabled()
        }
        .navigationEntryFocus(isPresented ? .pending : nil)
        #else
        content
        #endif
    }
}

#if os(tvOS)
struct LiveTVPreviewIntroductionView: View {
    let choose: (LiveTVPreviewStyle) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 32) {
                Text("Live previews")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Choose where the focused channel plays as you browse.")
                LiveTVPreviewStylePicker(selection: nil, isIntroduction: true, choose: choose)
            }
            .padding(48)
            .frame(maxWidth: 1280)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
        .onExitCommand { choose(.off) }
    }
}
#endif
