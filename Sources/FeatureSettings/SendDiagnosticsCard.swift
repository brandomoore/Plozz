#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreNetworking
import CoreUI
import CrashReporting
#if os(iOS)
import UIKit
#endif

struct DiagnosticSubmissionStatus: View {
    let result: DiagnosticSubmission
    var verticalPadding: CGFloat = 8
    @State private var copied = false
    @ScaledMetric(relativeTo: .body) private var markSize: CGFloat = 17

    var body: some View {
        switch result {
        case .failed:
            InlineErrorMessage(Text(SettingsCopy.diagnosticSubmissionFailed))
        case .sent(let reference), .unconfirmed(let reference), .reportWithoutMessage(let reference):
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Report code").settingsHelperText()
                    HStack(spacing: PlozzTheme.Spacing.xxSmall) {
                        Text(verbatim: reference.code)
                            .font(.system(.title2, design: .monospaced).weight(.semibold))
                            .speechSpellsOutCharacters()
                            .accessibilityIdentifier("diagnostics-reference")
                        #if os(iOS)
                        Button {
                            UIPasteboard.general.string = reference.code
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy code", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .plozzInlineActionButton(iconOnly: true)
                        #endif
                    }
                }
                if case .unconfirmed = result {
                    InlineErrorMessage(Text("Couldn’t confirm delivery. Check your connection and try again."))
                } else if case .reportWithoutMessage = result {
                    InlineErrorMessage(Text("Diagnostics arrived, but your message wasn’t confirmed. Try again."))
                }
                Text("Include this code in your bug report.").settingsHelperText()
                #if os(iOS)
                Link(destination: reference.issueDraftURL) {
                    Label {
                        Text("Create bug report on GitHub")
                    } icon: {
                        Image("GitHubMark")
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: markSize, height: markSize)
                    }
                }
                .plozzInlineActionButton()
                .accessibilityHint("Opens a public bug report draft with only the report code.")
                #endif
            }
            .padding(.vertical, verticalPadding)
        }
    }
}

private struct DiagnosticsActionRow: View {
    @ViewBuilder let send: DiagnosticsSendButton

    var body: some View {
        HStack(spacing: 0) {
            send
            Spacer(minLength: 16)
            DiagnosticsInfoButton()
        }
        #if os(iOS)
        .accessibilityElement(children: .contain)
        #endif
    }
}

#if os(iOS)
public struct MobileDiagnosticsSubmissionSection: View {
    @Binding private var sharingEnabled: Bool
    @State private var message = ""
    @State private var status: DiagnosticSubmission?
    @State private var isSending = false
    @FocusState private var editing: Bool
    private let isConfigured: Bool
    private let submit: @MainActor (String) async -> DiagnosticSubmission

    public init(sharingEnabled: Binding<Bool>, isConfigured: Bool, submit: @escaping @MainActor (String) async -> DiagnosticSubmission) {
        _sharingEnabled = sharingEnabled
        self.isConfigured = isConfigured
        self.submit = submit
    }

    public var body: some View {
        let note = CrashDiagnostics.normalizedNote(message)
        let rowPadding = MobileSettingsMetrics.rowInset - MobileSettingsMetrics.controlVerticalInset
        SettingsSectionGroup("Send Diagnostics") {
            TextField(text: $message, prompt: Text(SettingsCopy.diagnosticsPrompt), axis: .vertical) {
                Text(SettingsCopy.diagnosticsMessage)
            }
            .lineLimit(2...4)
            .padding(.vertical, rowPadding)
            .focused($editing)
            .accessibilityIdentifier("diagnostics-message")
            .disabled(!isConfigured || isSending)
            .onChange(of: message) { if !message.isEmpty { status = nil } }
            DiagnosticsActionRow {
                DiagnosticsSendButton(
                    sharingEnabled: $sharingEnabled, isConfigured: isConfigured,
                    hasMessage: note != nil, isSending: isSending, isSubmitted: status?.isSent == true
                ) {
                    guard !isSending, let note else { return }
                    editing = false
                    isSending = true
                    status = nil
                    Task {
                        let sent = await submit(note)
                        if sharingEnabled && sent.isSent { message = "" }
                        status = sharingEnabled ? sent : nil
                        isSending = false
                    }
                }
            }
            .padding(.vertical, rowPadding)
            if let status {
                DiagnosticSubmissionStatus(result: status, verticalPadding: rowPadding)
            }
        } footer: {
            if !isConfigured { Text(SettingsCopy.diagnosticSharingUnavailable) }
            else if !sharingEnabled { Text(SettingsCopy.diagnosticSharingRequired) }
            else if note == nil && !message.isEmpty { Text(SettingsCopy.diagnosticsDescriptionRequired) }
        }
        .onChange(of: sharingEnabled) { status = nil }
    }
}
#endif

public struct IssueDiagnosticSubmissionForm: DiagnosticSubmissionFormProviding {
    private let sharingEnabled: Binding<Bool>
    public let isConfigured: Bool
    private let submit: @MainActor (String, PlaybackDiagnosticReport) async -> DiagnosticSubmission

    public init(
        sharingEnabled: Binding<Bool>, isConfigured: Bool,
        submit: @escaping @MainActor (String, PlaybackDiagnosticReport) async -> DiagnosticSubmission = {
            await CrashDiagnostics.send(note: $0, issue: $1)
        }
    ) {
        self.sharingEnabled = sharingEnabled
        self.isConfigured = isConfigured
        self.submit = submit
    }

    public func form(for report: PlaybackDiagnosticReport) -> AnyView {
        AnyView(SendDiagnosticsCard(sharingEnabled: sharingEnabled, isConfigured: isConfigured) { note in
            await submit(note, report)
        })
    }
}

struct SendDiagnosticsCard: View {
    @Binding var sharingEnabled: Bool
    let isConfigured: Bool
    var submit: (@MainActor (String) async -> DiagnosticSubmission)?
    @Environment(\.episodeRailDiagnostics) private var episodeDiagnostics
    @State private var status: DiagnosticSubmission?
    @State private var isSending = false
    @State private var message: String = ""   // l10n:content — user-typed message text
    #if os(iOS)
    @FocusState private var editing: Bool
    #endif

    var body: some View {
        let note = CrashDiagnostics.normalizedNote(message)
        SettingsPanel(title: submit == nil ? "Send Diagnostics" : nil) {
            VStack(alignment: .leading, spacing: 18) {
                #if os(iOS)
                TextField(text: $message, prompt: Text(SettingsCopy.diagnosticsPrompt), axis: .vertical) {
                    Text(SettingsCopy.diagnosticsMessage)
                }
                .lineLimit(2...4)
                .focused($editing)
                .accessibilityIdentifier("diagnostics-message")
                .disabled(!isConfigured || isSending)
                #else
                TextField(text: $message, prompt: Text(SettingsCopy.diagnosticsPrompt)) {
                    Text(SettingsCopy.diagnosticsMessage)
                }
                .accessibilityIdentifier("diagnostics-message")
                .disabled(!isConfigured || isSending)
                #endif

                DiagnosticsActionRow {
                    DiagnosticsSendButton(
                        sharingEnabled: $sharingEnabled, isConfigured: isConfigured,
                        hasMessage: note != nil,
                        isSending: isSending, isSubmitted: status?.isSent == true
                    ) {
                        guard !isSending, sharingEnabled, let note else { return }
                        #if os(iOS)
                        editing = false
                        #endif
                        isSending = true
                        status = nil
                        let selection = episodeDiagnostics?.lastSelection
                        Task {
                            defer { isSending = false }
                            let result: DiagnosticSubmission
                            if let submit { result = await submit(note) }
                            else { result = await CrashDiagnostics.send(note: note, episodeRail: selection) }
                            if sharingEnabled && result.isSent { message = "" }
                            status = sharingEnabled ? result : nil
                        }
                    }
                }

                if let status { DiagnosticSubmissionStatus(result: status) }
                if !isConfigured {
                    Text(SettingsCopy.diagnosticSharingUnavailable).settingsHelperText()
                } else if !sharingEnabled {
                    Text(SettingsCopy.diagnosticSharingRequired).settingsHelperText()
                } else if note == nil && !message.isEmpty {
                    Text(SettingsCopy.diagnosticsDescriptionRequired).settingsHelperText()
                }
            }
        }
        .onChange(of: message) { if !message.isEmpty { status = nil } }
        .onChange(of: sharingEnabled) { status = nil }
    }
}
#endif
