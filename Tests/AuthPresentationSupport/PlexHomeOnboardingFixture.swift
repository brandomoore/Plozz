import CoreModels
@testable import CoreUI
import SwiftUI

struct PlexHomeOnboardingFixture: View {
    @State private var result: String?
    @State private var imported = false
    @State private var importedLocalProfile: String?

    private var users: [PlexHomeUser] {
        let initial: [PlexHomeUser] = [
            .init(id: "parent", name: "alexander-morgan", requiresPIN: true, isAdmin: true),
            .init(id: "child", name: "Sam", requiresPIN: false, isRestricted: true),
            .init(id: "guest", name: "Taylor", requiresPIN: false)
        ]
        if ProcessInfo.processInfo.arguments.contains("--plex-home-single-user") { return [initial[0]] }
        guard ProcessInfo.processInfo.arguments.contains("--plex-home-long-list") else { return initial }
        return initial + (1...13).map {
            .init(id: "viewer-\($0)", name: String(format: "Viewer %02d", $0), requiresPIN: false)
        }
    }

    var body: some View {
        Group {
            if let result {
                Text(verbatim: result)
                    .accessibilityIdentifier("plex-home-result")
            } else {
                PlexHomeOnboardingContent(serverName: "Cedar House", users: users, existingUserIDs: ["parent"],
                    profileChoices: ProcessInfo.processInfo.arguments.contains("--plex-home-shared-user")
                        ? ["parent": ["first": "First viewer", "second": "Second viewer"]] : [:],
                    reduceMotion: ProcessInfo.processInfo.arguments.contains("--plex-home-reduce-motion"), onImportAll: { choices in
                    imported = true
                    importedLocalProfile = choices["parent"]
                    return .added
                }) { user, addAll, choices in
                    result = addAll != imported ? "incorrect-import" : "\(user.id):\(addAll ? "all" : "one")"
                    if let id = choices["parent"] { result? += ":\(id)" }
                    if addAll, importedLocalProfile != choices["parent"] { result = "incorrect-profile" }
                    return true
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { AppBackground(palette: .dark) }
        .environment(\.themePalette, .dark)
        .environment(\.colorScheme, .dark)
        #if os(iOS)
        .environment(\.plozzMetrics, .touch(density: .standard))
        #endif
    }
}
