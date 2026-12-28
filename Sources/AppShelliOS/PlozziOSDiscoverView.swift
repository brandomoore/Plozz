#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import FeatureHomeCore
import SwiftUI

struct PlozziOSDiscoverView<Header: View>: View {
    let appModel: PlozziOSAppModel
    let browseModel: DiscoverBrowseModel
    let isActive: Bool
    @ViewBuilder let header: () -> Header

    var body: some View {
        DiscoverBrowseView(model: browseModel, isActive: isActive, embeddedInSearch: true, scrollHeader: header) { feed, items, loading, loadMore in
            if items.isEmpty && loading {
                PlozziOSHomeSkeletonRail(
                    title: Text(feed.title), style: .poster,
                    showsCaption: appModel.settings.cardStyle.captions.showsLabels(in: .home)
                )
            } else {
                PlozziOSHomeMediaRail(
                    title: Text(feed.title), items: items, style: .poster, appModel: appModel,
                    loadingPlaceholderCount: loading ? 6 : 0, onLoadMore: loadMore
                )
            }
        }
    }
}

extension PlozziOSSearchAudience {
    @MainActor func makeBrowseModel(appModel: PlozziOSAppModel, language: String) -> DiscoverBrowseModel {
        DiscoverRuntime.makeModel(
            namespace: appModel.profiles.activeNamespace, accounts: appModel.accountsProviders.homeAccounts,
            identitySources: appModel.identityIndex.identitySourcesProvider,
            visibility: appModel.settings.homeVisibility.visibility, seer: appModel.seerService,
            language: language,
            pendingWatchMutations: { [weak appModel] in await appModel?.pendingWatchMutations() ?? [] },
            isCurrent: { [weak appModel] in
                guard let appModel else { return false }
                return permitsDiscovery(in: appModel)
            }
        )
    }
}
#endif
