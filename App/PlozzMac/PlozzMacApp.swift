import AppShellMac
import SwiftUI

@main
struct PlozzMacApp: App {
    var body: some Scene {
        Window("Plozz", id: "main") {
            MacRootView()
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1240, height: 800)
        .windowStyle(.hiddenTitleBar)
        .commands { MacMediaCommands() }
        Settings { MacPlaybackSettings() }
    }
}
