#if canImport(SwiftUI)
import SwiftUI
import CoreModels

@MainActor
public struct AppLanguageScope<Content: View>: View {
    @Environment(\.locale) private var inheritedLocale
    @Environment(\.layoutDirection) private var inheritedLayoutDirection
    private let model: AppLanguageSettingsModel
    private let content: Content

    public init(
        model: AppLanguageSettingsModel,
        @ViewBuilder content: () -> Content
    ) {
        self.model = model
        self.content = content()
    }

    public var body: some View {
        content
            .environment(model)
            .environment(\.locale, model.locale ?? inheritedLocale)
            .environment(
                \.layoutDirection,
                model.language.isRightToLeft.map {
                    $0 ? LayoutDirection.rightToLeft : .leftToRight
                } ?? inheritedLayoutDirection
            )
            // l10n guard's `eager-localization` rule is what keeps that true).
    }
}
#endif
