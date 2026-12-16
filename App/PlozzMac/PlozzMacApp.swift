import AppShellMac
import SwiftUI

@main
struct PlozzMacApp: App {
    @State private var session = MacSession()

    var body: some Scene {
        Window("Plozz", id: "main") {
            MacRootView(session: session)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1240, height: 800)
        .windowStyle(.hiddenTitleBar)
        .commands { MacMediaCommands() }
        Settings { MacPlaybackSettings(session: session) }
    }
}
