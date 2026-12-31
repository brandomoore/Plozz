import CoreUI
import CrashReporting
import FeatureSettings
import SwiftUI

struct DiagnosticsSharingFixture: View {
    @State private var showsOnboarding = ProcessInfo.processInfo.arguments.contains("--diagnostics-onboarding")
    @State private var sharingEnabled = ProcessInfo.processInfo.arguments.contains("--diagnostics-enabled")
    @State private var submissions = 0
    @State private var issueDraft: URL?
    private let isConfigured = !ProcessInfo.processInfo.arguments.contains("--diagnostics-unavailable")
    private let isLight = ProcessInfo.processInfo.arguments.contains("--light")

    var body: some View {
        Group {
            if ProcessInfo.processInfo.arguments.contains("--diagnostics-error-details") {
                ContentFailureActions(report: .library(.init(
                    provider: .plex, operation: .homeContinueWatching,
                    failures: [.init(section: .continueWatching, error: .serverUnreachable)]
                ))) {}
                    .environment(\.diagnosticSubmissionForm, issueForm)
            } else if showsOnboarding {
                CrashReportingConsentView(changed: ProcessInfo.processInfo.arguments.contains("--diagnostics-changed")) { choice in
                    sharingEnabled = choice
                    showsOnboarding = false
                }
            } else {
                DiagnosticsSharingSettingsFixture(
                    sharingEnabled: $sharingEnabled, submissions: $submissions, isConfigured: isConfigured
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
            return IssueDiagnosticSubmissionForm(sharingEnabled: $sharingEnabled, isConfigured: isConfigured) { _, _ in .sent(.init()) }
        }
        return IssueDiagnosticSubmissionForm(sharingEnabled: $sharingEnabled, isConfigured: isConfigured)
    }
}

private struct DiagnosticsSharingSettingsFixture: View {
    @Binding var sharingEnabled: Bool
    @Binding var submissions: Int
    let isConfigured: Bool
    @State private var pending: CheckedContinuation<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                SettingsSectionGroup {
                    Toggle(isOn: $sharingEnabled) { Text(SettingsCopy.shareDiagnostics) }
                        .disabled(!isConfigured)
                        .accessibilityIdentifier("diagnostics-sharing-toggle")
                }
                MobileDiagnosticsSubmissionSection(sharingEnabled: $sharingEnabled, isConfigured: isConfigured) { _ in
                    submissions += 1
                    if ProcessInfo.processInfo.arguments.contains("--diagnostics-sending") {
                        await withCheckedContinuation { pending = $0 }
                    }
                    if ProcessInfo.processInfo.arguments.contains("--diagnostics-partial") { return .reportWithoutMessage(.init()) }
                    return ProcessInfo.processInfo.arguments.contains("--diagnostics-fail") ? .failed : .sent(.init())
                }
            }
            .settingsPageSurface()
            .navigationTitle("Help & Diagnostics")
        }
        .overlay(alignment: .bottomTrailing) {
            if let pending {
                Button {
                    self.pending = nil
                    pending.resume()
                } label: { Color.clear.frame(width: 44, height: 44).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityLabel("Acknowledge test report")
            }
        }
    }
}
