import AppShellMac
import SwiftUI

@main
struct PlozzMacApp: App {
    @State private var session = MacSession()

    var body: some Scene {
        Window("Plozz", id: "main") {
            // Hosted tests mount their own windows and explicitly supply their accounts.
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil {
                Color.clear
            } else {
                MacRootView(session: session)
                    .frame(minWidth: 760, minHeight: 480)
            }
        }
        .defaultSize(width: 1240, height: 800)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .commands { MacMediaCommands() }
        Settings { MacPlaybackSettings(session: session) }
            .windowStyle(.hiddenTitleBar)
    }
}
