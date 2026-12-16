#if os(macOS)
import AppKit
import CoreModels
import CoreNetworking
import EnginePlozzigenMac
import FeatureAuthCore
import MediaTransportCore
import ProviderJellyfin
import ProviderPlex
import ProviderSilo
import ProviderSubsonic
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class MacLibrary {
    let account: Account
    let provider: any MediaProvider
    let resolver = ManagedAuthenticatedHTTPResolver()
    var libraries: [MediaLibrary] = []
    var recent: [MediaItem] = []
    var continuing: [MediaItem] = []
    var failure: LocalizedStringResource?
    var loaded = false
    var revision = UUID()
    private var active = true

    init(account: Account, store: AccountStore, http: any HTTPClient = URLSessionHTTPClient()) throws {
        self.account = account
        let session = try Self.session(for: account, store: store)
        switch account.server.provider {
        case .jellyfin, .emby:
            provider = JellyfinProvider(session: session, accountID: account.id,
                                        credentialRevision: account.credentialRevision, http: http, hybridEngineEnabled: true)
        case .plex:
            provider = PlexProvider(session: session, accountID: account.id,
                                    credentialRevision: account.credentialRevision, http: http, hybridEngineEnabled: true,
                                    connectionRefresh: PlexProvider.connectionRefresh(for: session))
        case .silo:
            let context = ProviderResolutionContext(session: session, accountID: account.id,
                                                    credentialRevision: account.credentialRevision)
            provider = try SiloProvider(context: context, credentials: store, http: http)
        case .subsonic:
            provider = try SubsonicProvider(context: .init(session: session, accountID: account.id,
                                                          credentialRevision: account.credentialRevision))
        default: throw AppError.invalidResponse
        }
        resolver.configure { [weak self] _ in
            guard let self, active else { throw AppError.unauthorized }
            return .init(provider: provider.kind, accountID: account.id,
                         credentialRevision: account.credentialRevision, baseURL: account.server.baseURL,
                         token: try Self.session(for: account, store: store).accessToken,
                         resourceResolver: provider as? any ProviderHTTPResourceResolving,
                         originProvider: provider as? any AuthenticatedHTTPOriginProviding,
                         connectionScopeKey: account.connectionScopeKey)
        }
    }

    private static func session(for account: Account, store: AccountStore) throws -> UserSession {
        guard let token = store.token(for: account.id),
              store.loadAccounts().contains(where: { $0.connectionScopeKey == account.connectionScopeKey }) else {
            throw AppError.unauthorized
        }
        return account.session(token: token)
    }

    func deactivate() { active = false }

    func refresh() async {
        failure = nil
        do {
            async let history = provider.continueWatching(limit: 24)
            async let added = provider.latest(limit: 36)
            let sections = try await provider.libraries()
            try Task.checkCancellation()
            libraries = sections
            let rows = try await (history, added)
            try Task.checkCancellation()
            (continuing, recent) = rows
            loaded = true
        } catch {
            guard !Task.isCancelled else { return }
            failure = (error as? AppError)?.userMessage ?? "Couldn’t load your library."
        }
    }
}

@MainActor @Observable
final class MacSession {
    private(set) var store: AccountStore?
    private let profiles = ProfileStore()
    private(set) var library: MacLibrary?
    private(set) var player: MacPlayer?
    var failure: LocalizedStringResource?
    var importing = false
    var choosingServer = false
    private var preparing: Task<Void, Never>?
    var busy = false

    func restore() {
        guard store == nil else { return }
        do {
            let store = try DefaultAccountStoreFactory.make()
            self.store = store
            let roster = try profiles.readProfiles()
            guard !roster.isEmpty else { return }
            guard roster.count == 1, let profile = roster.first, profile.id == ProfileStore.defaultProfileID,
                  profile.lock == nil, profile.parentalPIN == nil, profile.isKidsProfile != true,
                  profile.plexHomeUserID == nil, profile.plexHomeUserBindings?.isEmpty != false,
                  profiles.parentalPIN() == nil else { throw AppError.accessRestricted }
            let ids = try profiles.readActiveAccountIDs(forProfile: profile.id) ?? store.activeAccountIDs()
            if let account = store.loadAccounts().first(where: { ids.contains($0.id) }) {
                library = try MacLibrary(account: account, store: store)
            }
        } catch {
            store = nil
            failure = (error as? AppError)?.userMessage ?? "Couldn’t open your accounts."
        }
    }

    func connect(_ session: UserSession) throws {
        guard let store, library == nil, choosingServer else { throw AppError.unauthorized }
        let account = try store.registerAuthenticatedSession(session).account
        let next = try MacLibrary(account: account, store: store)
        let roster = profiles.migrateLegacyIfNeeded(defaultName: account.userName, defaultActiveAccountIDs: [account.id])
        guard roster.count == 1, roster.first?.id == ProfileStore.defaultProfileID else { throw AppError.accessRestricted }
        profiles.setActiveAccountIDs([account.id], forProfile: ProfileStore.defaultProfileID)
        profiles.setActiveProfileID(ProfileStore.defaultProfileID)
        store.setActiveAccountIDs([account.id])
        library = next
        choosingServer = false
    }

    func disconnect() {
        guard let library, let store else { return }
        cancelPreparation()
        do {
            try store.remove(id: library.account.id)
            library.deactivate()
            profiles.setActiveAccountIDs([], forProfile: ProfileStore.defaultProfileID)
            self.library = nil
        } catch { failure = "Couldn’t remove this account." }
    }

    func cancelPreparation() {
        preparing?.cancel()
        preparing = nil
        busy = false
    }

    func play(_ item: MediaItem) {
        prepare(title: item.title) { library in
            let request = try await library.provider.playbackInfo(for: item.id)
            return .video(request)
        }
    }

    func playTrack(_ track: MusicTrack) {
        prepare(title: track.title) { library in
            guard let music = library.provider as? any MusicProvider else { throw AppError.invalidResponse }
            return .audio(try await music.audioPlaybackInfo(for: track.id, queueContext: nil))
        }
    }

    private func prepare(title: String, negotiate: @escaping @MainActor (MacLibrary) async throws -> MacPlaybackRequest) {
        guard let library, player == nil, !busy else { return }
        busy = true
        preparing = Task {
            defer { if !Task.isCancelled { busy = false; preparing = nil } }
            do {
                let request = try await negotiate(library)
                try Task.checkCancellation()
                let url: URL
                switch request.playbackSource {
                case .authenticatedHTTP(let locator): url = try await library.resolver.resolve(locator)
                case .publicURL(let source): url = source.url
                case nil:
                    guard let stream = request.streamURL else { throw AppError.invalidResponse }
                    url = stream
                default: throw AppError.invalidResponse
                }
                try Task.checkCancellation()
                guard self.library === library else { return }
                player = try MacPlayer(url: url, title: title, request: request, provider: library.provider)
            } catch {
                if !Task.isCancelled { failure = (error as? AppError)?.userMessage ?? "Couldn’t prepare playback." }
            }
        }
    }

    func open(_ url: URL) {
        guard url.isFileURL, player == nil, !busy else { return }
        do { player = try MacPlayer(url: url, title: url.deletingPathExtension().lastPathComponent) }
        catch { failure = "Couldn’t open the player." }
    }

    func closePlayer() {
        guard let player else { return }
        let stopped = player.stop()
        self.player = nil
        if let library, let stopped {
            Task {
                await stopped.value
                if self.library === library { library.revision = UUID() }
            }
        }
    }
}

public struct MacRootView: View {
    @State private var session: MacSession

    public init() { self.init(session: MacSession()) }

    init(session: MacSession) {
        _session = State(initialValue: session)
    }

    public var body: some View {
        ZStack {
            if let library = session.library {
                MacBrowser(library: library)
                    .id(library.account.id)
                    .task(id: library.revision) { await library.refresh() }
                    .disabled(session.player != nil || session.busy)
                    .accessibilityHidden(session.player != nil)
                    .toolbar(session.player == nil ? .automatic : .hidden, for: .windowToolbar)
            } else {
                MacWelcome()
            }
            if session.busy {
                VStack {
                    ProgressView()
                    Button("Cancel", action: session.cancelPreparation)
                }
                .padding(24)
                .background(.regularMaterial, in: .rect(cornerRadius: 18))
            }
            if let player = session.player {
                MacPlayerView(player: player, close: session.closePlayer)
                    .id(ObjectIdentifier(player))
                    .ignoresSafeArea()
            }
        }
        .environment(session)
        .focusedSceneValue(\.macSession, session)
        .tint(.primary)
        .task { session.restore() }
        .onDisappear { session.cancelPreparation(); session.closePlayer() }
        .fileImporter(isPresented: $session.importing, allowedContentTypes: [.movie, .audio, .data]) { result in
            switch result {
            case .success(let url): session.open(url)
            case .failure: session.failure = "Couldn’t open this file."
            }
        }
        .sheet(isPresented: $session.choosingServer) {
            if let store = session.store { MacSignIn(deviceID: store.deviceID(), connect: session.connect) }
        }
        .alert("Plozz", isPresented: Binding(get: { session.failure != nil }, set: { if !$0 { session.failure = nil } })) {
            Button("OK") { session.failure = nil }
        } message: {
            if let failure = session.failure { Text(failure) }
        }
    }
}

private struct MacWelcome: View {
    @Environment(MacSession.self) private var session

    var body: some View {
        VStack(spacing: 24) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().scaledToFit().frame(width: 110, height: 110)
                .accessibilityHidden(true)
            Text("Plozz").font(.largeTitle.bold())
            HStack {
                if session.store != nil {
                    Button("Connect Server", systemImage: "externaldrive.connected.to.line.below") { session.choosingServer = true }
                } else {
                    Button("Retry", action: session.restore)
                }
                Button("Open File", systemImage: "folder") { session.importing = true }
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .disabled(session.player != nil)
        .accessibilityHidden(session.player != nil)
    }
}

extension FocusedValues {
    @Entry var macSession: MacSession?
}

public struct MacMediaCommands: Commands {
    @FocusedValue(\.macSession) private var session

    public init() {}

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open File…") { session?.importing = true }
                .keyboardShortcut("o")
                .disabled(session == nil || session?.player != nil || session?.busy == true || session?.choosingServer == true)
        }
        CommandMenu("Playback") {
            Group {
                Button("Play/Pause") { session?.player?.toggle() }
                Button("Skip Back 10 Seconds") { session?.player?.skip(-10) }
                Button("Skip Forward 10 Seconds") { session?.player?.skip(10) }
                Divider()
                Button("Toggle Full Screen") { session?.player?.toggleFullscreen() }
                Button("Close Player") { session?.closePlayer() }
            }.disabled(session?.player == nil)
        }
    }
}

public struct MacPlaybackSettings: View {
    @AppStorage(PlaybackControlsDelay.storageKey) private var seconds = PlaybackControlsInactivity.defaultGrace

    public init() {}

    public var body: some View {
        Form {
            LabeledContent("Hide controls after") {
                Slider(value: $seconds, in: PlaybackControlsDelay.range, step: PlaybackControlsDelay.step)
                    .accessibilityLabel("Hide controls after")
                Text(Duration.seconds(seconds), format: .units(allowed: [.seconds], fractionalPart: .show(length: 2)))
                    .monospacedDigit()
            }
        }
        .padding(24).frame(width: 420)
    }
}
#endif
