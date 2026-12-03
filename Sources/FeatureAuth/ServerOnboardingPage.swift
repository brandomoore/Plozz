#if os(iOS)
import CoreModels
import CoreUI
import SwiftUI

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

public struct ServerConnectionCode: View {
    @Environment(\.themePalette) private var palette
    let code: String
    let countdown: (expiresAt: Date, lifetime: TimeInterval)?

    public init(code: String, expiresAt: Date, lifetime: TimeInterval) {
        self.code = code
        countdown = (expiresAt, lifetime)
    }

    init(code: String) {
        self.code = code
        countdown = nil
    }

    public var body: some View {
        VStack(spacing: 16) {
            if let countdown {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 20) {
                        codeAndTimer(countdown)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 20) {
                        codeAndTimer(countdown)
                    }
                }
            } else {
                codePanel
            }
            Text("Waiting for approval…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    private var codePanel: some View {
        ConnectionCodeView(code).textSelection(.enabled)
    }

    @ViewBuilder
    private func codeAndTimer(_ timer: (expiresAt: Date, lifetime: TimeInterval)) -> some View {
        codePanel
        LinkCodeExpiryCountdown(expiresAt: timer.expiresAt, lifetime: timer.lifetime, size: 56,
                                tint: palette.secondaryText)
    }
}

struct MobileAccountLinkInstructions: View {
    @Environment(\.openURL) private var openURL
    @State private var browserOpenFailed = false
    let buttonTitle: LocalizedStringKey
    let authorizationURL: URL
    let manualAddress: String
    var codePrompt: LocalizedStringKey = "Or enter a code at"
    let browserFailure: LocalizedStringKey
    let code: ServerConnectionCode

    var body: some View {
        Button {
            openURL(authorizationURL) { accepted in browserOpenFailed = !accepted }
        } label: {
            Label(buttonTitle, systemImage: "safari").plozzPageActionLabel()
        }
        .plozzPageActionButton()
        .controlSize(.large)
        if browserOpenFailed {
            Label(browserFailure, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        VStack(spacing: 16) {
            VStack(spacing: 4) {
                Text(codePrompt)
                    .foregroundStyle(.secondary)
                Text(verbatim: manualAddress).font(.title3.bold())
            }
            code
        }
        .frame(maxWidth: .infinity)
    }
}
#endif
