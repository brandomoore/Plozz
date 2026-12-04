#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import FeatureHomeCore
import SwiftUI

struct PlozziOSDiscoverView: View {
    let appModel: PlozziOSAppModel
    let audience: PlozziOSSearchAudience
    let isActive: Bool
    @Environment(\.locale) private var locale
    @State private var browseModel: DiscoverBrowseModel?

    var body: some View {
        Group {
            if let browseModel {
                DiscoverBrowseView(model: browseModel, isActive: isActive, embeddedInSearch: true) { feed, items, loading, loadMore in
                    PlozziOSHomeMediaRail(
                        title: Text(feed.title), items: items, style: .poster, appModel: appModel,
                        loadingPlaceholderCount: loading ? 6 : 0, onLoadMore: loadMore
                    )
                }
            } else {
                Color.clear
            }
        }
        .task(id: isActive) {
            guard isActive, !Task.isCancelled, browseModel == nil, audience.permitsDiscovery(in: appModel) else { return }
            browseModel = DiscoverRuntime.makeModel(
                namespace: appModel.profiles.activeNamespace, accounts: appModel.accountsProviders.homeAccounts,
                identitySources: appModel.identityIndex.identitySourcesProvider,
                visibility: appModel.settings.homeVisibility.visibility, seer: appModel.seerService,
                language: locale.identifier,
                pendingWatchMutations: { [weak appModel] in await appModel?.pendingWatchMutations() ?? [] },
                isCurrent: { [weak appModel, audience] in
                    guard let appModel else { return false }
                    return audience.permitsDiscovery(in: appModel)
                }
            )
        }
    }
}
#endif
