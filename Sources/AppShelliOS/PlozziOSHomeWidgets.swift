#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import FeatureHomeCore
import Foundation
import HomeWidgetRuntime
import SwiftUI

extension PlozziOSAppModel {
    /// Admission covers pending profile and parental challenges. External surfaces must also
    /// exclude the admitted viewer's own PIN-protected history.
    var homeWidgetScope: String? {
        guard homeWidgets.store != nil, allowsHomeContentAccess, !isOfflineMode,
              accountsProviders.hasResolvedAccounts, !accountsProviders.profileShowsPINLock(profiles.activeProfile),
              plexHomeUsers.plexReauthentication == nil, plexHomeUsers.pendingPlexUserSelection == nil
        else { return nil }
        // Effective Plex credentials are not observable themselves.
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

/// Keep widget observation out of the tab shell's body. Read only the bounded projection
/// and use SwiftUI task cancellation to supersede in-flight artwork when either feed changes.
struct PlozziOSWidgetPublication: View {
    let appModel: PlozziOSAppModel
    let home: HomeViewModel
    let upcomingScope: String
    @Environment(\.locale) private var locale

    var body: some View {
        @Bindable var publisher = appModel.homeWidgets
        let value = input
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .task(id: value, priority: .utility) {
                if let value { await appModel.homeWidgets.publish(value, appModel: appModel) }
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
        if visibility.isGlobalRowEnabled(.upcoming), home.upcoming.scopeKey == upcomingScope, !home.upcoming.isLoading {
            upcoming = home.homeReleases(for: home.state.value, visibility: visibility)
                .releases(including: visibility.upcomingCategories(for: .global(.upcoming)))
        }
        return .init(scope: scope, watching: home.confirmedContinueWatchingForExport, upcoming: upcoming,
                     language: locale.identifier, visibility: visibility)
    }
}
#endif
