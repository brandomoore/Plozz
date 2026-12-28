#if os(iOS)
import SwiftUI

public struct ServerConnectionCode: View {
    @Environment(\.themePalette) private var palette
    let code: String
    let countdown: (expiresAt: Date, lifetime: TimeInterval)?

    public init(code: String, expiresAt: Date, lifetime: TimeInterval) {
        self.code = code
        countdown = (expiresAt, lifetime)
    }

    package init(code: String) {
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
        ConnectionCodeView(code, size: code.count > 6 ? 30 : nil).textSelection(.enabled)
    }

    @ViewBuilder
    private func codeAndTimer(_ timer: (expiresAt: Date, lifetime: TimeInterval)) -> some View {
        codePanel
        LinkCodeExpiryCountdown(expiresAt: timer.expiresAt, lifetime: timer.lifetime, size: 56,
                                tint: palette.secondaryText)
    }
}

package struct MobileAccountLinkInstructions: View {
    @Environment(\.openURL) private var openURL
    @State private var browserOpenFailed = false
    let buttonTitle: LocalizedStringKey
    let authorizationURL: URL?
    let manualAddress: String
    let codePrompt: LocalizedStringKey
    let browserFailure: LocalizedStringKey
    let code: ServerConnectionCode
    let canOpen: @MainActor () -> Bool

    package init(
        buttonTitle: LocalizedStringKey, authorizationURL: URL?, manualAddress: String,
        codePrompt: LocalizedStringKey = "Or enter a code at",
        browserFailure: LocalizedStringKey, code: ServerConnectionCode,
        canOpen: @escaping @MainActor () -> Bool = { true }
    ) {
        self.buttonTitle = buttonTitle
        self.authorizationURL = authorizationURL
        self.manualAddress = manualAddress
        self.codePrompt = codePrompt
        self.browserFailure = browserFailure
        self.code = code
        self.canOpen = canOpen
    }

    package var body: some View {
        if let authorizationURL {
            Button {
                guard canOpen() else { return }
                openURL(authorizationURL) { accepted in browserOpenFailed = !accepted }
            } label: {
                Label(buttonTitle, systemImage: "safari").plozzPageActionLabel()
            }
            .plozzPageActionButton()
            .controlSize(.large)
        }
        if browserOpenFailed {
            Label(browserFailure, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        VStack(spacing: 16) {
            VStack(spacing: 4) {
                Text(authorizationURL == nil ? "Enter this code at" : codePrompt)
                    .foregroundStyle(.secondary)
                Text(verbatim: manualAddress).font(.title3.bold())
            }
            code
        }
        .frame(maxWidth: .infinity)
    }
}
#endif
