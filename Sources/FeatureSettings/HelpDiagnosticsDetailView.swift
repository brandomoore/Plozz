#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreNetworking
import CoreUI

struct HelpDiagnosticsDetailView: View {
    @Environment(\.episodeRailDiagnostics) private var episodeDiagnostics
    let appVersion: String
    let appBuild: String
    let repoURL: String
    let accounts: [Account]
    @Bindable var diagnostics: DiagnosticsSettingsModel
    @Bindable var crashReporting: CrashReportingSettingsModel
    @State private var showingSharedData = false
    let crashReportingConfigured: Bool

    private static let feedbackEmail = "feedback@plozz.app"

    private var report: DiagnosticsReport {
        DiagnosticsReport(
            appVersion: appVersion,
            appBuild: appBuild,
            providers: providerSummary,
            repoURL: repoURL,
            recentLogTail: PlozzLog.privacyFilteredLogText(entries: PlozzLog.recentEntries(limit: 8)),
            marketingVersion: AppVersionIdentity.current.marketingVersion,
            episodeRail: episodeDiagnostics?.lastSelection
        )
    }

    private var providerSummary: String {
        let names = accounts.map { $0.server.provider.displayName }
        var seen = Set<String>()
        let distinct = names.filter { seen.insert($0).inserted }
        return distinct.isEmpty ? "none" : distinct.joined(separator: ", ")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                #if os(tvOS)
                SettingsPageHeader("Help & Diagnostics")
                #endif
                reportPanel
                    .settingsWorkspaceEntry()
                sendDiagnosticsPanel
                crashReportingPanel
                diagnosticsPanel
                recentActivityPanel
            }
            .frame(maxWidth: 1200, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
            .padding(.vertical, 40)
        }
        .scrollClipDisabled()
    }

    // MARK: - Report a Problem

    private var reportPanel: some View {
        FocusableSettingsPanel(title: "Report a Problem") {
            VStack(alignment: .leading, spacing: 20) {
                Text("Scan the code or go to the link to submit a GitHub issue.")
                    .font(.callout)
                    .plozzForeground(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(alignment: .top, spacing: 36) {
                    VStack(alignment: .leading, spacing: 12) {
                        infoRow("GitHub", report.newIssueShortURL)
                        infoRow("Email", Self.feedbackEmail)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(spacing: 12) {
                        SettingsQRCode(string: report.newIssueURLString, correctionLevel: .low, centerMark: nil)
                            .frame(width: 360, height: 360)
                        Text("Scan to report\na bug")
                            .font(.caption)
                            .multilineTextAlignment(.center)
                            .plozzForeground(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - Send to Developer (surfaced here so it's discoverable, not buried)

    private var sendDiagnosticsPanel: some View {
        SendDiagnosticsCard(
            sharingEnabled: $crashReporting.isEnabled,
            isConfigured: crashReportingConfigured
        )
    }

    // MARK: - Crash reporting

    private var crashReportingPanel: some View {
        SettingsPanel {
            Toggle(isOn: $crashReporting.isEnabled) { Text(SettingsCopy.shareDiagnostics) }
                .toggleStyle(SettingsSwitchToggleStyle())
                .accessibilityIdentifier("diagnostics-sharing-toggle")
                .disabled(!crashReportingConfigured).settingsSearchAnchor("diagnostic-sharing")
            Text(SettingsCopy.communityDisclosure)
            Button("View Shared Data") { showingSharedData = true }
                .plozzSheet(isPresented: $showingSharedData) {
                    DiagnosticsInformationView()
                }
        }
    }

    // MARK: - Diagnostics controls

    private var diagnosticsPanel: some View {
        SettingsPanel(title: "Diagnostics") {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Playback Diagnostics Overlay", isOn: $diagnostics.settings.isEnabled)
                    .toggleStyle(SettingsSwitchToggleStyle()).settingsSearchAnchor("playback-diagnostics-overlay")
                Text("Shows codec, bitrate, buffer, and memory during playback.")
                    .font(.footnote)
                    .plozzForeground(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle(
                    "Home Performance Overlay",
                    isOn: $diagnostics.settings.homePerformanceOverlayEnabled
                )
                .toggleStyle(SettingsSwitchToggleStyle()).settingsSearchAnchor("home-performance-overlay")
                Text("Shows FPS, hitches, and thermal state on Home.")
                    .font(.footnote)
                    .plozzForeground(.secondary)
            }
        }
    }

    // MARK: - Recent activity (read-only, redacted) — opens its own page
    private var recentActivityPanel: some View {
        SettingsPanel(
            footer: "Recent app logs are stored on this Apple TV. You can choose to share them when reporting a problem."
        ) {
            SettingsRouteLink(value: SettingsRoute.recentActivity) {
                SettingsRowLabel(icon: "list.bullet.rectangle", title: "Recent Activity") {
                    Text("The latest app log lines from this Apple TV")
                        .font(.subheadline)
                        .settingsRowSecondary()
                        .lineLimit(1)
                } trailing: {
                    HStack(spacing: 16) {
                        Text(recentActivityCountLabel)
                            .font(.subheadline)
                            .settingsRowSecondary()
                            .lineLimit(1)
                        Image(systemName: "chevron.forward")
                            .font(.caption.weight(.semibold))
                            .settingsRowSecondary()
                    }
                }
            }
            .buttonStyle(SettingsFocusButtonStyle())
        }
    }

    private var recentActivityCountLabel: LocalizedStringResource {
        let count = PlozzLog.recentEntries(limit: 500).count
        guard count > 0 else { return "None yet" }
        return "\(count) lines"
    }

    private func infoRow(_ label: String, _ value: String) -> some View {   // l10n:content — diagnostic row label, developer-facing
        HStack(spacing: 16) {
            Text(label)
                .plozzForeground(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: 150, alignment: .leading)
            Text(value)
            Spacer(minLength: 0)
        }
        .font(.headline)
    }
}

#endif
