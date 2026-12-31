#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public struct CrashReportingConsentView: View {
    @Environment(\.themePalette) private var palette

    private let changed: Bool
    private let onChoice: (Bool) -> Void

    public init(changed: Bool = false, onChoice: @escaping (Bool) -> Void) {
        self.changed = changed
        self.onChoice = onChoice
    }

    public var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 32)
                    SettingsPanel(contentPadding: cardPadding) {
                        CrashReportingConsentPrompt(changed: changed, onChoice: onChoice)
                            .frame(maxWidth: .infinity)
                    }
                    #if os(iOS)
                    .accessibilityElement(children: .contain)
                    #endif
                    .accessibilityIdentifier("diagnostics-consent-card")
                    .overlay(alignment: .topTrailing) {
                        DiagnosticsInfoButton()
                            .padding(12)
                    }
                    Spacer(minLength: 72)
                    CrashReportingConsentFooter()
                }
                .frame(maxWidth: contentWidth)
                .padding(32)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollClipDisabled()
        }
        .background { AppBackground(palette: palette) }
        .tint(palette.accent)
        .accessibilityIdentifier("diagnostics-consent")
    }

    private var contentWidth: CGFloat {
        #if os(tvOS)
        900
        #else
        480
        #endif
    }

    private var cardPadding: EdgeInsets {
        #if os(tvOS)
        let inset = PlozzTheme.Spacing.xxxLarge
        return EdgeInsets(top: inset, leading: inset, bottom: inset, trailing: inset)
        #else
        return .settingsPanelDefault
        #endif
    }
}

private struct CrashReportingConsentPrompt: View {
    let changed: Bool
    let onChoice: (Bool) -> Void

    var body: some View {
        VStack(spacing: 28) {
            PlozzSetupWordmark()
                .accessibilityHidden(true)
                .frame(maxWidth: .infinity)

            VStack(spacing: 16) {
                OnboardingHeader(changed ? Text(SettingsCopy.diagnosticsChanged) : Text("Help improve Plozz?"))
                if changed {
                    Text("Sharing is off until you agree to include weekly feature counts.")
                }
                Text(SettingsCopy.communityDisclosure)
                    .font(.body)
            }
            .plozzForeground(.primary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            CrashReportingConsentChoices(onChoice: onChoice)
        }
    }
}

private struct CrashReportingConsentChoices: View {
    let onChoice: (Bool) -> Void

    var body: some View {
        #if os(iOS)
        VStack(spacing: 16) { buttons }
        #else
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 24) { buttons }
                .fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 16) { buttons }
        }
        .controlSize(.large)
        #if os(tvOS)
        .focusSection()
        #endif
        #endif
    }

    @ViewBuilder private var buttons: some View {
        Button { onChoice(true) } label: {
            Text(SettingsCopy.shareDiagnostics).plozzPageActionLabel()
        }
        .fixedSize(horizontal: false, vertical: true)
        .plozzPageActionButton(role: .primary, size: .regular)
        .accessibilityIdentifier("diagnostics-consent-share")

        Button { onChoice(false) } label: {
            Text("Don't Share").plozzPageActionLabel()
        }
        .fixedSize(horizontal: false, vertical: true)
        .plozzPageActionButton(role: .secondary, size: .regular)
        .accessibilityIdentifier("diagnostics-consent-decline")
    }
}

private struct CrashReportingConsentFooter: View {
    #if os(tvOS)
    @State private var showingRepository = false
    #endif
    @ScaledMetric(relativeTo: .body) private var iconSize = 20

    var body: some View {
        Group {
            #if os(tvOS)
            Button {
                showingRepository = true
            } label: {
                repositoryLabel
            }
            #else
            Link(destination: AppLinks.repository) {
                repositoryLabel
            }
            #endif
        }
        #if os(iOS)
        .plozzInlineActionButton()
        #else
        .plozzActionButton(role: .secondary)
        .controlSize(.small)
        #endif
        .accessibilityIdentifier("diagnostics-consent-repository")
        #if os(tvOS)
        .plozzSheet(isPresented: $showingRepository) {
            CrashReportingConsentRepositoryView()
        }
        #endif
    }

    private var repositoryLabel: some View {
        Label {
            Text("GitHub repo")
        } icon: {
            Image("GitHubMark")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: iconSize, height: iconSize)
        }
    }
}

#if os(tvOS)
private struct CrashReportingConsentRepositoryView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text(SettingsCopy.automaticDiagnostics)
                    Text(SettingsCopy.automaticDiagnosticsExclusions)
                    Text(SettingsCopy.manualDiagnostics)
                    Text("Scan to open the Plozz GitHub repo.")
                    SettingsQRCode(string: AppLinks.repository.absoluteString, correctionLevel: .low)
                        .frame(width: 240, height: 240)
                        .frame(maxWidth: .infinity)
                    Text(AppLinks.repository.absoluteString)
                        .font(.footnote)
                }
                .padding(32)
                .frame(maxWidth: 900)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Plozz on GitHub")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
#endif
#endif
