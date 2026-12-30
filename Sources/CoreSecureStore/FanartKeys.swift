import Foundation
import CoreModels

package enum FanartKeys {
    package static let project = (Bundle.main.object(forInfoDictionaryKey: "FanartAPIKey") as? String)
        .flatMap { $0.isEmpty || $0.contains("$(") ? nil : $0 }
    private static let store = KeychainStore(service: "com.plozz.app.household")
    private static let account = "com.plozz.metadata.fanartClientKey"

    package static var personal: String? { store.string(for: account) }
    package static var cacheScope: String { personal.map(WatchlistReconciliationIdentity.credential) ?? "" }

    package static func update(_ key: String?) throws {
        if let key {
            try store.setString(key, for: account)
        } else {
            try store.removeValue(for: account)
        }
    }
}
