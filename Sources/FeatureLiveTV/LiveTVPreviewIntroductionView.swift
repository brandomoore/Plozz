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
        ViewThatFits(in: .vertical) {
            choices.fixedSize(horizontal: false, vertical: true)
            ScrollView { choices }
        }
        .frame(maxWidth: 1164)
        .onExitCommand { choose(.off) }
    }

    private var choices: some View {
        VStack(spacing: 28) {
            PlozzDialogHeading(Text("Enable live previews?"))
            LiveTVPreviewStylePicker(selection: nil, isIntroduction: true, choose: choose)
        }
        .padding(40)
    }
}
#endif
