#if os(iOS) || os(macOS)
import AniListService
import CoreModels
#if os(macOS)
import SharedRendering
#else
import CoreUI
#endif
import MALService
import MDBListService
import SimklService
import SwiftUI
import TraktService
import WetrakrService
import LastFmService
import TrackerRuntime

package struct TrackerAccountContent: View {
    let page: SettingsSearchPage
    let services: TrackerServices
    let makeSession: @MainActor (any TrackerHistorySyncReading) -> TrackerHistoryImportSession

    /// Mac groups a lone connect action with the service introduction. Keep
    /// the same button and search anchor as the regular account section.
    package var showsConnectOnly: Bool {
        #if os(macOS)
        page != .publicMetaDB && services.rowPhase(for: page) == .disconnected
        #else
        false
        #endif
    }

    package init(page: SettingsSearchPage, services: TrackerServices,
                 makeSession: @escaping @MainActor (any TrackerHistorySyncReading) -> TrackerHistoryImportSession) {
        self.page = page
        self.services = services
        self.makeSession = makeSession
    }

    @ViewBuilder package var body: some View {
        if page == .publicMetaDB {
            PublicMetaDBSettingsContent(
                service: services.publicMetaDB, makeHistoryImport: { makeSession(services.publicMetaDB) }
            )
        } else {
            switch page {
            case .trakt:
                account(services.trakt) { TraktSettingsContent(service: services.trakt) }
            case .simkl:
                account(services.simkl) { SimklSettingsContent(service: services.simkl) }
            case .wetrakr:
                account(services.wetrakr) { WetrakrSettingsContent(service: services.wetrakr) }
            #if os(macOS)
            case .mdbList:
                let service = services.mdbList
                if case .connected = service.phase, let connection = service.connectionID {
                    Group {
                        MDBListConsentSettings(service: service, connection: connection)
                        if let activation = service.historyActivationID {
                            TrackerHistorySyncLink { makeSession(service) }.id(activation)
                        }
                        MDBListRefreshSettings(service: service, connection: connection)
                    }
                    .id(connection)
                }
                credentialsSection { MacMDBListAccount(service: service) }
            #endif
            case .anilist:
                account(services.anilist) { AniListSettingsContent(service: services.anilist) }
            case .myanimelist:
                account(services.mal) { MALSettingsContent(service: services.mal) }
            case .lastfm:
                if let music = services.lastfm {
                    if let connection = music.historyConnectionID {
                        TrackerActivationRow(tracker: music, trackerID: "lastfm").id(connection)
                    }
                    credentialsSection { LastFmSettingsContent(service: music) }
                }
            default: EmptyView()
            }
        }
    }

    @ViewBuilder private func account<Content: View>(
        _ tracker: any TrackerHistorySyncReading,
        @ViewBuilder credentials: () -> Content
    ) -> some View {
        if let connection = tracker.historyConnectionID {
            TrackerAccountSettingsRows(tracker: tracker, makeSession: { makeSession(tracker) }).id(connection)
        }

        credentialsSection(content: credentials)
    }

    @ViewBuilder private func credentialsSection<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        #if os(macOS)
        if showsConnectOnly { content() }
        else { SettingsSectionGroup("Account", content: content) }
        #else
        SettingsSectionGroup("Account", content: content)
        #endif
    }
}

#if os(macOS)
private struct MacMDBListAccount: View {
    let service: MDBListService
    @State private var disconnecting: UInt64?
    @State private var confirming = false

    var body: some View {
        Group {
            switch service.phase {
            case .unknown, .savingConnection, .authorizing: loadingStatus
            case .unavailable: unavailableStatus
            case .disconnected:
                Button("Connect MDBList") { if service.permitsTracking() { service.connect() } }
                    .accessibilityIdentifier("mdblist.connect")
                    .settingsSearchAnchor("mdblist-account", fallbackFor: SettingsSearchCatalog.targets(on: .mdbList))
            case let .connecting(code, url, expiry):
                MacTrackerPairing(url: service.verificationURLComplete?.absoluteString ?? url, action: "Open MDBList",
                                  code: code, expiresAt: expiry, lifetime: service.codeLifetime, cancel: service.cancelConnect)
                Text("Approving the code gives Plozz read and write access to your MDBList account and starts playback tracking.")
                    .foregroundStyle(.secondary)
            case let .connected(name):
                connectedStatus(username: name).settingsSearchAnchor("mdblist-account")
                disconnect
            case let .error(message), let .syncError(message, _):
                errorStatus(message)
                Button("Retry") {
                    guard service.permitsTracking() else { return }
                    if service.hasSavedConnection { Task { await service.refreshStatus() } }
                    else { service.connect() }
                }
                if service.hasSavedConnection { disconnect }
            }
        }
        .disabled(disconnecting != nil)
    }

    private var disconnect: some View {
        Button("Disconnect", role: .destructive) { confirming = true }
            .confirmationDialog("Disconnect MDBList?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) { disconnecting = service.connectionRevision }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This stops syncing for this profile. Lists and history stay on MDBList.")
            }
            .task(id: disconnecting) {
                guard let revision = disconnecting else { return }
                defer { disconnecting = nil }
                guard !Task.isCancelled, service.connectionRevision == revision, service.permitsTracking() else { return }
                await service.disconnect()
            }
    }
}
#endif

private struct LastFmSettingsContent: View {
    let service: LastFmService

    var body: some View {
        switch service.phase {
        case .unknown: loadingStatus
        case .unavailable: unavailableStatus
        case .disconnected: connect
        case .connecting(let url, let expiresAt):
            #if os(macOS)
            MacTrackerPairing(url: url, action: "Authorize on Last.fm", expiresAt: expiresAt, cancel: service.cancelConnect)
            #else
            if let destination = URL(string: url) { Link("Authorize on Last.fm", destination: destination) }
            Button("Cancel", role: .cancel) { service.cancelConnect() }.settingsActionRow()
            #endif
        case .connected(let username):
            connectedStatus(username: username)
            Button("Disconnect", role: .destructive) { Task { await service.disconnect() } }.settingsActionRow()
        case .error(let message):
            errorStatus(message)
            connect
        }
    }

    private var connect: some View {
        Button("Connect Last.fm", systemImage: "link", action: service.connect)
            .settingsActionRow().trackerConnectionSearchTarget(.lastfm)
    }
}

private struct TraktSettingsContent: View {
    let service: TraktService
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @State private var browser = TrackerBrowserAuthorization()
    #endif
    @State private var confirmingReconnect = false

    var body: some View {
        Group {
            content
        }
        .confirmationDialog("Reconnect Trakt for this profile?", isPresented: $confirmingReconnect, titleVisibility: .visible) {
            Button("Reconnect Trakt", role: .destructive, action: connect)
            Button("Cancel", role: .cancel) {}
        } message: {
            #if os(macOS)
            Text("Reconnecting replaces this profile’s Trakt connection on this Mac.")
            #else
            Text("Try Retry first. Reconnecting replaces this profile's Trakt connection on all your Plozz devices. Other profiles are not affected.")
            #endif
        }
        .onChange(of: service.phase) { _, _ in
            confirmingReconnect = false
        }
    }

    @ViewBuilder
    private var content: some View {
        switch service.phase {
        case .unknown, .savingConnection:
            loadingStatus
        case .unavailable:
            unavailableStatus
        case .disconnected:
            connectButton
        case .authorizing:
            loadingStatus
            Button("Cancel", role: .cancel) {
                service.cancelConnect()
            }
            .settingsActionRow()
        case let .connecting(userCode, verificationURL, expiresAt):
            let activationURL = TrackerPairingLink.activationURL(verificationURL: verificationURL, code: userCode)
            #if os(macOS)
            MacTrackerPairing(url: activationURL,
                              action: "Open Trakt", code: userCode, expiresAt: expiresAt,
                              lifetime: service.codeLifetime, cancel: service.cancelConnect)
            #else
            Text("Enter this code on Trakt:")
                .plozzForeground(.secondary)
            Text(userCode)
                .font(.title2.monospaced().weight(.semibold))
                .textSelection(.enabled)
            if let url = URL(string: activationURL) {
                Button("Open Trakt") {
                    openURL(url)
                }
                .settingsActionRow()
            }
            Button("Cancel", role: .cancel) {
                service.cancelConnect()
            }
            .settingsActionRow()
            #endif
        case let .connected(username):
            connectedStatus(username: username)
            Button("Disconnect", role: .destructive) {
                Task { await service.disconnect() }
            }
            .settingsActionRow()
        case let .error(message):
            errorStatus(message)
            connectButton
        case let .syncError(message, canReconnect):
            errorStatus(message)
            Button("Retry") {
                Task { await service.refreshStatus() }
            }
            .settingsActionRow()
            .trackerConnectionSearchTarget(.trakt)
            if canReconnect {
                Button("Reconnect Trakt") { confirmingReconnect = true }
                    .settingsActionRow()
            }
        }
    }

    private var connectButton: some View {
        Button("Connect Trakt", action: connect)
            .settingsActionRow()
            .trackerConnectionSearchTarget(.trakt)
    }

    private func connect() {
        #if os(iOS)
        if #available(iOS 17.4, *),
           Bundle.main.bundleIdentifier == "com.thatcube.Plozz" {
            service.connect { url, callback in
                try await browser.authorize(url: url, callback: callback)
            }
            return
        }
        #endif
        service.connect()
    }
}

private struct WetrakrSettingsContent: View {
    let service: WetrakrService
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @State private var browser = TrackerBrowserAuthorization()
    #endif
    @State private var confirmingReconnect = false

    var body: some View {
        Group { content }
            .confirmationDialog("Reconnect WeTrakr for this profile?", isPresented: $confirmingReconnect, titleVisibility: .visible) {
                Button("Reconnect WeTrakr", role: .destructive, action: connect)
                Button("Cancel", role: .cancel) {}
            } message: {
                #if os(macOS)
                Text("Reconnecting replaces this profile’s WeTrakr connection on this Mac.")
                #else
                Text("Try Retry first. Reconnecting replaces this profile's WeTrakr connection on all your Plozz devices. Other profiles are not affected.")
                #endif
            }
            .onChange(of: service.phase) { _, _ in
                confirmingReconnect = false
            }
    }

    @ViewBuilder private var content: some View {
        switch service.phase {
        case .unknown, .savingConnection:
            loadingStatus
        case .unavailable:
            unavailableStatus
        case .disconnected:
            Button("Connect WeTrakr", action: connect)
                .settingsActionRow()
                .trackerConnectionSearchTarget(.wetrakr)
        case .authorizing:
            loadingStatus
            Button("Cancel", role: .cancel) { service.cancelConnect() }
                .settingsActionRow()
        case let .connecting(code, verificationURL, expiresAt):
            let activationURL = TrackerPairingLink.activationURL(verificationURL: verificationURL, code: code)
            #if os(macOS)
            MacTrackerPairing(url: activationURL,
                              action: "Open WeTrakr", code: code, expiresAt: expiresAt,
                              lifetime: service.codeLifetime, cancel: service.cancelConnect)
            #else
            Text("Enter this code on WeTrakr:")
                .plozzForeground(.secondary)
            Text(code)
                .font(.title2.monospaced().weight(.semibold))
                .textSelection(.enabled)
            if let url = URL(string: activationURL) {
                Button("Open WeTrakr") { openURL(url) }
                    .settingsActionRow()
            }
            Button("Cancel", role: .cancel) { service.cancelConnect() }
                .settingsActionRow()
            #endif
        case let .connected(username):
            connectedStatus(username: username)
            Button("Disconnect", role: .destructive) { Task { await service.disconnect() } }
                .settingsActionRow()
        case let .error(message):
            errorStatus(message)
            Button("Connect WeTrakr", action: connect)
                .settingsActionRow()
                .trackerConnectionSearchTarget(.wetrakr)
        case let .syncError(message, canReconnect):
            errorStatus(message)
            Button("Retry") { Task { await service.refreshStatus() } }
                .settingsActionRow()
                .trackerConnectionSearchTarget(.wetrakr)
            if canReconnect {
                Button("Reconnect WeTrakr") { confirmingReconnect = true }
                    .settingsActionRow()
            }
        }
    }

    private func connect() {
        #if os(iOS)
        if #available(iOS 17.4, *), Bundle.main.bundleIdentifier == "com.thatcube.Plozz" {
            service.connect { url, callback in try await browser.authorize(url: url, callback: callback) }
            return
        }
        #endif
        service.connect()
    }
}

private struct SimklSettingsContent: View {
    let service: SimklService
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch service.phase {
        case .unknown:
            loadingStatus
        case .unavailable:
            unavailableStatus
        case .disconnected:
            connectButton
        case let .connecting(userCode, verificationURL, expiresAt):
            let activationURL = TrackerPairingLink.activationURL(verificationURL: verificationURL, code: userCode)
            #if os(macOS)
            MacTrackerPairing(url: activationURL,
                              action: "Open Simkl", code: userCode, expiresAt: expiresAt,
                              lifetime: service.codeLifetime, cancel: service.cancelConnect)
            #else
            Text("Enter this code on Simkl:")
                .plozzForeground(.secondary)
            Text(userCode)
                .font(.title2.monospaced().weight(.semibold))
                .textSelection(.enabled)
            if let url = URL(string: activationURL) {
                Button("Open Simkl") {
                    openURL(url)
                }
                .settingsActionRow()
            }
            Button("Cancel", role: .cancel) {
                service.cancelConnect()
            }
            .settingsActionRow()
            #endif
        case let .connected(username):
            connectedStatus(username: username)
            Button("Disconnect", role: .destructive) {
                Task { await service.disconnect() }
            }
            .settingsActionRow()
        case let .error(message):
            errorStatus(message)
            connectButton
        }
    }

    private var connectButton: some View {
        Button("Connect Simkl") {
            service.connect()
        }
        .settingsActionRow()
        .trackerConnectionSearchTarget(.simkl)
    }
}

private struct AniListSettingsContent: View {
    let service: AniListService
    @Environment(\.openURL) private var openURL
    @State private var code = ""

    var body: some View {
        switch service.phase {
        case .unknown:
            loadingStatus
        case .unavailable:
            unavailableStatus
        case .disconnected:
            connectButton
        case let .awaitingToken(authorizationURL):
            authorizationForm(
                authorizationURL: authorizationURL,
                openButtonTitle: "Open AniList",
                submitButtonTitle: "Redeem Code"
            ) {
                Task { await service.submitToken(code) }
            }
        case let .connected(username):
            connectedStatus(username: username)
            Button("Disconnect", role: .destructive) {
                Task { await service.disconnect() }
            }
            .settingsActionRow()
        case let .error(message):
            errorStatus(message)
            connectButton
        }
    }

    private var connectButton: some View {
        Button("Connect AniList") {
            code = ""
            service.connect()
        }
        .settingsActionRow()
        .trackerConnectionSearchTarget(.anilist)
    }

    @ViewBuilder
    private func authorizationForm(
        authorizationURL: String,
        openButtonTitle: String,
        submitButtonTitle: String,
        submit: @escaping () -> Void
    ) -> some View {
        #if os(macOS)
        MacTrackerPairing(url: authorizationURL, action: "Open AniList")
        #else
        Text("Authorize in your browser, then enter the short code shown there.")
            .plozzForeground(.secondary)
        if let url = URL(string: authorizationURL) {
            Button(openButtonTitle) {
                openURL(url)
            }
            .settingsActionRow()
        }
        #endif
        TextField("Authorization code", text: $code)
            #if os(iOS)
            .textInputAutocapitalization(.characters)
            #endif
            .autocorrectionDisabled()
        Button(submitButtonTitle, action: submit)
            .settingsActionRow()
            .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        Button("Cancel", role: .cancel) {
            service.cancelConnect()
        }
        .settingsActionRow()
    }
}

private struct MALSettingsContent: View {
    let service: MALService
    @Environment(\.openURL) private var openURL
    @State private var code = ""

    var body: some View {
        switch service.phase {
        case .unknown:
            loadingStatus
        case .unavailable:
            unavailableStatus
        case .disconnected:
            connectButton
        case let .awaitingAuthorizationCode(authorizationURL):
            #if os(macOS)
            MacTrackerPairing(url: authorizationURL, action: "Open MyAnimeList")
            #else
            Text("Authorize in your browser, then enter the short code shown there.")
                .plozzForeground(.secondary)
            if let url = URL(string: authorizationURL) {
                Button("Open MyAnimeList") {
                    openURL(url)
                }
                .settingsActionRow()
            }
            #endif
            TextField("Authorization code", text: $code)
                #if os(iOS)
                .textInputAutocapitalization(.characters)
                #endif
                .autocorrectionDisabled()
            Button("Redeem Code") {
                service.submitAuthorizationCode(code)
            }
            .settingsActionRow()
            .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {
                service.cancelConnect()
            }
            .settingsActionRow()
        case let .connected(username):
            connectedStatus(username: username)
            Button("Disconnect", role: .destructive) {
                Task { await service.disconnect() }
            }
            .settingsActionRow()
        case let .error(message):
            errorStatus(message)
            connectButton
        }
    }

    private var connectButton: some View {
        Button("Connect MyAnimeList") {
            code = ""
            service.connect()
        }
        .settingsActionRow()
        .trackerConnectionSearchTarget(.myanimelist)
    }
}

private extension View {
    /// When account controls don't exist yet, reveal their connection prerequisite instead.
    func trackerConnectionSearchTarget(_ page: SettingsSearchPage) -> some View {
        settingsSearchAnchor("connect-\(page.rawValue)", fallbackFor: SettingsSearchCatalog.targets(on: page))
    }
}

private var loadingStatus: some View {
    HStack {
        ProgressView()
        Text("Checking connection…")
            .plozzForeground(.secondary)
    }
}

private var unavailableStatus: some View {
    Label("Unavailable in this build", systemImage: "exclamationmark.triangle")
        .plozzForeground(.secondary)
}

private func connectedStatus(username: String) -> some View {
    TrackerConnectedStatus(username: username)
}

private func errorStatus(_ message: LocalizedStringResource) -> some View {
    Label(message, systemImage: "exclamationmark.triangle.fill")
        .foregroundStyle(.red)
}
#endif
