#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import FeatureHomeCore
import SwiftUI

struct PlozziOSDiscoverView: View {
    let appModel: PlozziOSAppModel
    let browseModel: DiscoverBrowseModel
    let isActive: Bool

    var body: some View {
        DiscoverBrowseView(model: browseModel, isActive: isActive, embeddedInSearch: true) { feed, items, loading, loadMore in
            PlozziOSHomeMediaRail(
                title: Text(feed.title), items: items, style: .poster, appModel: appModel,
                loadingPlaceholderCount: loading ? 6 : 0, onLoadMore: loadMore
            )
        }
    }

    static func makeModel(appModel: PlozziOSAppModel, audience: PlozziOSSearchAudience, language: String) -> DiscoverBrowseModel {
        DiscoverRuntime.makeModel(
            namespace: appModel.profiles.activeNamespace, accounts: appModel.accountsProviders.homeAccounts,
            identitySources: appModel.identityIndex.identitySourcesProvider,
            visibility: appModel.settings.homeVisibility.visibility, seer: appModel.seerService,
            language: language,
            pendingWatchMutations: { [weak appModel] in await appModel?.pendingWatchMutations() ?? [] },
            isCurrent: { [weak appModel, audience] in
                guard let appModel else { return false }
                return audience.permitsDiscovery(in: appModel)
            }
        )
    }
}
#endif
