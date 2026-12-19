#if os(macOS)
import AppKit
import CloudKit
import CloudSyncRuntime
import CoreModels
import FeatureSyncCloud
import FeatureSyncSetup
import SharedRendering
import SwiftUI

struct MacSyncLifecycle: ViewModifier {
    let session: MacSession

    func body(content: Content) -> some View {
        let cloud = session.cloud
        content
            .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
                Task { await cloud.foreground() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSUbiquitousKeyValueStore.didChangeExternallyNotification)) { _ in
                if cloud.enabled { cloud.refreshPending() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: cloud.defaults)) { _ in
                cloud.schedulePublish(defaultsOnly: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: .plozzLiveTVPortableStateDidChange)) { _ in
                cloud.schedulePublish()
            }
            .onReceive(NotificationCenter.default.publisher(for: .plozzLiveTVPlaybackIdentityDidBecomeIdle)) { _ in
                cloud.schedulePublish()
            }
            .onReceive(NotificationCenter.default.publisher(for: .plozzTrackerTokensDidChangeRemotely)) { _ in
                Task { await cloud.refreshTrackers() }
            }
            .onChange(of: session.roster) { cloud.schedulePublish() }
            .onChange(of: session.accounts) { cloud.schedulePublish() }
            .signInSyncPermission(cloud.credentials?.publicationPermission,
                                  canPresent: cloud.enabled && session.canManageSync && session.player == nil &&
                                      !session.needsSetup && cloud.restoration.phase == .hidden,
                                  sourceNames: { $0.accounts.map { "\($0.server.name) — \($0.userName)" }.joined(separator: "\n") }) {
                request, allow in
                if cloud.credentials?.resolvePublicationPermission(request, allow: allow) == true { cloud.schedulePublish() }
                else { session.failure = "Couldn't save sign-in sync permission." }
            }
    }
}

struct MacCloudOnboarding: View {
    let cloud: MacCloudSync

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "icloud").font(.largeTitle).accessibilityHidden(true)
            Text("iCloud Sync").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text("Keep profiles, settings, watchlist, and supported sign-ins in sync across your devices.")
                .multilineTextAlignment(.center).frame(maxWidth: 400)
            if let problem = cloud.problem { Text(problem) }
            HStack {
                Button("Not now") { cloud.setEnabled(false) }.keyboardShortcut(.cancelAction)
                if cloud.service == nil {
                    Button("Retry", action: cloud.retryAttachment)
                } else {
                    Button("Enable iCloud Sync") { cloud.setEnabled(true) }.macProviderPrimary()
                }
            }.controlSize(.large)
            Text("You can change this in Settings.").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { MacPageBackground() }
    }
}

struct MacCloudRestoration: View {
    let cloud: MacCloudSync

    var body: some View {
        let phase = cloud.restoration.phase
        VStack(spacing: 16) {
            if phase != .unavailable { ProgressView() }
            if phase == .unavailable { Text("Couldn't restore your setup").font(.title2.bold()) }
            else if phase == .stopping { Text("Preparing manual setup…") }
            else {
                switch cloud.restoration.activity {
                case .profilesAndSettings: Text("Restoring profiles and settings…")
                case .servers: Text("Restoring servers…")
                case .liveTVSources: Text("Restoring Live TV sources…")
                case .signingInToServers: Text("Signing in to servers…")
                default: Text("Checking iCloud…")
                }
            }
            if phase == .slow || phase == .unavailable {
                HStack {
                    Button("Set up manually", action: cloud.manualSetup)
                    if phase == .unavailable { Button("Retry", action: cloud.retryRestoration).macProviderPrimary() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { MacPageBackground() }
    }
}

struct MacSyncSettings: View {
    let session: MacSession
    @State private var reset = false
    @State private var erase = false
    @State private var reviewingErasure = false
    @State private var breakdown = false
    @State private var inventory: SyncDataInventory?
    @State private var loadFailed = false
    @State private var refresh = 0
    @State private var pairing: MacSetupPairing?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let cloud = session.cloud
        let status = cloud.status
        let busy = cloud.starting || cloud.syncingManually || status.isRecovering
        Form {
            Section {
                Toggle("iCloud Sync", isOn: Binding(get: { cloud.enabled }, set: cloud.setEnabled))
                    .disabled(busy || cloud.service == nil).macSetting("icloud-sync")
                if cloud.service == nil {
                    Text("iCloud sync is unavailable").foregroundStyle(.secondary)
                    if cloud.available { Button("Retry", action: cloud.retryAttachment) }
                } else if cloud.enabled {
                    HStack {
                        if status.phase == .syncing || busy { ProgressView().controlSize(.small) }
                        Text(status.summary)
                        Spacer()
                        Button("Sync Now") { Task { await cloud.syncNow() } }
                            .disabled(busy || status.phase == .syncing || cloud.restoration.phase != .hidden)
                    }
                }
                if let problem = cloud.problem { Text(problem) }
                if let message = cloud.recoveryMessage { Text(message) }
            } footer: {
                Text("Keep profiles, settings, watchlist, and supported sign-ins in sync across your devices.")
            }
            if cloud.setup != nil {
                Section("Device Setup") {
                    Button("Import Setup", systemImage: "qrcode") { pair(receiving: true) }
                    if !session.accounts.isEmpty {
                        Button("Send Setup", systemImage: "square.and.arrow.up") { pair(receiving: false) }
                    }
                    ForEach(cloud.offers) { offer in
                        LabeledContent {
                            Button("Review") { pair(receiving: false, offer: offer) }
                        } label: { Text(verbatim: offer.deviceName) }
                    }
                }.disabled(busy || session.player != nil || session.busy)
            }
            if cloud.enabled {
                Section("Sync on This Device") {
                    Toggle("Sync Auto-Generated Plozz Channels", isOn: Binding(get: {
                        DeviceSyncCategory.channelSchedules.revision(defaults: cloud.defaults) != "off"
                    }, set: { enabled in
                        DeviceSyncCategory.channelSchedules.setEnabled(enabled, defaults: cloud.defaults)
                        cloud.liveTV?.refreshParticipation()
                        Task { await cloud.syncNow() }
                    })).disabled(busy)
                    if let bridge = cloud.liveTV {
                        Text(bridge.statusSummary(profileID: session.profileID)).foregroundStyle(.secondary)
                    }
                }
            }
            if !cloud.pending.isEmpty {
                Section("Servers to Set Up") {
                    ForEach(cloud.pending) { server in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(verbatim: server.serverName)
                                Text(verbatim: server.userName).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Ignore") { cloud.ignore(server) }
                            Button("Use Another Device") { pair(receiving: true, server: server) }
                            Button("Sign In") {
                                guard session.canManageSync, cloud.pending.contains(server) else { return }
                                openWindow(id: "main")
                                session.signIn(to: server)
                            }
                        }
                    }
                }.disabled(busy || session.player != nil || session.busy)
            }
            if let service = cloud.service {
                Section("Troubleshooting") {
                    if let detail = status.itemsDetail { Text(detail) }
                    if let tag = status.accountTag { LabeledContent("iCloud account", value: "\(tag)…") }
                    if let diagnostic = status.lastDiagnostic { Text(verbatim: diagnostic).textSelection(.enabled) }
                    DisclosureGroup("Sync Data on This Device", isExpanded: $breakdown) {
                        if let inventory {
                            ForEach(inventory.rows) { row in
                                LabeledContent {
                                    Text("\(row.recordCount) records · \(row.payloadBytes, format: .byteCount(style: .file))")
                                } label: { Text(row.category.title) }
                            }
                            Text("\(inventory.pendingUploads) pending uploads · \(inventory.pendingDeletions) pending deletions")
                        } else if loadFailed { Text("Could not load the sync breakdown. Try refreshing.") }
                        else { ProgressView() }
                        Button("Refresh Breakdown") { refresh += 1 }
                    }
                    .disclosureGroupStyle(MacSettingsDisclosureStyle())
                    .task(id: breakdown ? refresh : nil) {
                        guard breakdown else { return }
                        do { inventory = try await service.dataInventory(); loadFailed = false }
                        catch { inventory = nil; loadFailed = true }
                    }
                    Button("Reload From iCloud", systemImage: "arrow.down.circle") {
                        Task { await cloud.recover(.reload) }
                    }.disabled(!cloud.enabled)
                    Button("Reset Sync", systemImage: "arrow.counterclockwise.icloud", role: .destructive) {
                        reset = true
                    }.disabled(!cloud.enabled)
                    Button("Erase Sync Data", systemImage: "trash", role: .destructive) { reviewingErasure = true }
                }.disabled(busy || session.player != nil || session.busy)
            }
        }
        .toggleStyle(MacSettingsSwitchStyle())
        .disabled(!session.canManageSync)
        .sheet(item: $pairing) { MacSetupSheet(pairing: $0, cloud: cloud) }
        .confirmationDialog("Reset synced data?", isPresented: $reset, titleVisibility: .visible) {
            Button("Reset & Re-upload From This Device", role: .destructive) { Task { await cloud.recover(.reset) } }
        } message: { Text("Replaces iCloud data with this device’s copy. Other devices keep their logins.") }
        .sheet(isPresented: $reviewingErasure) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Erase Sync Data").font(.headline)
                Text("This permanently deletes Plozz sync data from iCloud, signs you out, and removes profiles and settings on this Mac.")
                Text("Turn off sync on other devices first so they don't upload their data again.")
                Text("To also erase iCloud Keychain server logins, use Plozz on iPhone or iPad.")
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { reviewingErasure = false }.keyboardShortcut(.cancelAction)
                    Button("Erase Sync Data…", role: .destructive) { erase = true }
                        .disabled(!session.canManageSync || busy || session.busy || session.player != nil)
                }
            }
            .frame(width: 410).padding(24)
            .alert("Erase sync data?", isPresented: $erase) {
                Button("Cancel", role: .cancel) {}
                Button("Erase Data", role: .destructive) {
                    reviewingErasure = false
                    Task { await cloud.recover(.erase) }
                }
            } message: { Text("This cannot be undone. iCloud Sync will stay off on this device.") }
        }
        .onChange(of: status.accountTag) {
            erase = false
            reviewingErasure = false
            reset = false
            pairing = nil
            inventory = nil
            breakdown = false
        }
    }

    private func pair(receiving: Bool, server: SyncedAccountDescriptor? = nil, offer: SyncPairingRendezvous? = nil) {
        do {
            pairing = try MacSetupPairing(model: session.cloud.makePairingModel(), receiving: receiving, server: server, offer: offer)
        } catch { session.cloud.problem = "Setup didn't complete. Please try again." }
    }

    private struct MacSetupPairing: Identifiable {
        let id = UUID()
        let model: SyncSetupPairingModel
        let receiving: Bool
        let server: SyncedAccountDescriptor?
        let offer: SyncPairingRendezvous?
    }

    private struct MacSetupSheet: View {
        let pairing: MacSetupPairing
        let cloud: MacCloudSync
        @Environment(\.dismiss) private var dismiss
        @State private var code = ""
        @State private var result: LocalizedStringResource?

        var body: some View {
            let model = pairing.model
            VStack(spacing: 16) {
                if let result {
                    Text(result)
                } else {
                    switch model.phase {
                    case .idle:
                        if pairing.receiving { ProgressView() }
                        else if let offer = pairing.offer {
                            Text(verbatim: offer.deviceName).font(.title2.bold())
                            if let name = offer.requestedServerName {
                                Text("Send the sign-in for \(name) to this device?")
                            } else {
                                Text("Send profiles, settings, and supported sign-ins to this device?")
                            }
                            Button("Send") { Task { await model.adopt(offer) } }
                                .disabled(!cloud.offers.contains(offer))
                        } else {
                            Text("Send Setup").font(.title2.bold())
                            Text("Send profiles, settings, and supported sign-ins to your other device.")
                            if model.discoveryDenied {
                                Text("Allow Local Network access in System Settings, then try again.")
                            }
                            ForEach(model.nearbyDevices) { device in
                                Button {
                                    Task {
                                        if let offer = cloud.setup?.discoverRendezvousTargets().first(where: { $0.serviceName == device.serviceName }) {
                                            await model.adopt(offer)
                                        } else { await model.pair(with: device) }
                                    }
                                } label: {
                                    Text("\(device.displayName) · \(SyncPairingCode.grouped(device.serviceName))")
                                }
                            }
                            HStack {
                                TextField("Enter Code", text: $code)
                                Button("Send") {
                                    Task {
                                        if let offer = cloud.setup?.discoverRendezvousTargets().first(where: { $0.serviceName == SyncPairingCode.normalize(code) }) {
                                            await model.adopt(offer)
                                        } else { await model.send(code: code) }
                                    }
                                }.disabled(code.isEmpty)
                            }
                        }
                    case .waitingForPeer(let code, _):
                        Text("Enter this code on your other device.")
                        Text(verbatim: SyncPairingCode.grouped(code)).font(.largeTitle.monospaced())
                    case .confirmingSAS(let code):
                        Text("Do the codes match?")
                        Text(verbatim: code).font(.largeTitle.monospacedDigit())
                        HStack {
                            Button("Doesn’t Match") { model.confirmSASMatch(false) }
                            Button("Matches") { model.confirmSASMatch(true) }
                        }
                    case .applying:
                        if let code = model.hostSASCode {
                            Text("Compare this code on your other device.")
                            Text(verbatim: code).font(.largeTitle.monospacedDigit())
                        } else { ProgressView() }
                    case .applied(let transfer):
                        if let server = pairing.server { Text(verbatim: server.serverName) }
                        else { Text("Import profiles, settings, and supported sign-ins from your other device?") }
                        Button("Import") {
                            guard model.canSend else { dismiss(); return }
                            do {
                                let outcome = try cloud.receive(transfer, server: pairing.server)
                                model.recordApplication(outcome)
                                if outcome.isTotalCredentialFailure { result = "Setup didn't complete. Please try again." }
                                else if outcome.isPartialFailure { result = "Some servers still need sign-in." }
                                else { dismiss() }
                            } catch { result = "Setup didn't complete. Please try again." }
                        }
                    case .sent: Text("Setup sent.")
                    case .failed(let message): Text(message)
                    case .connecting, .sending: ProgressView("Setting up your device…")
                    }
                }
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .frame(width: 360).padding(24)
            .task {
                if pairing.receiving {
                    await model.startReceiving(requestedAccountID: pairing.server?.id, requestedServerName: pairing.server?.serverName)
                } else if pairing.offer == nil { model.startDiscovery() }
            }
            .onChange(of: model.canSend) {
                if !model.canSend { dismiss() }
            }
            .onDisappear {
                if pairing.receiving { model.stopReceiving() }
                else { model.stopDiscovery(); model.cancelSending() }
            }
        }
    }
}
#endif
