#if canImport(SwiftUI)
import CoreModels
import SwiftUI

/// The app supplies its Settings form so error surfaces don't depend on the reporting SDK.
@MainActor public protocol DiagnosticSubmissionFormProviding {
    func form(for report: PlaybackDiagnosticReport) -> AnyView
}

public extension EnvironmentValues {
    @Entry var diagnosticSubmissionForm: (any DiagnosticSubmissionFormProviding)?
    @Entry var episodeRailDiagnostics: EpisodeRailDiagnosticStore?
}

public struct PlaybackDiagnosticDetailsView: View {
    // Keep the error paired with the draft even if its source refreshes while Details is open.
    @State private var report: PlaybackDiagnosticReport
    private let onRetry: (() -> Void)?
    @Environment(\.diagnosticSubmissionForm) private var submission
    @Environment(\.themePalette) private var palette

    public init(report: PlaybackDiagnosticReport, onRetry: (() -> Void)? = nil) {
        _report = State(initialValue: report)
        self.onRetry = onRetry
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                #if !os(iOS)
                Text("Details")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                #endif
                if let message = report.message {
                    Text(message).font(.body).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("diagnostic-error-message")
                }
                if case .library(let diagnostic) = report {
                    ForEach(Array(diagnostic.failures.enumerated()), id: \.offset) { _, failure in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(failure.section.title).font(.headline)
                            InlineErrorMessage(Text(failure.error.userMessage))
                        }
                    }
                }
                if let onRetry {
                    Button("Try Again", action: onRetry)
                        .plozzActionButton()
                        .accessibilityIdentifier("content-failure-retry")
                }
                if let submission {
                    submission.form(for: report)
                } else {
                    Text(SettingsCopy.diagnosticSharingUnavailable).settingsHelperText()
                }
            }
            .frame(maxWidth: 1_000, alignment: .leading)
            .padding(32)
            .frame(maxWidth: .infinity)
        }
        .background { SettingsPageBackground() }
        .tint(palette.primaryText)
        #if os(iOS)
        .navigationTitle("Details")
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

public struct PlaybackDiagnosticDetailsSheet: View {
    private let report: PlaybackDiagnosticReport
    private let onRetry: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    public init(report: PlaybackDiagnosticReport, onRetry: (() -> Void)? = nil) {
        self.report = report
        self.onRetry = onRetry
    }

    public var body: some View {
        NavigationStack {
            PlaybackDiagnosticDetailsView(report: report, onRetry: onRetry)
                .toolbar {
                    #if os(iOS)
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { dismiss() }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("playback-diagnostics-close")
                    }
                    #else
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                    #endif
                }
        }
    }
}
#endif
