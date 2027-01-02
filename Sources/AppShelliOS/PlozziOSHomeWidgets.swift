#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import FeatureHomeCore
import Foundation
import HomeWidgetRuntime
import SwiftUI

extension PlozziOSAppModel {
    /// Unlocking a profile in the app does not authorize exposing its PIN-protected history in
    /// widgets.
    var homeWidgetScope: String? {
        guard homeWidgets.store != nil, allowsHomeContentAccess, !isOfflineMode,
              accountsProviders.hasResolvedAccounts, !accountsProviders.profileShowsPINLock(profiles.activeProfile),
              plexHomeUsers.plexReauthentication == nil, plexHomeUsers.pendingPlexUserSelection == nil
        else { return nil }
        // Plex credentials are not observable, so read the identity generation to track
        // changes.
        _ = plexHomeUsers.plexIdentityGeneration
        let accounts = accountsProviders.resolvedActiveAccounts
        guard !accounts.isEmpty, Set(accounts.map(\.account.id)) ==
                Set(accountsProviders.activeAccountIDs(forProfile: profiles.activeProfileID)) else { return nil }
        let visibility = settings.homeVisibility.visibility
        let spoilers = settings.spoilers.settings
        let identity = accountsProviders.liveTVAuthorizationID
        let requestScope = UpcomingFeedLoader.scopeKey(
            profileID: profiles.activeProfileID, accounts: accounts, requestIdentity: seerService.requestIdentity,
            connectionRevision: nil, language: "", regionCode: nil, requestServerURL: seerService.savedBaseURLString
        )
        return HomeWidgetPublisher.scope(identity: identity, requestScope: requestScope, visibility: visibility,
                                         spoilers: spoilers, tracker: settings.playback.trackerWatchHistory.exportScope)
    }
}

typealias PlozziOSHomeWidgetPublisher = HomeWidgetPublisher

extension HomeWidgetPublisher {
    func publish(_ input: Input, appModel: PlozziOSAppModel) async {
        await publish(input, currentScope: { appModel.homeWidgetScope }) { fetch in
            await HomeWidgetCards.make(watching: input.watching ?? [], upcoming: input.upcoming ?? [],
                                       appModel: appModel, allowsArtworkFetch: fetch)
        }
    }
}

struct PlozziOSWidgetPublication: View {
    let appModel: PlozziOSAppModel
    let home: HomeViewModel
    let upcomingScope: String
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase

    private var unconfirmedScope: String? {
        let model = home.upcoming
        guard scenePhase == .active, model.scopeKey == upcomingScope, model.refreshRevision == 0,
              !model.isLoading, model.confirmedReleases == nil, model.failedSourceCount == 0,
              appModel.settings.homeVisibility.visibility.isGlobalRowEnabled(.upcoming),
              let scope = appModel.homeWidgetScope, scope == appModel.homeWidgets.scope else { return nil }
        return scope
    }

    var body: some View {
        @Bindable var publisher = appModel.homeWidgets
        let value = input
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .task(id: value, priority: .utility) {
                if let value { await appModel.homeWidgets.publish(value, appModel: appModel) }
            }
            .task(id: unconfirmedScope, priority: .utility) {
                guard let scope = unconfirmedScope, await publisher.hasUpcomingWidget(),
                      !Task.isCancelled, unconfirmedScope == scope else { return }
                home.upcoming.refreshRevision += 1
            }
            .onChange(of: publisher.selection?.id, initial: true) { _, id in
                if id != nil, home.upcoming.confirmedReleases == nil { home.upcoming.refreshRevision += 1 }
            }
            .plozzFullScreenCover(item: $publisher.selection) { selection in
                NavigationStack {
                    Group {
                        if selection.scope != appModel.homeWidgetScope { Color.clear }
                        else if let releases = input?.upcoming {
                            if let release = releases.first(where: { PlozziOSHomeWidgetCards.upcomingID($0) == selection.id }) {
                                PlozziOSItemPage(appModel: appModel, item: release.item)
                            } else {
                                ContentUnavailableView("Title unavailable", systemImage: "calendar")
                            }
                        } else if home.upcoming.scopeKey == upcomingScope, !home.upcoming.isLoading,
                                  home.upcoming.failedSourceCount > 0 {
                            ContentUnavailableView("Title unavailable", systemImage: "calendar")
                        } else { ProgressView() }
                    }
                    .plozziOSItemNavigation(appModel: appModel)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", systemImage: "xmark") { publisher.selection = nil }
                                .labelStyle(.iconOnly)
                        }
                    }
                }
            }
    }

    private var input: PlozziOSHomeWidgetPublisher.Input? {
        guard let scope = appModel.homeWidgets.scope, scope == appModel.homeWidgetScope else { return nil }
        let visibility = appModel.settings.homeVisibility.visibility
        var upcoming: [UpcomingRelease]?
        if home.upcoming.scopeKey == upcomingScope {
            upcoming = home.confirmedUpcomingForExport(visibility: visibility)
        }
        return .init(scope: scope, watching: home.confirmedContinueWatchingForExport, upcoming: upcoming,
                     language: locale.identifier, visibility: visibility)
    }
}
#endif
