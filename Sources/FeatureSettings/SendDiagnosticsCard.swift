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
    @State private var copied = false

    var body: some View {
        switch result {
        case .failed:
            InlineErrorMessage(Text(SettingsCopy.diagnosticSubmissionFailed))
        case .queued(let reference), .reportWithoutMessage(let reference):
            VStack(alignment: .leading, spacing: 8) {
                Text("Report code").font(.subheadline)
                HStack(spacing: 12) {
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
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .plozzActionButton(role: .secondary)
                    .buttonBorderShape(.circle)
                    #endif
                }
                if result.isQueued {
                    Text("Queued for delivery. Share this code with support.").settingsHelperText()
                } else {
                    InlineErrorMessage(Text("The report was queued without your message. Try sending again."))
                }
                #if os(iOS)
                Link(destination: reference.issueDraftURL) {
                    Label("Draft Public GitHub Issue", systemImage: "arrow.up.right")
                }
                .plozzActionButton(role: .secondary)
                .accessibilityHint("Only the report code is added to the draft.")
                #endif
            }
            .padding(.vertical, 4)
        }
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
        SettingsSectionGroup("Send Diagnostics", accessory: { DiagnosticsInfoButton() }) {
            TextField(text: $message, axis: .vertical) { Text(SettingsCopy.diagnosticsMessage) }
                .lineLimit(2...4)
                .padding(.vertical, MobileSettingsMetrics.descriptionBottomInset - MobileSettingsMetrics.controlVerticalInset)
                .focused($editing)
                .accessibilityIdentifier("diagnostics-message")
                .disabled(!isConfigured || isSending)
                .onChange(of: message) { if !message.isEmpty { status = nil } }
            DiagnosticsSendButton(
                sharingEnabled: $sharingEnabled, isConfigured: isConfigured,
                hasMessage: note != nil, isSending: isSending, isSubmitted: status?.isQueued == true
            ) {
                guard !isSending, let note else { return }
                editing = false
                isSending = true
                status = nil
                Task {
                    let sent = await submit(note)
                    if sent.isQueued { message = "" }
                    status = sharingEnabled ? sent : nil
                    isSending = false
                }
            }
            if let status { DiagnosticSubmissionStatus(result: status) }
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
    private let isConfigured: Bool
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
        SettingsPanel(title: "Send Diagnostics") {
            VStack(alignment: .leading, spacing: 18) {
                #if os(iOS)
                TextField(text: $message, axis: .vertical) { Text(SettingsCopy.diagnosticsMessage) }
                    .lineLimit(2...4)
                    .focused($editing)
                    .accessibilityIdentifier("diagnostics-message")
                    .disabled(!isConfigured || isSending)
                #else
                TextField(text: $message) {
                    Text(SettingsCopy.diagnosticsMessage)
                }
                .accessibilityIdentifier("diagnostics-message")
                .disabled(!isConfigured || isSending)
                #endif

                HStack(spacing: 16) {
                    DiagnosticsSendButton(
                        sharingEnabled: $sharingEnabled, isConfigured: isConfigured,
                        hasMessage: note != nil,
                        isSending: isSending, isSubmitted: status?.isQueued == true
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
                            if result.isQueued { message = "" }
                            status = sharingEnabled ? result : nil
                        }
                    }
                    DiagnosticsInfoButton()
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
