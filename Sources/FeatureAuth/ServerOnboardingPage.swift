#if canImport(SwiftUI)
import CoreUI

public typealias LinkCodeExpiryCountdown = CoreUI.LinkCodeExpiryCountdown
#endif

#if os(iOS)
import CoreModels
import SwiftUI

public typealias ServerConnectionCode = CoreUI.ServerConnectionCode

public struct ServerOnboardingPage<Content: View>: View {
    let provider: ProviderKind?
    let title: Text
    let subtitle: Text?
    @ViewBuilder let content: () -> Content

    public init(provider: ProviderKind?, title: Text, subtitle: Text? = nil,
                @ViewBuilder content: @escaping () -> Content) {
        self.provider = provider
        self.title = title
        self.subtitle = subtitle
        self.content = content
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 16) {
                    if let provider {
                        ProviderBrandMark(provider: provider, size: 72)
                            .accessibilityHidden(true)
                    }
                    OnboardingHeader(title, subtitle: subtitle)
                }
                .frame(maxWidth: .infinity)
                content()
            }
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .settingsPageSurface(horizontalInset: 20)
        .settingsSignInFields()
    }
}
#endif
