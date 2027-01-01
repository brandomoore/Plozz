#if canImport(SwiftUI)
import CoreModels
import SwiftUI

@MainActor public protocol DiagnosticSubmissionFormProviding {
    var isConfigured: Bool { get }
    func form(for report: PlaybackDiagnosticReport) -> AnyView
}

public extension EnvironmentValues {
    @Entry var diagnosticSubmissionForm: (any DiagnosticSubmissionFormProviding)?
    @Entry var episodeRailDiagnostics: EpisodeRailDiagnosticStore?
}

public struct PlaybackDiagnosticDetailsView: View {
    @State private var report: PlaybackDiagnosticReport
    private let fallbackMessage: LocalizedStringResource?
    private let onRetry: (() -> Void)?
    @Environment(\.diagnosticSubmissionForm) private var submission
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    public init(report: PlaybackDiagnosticReport, fallbackMessage: LocalizedStringResource? = nil, onRetry: (() -> Void)? = nil) {
        _report = State(initialValue: report)
        self.fallbackMessage = fallbackMessage
        self.onRetry = onRetry
    }

    private var supportText: String { // l10n:content — technical support report
        let version = AppVersionIdentity.current
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if os(tvOS)
        let platform = "tvOS"
        #elseif os(iOS)
        let platform = "iOS"
        #else
        let platform = "macOS"
        #endif
        return report.supportText
            + "\napp_version=\(version.displayVersion)\napp_build=\(version.build)"
            + "\nplatform=\(platform)\nos_version=\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }

    @ViewBuilder
    private var reportContent: some View {
        #if os(tvOS)
        let lines = supportText.split(separator: "\n", omittingEmptySubsequences: false)
        let blockSize = 6
        let starts = Array(stride(from: 0, to: lines.count, by: blockSize))
        VStack(alignment: .leading, spacing: 12) {
            ForEach(starts, id: \.self) { start in
                reportBlock(lines[start..<min(start + blockSize, lines.count)].joined(separator: "\n"))
                    .focusable()
                    .accessibilityIdentifier(start == 0 ? "playback-diagnostic-report" : "playback-diagnostic-report-\(start)")
            }
        }
        .focusSection()
        #else
        reportBlock(supportText)
            #if os(iOS)
            .textSelection(.enabled)
            #endif
            .accessibilityIdentifier("playback-diagnostic-report")
        #endif
    }

    private func reportBlock(_ text: String) -> some View {
        Text(verbatim: text)
            #if os(tvOS)
            .font(.system(.body, design: .monospaced))
            #else
            .font(.system(.callout, design: .monospaced))
            #endif
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 18))
    }

    public var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    DiagnosticErrorSummary(report: report, fallbackMessage: fallbackMessage)
                        .padding(.bottom, 24)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { actions }
                            .fixedSize(horizontal: true, vertical: false)
                        VStack(spacing: 12) { actions }
                    }
                    if let submission, submission.isConfigured {
                        submission.form(for: report)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(height: expanded ? nil : 0, alignment: .top)
                            .clipped()
                            .opacity(expanded ? 1 : 0)
                            .offset(y: expanded || reduceMotion ? 0 : -12)
                            .disabled(!expanded)
                            .allowsHitTesting(expanded)
                            .accessibilityHidden(!expanded)
                            .padding(.top, expanded ? 24 : 0)
                    } else {
                        Text(SettingsCopy.diagnosticSharingUnavailable).settingsHelperText()
                            .padding(.top, 24)
                    }
                    if case .onDemand(let error, _, _, _, _, _, _) = report,
                       case .playback(let failure) = error,
                       failure.engineFailure != .sourceRefused, failure.engineFailure != .nativeItemFailed,
                       let reason = failure.engineFailure?.message, reason != report.message {
                        Text(reason).font(.callout).foregroundStyle(.secondary)
                    }
                    reportContent.padding(.vertical, 24)
                    Text("Sharing is optional. This report excludes server addresses, credentials, account names, and media titles.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    #if os(iOS)
                    ShareLink(item: supportText) { Label("Share details", systemImage: "square.and.arrow.up") }
                        .plozzActionButton(role: .primary)
                    #endif
                }
                #if os(tvOS)
                .frame(maxWidth: 1_000)
                #else
                .frame(maxWidth: 560)
                #endif
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background { SettingsPageBackground() }
        .tint(palette.primaryText)
        #if os(iOS)
        .navigationTitle("Details")
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    @ViewBuilder private var actions: some View {
        if let onRetry {
            Button("Try Again", systemImage: "arrow.clockwise", action: onRetry)
                #if os(tvOS)
                .plozzPageActionButton(role: .secondary)
                #else
                .plozzPageActionButton()
                #endif
                .accessibilityIdentifier("content-failure-retry")
        }
        if submission?.isConfigured == true {
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.36)) {
                    expanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Text("Send Diagnostics")
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
            }
            .plozzPageActionButton(role: .secondary)
            .accessibilityIdentifier("diagnostics-disclosure")
            .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
        }
    }
}

private struct DiagnosticErrorSummary: View {
    let report: PlaybackDiagnosticReport
    let fallbackMessage: LocalizedStringResource?
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(palette.errorText)
                .padding(16)
                .background(palette.errorText.opacity(0.10), in: Circle())
                .accessibilityHidden(true)
            if case .library(let diagnostic) = report, !diagnostic.failures.isEmpty {
                ForEach(Array(diagnostic.failures.enumerated()), id: \.offset) { _, failure in
                    summary(failure.section.title, message: failure.error.userMessage)
                }
            } else {
                summary(title, message: report.message ?? fallbackMessage)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func summary(_ title: LocalizedStringResource, message: LocalizedStringResource?) -> some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            if let message {
                Text(message)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("diagnostic-error-message")
            }
        }
    }

    private var title: LocalizedStringResource {
        switch report {
        case .onDemand: "Playback"
        case .playback: "Live TV"
        case .setup: "Live TV Setup"
        case .seasonEpisodes: "Episodes"
        case .homeSection: "Home"
        case .library: "Library"
        }
    }
}

public struct PlaybackDiagnosticDetailsSheet: View {
    private let report: PlaybackDiagnosticReport
    private let fallbackMessage: LocalizedStringResource?
    private let onRetry: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    public init(report: PlaybackDiagnosticReport, fallbackMessage: LocalizedStringResource? = nil, onRetry: (() -> Void)? = nil) {
        self.report = report
        self.fallbackMessage = fallbackMessage
        self.onRetry = onRetry
    }

    public var body: some View {
        NavigationStack {
            PlaybackDiagnosticDetailsView(report: report, fallbackMessage: fallbackMessage, onRetry: onRetry.map { retry in
                {
                    dismiss()
                    retry()
                }
            })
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
