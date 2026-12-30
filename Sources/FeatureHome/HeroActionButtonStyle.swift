#if canImport(SwiftUI)
import CoreUI
import SwiftUI

struct HeroActionButtonStyle: ViewModifier {
    let prominent: Bool
    var circular: Bool = false

    @ViewBuilder
    func body(content: Content) -> some View {
        shaped(content).plozzActionButton(role: .secondary)
    }

    @ViewBuilder
    private func shaped(_ content: some View) -> some View {
        if circular {
            content.buttonBorderShape(.circle)
        } else {
            content
        }
    }
}
#endif
