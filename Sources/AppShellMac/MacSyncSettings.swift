#if os(macOS)
import AppKit
import CloudKit
import CloudSyncRuntime
import CoreModels
import FeatureSyncCloud
import FeatureSyncSetup
import SharedRendering
import SwiftUI
import UniformTypeIdentifiers

struct MacSyncLifecycle: ViewModifier {
    let session: MacSession

    func body(content: Content) -> some View {
        let cloud = session.cloud
        content
            .onChange(of: session.setupInvitations.admission(in: session), initial: true) {
                session.setupInvitations.advance(in: session)
            }
            .sheet(item: session.setupInvitations.presentation(fromSettings: false)) {
                MacSyncSettings.MacSetupSheet(pairing: $0, cloud: cloud)
                    .macAppearance(session.appearance)
            }
            .onDisappear {
                if session.setupInvitations.active?.fromSettings != true { session.setupInvitations.cancel() }
            }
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
                                  sourceNames: { $0.sourceNames }) {
                request, allow in
                if cloud.credentials?.resolvePublicationPermission(request, allow: allow) == true { cloud.schedulePublish() }
                else { session.failure = "Couldn't save sign-in sync permission." }
            }
    }
}

struct MacSetupOptions: View {
    let session: MacSession
    let back: () -> Void

    var body: some View {
        let cloud = session.cloud
        Form {
            Section {
                if cloud.available {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("iCloud Sync", systemImage: "icloud", isOn: Binding(
                            get: { cloud.needsChoice || cloud.enabled }, set: cloud.setEnabled
                        ))
                        .disabled(cloud.starting || cloud.status.isRecovering)
                        Text("Keep profiles and settings in sync across your devices.").foregroundStyle(.secondary)
                        if let problem = cloud.problem { Text(problem) }
                        if cloud.service == nil { Button("Retry", action: cloud.retryAttachment) }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        session.setupInvitations.present(.receive(nil), in: session, fromSettings: false)
                    } label: {
                        HStack {
                            Label("Receive Setup", systemImage: "square.and.arrow.down")
                            Spacer()
                            Image(systemName: "chevron.forward").foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(!session.canPresentDeviceSetup || session.setupInvitations.hasInvitation)
                    Text("Copy a setup once from another device. No iCloud required.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Setup Options").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            } footer: {
                Button("Back", action: back).keyboardShortcut(.cancelAction).macPageControl()
            }
        }
        .formStyle(.grouped)
        .toggleStyle(MacSettingsSwitchStyle())
        .scrollContentBackground(.hidden)
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity)
        .background { MacPageBackground() }
        .macContentScheme()
    }
}

struct MacCloudRestoration: View {
    let cloud: MacCloudSync

    var body: some View {
        let phase = cloud.restoration.phase
        VStack(spacing: 16) {
            if phase == .restoring {
                Text("Welcome back").font(.largeTitle.bold())
            }
            if phase != .unavailable { ProgressView() }
            if phase == .unavailable { Text("Couldn't restore your setup").font(.title2.bold()) }
            else if phase == .stopping { Text("Preparing manual setup…") }
            else {
                switch cloud.restoration.activity {
                case .profilesAndSettings: Text("Restoring profiles and settings…")
                case .servers: Text("Restoring servers…")
                case .liveTVSources: Text("Restoring Live TV sources…")
                case .signingInToServers: Text("Signing in to servers…")
                default:
                    if phase == .restoring { Text("Restoring setup from iCloud…") }
                    else { Text("Checking iCloud…") }
                }
            }
            if phase == .slow || phase == .unavailable {
                HStack {
                    Button("Set up manually", action: cloud.manualSetup)
                    if phase == .unavailable { Button("Retry", action: cloud.retryRestoration).macProviderPrimary() }
                }
                .macPageControl()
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
                Section("One-Time Transfer") {
                    Button("Receive Setup", systemImage: "square.and.arrow.down") { session.setupInvitations.present(.receive(nil), in: session) }
                    Button("Open Setup Invitation…", systemImage: "qrcode.viewfinder") {
                        session.setupInvitations.present(.open, in: session)
                    }
                    if !session.accounts.isEmpty {
                        Button("Send Setup", systemImage: "square.and.arrow.up") { session.setupInvitations.present(.send(nil), in: session) }
                    }
                    ForEach(cloud.offers) { offer in
                        LabeledContent {
                            Button("Review") { session.setupInvitations.present(.send(offer), in: session) }
                        } label: { Text(verbatim: offer.deviceName) }
                    }
                }.disabled(!session.canPresentDeviceSetup || session.setupInvitations.active != nil)
            }
            if cloud.enabled {
                Section("Sync on This Device") {
                    Toggle("Sync Auto-Generated Plozz Channels", isOn: Binding(get: {
                        DeviceSyncCategory.channelSchedules.revision(defaults: cloud.defaults) != "off"
                    }, set: { enabled in
                        DeviceSyncCategory.channelSchedules.setEnabled(enabled, defaults: cloud.defaults)
                        cloud.liveTV?.refreshParticipation()
                        Task { await cloud.syncNow() }
                    })).disabled(busy).macSetting("sync-channel-schedules")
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
                            Button("Use Another Device") { session.setupInvitations.present(.receive(server), in: session) }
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
        .sheet(item: session.setupInvitations.presentation(fromSettings: true)) {
            MacSetupSheet(pairing: $0, cloud: cloud)
        }
        .onDisappear {
            if session.setupInvitations.active?.fromSettings == true { session.setupInvitations.cancel() }
        }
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
            session.setupInvitations.cancel()
            inventory = nil
            breakdown = false
        }
    }

    struct MacSetupSheet: View {
        let pairing: MacSetupPairing
        let cloud: MacCloudSync
        @Environment(\.dismiss) private var dismiss
        @State private var code = ""
        @State private var result: LocalizedStringResource?
        @State private var pickingImage = false
        @State private var imageURL: URL?

        var body: some View {
            let model = pairing.model
            VStack(spacing: 16) {
                if let result {
                    Text(result)
                } else {
                    switch model.phase {
                    case .idle:
                        switch pairing.mode {
                        case .receive: ProgressView()
                        case .open: invitationEntry
                        case .review(let invite):
                            if case .send = invite, !pairing.canExport {
                                Text("Sign in to a server before sending setup.")
                            } else {
                                if case .receive = invite {
                                    Text("Set up this Mac from your other device?")
                                } else {
                                    Text("Send profiles, settings, and supported sign-ins to this device?")
                                }
                                Button("Continue") {
                                    guard invite.isCurrent else { result = "The setup code expired. Try again."; return }
                                    pairing.confirm(invite)
                                }.accessibilityIdentifier("setup-invitation-confirm")
                            }
                        case .send(.some(let offer)):
                            Text(verbatim: offer.deviceName).font(.title2.bold())
                            if let name = offer.requestedServerName {
                                Text("Send the sign-in for \(name) to this device?")
                            } else {
                                Text("Send profiles, settings, and supported sign-ins to this device?")
                            }
                            Button("Send") { pairing.start { await $0.adopt(offer) } }
                                .disabled(!cloud.offers.contains(offer))
                        case .send(nil):
                            MacSetupSender(pairing: pairing, cloud: cloud)
                        }
                    case .waitingForPeer(let code, let invite):
                        if case .review(.receive) = pairing.mode {
                            ProgressView("Check your other device.")
                        } else {
                            MacSetupQR(value: invite.encoded())
                            Text("Or enter this code on your other device.")
                            Text(verbatim: SyncPairingCode.grouped(code)).font(.largeTitle.monospaced())
                        }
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
                            guard !pairing.cancelled, model.canSend else { close(); return }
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
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
            .multilineTextAlignment(.center)
            .frame(width: 360).padding(24)
            .task {
                guard !Task.isCancelled, !pairing.cancelled, model.canSend else { close(); return }
                switch pairing.mode {
                case .receive:
                    await model.startReceiving(requestedAccountID: pairing.server?.id, requestedServerName: pairing.server?.serverName)
                case .send(nil): model.startDiscovery(offeringSetup: true)
                default: break
                }
            }
            .onChange(of: model.canSend) {
                if !model.canSend { close() }
            }
            .onDisappear { pairing.cancel() }
        }

        private func close() {
            pairing.cancel()
            dismiss()
        }

        private var invitationEntry: some View {
            VStack(spacing: 12) {
                TextField("Setup Link", text: $code)
                HStack {
                    Button("Open QR Image…") { pickingImage = true }
                    Button("Continue") {
                        guard let invite = MacSetupInvitation(code) else {
                            result = "That doesn't look like a Plozz setup link."
                            return
                        }
                        pairing.mode = .review(invite)
                    }.disabled(code.isEmpty)
                }
                if imageURL != nil { ProgressView() }
                if !pairing.fromSettings {
                    Button("Show Setup Code") {
                        pairing.mode = .receive(nil)
                        pairing.start { await $0.startReceiving() }
                    }
                }
            }
            .disabled(imageURL != nil)
            .fileImporter(isPresented: $pickingImage, allowedContentTypes: [.image]) { selection in
                do { imageURL = try selection.get() }
                catch CocoaError.userCancelled { return }
                catch { result = "Couldn’t open this file." }
            }
            .task(id: imageURL) {
                guard let imageURL else { return }
                do {
                    let invite = try await MacSetupInvitation.readQR(from: imageURL)
                    guard !Task.isCancelled, !pairing.cancelled, pairing.model.canSend else { return }
                    pairing.mode = .review(invite)
                } catch is CancellationError { return }
                catch { result = "That doesn't look like a Plozz setup code." }
            }
        }
    }
}

private struct MacSetupSender: View {
    let pairing: MacSetupPairing
    let cloud: MacCloudSync
    @State private var code = ""

    var body: some View {
        let model = pairing.model
        VStack(spacing: 16) {
            Text("Send Setup").font(.title2.bold())
            Text("Send profiles, settings, and supported sign-ins to your other device.")
            if model.discoveryDenied {
                Text("Allow Local Network access in System Settings, then try again.")
            } else if model.sourceInviteExpired {
                Button("Refresh Code") { model.startDiscovery(offeringSetup: true) }
            } else if let receiver = model.sourceReceiver {
                Text(verbatim: receiver.displayName)
                Button("Send") { pairing.start { await $0.sendToSourceReceiver(receiver) } }
            } else if let source = model.sourceInvite {
                MacSetupQR(value: source.encoded())
            }
            if model.sourceReceiver == nil {
                if !model.nearbyDevices.isEmpty {
                    ScrollView {
                        VStack {
                            ForEach(model.nearbyDevices) { device in
                                Button { send(to: device) } label: {
                                    Text(verbatim: "\(device.displayName) · \(SyncPairingCode.grouped(device.serviceName))")
                                }
                            }
                        }
                    }.frame(height: min(96, CGFloat(model.nearbyDevices.count) * 32))
                }
                HStack {
                    TextField("Enter Code", text: $code)
                    Button("Send") { send(to: nil) }.disabled(code.isEmpty)
                }
            }
        }
    }

    private func send(to device: DiscoveredPairingDevice?) {
        let name = device?.serviceName ?? SyncPairingCode.normalize(code)
        pairing.start { model in
            if let offer = cloud.setup?.discoverRendezvousTargets().first(where: { $0.serviceName == name }) {
                await model.adopt(offer)
            } else if let device {
                await model.pair(with: device)
            } else {
                await model.send(code: name)
            }
        }
    }
}

struct MacSetupQR: View {
    let value: String

    var body: some View {
        QRCodeView(value)
            .frame(width: 200, height: 200)
            .padding(16).background(.white, in: .rect(cornerRadius: 14))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Scan QR Code")
    }
}
#endif
