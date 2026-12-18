#if os(iOS) || os(macOS)
import AniListService
import CoreModels
#if os(macOS)
import SharedRendering
#else
import CoreUI
#endif
import MALService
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
            case .anilist:
                account(services.anilist) { AniListSettingsContent(service: services.anilist) }
            case .myanimelist:
                account(services.mal) { MALSettingsContent(service: services.mal) }
            case .lastfm:
                if let music = services.lastfm { LastFmSettingsContent(service: music) }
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

        SettingsSectionGroup("Account", content: credentials)
    }
}

private struct LastFmSettingsContent: View {
    let service: LastFmService

    var body: some View {
        if let connection = service.historyConnectionID {
            TrackerActivationRow(tracker: service, trackerID: "lastfm").id(connection)
        }
        SettingsSectionGroup("Account") {
            switch service.phase {
            case .unknown: loadingStatus
            case .unavailable: unavailableStatus
            case .disconnected: connect
            case .connecting(let url, _):
                if let destination = URL(string: url) { Link("Authorize on Last.fm", destination: destination) }
                Button("Cancel", role: .cancel) { service.cancelConnect() }.settingsActionRow()
            case .connected(let username):
                connectedStatus(username: username)
                Button("Disconnect", role: .destructive) { Task { await service.disconnect() } }.settingsActionRow()
            case .error(let message):
                errorStatus(message)
                connect
            }
        }
    }

    private var connect: some View {
        Button("Connect Last.fm") { service.connect() }.settingsActionRow().trackerConnectionSearchTarget(.lastfm)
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
            Text("Try Retry first. Reconnecting replaces this profile's Trakt connection on all your Plozz devices. Other profiles are not affected.")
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
        case let .connecting(userCode, verificationURL, _):
            Text("Enter this code on Trakt:")
                .plozzForeground(.secondary)
            Text(userCode)
                .font(.title2.monospaced().weight(.semibold))
                .textSelection(.enabled)
            if let url = URL(string: verificationURL) {
                Button("Open Trakt") {
                    openURL(url)
                }
                .settingsActionRow()
            }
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
                Text("Try Retry first. Reconnecting replaces this profile's WeTrakr connection on all your Plozz devices. Other profiles are not affected.")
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
        case let .connecting(code, verificationURL, _):
            Text("Enter this code on WeTrakr:")
                .plozzForeground(.secondary)
            Text(code)
                .font(.title2.monospaced().weight(.semibold))
                .textSelection(.enabled)
            if let url = URL(string: verificationURL) {
                Button("Open WeTrakr") { openURL(url) }
                    .settingsActionRow()
            }
            Button("Cancel", role: .cancel) { service.cancelConnect() }
                .settingsActionRow()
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
        case let .connecting(userCode, verificationURL, _):
            Text("Enter this code on Simkl:")
                .plozzForeground(.secondary)
            Text(userCode)
                .font(.title2.monospaced().weight(.semibold))
                .textSelection(.enabled)
            if let url = URL(string: verificationURL) {
                Button("Open Simkl") {
                    openURL(url)
                }
                .settingsActionRow()
            }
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
        Text("Authorize in your browser, then enter the short code shown there.")
            .plozzForeground(.secondary)
        if let url = URL(string: authorizationURL) {
            Button(openButtonTitle) {
                openURL(url)
            }
            .settingsActionRow()
        }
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
            Text("Authorize in your browser, then enter the short code shown there.")
                .plozzForeground(.secondary)
            if let url = URL(string: authorizationURL) {
                Button("Open MyAnimeList") {
                    openURL(url)
                }
                .settingsActionRow()
            }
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
