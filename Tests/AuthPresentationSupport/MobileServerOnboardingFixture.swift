#if os(iOS)
import CoreModels
import CoreNetworking
import CoreUI
import FeatureAuth
import FeatureAuthCore
import FeatureDiscoveryCore
import ProviderSilo
import SwiftUI
@testable import AppShelliOS

@MainActor
struct MobileServerOnboardingFixture: View {
    let page: String
    let presentsAsSheet: Bool
    @State private var appModel: PlozziOSAppModel
    @State private var http: MobileOnboardingHTTP
    @State private var completedIDs: [String] = []
    @State private var showingSetup = true
    @State private var showingSourceChooser = false
    @State private var showingTransfer = false
    @State private var plexRecovery: PlexAuthViewModel?

    init(page: String, presentsAsSheet: Bool = false) {
        self.page = page
        self.presentsAsSheet = presentsAsSheet
        SyncSetupFeatureFlag().isEnabled = false
        let defaults = UserDefaults(suiteName: "MobileOnboarding.\(UUID().uuidString)")!
        let accounts = AccountStore(secureStore: InMemorySecureStore())
        let admission = AppAdmissionStore(defaults: defaults)
        if page == "libraries-empty" { admission.recordStandaloneChoice() }
        let model = PlozziOSAppModel(appAdmissionStore: admission, accountStore: accounts,
                                     profileStore: ProfileStore(defaults: defaults))
        if ["discovery", "sources", "libraries", "saved-many"].contains(page) {
            do {
                let names = page == "saved-many" ? ["Alex", "Sam", "Taylor"] : ["Alex"]
                for (index, name) in names.enumerated() {
                    let id = index == 0 ? "fixture" : "fixture-\(index)"
                    try accounts.add(Account(
                        id: id, server: Self.server(.jellyfin),
                        userID: name.lowercased(), userName: name, deviceID: "fixture"
                    ), token: "fixture")
                    try model.profiles.addSourceMemberships([id], for: model.profiles.activeProfileID)
                }
                model.accountsProviders.reloadAccounts()
                if page == "saved-many" {
                    model.profiles.markFirstRunProfileSetupComplete()
                    model.selectProfile(model.profiles.activeProfileID)
                }
            } catch {
                fatalError("Could not prepare onboarding fixture: \(error)")
            }
        }
        _appModel = State(initialValue: model)
        _http = State(initialValue: MobileOnboardingHTTP(
            plexLinked: page == "plex-servers",
            singlePlexServer: ProcessInfo.processInfo.arguments.contains("--one-plex-server"),
            rejectsFirstPassword: page == "password-error",
            rejectsFirstQuickConnect: page == "quick-error",
            approvesEmby: page != "emby-waiting"
        ))
    }

    var body: some View {
        Group {
            if !completedIDs.isEmpty {
                Text("Added: \(completedIDs.sorted().joined(separator: ", "))")
                    .accessibilityIdentifier("onboarding-completed")
            } else if presentsAsSheet && page != "welcome" && !page.hasPrefix("home-") {
                Text("Servers")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .plozzSheet(isPresented: $showingSetup) {
                        content.presentationSizing(.page)
                    }
            } else {
                content
            }
        }
        .onChange(of: appModel.accounts.map(\.id)) { _, _ in
            if page == "flow" || page == "emby-connect" { completedIDs = appModel.accounts.map(\.server.id) }
            if page == "live" {
                completedIDs = appModel.accounts.map { "\($0.server.provider.rawValue):\($0.userName)" }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case "welcome":
            PlozziOSOnboardingView(appModel: appModel)
        case "chooser":
            addServer()
        case "live":
            AddServerView(appModel: appModel)
        case "emby-connect", "emby-waiting":
            addServer(provider: .emby)
        case "plex-recovery":
            PlexAccountRecoveryView(
                name: "Viewer", message: AppError.unauthorized.userMessage, signIn: plexRecovery,
                onSignIn: {
                    plexRecovery = PlexAuthViewModel(
                        service: PlexAuthService(deviceID: "fixture", http: http, probeHTTP: http),
                        reconnectingAccount: Account(server: Self.server(.plex), userID: "alex",
                                                     userName: "Viewer", deviceID: "fixture"),
                        onAuthenticated: { completedIDs = [$0.server.id] }
                    )
                }, onRetry: {}, onCancel: { showingSetup = false }, onCancelSignIn: { plexRecovery = nil }
            )
        case "discovery", "flow":
            addServer(provider: .jellyfin)
        case "silo-flow":
            addServer(provider: .silo)
        case "seeded":
            addServer(provider: .emby, address: "https://emby.example.test/media")
        case "iptv":
            AddServerView(appModel: appModel, initialProvider: .iptv)
        case "share":
            AddServerView(appModel: appModel, initialProvider: .mediaShare)
        case "home-empty", "home-new", "sources", "libraries", "libraries-empty":
            NavigationStack {
                Group {
                    if page == "sources" {
                        PlozziOSServersSettingsView(
                            appModel: appModel, onAddServer: { showingSourceChooser = true }
                        )
                    } else if page.hasPrefix("libraries") {
                        PlozziOSMyLibrariesSettingsView(
                            appModel: appModel, onAddServer: { showingSourceChooser = true }
                        )
                    } else {
                        PlozziOSHomeEmptyState(
                            hasAccounts: page == "home-empty",
                            onAddSource: { showingSourceChooser = true },
                            onReceiveSetup: page == "home-new" ? { showingTransfer = true } : nil
                        )
                    }
                }
                .plozzSheet(isPresented: $showingSourceChooser) {
                    addServer().presentationSizing(.page)
                }
                .plozzFullScreenCover(isPresented: $showingTransfer) {
                    PlozziOSSyncSetupReceiveView(appModel: appModel) { showingTransfer = false }
                }
            }
        default:
            NavigationStack {
                isolatedSignIn
                    .toolbar {
                        if page != "plex" && page != "plex-servers" {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { showingSetup = false }
                            }
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private var isolatedSignIn: some View {
        if page == "plex" || page == "plex-servers" {
            PlexServerSignInView(viewModel: PlexAuthViewModel(
                service: PlexAuthService(
                    deviceID: "fixture", http: http, probeHTTP: http,
                    config: .init(pollInterval: 0.1, timeout: 300)
                ),
                onAuthenticated: { completedIDs = [$0.server.id] },
                onAuthenticatedMany: { completedIDs = $0.map(\.server.id) }
            ))
        } else if page == "silo" || page == "silo-pin" {
            SiloSignInView(
                viewModel: SiloAuthViewModel(
                    server: Self.server(.silo), deviceID: "fixture",
                    service: SiloAuthentication(baseURL: Self.server(.silo).baseURL,
                                                http: OnboardingPreviewHTTP(approved: page == "silo-pin")),
                    onAuthenticated: { completedIDs = [$0.userID] }
                ),
                server: Self.server(.silo), showsCancelButton: false, onCancel: {}
            )
        } else if page == "password" || page == "password-error" {
            PasswordServerSignInView(
                server: Self.server(.jellyfin), appModel: appModel, http: http,
                onAuthenticated: { completedIDs = [$0.server.id] }, onUseQuickConnect: {}
            )
        } else {
            ManagedServerSignInView(
                server: Self.server(page == "emby" ? .emby : .jellyfin),
                appModel: appModel, onComplete: {}, onCancel: {},
                onAuthenticated: { completedIDs = [$0.server.id] }, http: http
            )
        }
    }

    private func addServer(provider: ProviderKind? = nil, address: String = "") -> AddServerView {
        AddServerView(
            appModel: appModel, initialProvider: provider, initialAddress: address, http: http,
            discoveryModel: { kind in
                ServerPickerViewModel(
                    provider: kind, discovery: MobileOnboardingDiscovery(server: Self.server(kind)),
                    validator: ServerValidator(provider: kind, http: http), store: MobileOnboardingRecents()
                )
            }
        )
    }

    static func server(_ provider: ProviderKind) -> MediaServer {
        MediaServer(
            id: "living-room", name: "Living Room",
            baseURL: URL(string: "https://\(provider.rawValue).example.test")!,
            provider: provider
        )
    }
}

private struct MobileOnboardingDiscovery: ServerDiscovering {
    let server: MediaServer
    func discover(timeout: TimeInterval) -> AsyncStream<MediaServer> {
        AsyncStream { continuation in
            continuation.yield(server)
            continuation.finish()
        }
    }
}

private struct MobileOnboardingRecents: LastServerStoring {
    var recentServers: [MediaServer] = []
}
#endif

#if os(iOS) || os(macOS)
import CoreModels
import CoreNetworking
import Foundation

actor MobileOnboardingHTTP: HTTPClient {
    let plexLinked: Bool
    let singlePlexServer: Bool
    let approvesEmby: Bool
    private var rejectsFirstPassword: Bool
    private var rejectsFirstQuickConnect: Bool
    private let silo = OnboardingPreviewHTTP()

    init(plexLinked: Bool = false, singlePlexServer: Bool = false, rejectsFirstPassword: Bool = false,
         rejectsFirstQuickConnect: Bool = false, approvesEmby: Bool = true) {
        self.plexLinked = plexLinked
        self.singlePlexServer = singlePlexServer
        self.approvesEmby = approvesEmby
        self.rejectsFirstPassword = rejectsFirstPassword
        self.rejectsFirstQuickConnect = rejectsFirstQuickConnect
    }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        if baseURL.host == "silo.example.test" {
            return try await silo.send(endpoint, baseURL: baseURL)
        }
        let body: String
        switch endpoint.path {
        case "/pin":
            let fields: [URLQueryItem]
            if let data = endpoint.body {
                var form = URLComponents()
                form.percentEncodedQuery = String(decoding: data, as: UTF8.self)
                fields = form.queryItems ?? []
            } else {
                fields = endpoint.queryItems
            }
            guard let id = fields.first(where: { $0.name == "deviceId" })?.value else { throw AppError.invalidResponse }
            body = """
            {"Pin":"EXAMPLE","DeviceId":"\(id)","IsConfirmed":\(approvesEmby && endpoint.method == .get),"IsExpired":false}
            """
        case "/pin/authenticate":
            body = #"{"UserId":"cloud","AccessToken":"fixture-cloud"}"#
        case "/servers":
            body = """
            [{"SystemId":"other","Name":"Other","Url":"https://other.example.test","AccessKey":"other"},
             {"SystemId":"living-room","Name":"Living Room","Url":"https://emby.example.test","AccessKey":"fixture-key"}]
            """
        case "/Connect/Exchange":
            body = #"{"LocalUserId":"alex","AccessToken":"fixture"}"#
        case "/Users/alex":
            body = #"{"Id":"alex","Name":"Alex"}"#
        case "/QuickConnect/Enabled":
            if rejectsFirstQuickConnect {
                rejectsFirstQuickConnect = false
                throw AppError.quickConnectUnavailable
            }
            body = "true"
        case "/QuickConnect/Initiate", "/QuickConnect/Connect":
            body = #"{"Authenticated":false,"Secret":"fixture","Code":"654321"}"#
        case "/Users/AuthenticateByName":
            if rejectsFirstPassword {
                rejectsFirstPassword = false
                throw AppError.invalidCredentials
            }
            body = #"{"User":{"Id":"alex","Name":"Alex"},"AccessToken":"fixture","ServerId":"living-room"}"#
        case "/System/Info/Public":
            body = #"{"Id":"living-room","ServerName":"Living Room","Version":"10.11.0"}"#
        case "/api/v2/pins":
            body = #"{"id":1,"code":"ABCD","expiresIn":300}"#
        case "/api/v2/pins/1":
            body = plexLinked
                ? #"{"id":1,"code":"ABCD","authToken":"fixture"}"#
                : #"{"id":1,"code":"ABCD"}"#
        case "/api/v2/user":
            body = #"{"uuid":"alex","username":"Alex"}"#
        case "/api/v2/resources":
            let servers = [("home", "Home Server", true), ("studio", "Studio Server", true),
                           ("shared", "Friends and Family", false)]
            let rows = servers.prefix(singlePlexServer ? 1 : servers.count).map { id, name, owned in
                """
                {"clientIdentifier":"\(id)","name":"\(name)","provides":"server","owned":\(owned),
                 "accessToken":"fixture","connections":[{"uri":"https://\(id).example.test","local":\(owned)}]}
                """
            }
            body = "[" + rows.joined(separator: ",") + "]"
        case "/identity": body = "{}"
        default: throw AppError.notFound
        }
        return (Data(body.utf8), HTTPURLResponse(
            url: baseURL.appendingPathComponent(endpoint.path),
            statusCode: 200, httpVersion: nil, headerFields: nil
        )!)
    }
}
#endif
