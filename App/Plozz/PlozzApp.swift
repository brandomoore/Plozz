import AppIntents
import SwiftUI
import AppShell
import AppRuntime
import CoreModels
import CoreUI
import FeatureSettings
import TopShelfKit
#if DEBUG
import FeaturePlayback
#endif

/// Plozz — an open-source tvOS client for Jellyfin, Emby, Plex, and media shares.
@main
struct PlozzApp: App {
    @State private var launchProfiles: ProfilesModel?
    @State private var shell = LazyViewState<AppState>()
    #if DEBUG
    @State private var showsSubtitleFileMatchPreview = SubtitleFileMatchPreview.isRequested()
    #endif

    init() {
        if !TopShelfSettingsModel.shared.settings.isEnabled { TopShelfPublisher.revoke() }
        _ = AppInstallation.current
        _launchProfiles = State(initialValue: SyncSetupLaunchPreparation.prepareProfiles())
        ProcessSignalPolicy.ignoreBrokenPipe()
        if HandoffDiagnostics.remoteTouchTrace {
            HandoffDiagnostics.emit("input REMOTE_TRACE armed")
        }
        URLCache.shared = URLCache(
            memoryCapacity: 64 * 1024 * 1024,   // 64 MB in memory
            diskCapacity: 512 * 1024 * 1024,    // 512 MB on disk
            directory: nil
        )
        MainActor.assumeIsolated {
            SceneForeground.shared.start()
            MainThreadStallProbe.startIfRequested()
        }
        // At process start, not behind any view. The hero-artwork trace latches so
        // it survives a relaunch, and the switch that turns it back off therefore
        // has to run somewhere that always runs — a tab-change hook does not, when
        // the app opens on the profile picker and never reaches the tabs.
        HeroArtDiagnostics.armLatchIfTracing()
    }

    var body: some Scene {
        WindowGroup {
            // A profile that follows System must not inherit the primary profile's override.
            Group {
                if !ReleaseChannelLaunch.shared.isReady {
                    ProgressView()
                } else if let launchProfiles {
                    #if DEBUG
                    if showsSubtitleFileMatchPreview {
                        SubtitleFileMatchPreview {
                            showsSubtitleFileMatchPreview = false
                        }
                    } else {
                        RootView(appState: shell.value { AppState(profilesModel: launchProfiles) })
                    }
                    #else
                    RootView(appState: shell.value { AppState(profilesModel: launchProfiles) })
                    #endif
                } else {
                    ICloudSetupUnavailableView {
                        launchProfiles = SyncSetupLaunchPreparation.prepareProfiles()
                    }
                }
            }
            // Back must never quit the app just because focus hasn't settled —
            // see `TVBackButtonGuard`.
            .tvBackButtonGuard()
            .environment(SearchPlozzIntent.inbox)
            .plozzBrandScope()
            .correctsUnannouncedForeground()
            .diagnosticRecordingStatus()
        }
    }
}

struct SearchPlozzIntent: ShowInAppSearchResultsIntent {
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let title: LocalizedStringResource = "Search Plozz"
    static let searchScopes: [StringSearchScope] = [.general, .movies, .tv]
    @MainActor static let inbox = TVSearchIntentInbox()

    @Parameter(title: "Search")
    var criteria: StringSearchCriteria

    @MainActor
    func perform() async throws -> some IntentResult {
        Self.inbox.submit(criteria.term)
        return .result()
    }
}
