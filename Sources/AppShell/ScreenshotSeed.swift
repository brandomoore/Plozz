import CoreModels
import CoreNetworking
import CoreSecureStore
import FeatureAuthCore
import FeaturePlayback
import Foundation
import SeerService

enum ScreenshotSeed {
    @MainActor
    static func applyIfRequested(to appState: AppState) {
        #if DEBUG
        appState.screenshotDirector.startWatchingForRequests()

        setSubtitleMode = { [weak appState] mode in
            appState?.profileSettings.subtitleBehaviorModel.settings.subtitleMode = mode
        }

        let environment = ProcessInfo.processInfo.environment
        #if targetEnvironment(simulator)
        connectSeerrIfRequested(appState, environment: environment)
        if environment["PLOZZ_SHOTS_SETTINGS"] == "1" {
            FeatureIntroductionStore().markCompleted(.homeLayout)
            if !appState.profilesModel.firstRunProfileSetupComplete {
                switch appState.state {
                case .onboarding(.confirmProfile, _) where appState.allowsStandalonePlayback:
                    break
                default:
                    guard appState.enterStandalonePlayback() else {
                        PlozzLog.boot("Settings capture could not enter standalone setup")
                        return
                    }
                }
                _ = appState.profilesModel.seedDefaultProfileIdentity(name: "Alex", avatarImageURL: nil)
                appState.profilesModel.add(name: "Sam", avatarSymbol: "person.crop.circle", colorIndex: 3)
                appState.confirmFirstRunProfile()
                appState.finishThemeSelection()
                FeatureIntroductionStore().markCompleted(.navigationStyles)
                appState.finishNavigationSelection()
            }
            if let mode = environment["PLOZZ_SHOTS_SETTINGS_KIDS"],
               var sam = appState.profilesModel.profiles.first(where: { $0.name == "Sam" }) {
                sam.replaceKidsProfile(with: mode != "off")
                appState.profilesModel.update(sam)
                appState.profilesModel.setParentalPIN(mode == "pin" ? ParentalPIN.make(pin: "1234") : nil)
            }
            let navigationStyle =
                environment["PLOZZ_SHOTS_SETTINGS_NAVIGATION"].flatMap(NavigationStyle.init(rawValue:)) ?? .rail
            for profile in appState.profilesModel.profiles where ["Alex", "Sam"].contains(profile.name) {
                let namespace = profile.settingsNamespace(isDefault: appState.profilesModel.isDefault(profile))
                NavigationStyleSettingsStore(namespace: namespace).save(navigationStyle)
                do {
                    let store = LiveTVSourceStorage.store(namespace: namespace)
                    var sources = try store.load()
                    sources.playlists.removeAll { $0.id.hasPrefix("settings-review-") }
                    if let address = environment["PLOZZ_SHOTS_SETTINGS_SOURCES"],
                       let origin = URL(string: address), origin.scheme == "http",
                       origin.host == "127.0.0.1" {
                        let viewStore = LiveTVViewSettingsStore(namespace: namespace)
                        var viewSettings = viewStore.load()
                        viewSettings.chooseAutoPreview(false)
                        viewStore.save(viewSettings)
                        for (index, name) in [
                            "Northstar TV", "Harbor Channels", "Weekend Sports",
                            "Documentary Club", "Family Channels", "City News"
                        ].enumerated() {
                            sources.playlists.append(LiveTVPlaylistSource(
                                id: "settings-review-\(index)", name: name,
                                playlistURL: origin.appendingPathComponent("playlist-\(index).m3u"),
                                guideURLs: [origin.appendingPathComponent("guide.xml")]
                            ))
                        }
                    }
                    try store.save(sources)
                } catch {
                    PlozzLog.boot("Settings source capture fixture could not be saved")
                }
            }
            appState.profileSettings.navigationStyleModel.style = navigationStyle
            return
        }
        if signInJellyfinIfRequested(appState, environment: environment) { return }
        #endif
        guard let host = environment["PLOZZ_SHOTS_NFS_HOST"],
              let export = environment["PLOZZ_SHOTS_NFS_EXPORT"],
              !host.isEmpty,
              !export.isEmpty
        else { return }

        guard appState.accountsProviders.accounts.isEmpty else { return }

        let port = environment["PLOZZ_SHOTS_NFS_PORT"].flatMap(Int.init)
        let name = environment["PLOZZ_SHOTS_NFS_NAME"] ?? ""

        appState.didConfigureNFSShare(
            host: host,
            port: port,
            exportPath: export,
            displayName: name
        )

        appState.confirmFirstRunProfile()
        appState.finishThemeSelection()
        FeatureIntroductionStore().markCompleted(.navigationStyles)
        appState.finishNavigationSelection()

        appState.profileSettings.subtitleBehaviorModel.settings.subtitleMode = .all
        #endif
    }

    @MainActor
    static var setSubtitleMode: ((SubtitleMode) -> Void)?

    @MainActor
    static var pausesPlayback = false

    @MainActor
    static var pendingPlayerSeek: TimeInterval?

    /// Pausing during startup can leave the spinner up indefinitely. Wait for it to clear, then
    /// seek back to the requested frame to account for buffering.
    @MainActor
    private static func freeze(_ viewModel: PlayerViewModel, at target: TimeInterval?) async {
        for _ in 0..<120 {
            try? await LiveTVTimer.sleep(for: .milliseconds(250))
            guard !viewModel.showBringUpSpinner else { continue }
            try? await LiveTVTimer.sleep(for: .seconds(2))
            break
        }
        if let target { await viewModel.seek(to: target) }
        for _ in 0..<80 {
            try? await LiveTVTimer.sleep(for: .milliseconds(250))
            if !viewModel.showBringUpSpinner { break }
        }
        try? await LiveTVTimer.sleep(for: .milliseconds(750))
        if !viewModel.controls.isPaused { viewModel.togglePlayPause() }
    }

    @MainActor
    static func holdPlayerControlsIfRequested(_ viewModel: PlayerViewModel?) {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        guard environment["PLOZZ_SHOTS_NFS_HOST"] != nil,
              environment["PLOZZ_SHOTS_HOLD_CONTROLS"] == "1",
              let viewModel
        else { return }


        if pausesPlayback {
            pausesPlayback = false
            let target = pendingPlayerSeek
            pendingPlayerSeek = nil
            Task { @MainActor in
                await freeze(viewModel, at: target)
            }
        }

        if PlayerScreenshotHook.pendingPanel != nil { return }

        Task { @MainActor in
            for _ in 0..<240 {
                viewModel.controls.controlsVisible = true
                try? await LiveTVTimer.sleep(for: .milliseconds(250))
            }
        }
        #endif
    }

    @MainActor
    static func connectSeerrIfRequested(_ appState: AppState, environment: [String: String]) {
        #if DEBUG && targetEnvironment(simulator)
        guard let address = environment["PLOZZ_SHOTS_SEERR_URL"], let baseURL = URL(string: address),
              let key = environment["PLOZZ_SHOTS_SEERR_KEY"], !key.isEmpty
        else { return }
        let seer = appState.seerService
        Task { @MainActor in
            try? await LiveTVTimer.sleep(for: .seconds(1))
            guard !seer.isConfigured else { return }
            await seer.connect(baseURL: baseURL, apiKey: key)
        }
        #endif
    }

    @MainActor
    static func signInJellyfinIfRequested(_ appState: AppState, environment: [String: String]) -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        guard let address = environment["PLOZZ_SHOTS_JELLYFIN_URL"], let baseURL = URL(string: address),
              let user = environment["PLOZZ_SHOTS_JELLYFIN_USER"],
              let password = environment["PLOZZ_SHOTS_JELLYFIN_PASSWORD"], !password.isEmpty
        else { return false }
        guard appState.accountsProviders.accounts.isEmpty else { return true }
        let server = MediaServer(id: address, name: "Jellyfin", baseURL: baseURL, provider: .jellyfin)
        let service = PasswordSignInService(server: server, deviceID: appState.accountsProviders.deviceID)
        Task { @MainActor in
            do {
                let session = try await service.signIn(username: user, password: password)
                guard appState.didAuthenticate(session) else { return }
                appState.confirmLibrarySelection()
                appState.confirmFirstRunProfile()
                appState.completeFirstRunSeerrSetup()
                appState.finishThemeSelection()
                FeatureIntroductionStore().markCompleted(.navigationStyles)
                appState.finishNavigationSelection()
            } catch {
                PlozzLog.boot("Jellyfin capture sign-in failed")
            }
        }
        return true
        #else
        return false
        #endif
    }
}
