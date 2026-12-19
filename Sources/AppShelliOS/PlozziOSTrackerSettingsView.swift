#if os(iOS)
import CoreModels
import CoreUI
import MDBListService
import SwiftUI
import FeatureSettings

struct PlozziOSTrackerSettingsView: View {
    let appModel: PlozziOSAppModel
    @Environment(\.mdbListService) private var mdbList
    @State private var destination: SettingsSearchPage?

    private var pages: [SettingsSearchPage] {
        appModel.trackers.pages.filter { $0 != .mdbList || mdbList != nil }
    }

    var body: some View {
        @Bindable var playback = appModel.settings.playback
        List {
            SettingsSectionGroup {
                TrackerOnlyWatchHistoryControl(playback: playback)
                if !playback.settings.trackerOnlyWatchHistory {
                    SettingsDescribedControl {
                        Toggle("Sync across servers", isOn: $playback.settings.syncWatchAcrossServers)
                            .accessibilityIdentifier("cross-server-watch-sync")
                            .settingsSearchAnchor("cross-server-watch-sync")
                    } description: {
                        Text("Sync watched status and playback progress across all your servers. Mark a movie watched in Plozz, and it’s marked watched on every server that has it.")
                    }
                }
            }
            .settingsSearchGroup(["tracker-only-watch-history", "cross-server-watch-sync"])

            SettingsSectionGroup {
                ForEach(pages, id: \.self) { page in
                    if let account = page.trackerAccount {
                        Button { destination = page } label: {
                            SettingsDisclosureLabel { Text(verbatim: account.name) }
                        }
                        .settingsActionRow()
                        .accessibilityIdentifier("settings-page-\(account.rowID)")
                    }
                }
            } footer: {
                if !playback.settings.trackerOnlyWatchHistory {
                    Text("Connect a tracker to report what you watch in this profile. Syncing history to media shares is optional.")
                }
            }
        }
        .settingsPageSurface()
        .navigationTitle("Trackers")
        .navigationDestination(item: $destination) { page in
            PlozziOSTrackerAccountPage(page: page, appModel: appModel)
        }
    }
}

struct PlozziOSTrackerAccountPage: View {
    let page: SettingsSearchPage
    let appModel: PlozziOSAppModel
    @Environment(\.mdbListService) private var mdbList
    @State private var browser = TrackerBrowserAuthorization()

    var body: some View {
        if let account = page.trackerAccount, appModel.trackers.pages.contains(page), page != .mdbList || mdbList != nil {
            List {
                Group {
                    if page == .mdbList, let mdbList {
                        MDBListSettingsContent(service: mdbList, history: MDBListHistoryActions(
                            makeEnrollment: appModel.makeMDBListHistoryImport,
                            makeTransfer: appModel.makeMDBListHistoryTransfer
                        )) {
                            if mdbList.usesBrowserSignIn {
                                mdbList.connect { url, callback in try await browser.authorize(url: url, callback: callback) }
                            } else { mdbList.connect() }
                        }
                    } else {
                        TrackerAccountContent(page: page, services: appModel.trackers, makeSession: appModel.makeTrackerHistoryImport)
                    }
                }
                .settingsSearchGroup(SettingsSearchCatalog.targets(on: page))
            }
            .settingsPageSurface()
            .navigationTitle(Text(verbatim: account.name))
            .task { await appModel.trackers.refreshAccount(page) }
        } else {
            ContentUnavailableView("Setting unavailable", systemImage: "magnifyingglass")
        }
    }
}
#endif
