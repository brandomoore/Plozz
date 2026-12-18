#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI
import TrackerRuntime
import TrackerSettingsUI

struct MacTrackerSettings: View {
    let runtime: MacTrackerRuntime
    @Binding var selected: SettingsSearchPage?

    var body: some View {
        @Bindable var playback = runtime.playback
        let pages = runtime.services.pages
        Form {
            if let selected, pages.contains(selected), selected.trackerAccount != nil {
                TrackerAccountContent(page: selected, services: runtime.services, makeSession: runtime.makeSession)
                    .id(selected)
                    .environment(playback)
                    .task(id: selected) {
                        guard runtime.authorized else { return }
                        await runtime.services.refreshAccount(selected)
                    }
            } else {
                MacSettingsSection(title: "Watch history", systemImage: "clock") {
                    TrackerOnlyWatchHistoryControl(playback: playback)
                    if !playback.settings.trackerOnlyWatchHistory {
                        Toggle("Sync across servers", isOn: $playback.settings.syncWatchAcrossServers)
                            .disabled(runtime.accounts.count < 2)
                            .macSetting("cross-server-watch-sync")
                    }
                }
                MacSettingsSection(title: "Trackers", systemImage: "link") {
                    ForEach(pages, id: \.self) { page in
                        if let account = page.trackerAccount {
                            Button { selected = page } label: {
                                HStack {
                                    Text(verbatim: account.name)
                                    Spacer()
                                    Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("settings-page-\(account.rowID)")
                        }
                    }
                }
            }
        }
        .toggleStyle(MacSettingsSwitchStyle())
        .disabled(!runtime.authorized)
    }
}
#endif
