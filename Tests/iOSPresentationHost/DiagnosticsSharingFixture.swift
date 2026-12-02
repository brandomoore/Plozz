import CoreUI
import CrashReporting
import FeatureSettings
import SwiftUI

struct DiagnosticsSharingFixture: View {
    @State private var showsOnboarding = ProcessInfo.processInfo.arguments.contains("--diagnostics-onboarding")
    @State private var sharingEnabled = ProcessInfo.processInfo.arguments.contains("--diagnostics-enabled")
    @State private var message = ProcessInfo.processInfo.arguments.contains("--diagnostics-with-message")
        ? "Search returned no matches" : ""
    @State private var submissions = 0
    @State private var issueDraft: URL?
    private let isConfigured = !ProcessInfo.processInfo.arguments.contains("--diagnostics-unavailable")
    private let isLight = ProcessInfo.processInfo.arguments.contains("--light")

    var body: some View {
        Group {
            if ProcessInfo.processInfo.arguments.contains("--diagnostics-error-details") {
                ContentFailureActions(report: .homeSection(.failed(.serverUnreachable), provider: .jellyfin)) {}
                    .environment(\.diagnosticSubmissionForm, issueForm)
            } else if showsOnboarding {
                CrashReportingConsentView { choice in
                    sharingEnabled = choice
                    showsOnboarding = false
                }
            } else {
                DiagnosticsSharingSettingsFixture(
                    sharingEnabled: $sharingEnabled, message: $message,
                    submissions: $submissions, isConfigured: isConfigured
                )
            }
        }
        .overlay(alignment: .bottomLeading) {
            VStack {
                Text(verbatim: "\(submissions)")
                    .accessibilityIdentifier("diagnostics-submission-count")
                if let issueDraft {
                    Text(verbatim: issueDraft.absoluteString)
                        .accessibilityIdentifier("diagnostics-opened-draft")
                }
            }
            .foregroundStyle(.clear)
            .allowsHitTesting(false)
        }
        .environment(\.openURL, OpenURLAction { url in
            issueDraft = url
            return .handled
        })
        .environment(\.themePalette, isLight ? .light : .dark)
        .environment(\.colorScheme, isLight ? .light : .dark)
        .environment(\.locale, Locale(identifier: "en_US"))
        .preferredColorScheme(isLight ? .light : .dark)
    }

    private var issueForm: IssueDiagnosticSubmissionForm {
        if ProcessInfo.processInfo.arguments.contains("--diagnostics-accept") {
            return IssueDiagnosticSubmissionForm(sharingEnabled: $sharingEnabled, isConfigured: isConfigured) { _, _ in .queued(.init()) }
        }
        return IssueDiagnosticSubmissionForm(sharingEnabled: $sharingEnabled, isConfigured: isConfigured)
    }
}

private struct DiagnosticsSharingSettingsFixture: View {
    @Binding var sharingEnabled: Bool
    @Binding var message: String
    @Binding var submissions: Int
    let isConfigured: Bool

    var body: some View {
        NavigationStack {
            List {
                SettingsSectionGroup {
                    Toggle(isOn: $sharingEnabled) { Text(SettingsCopy.shareDiagnostics) }
                        .disabled(!isConfigured)
                        .accessibilityIdentifier("diagnostics-sharing-toggle")
                }
                if !ProcessInfo.processInfo.arguments.contains("--diagnostics-sending"),
                   !ProcessInfo.processInfo.arguments.contains("--diagnostics-submitted") {
                    MobileDiagnosticsSubmissionSection(sharingEnabled: $sharingEnabled, isConfigured: isConfigured) { _ in
                        submissions += 1
                        if ProcessInfo.processInfo.arguments.contains("--diagnostics-partial") { return .reportWithoutMessage(.init()) }
                        return ProcessInfo.processInfo.arguments.contains("--diagnostics-fail") ? .failed : .queued(.init())
                    }
                } else {
                    buttonStateFixture
                }
            }
            .settingsPageSurface()
            .navigationTitle("Help & Diagnostics")
        }
    }

    private var buttonStateFixture: some View {
        SettingsSectionGroup("Send Diagnostics", accessory: { DiagnosticsInfoButton() }) {
            TextField(text: $message, axis: .vertical) { Text(SettingsCopy.diagnosticsMessage) }
                .accessibilityIdentifier("diagnostics-message")
            DiagnosticsSendButton(
                sharingEnabled: $sharingEnabled, isConfigured: isConfigured,
                hasMessage: CrashDiagnostics.normalizedNote(message) != nil,
                isSending: ProcessInfo.processInfo.arguments.contains("--diagnostics-sending"),
                isSubmitted: ProcessInfo.processInfo.arguments.contains("--diagnostics-submitted")
            ) { submissions += 1 }
        }
    }
}
