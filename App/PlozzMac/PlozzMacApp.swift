import AppShellMac
import SwiftUI

@main
struct PlozzMacApp: App {
    @State private var session = MacSession()

    // Hosted tests can exercise the real scene without restoring the signed-in account.
    @MainActor @Observable
    final class HostedWindow {
        var session: MacSession?
    }

    static let hostedWindow = HostedWindow()

    private var windowSession: MacSession? {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil {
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
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .commands { MacMediaCommands() }
        Settings { MacPlaybackSettings(session: session) }
            .windowStyle(.hiddenTitleBar)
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
