#if canImport(SwiftUI)
import CoreModels
import CoreUI
import MDBListService
import SwiftUI

public struct MDBListHistoryActions {
    let makeEnrollment: @MainActor () -> TrackerHistoryImportSession
    let makeTransfer: @MainActor () -> TrackerHistoryImportSession

    public init(
        makeEnrollment: @escaping @MainActor () -> TrackerHistoryImportSession,
        makeTransfer: @escaping @MainActor () -> TrackerHistoryImportSession
    ) {
        self.makeEnrollment = makeEnrollment
        self.makeTransfer = makeTransfer
    }
}

public struct MDBListSettingsContent: View {
    private let service: MDBListService
    private let namespace: String?
    private let history: MDBListHistoryActions?
    @Environment(\.mdbListService) private var activeService

    public init(
        service: MDBListService,
        history: MDBListHistoryActions? = nil
    ) {
        self.service = service
        namespace = service.namespace
        self.history = history
    }

    public var body: some View {
        if activeService === service, service.namespace == namespace {
            if case .connected = service.phase, let connection = service.connectionID {
                MDBListConnectedSettings(service: service, connection: connection, history: history)
                    .id(connection)
            }
            MDBListAccountSettings(service: service, namespace: namespace)
                .id(namespace)
        } else {
            ContentUnavailableView("Setting unavailable", systemImage: "link")
        }
    }
}

struct MDBListWatchlistSettings: View {
    @Binding var isEnabled: Bool
    @State private var confirming = false

    var body: some View {
        SettingsSectionGroup {
            Toggle("Sync watchlist", isOn: Binding(
                get: { isEnabled },
                set: { enabled in
                    if enabled { confirming = true }
                    else { isEnabled = false }
                }
            ))
            .settingsSearchAnchor("mdblist-watchlist")
            .accessibilityIdentifier("mdblist.watchlist")
        } footer: {
            Text("Changes in Plozz and MDBList update both watchlists.")
        }
        .alert("Sync watchlist?", isPresented: $confirming) {
            Button("Enable sync") { isEnabled = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All titles you’ve added to your watchlist in Plozz will sync with MDBList.")
        }
    }
}

private struct MDBListConnectedSettings: View {
    let service: MDBListService
    let connection: String
    let history: MDBListHistoryActions?
    @Environment(PlaybackSettingsModel.self) private var playback: PlaybackSettingsModel?
    @State private var refresh = MDBListCatalogOperation()

    var body: some View {
        MDBListWatchlistSettings(isEnabled: Binding(
            get: { service.isWatchlistEnabled },
            set: { enabled in
                guard service.connectionID == connection, service.permitsTracking() else { return }
                service.setWatchlistEnabled(enabled)
            }
        ))
        SettingsSectionGroup {
            Toggle("Track playback", isOn: Binding(
                get: { service.isTrackingEnabled },
                set: { if service.connectionID == connection { service.setTrackingEnabled($0) } }
            ))
            .settingsSearchAnchor("tracker-enabled-mdblist")
            .accessibilityIdentifier("mdblist.enabled")
        } footer: {
            Text("Send progress and watched or unwatched changes to MDBList. Plozz marks movies and episodes watched at 90%. Turn this off if a server plugin already reports playback.")
        }
        if service.isTrackingEnabled, let activation = service.historyActivationID {
            if let history {
                TrackerHistorySyncLink(makeSession: history.makeEnrollment).id(activation)
            }
            if playback?.settings.trackerOnlyWatchHistory != true,
               history != nil || service.makeHistoryExport != nil {
                SettingsSectionGroup {
                    if let history {
                        SettingsPageLink {
                            MDBListTransferDestination(connection: connection, activation: activation) {
                                TrackerHistoryImportView(makeSession: history.makeTransfer)
                            }
                        } label: {
                            SettingsDisclosureLabel { Text("Compare watch history") }
                        }
                        .settingsActionRow()
                    }
                    if let export = service.makeHistoryExport {
                        SettingsPageLink {
                            MDBListTransferDestination(connection: connection, activation: activation) {
                                TrackerHistoryExportView(
                                    summary: "Copies watched movies and episodes, without adding repeat plays.",
                                    libraryKinds: [.movie, .series], makeSession: export
                                )
                            }
                        } label: {
                            SettingsDisclosureLabel { Text("Export server history") }
                        }
                        .settingsActionRow()
                    }
                } footer: {
                    Text("Review changes before importing from MDBList or exporting to it.")
                }
            }
        }
        SettingsSectionGroup {
            Button("Refresh lists") {
                refresh.run(service, connection: connection) { client in
                    try await client.refreshLists()
                    await service.expirePublicLists()
                } apply: { _ in
                    NotificationCenter.default.post(name: .mdbListCatalogDidChange, object: nil)
                }
            }
            .settingsActionRow()
            .settingsSearchAnchor("mdblist-refresh")
            .accessibilityIdentifier("mdblist.refresh")
            .disabled(refresh.running)
            MDBListCatalogStatus(operation: refresh)
        } footer: {
            Text("Home reuses list data for up to a day. Refresh to check for changes now.")
        }
        .onDisappear { refresh.cancel() }
    }
}

// A TV Settings page can outlive the account row that pushed it.
private struct MDBListTransferDestination<Content: View>: View {
    let connection: String
    let activation: String
    @ViewBuilder let content: () -> Content
    @Environment(\.mdbListService) private var activeService

    var body: some View {
        if let activeService, activeService.connectionID == connection, activeService.historyActivationID == activation {
            content()
        } else {
            ContentUnavailableView("Setting unavailable", systemImage: "link")
        }
    }
}

private struct MDBListAccountSettings: View {
    let service: MDBListService
    let namespace: String?
    @Environment(\.openURL) private var openURL
    @State private var browserOpenFailed = false
    @State private var confirmingReconnect = false
    @State private var confirmingDisconnect = false
    @State private var operation: Operation?
    private enum Operation: Equatable { case retry, disconnect(UInt64) }

    private static let targets = SettingsSearchCatalog.targets(on: .mdbList)

    var body: some View {
        SettingsSectionGroup("Account") {
            switch service.phase {
            case .unknown, .savingConnection:
                ProgressView("Checking connection…")
            case .unavailable:
                Text("This tracker isn't configured in this build.")
            case .disconnected:
                connectButton
            case .authorizing:
                ProgressView("Waiting for approval…")
                cancelButton
            case let .connecting(code, url, expiresAt):
                #if os(tvOS)
                DeviceCodeConnectingView(
                    serviceName: "MDBList", userCode: code, verificationURL: url,
                    expiresAt: expiresAt, codeLifetime: service.codeLifetime,
                    onCancel: { service.cancelConnect() },
                    verificationURLComplete: service.verificationURLComplete?.absoluteString ?? url
                )
                #else
                ConnectionCodeView(code)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity)
                if let destination = service.verificationURLComplete {
                    Button {
                        openApproval(destination)
                    } label: {
                        Label("Open MDBList", systemImage: "safari")
                    }
                    .settingsActionRow()
                }
                if browserOpenFailed {
                    Text("Couldn’t open the browser. Enter the code at mdblist.com/oauth/device/.")
                } else {
                    Text("Waiting for approval…")
                }
                cancelButton
                #endif
            case let .connected(username):
                TrackerConnectedStatus(username: username)
                    .settingsSearchAnchor("mdblist-account")
                disconnectButton
            case let .error(message):
                Text(message).plozzForeground(.secondary)
                if service.hasSavedConnection {
                    recoveryRows(canReconnect: true)
                } else {
                    connectButton
                }
            case let .syncError(message, canReconnect):
                Text(message).plozzForeground(.secondary)
                recoveryRows(canReconnect: canReconnect)
            }
        } footer: {
            if case .connecting = service.phase {
                Text("Approving the code gives Plozz read and write access to your MDBList account and starts playback tracking.")
            }
        }
        .disabled(operation != nil)
        .confirmationDialog("Reconnect MDBList for this profile?", isPresented: $confirmingReconnect, titleVisibility: .visible) {
            Button("Reconnect MDBList", role: .destructive) { service.connect() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Reconnecting starts playback tracking and gives Plozz read and write access to your MDBList account, including lists, ratings, collection and watch history.")
        }
        .confirmationDialog("Disconnect MDBList?", isPresented: $confirmingDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { operation = .disconnect(service.connectionRevision) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This stops syncing for this profile. Lists and history stay on MDBList.")
        }
        .task(id: operation) {
            guard let operation, service.namespace == namespace, !Task.isCancelled else { return }
            defer { self.operation = nil }
            switch operation {
            case .retry: await service.refreshStatus()
            case let .disconnect(revision):
                if service.connectionRevision == revision { await service.disconnect() }
            }
        }
        .onChange(of: service.phase) { _, _ in
            confirmingReconnect = false
            confirmingDisconnect = false
            browserOpenFailed = false
        }
    }

    #if os(iOS)
    private func openApproval(_ destination: URL) {
        guard service.namespace == namespace, service.permitsTracking(),
              service.verificationURLComplete == destination, case .connecting = service.phase else { return }
        browserOpenFailed = false
        openURL(destination) { accepted in
            guard service.verificationURLComplete == destination else { return }
            browserOpenFailed = !accepted
        }
    }
    #endif

    private var connectButton: some View {
        Button("Connect MDBList") { service.connect() }
            .settingsActionRow()
            .accessibilityIdentifier("mdblist.connect")
            .settingsSearchAnchor("mdblist-account", fallbackFor: Self.targets)
    }

    @ViewBuilder private func recoveryRows(canReconnect: Bool) -> some View {
        Button("Retry") { operation = .retry }
            .settingsActionRow()
            .settingsSearchAnchor("mdblist-account", fallbackFor: Self.targets)
        if canReconnect {
            Button("Reconnect MDBList") { confirmingReconnect = true }
                .settingsActionRow()
        }
        disconnectButton
    }

    private var cancelButton: some View {
        Button("Cancel", role: .cancel) { service.cancelConnect() }
            .settingsActionRow()
    }

    private var disconnectButton: some View {
        Button("Disconnect", role: .destructive) { confirmingDisconnect = true }
            .settingsActionRow()
            .accessibilityIdentifier("mdblist.disconnect")
    }
}
#endif
