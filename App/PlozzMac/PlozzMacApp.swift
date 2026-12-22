import AppShellMac
import SwiftUI
#if PLOZZ_DIRECT
import Combine
import Sparkle
#endif

@main
struct PlozzMacApp: App {
    @State private var session: MacSession
    @Environment(\.openWindow) private var openWindow
    #if PLOZZ_DIRECT
    private let updates = MacUpdates(start: !Self.isTesting)
    #endif

    private static var isTesting: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
    }

    init() {
        let session = MacSession()
        _session = State(initialValue: session)
        if !Self.isTesting {
            MacSession.activateDownloadNotifications()
            MediaVoice.current = session
        }
    }

    // Hosted tests can exercise the real scene without restoring the signed-in account.
    @MainActor @Observable
    final class HostedWindow {
        var session: MacSession?
    }

    static let hostedWindow = HostedWindow()

    private var windowSession: MacSession? {
        if Self.isTesting {
            return Self.hostedWindow.session
        }
        return session
    }

    var body: some Scene {
        Window(Text(verbatim: "Plozz"), id: "main") {
            if let session = windowSession {
                MacRootView(session: session)
                    .frame(minWidth: 760, minHeight: 480)
            } else {
                EmptyTestScene()
            }
        }
        .defaultSize(MacRootView.defaultWindowSize)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .onChange(of: session.downloadNotificationID) { _, id in
            if !Self.isTesting, id != nil { openWindow(id: "main") }
        }
        .onChange(of: session.voiceWindowRequest) { _, _ in
            if !Self.isTesting { openWindow(id: "main") }
        }
        .commands {
            MacMediaCommands()
            #if PLOZZ_DIRECT
            CommandGroup(after: .appInfo) {
                Button(MacSoftwareUpdateSettings.checkTitle) { updates.check() }
                    .disabled(!updates.canCheck)
            }
            #endif
        }
        Settings {
            #if PLOZZ_DIRECT
            MacPlaybackSettings(session: session, updates: updates)
            #else
            MacPlaybackSettings(session: session)
            #endif
        }
        .windowStyle(.hiddenTitleBar)
    }

    #if PLOZZ_DIRECT
    @MainActor @Observable
    final class MacUpdates: MacSoftwareUpdating {
        let controller: SPUStandardUpdaterController
        private(set) var canCheck = false
        private(set) var automatic = false
        private(set) var installs = false
        private(set) var lastChecked: Date?
        @ObservationIgnored private var observations = Set<AnyCancellable>()

        init(start: Bool) {
            controller = SPUStandardUpdaterController(
                startingUpdater: start, updaterDelegate: nil, userDriverDelegate: nil
            )
            let updater = controller.updater
            updater.publisher(for: \.canCheckForUpdates).sink { [weak self] ready in
                self?.canCheck = ready
                self?.lastChecked = self?.controller.updater.lastUpdateCheckDate
            }.store(in: &observations)
            updater.publisher(for: \.automaticallyChecksForUpdates).sink { [weak self] value in
                self?.automatic = value
            }.store(in: &observations)
            updater.publisher(for: \.automaticallyDownloadsUpdates).sink { [weak self] value in
                self?.installs = value
            }.store(in: &observations)
        }

        func check() { controller.checkForUpdates(nil) }
        func setAutomatic(_ enabled: Bool) { controller.updater.automaticallyChecksForUpdates = enabled }
        func setInstalls(_ enabled: Bool) { controller.updater.automaticallyDownloadsUpdates = enabled }
    }
    #endif

    // Suppressing the sole Window scene terminates the test runner when a fixture
    // closes. Keep it alive but invisible until a real window test supplies a session.
    private struct EmptyTestScene: NSViewRepresentable {
        final class Placeholder: NSView {
            override func viewWillMove(toWindow window: NSWindow?) {
                super.viewWillMove(toWindow: window)
                window?.alphaValue = 0
                window?.ignoresMouseEvents = true
            }
        }

        func makeNSView(context: Context) -> Placeholder { Placeholder() }
        func updateNSView(_ view: Placeholder, context: Context) {}
    }
}
