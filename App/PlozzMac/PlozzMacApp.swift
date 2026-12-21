import AppShellMac
import SwiftUI
#if PLOZZ_DIRECT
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
        .defaultSize(width: 1240, height: 800)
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
                MacUpdateCommands(updates: updates)
            }
            #endif
        }
        Settings { MacPlaybackSettings(session: session) }
            .windowStyle(.hiddenTitleBar)
    }

    #if PLOZZ_DIRECT
    @MainActor
    private final class MacUpdates: ObservableObject {
        let controller: SPUStandardUpdaterController
        @Published private(set) var canCheck = false
        @Published private(set) var automatic = false

        init(start: Bool) {
            controller = SPUStandardUpdaterController(
                startingUpdater: start, updaterDelegate: nil, userDriverDelegate: nil
            )
            controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
            controller.updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automatic)
        }
    }

    private struct MacUpdateCommands: View {
        @ObservedObject var updates: MacUpdates
        var body: some View {
            Button(MacUpdateLabels.check) { updates.controller.checkForUpdates(nil) }
                .disabled(!updates.canCheck)
            Toggle(MacUpdateLabels.automatic, isOn: Binding(
                get: { updates.automatic },
                set: { updates.controller.updater.automaticallyChecksForUpdates = $0 }
            ))
        }
    }
    #endif

    // The shared catalog is extracted with the standard (non-DMG) scheme.
    private enum MacUpdateLabels {
        static let check = LocalizedStringResource("Check for Updates…")
        static let automatic = LocalizedStringResource("Automatically Check for Updates")
    }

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
