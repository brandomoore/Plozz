#if canImport(SwiftUI)
import CoreModels
#if os(macOS)
import SharedRendering
#else
import CoreUI
#endif
import PublicMetaDBService
import SwiftUI

#if !os(macOS)
/// Keep the credential-bearing QR payload separate from its human-readable website.
package struct TrackerPhoneEntryPanel<Controls: View>: View {
    package init(instruction: LocalizedStringKey?, qrPayload: String?, website: String, @ViewBuilder controls: () -> Controls) {
        self.instruction = instruction
        self.qrPayload = qrPayload
        self.website = website
        self.controls = controls()
    }
    let instruction: LocalizedStringKey?
    let qrPayload: String?
    let website: String
    @ViewBuilder let controls: Controls

    package var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let instruction {
                Text(instruction)
                    .font(.callout)
                    .plozzForeground(.secondary)
            }
            HStack(alignment: .center, spacing: 32) {
                if let qrPayload {
                    QRCodeView(qrPayload)
                        .frame(width: 160, height: 160)
                        .padding(10)
                        .background(.white, in: RoundedRectangle(cornerRadius: PlozzTheme.Metrics.Radius.control))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("QR code")
                        .accessibilityAddTraits(.isImage)
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: website)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    controls
                }
            }
        }
    }
}
#endif

private struct PublicMetaDBTrackingRows: View {
    let service: PublicMetaDBService
    let makeHistoryImport: (@MainActor () -> TrackerHistoryImportSession)?

    var body: some View {
        TrackerActivationRow(tracker: service, trackerID: "publicmetadb", fallbackTargets: ["publicmetadb-account"])
        if let issue = service.playbackConsent?.lastFailure {
            PublicMetaDBPlaybackFailure(failure: issue)
        }
        if service.trackerEnabled, let makeHistoryImport {
            TrackerHistorySyncLink(makeSession: makeHistoryImport)
                .id(service.historyActivationID)
        }
    }
}

public struct PublicMetaDBSettingsContent: View {
    private let service: PublicMetaDBService
    private let makeHistoryImport: (@MainActor () -> TrackerHistoryImportSession)?
    @State private var key = ""
    @State private var confirmingDisconnect = false
    @State private var confirmingReplacement = false
    @State private var operation: Task<Void, Never>?
    @State private var storageError: AppError?
    @State private var showingEntry = false

    public init(
        service: PublicMetaDBService, makeHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil
    ) {
        self.service = service
        self.makeHistoryImport = makeHistoryImport
    }

    public var body: some View {
        if !showingEntry, service.phase == .connected, let connectionID = service.connectionID {
            PublicMetaDBTrackingRows(service: service, makeHistoryImport: makeHistoryImport)
                .id(connectionID)
        }
        SettingsSectionGroup("Account") {
            #if !os(macOS)
            if !service.hasSavedKey, service.phase == .disconnected, !showingEntry {
                Text("Connect to send movie and episode playback to PublicMetaDB.")
                    .plozzForeground(.secondary)
            }
            #endif
            if !showingEntry && (service.phase != .disconnected || service.hasSavedKey) {
                PublicMetaDBConnectionStatus(phase: service.phase)
            }
            if showingEntry {
                PublicMetaDBKeyEntryView(
                    service: service, key: $key,
                    onConnect: connectManually, onRetry: startPairing, onCancel: cancelEntry
                )
            } else {
                Button(service.hasSavedKey ? "Replace API key" : "Connect PublicMetaDB") {
                    if service.hasSavedKey { confirmingReplacement = true }
                    else { beginEntry() }
                }
                .settingsActionRow()
                .disabled(service.phase == .connecting)
                .accessibilityIdentifier("publicmetadb.pair")
                .settingsSearchAnchor(
                    service.hasSavedKey ? "publicmetadb-replace" : "publicmetadb-account",
                    fallbackFor: service.hasSavedKey ? [] : Self.searchTargets
                )
            }
            if !showingEntry, service.hasSavedKey, service.phase != .connected, service.phase != .connecting {
                Button("Retry saved connection") {
                    operation?.cancel()
                    operation = Task { await service.refreshStatus() }
                }
                .settingsActionRow()
                .settingsSearchAnchor("publicmetadb-account", fallbackFor: Self.searchTargets)
            }
            if service.hasSavedKey {
                Button("Disconnect", role: .destructive) { confirmingDisconnect = true }
                    .settingsActionRow()
            }
        }
        .confirmationDialog("Replace this profile's PublicMetaDB API key?", isPresented: $confirmingReplacement) {
            Button("Replace API key", role: .destructive, action: beginEntry)
            Button("Cancel", role: .cancel) {}
        } message: {
            #if os(macOS)
            Text("Replaces this profile’s key on this Mac. The old key stays valid on PublicMetaDB.")
            #else
            Text("Replaces the key on this profile’s synced devices. The old key stays valid on PublicMetaDB.")
            #endif
        }
        .confirmationDialog("Disconnect PublicMetaDB?", isPresented: $confirmingDisconnect) {
            Button("Disconnect", role: .destructive) {
                do { try service.disconnect() }
                catch { storageError = .unknown("Could not remove the saved PublicMetaDB key.") }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            #if os(macOS)
            Text("Removes this profile’s key from this Mac. Your history stays intact. To revoke the key, use PublicMetaDB.")
            #else
            Text("Removes the key from this profile’s synced devices. Your history stays intact. To revoke the key, use PublicMetaDB.")
            #endif
        }
        .alert("PublicMetaDB", isPresented: Binding(
            get: { storageError != nil }, set: { if !$0 { storageError = nil } }
        )) {
            Button("OK", role: .cancel) { storageError = nil }
        } message: {
            if let storageError { Text(storageError.userMessage) }
        }
        .onChange(of: service.connectionID) { _, _ in
            key = ""
            confirmingReplacement = false
            confirmingDisconnect = false
        }
        .onChange(of: service.phase) { _, phase in
            if phase == .connected {
                key = ""
                showingEntry = false
            }
        }
        .onChange(of: service.profileNamespace) { _, _ in
            cancelEntry()
            confirmingReplacement = false
            confirmingDisconnect = false
        }
        .onDisappear {
            cancelEntry()
        }
    }

    private static let searchTargets = SettingsSearchCatalog.targets(on: .publicMetaDB)

    private func beginEntry() {
        key = ""
        showingEntry = true
        #if os(tvOS)
        startPairing()
        #endif
    }

    private func startPairing() {
        operation?.cancel()
        operation = Task {
            guard !Task.isCancelled else { return }
            await service.connectUsingBrowser()
        }
    }

    private func connectManually() {
        let candidate = key
        operation?.cancel()
        operation = Task { await service.connect(key: candidate) }
    }

    private func cancelEntry() {
        let restoreStatus = showingEntry && (service.hasSavedKey || service.phase != .disconnected)
            && service.phase != .connected && service.phase != .credentialChangeFailed
        let namespace = service.profileNamespace
        operation?.cancel()
        service.browserPairing.cancel()
        showingEntry = false
        key = ""
        if restoreStatus {
            operation = Task {
                guard !Task.isCancelled, service.profileNamespace == namespace else { return }
                await service.refreshStatus()
            }
        }
    }
}

public struct PublicMetaDBKeyEntryView: View {
    public init(service: PublicMetaDBService, key: Binding<String>, onConnect: @escaping () -> Void,
                onRetry: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.service = service
        _key = key
        self.onConnect = onConnect
        self.onRetry = onRetry
        self.onCancel = onCancel
    }
    let service: PublicMetaDBService
    @Binding var key: String
    let onConnect: () -> Void
    let onRetry: () -> Void
    let onCancel: () -> Void
    #if os(tvOS)
    @Environment(\.isEnabled) private var isEnabled
    @State private var manual = false
    private enum EntryFocus { case manualAction, key }
    @FocusState private var entryFocus: EntryFocus?
    #endif

    public var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: SettingsFormMetrics.controlSpacing) {
            if manual {
                keyField.focused($entryFocus, equals: .key)
                statusRows
                HStack(spacing: 16) { actions }
            } else {
                websiteEntry
                HStack(spacing: 16) {
                    Button("Enter API key manually") {
                        service.switchToManualKeyEntry()
                        manual = true
                    }
                    .plozzActionButton()
                    .disabled(service.phase == .connecting)
                    .focused($entryFocus, equals: .manualAction)
                    .accessibilityIdentifier("publicmetadb.pair.manual")
                    cancelButton.plozzActionButton(role: .secondary)
                }
            }
        }
        .focusSection()
        .task(id: manual) {
            await Task.yield()
            guard !Task.isCancelled, isEnabled else { return }
            entryFocus = manual ? .key : .manualAction
        }
        #else
        keyField
        statusRows
        actions
        #endif
    }

    #if os(tvOS)
    private var websiteEntry: some View {
        let pairing = service.browserPairing
        return TrackerPhoneEntryPanel(
            instruction: pairing.challenge == nil ? nil : "Scan to enter your API key, or visit:",
            qrPayload: pairing.challenge?.url.absoluteString, website: "plozz.app/pmdb"
        ) {
            if let challenge = pairing.challenge {
                HStack {
                    Text("Pairing code").plozzForeground(.secondary)
                    Text(verbatim: challenge.displayCode)
                        .font(.headline.monospaced())
                        .accessibilityIdentifier("publicmetadb.pair.code")
                }
                .lineLimit(1)
            } else if pairing.isStarting {
                ProgressView("Loading QR code…")
            }
            statusRows
            if !pairing.isActive && service.phase != .connecting {
                Button("Try again", action: onRetry)
                    .accessibilityIdentifier("publicmetadb.pair.retry")
            }
        }
    }
    #endif

    private var keyField: some View {
        SecureField("API key", text: $key)
            #if !os(macOS)
            .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()
            .accessibilityIdentifier("publicmetadb.key")
    }

    @ViewBuilder private var statusRows: some View {
        if case .failed(let error) = service.phase { Text(error.userMessage) }
        if service.phase == .credentialChangeFailed {
            Text("Connection change failed. Retry before closing the app.")
        }
        if case .pairingFailed(let error) = service.phase {
            Text(error.userMessage).accessibilityIdentifier("publicmetadb.pair.error")
        }
        if service.phase == .connecting { ProgressView("Checking API key…") }
    }

    @ViewBuilder private var actions: some View {
        Button("Connect", action: onConnect)
            .settingsActionRow()
            .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || service.phase == .connecting)
            .accessibilityIdentifier("publicmetadb.connect")
        cancelButton
    }

    private var cancelButton: some View {
        Button("Cancel", role: .cancel, action: onCancel)
            .settingsActionRow()
            .accessibilityIdentifier("publicmetadb.pair.cancel")
    }
}

package struct PublicMetaDBConnectionStatus: View {
    package init(phase: PublicMetaDBService.Phase) {
        self.phase = phase
    }
    let phase: PublicMetaDBService.Phase
    package var text: Text {
        switch phase {
        case .disconnected: Text("Not connected")
        case .connecting: Text("Checking API key…")
        case .connected: Text("Connected")
        case .failed(let error): Text(error.userMessage)
        case .pairingFailed(let error): Text(error.userMessage)
        case .credentialChangeFailed: Text("Connection change failed. Retry before closing the app.")
        }
    }
    package var body: some View {
        Group {
            if phase == .connected {
                TrackerConnectedStatus()
            } else {
                HStack {
                    if phase == .connecting { ProgressView() }
                    text
                }
            }
        }
        .accessibilityIdentifier("publicmetadb.status")
    }
}
#endif
