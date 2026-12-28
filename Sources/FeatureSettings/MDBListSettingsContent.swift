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

private struct MDBListConnectedSettings: View {
    let service: MDBListService
    let connection: String
    let history: MDBListHistoryActions?
    @Environment(PlaybackSettingsModel.self) private var playback: PlaybackSettingsModel?

    var body: some View {
        MDBListConsentSettings(service: service, connection: connection)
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
        MDBListRefreshSettings(service: service, connection: connection)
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
                #elseif os(iOS)
                let destination = service.verificationURLComplete
                VStack(spacing: 28) {
                    MobileAccountLinkInstructions(
                        buttonTitle: "Open MDBList", authorizationURL: destination,
                        manualAddress: "mdblist.com/oauth/device/",
                        browserFailure: "Couldn’t open the browser. Enter the code at mdblist.com/oauth/device/.",
                        code: ServerConnectionCode(code: code, expiresAt: expiresAt, lifetime: service.codeLifetime)
                    ) {
                        service.namespace == namespace && service.permitsTracking()
                            && service.verificationURLComplete == destination && expiresAt > Date()
                    }
                }
                .id(expiresAt)
                .labelStyle(.titleAndIcon)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .settingsIllustratedRow()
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
        }
    }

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
