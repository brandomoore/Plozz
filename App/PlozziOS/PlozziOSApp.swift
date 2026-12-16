import AppShelliOS
import AppRuntime
import CoreModels
import CoreUI
import FeatureSettings
import SwiftUI
import UIKit

private final class PlozziOSAppDelegate: UIResponder, UIApplicationDelegate {
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        MacPlayback.updateMainMenu(with: builder)
    }

    func application(
        _ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        PlozziOSWindowOrientation.supportedOrientations(for: window)
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions:
            [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        PlozziOSDownloadNotificationBridge.activate()
        PlozziOSBackgroundSessionBridge.activate()
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        PlozziOSBackgroundSessionBridge.handleEvents(
            identifier: identifier,
            completionHandler: completionHandler
        )
    }
}

@main
struct PlozziOSApp: App {
    @State private var launchProfiles: ProfilesModel?
    @UIApplicationDelegateAdaptor(PlozziOSAppDelegate.self) private var appDelegate

    init() {
        _ = AppInstallation.current
        let profiles = SyncSetupLaunchPreparation.prepareProfiles()
        _launchProfiles = State(initialValue: profiles)
        PlozziOSCarPlaySceneDelegate.prepare(profiles: profiles)
        ProcessSignalPolicy.ignoreBrokenPipe()
        URLCache.shared = URLCache(
            memoryCapacity: 64 * 1024 * 1024,
            diskCapacity: 512 * 1024 * 1024,
            directory: nil
        )
        // Mirrors the tvOS entry point. `PLZSTALL=1` arms the opt-in main-actor
        // wake-up probe, which is how a device run can attribute the post-back
        // navigation lock to a real stall instead of a screenshot guess.
        MainActor.assumeIsolated { MainThreadStallProbe.startIfRequested() }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if !ReleaseChannelLaunch.shared.isReady {
                    ProgressView()
                } else if let launchProfiles {
                    PlozziOSRootView(profiles: launchProfiles)
                } else {
                    ICloudSetupUnavailableView {
                        launchProfiles = SyncSetupLaunchPreparation.prepareProfiles()
                        PlozziOSCarPlaySceneDelegate.prepare(profiles: launchProfiles)
                    }
                }
            }
            .diagnosticRecordingStatus()
            .plozzBrandScope()
        }
    }
}
