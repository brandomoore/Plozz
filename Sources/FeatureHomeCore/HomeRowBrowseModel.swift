import CoreModels
import HomeBrowseKit

public typealias HomeRowBrowseModel = HomeBrowseKit.HomeRowBrowseModel
public typealias HomeRowBrowseQuery = HomeBrowseKit.HomeRowBrowseQuery

public extension HomeRowBrowseModel {
    static func tagged(
        _ tag: String, excluding subject: MediaItem, accounts: [ResolvedAccount],
        disabledKeys: Set<String>, identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) -> HomeRowBrowseModel {
        tagged(tag, excluding: subject, accounts: accounts, disabledKeys: disabledKeys, identitySources: identitySources,
               discover: { accounts in
                   let result = await HomeAggregator().libraryDiscovery(from: accounts)
                   return FanoutResult(value: result.libraries, failures: result.failures, pending: [])
               }, isCurrent: isCurrent)
    }
}
