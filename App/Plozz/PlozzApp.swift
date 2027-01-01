import AppIntents
import SwiftUI
import UIKit
import AppShell
import AppRuntime
import CoreModels
import CoreUI
import FeatureSettings
import TopShelfKit
#if DEBUG
import FeaturePlayback
#endif

@main
struct PlozzApp: App {
    @State private var launchProfiles: ProfilesModel?
    @State private var shell = LazyViewState<AppState>()
    #if DEBUG
    @State private var showsSubtitleFileMatchPreview = SubtitleFileMatchPreview.isRequested()
    #endif

    init() {
        LaunchDiagnostics.shared.begin(
            build: AppInfo.build, prewarmed: ProcessInfo.processInfo.environment["ActivePrewarm"] == "1"
        )
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { _ in LaunchDiagnostics.shared.noteBackground() }
        if !TopShelfSettingsModel.shared.settings.isEnabled { TopShelfPublisher.revoke() }
        _ = AppInstallation.current
        let profiles = SyncSetupLaunchPreparation.prepareProfiles()
        _launchProfiles = State(initialValue: profiles)
        LaunchDiagnostics.shared.mark(.launchPrepared)
        if profiles == nil { LaunchDiagnostics.shared.finish(screen: .setupUnavailable) }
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
            LiveTVSiriPhrases.install(profileID: { profiles?.siriLiveTVProfileID(isAuthorized: false) })
        }
        // The trace latch survives relaunch, so its off switch must run even when the app
        // never gets past the profile picker.
        HeroArtDiagnostics.armLatchIfTracing()
    }

    var body: some Scene {
        WindowGroup {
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
