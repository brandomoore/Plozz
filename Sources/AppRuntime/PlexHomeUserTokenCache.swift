import Foundation
import FeatureAuthCore

/// Keep this cache for credential removal only. A Plex Home user can add a PIN after the protection
/// check, so cached tokens cannot authorize a new session.
public struct PlexHomeUserTokenCache {
    private let secureStore: SecureStore
    private static let indexKey = "__index__"

    public init(store: SecureStore) {
        self.secureStore = store
    }

    public static func makeDefault() -> PlexHomeUserTokenCache {
        #if canImport(Security)
        return PlexHomeUserTokenCache(store: KeychainStore(service: "com.plozz.app.plexhomeuser"))
        #else
        return PlexHomeUserTokenCache(store: InMemorySecureStore())
        #endif
    }

    private func entryKey(account: String, homeUser: String) -> String {
        "\(account)\u{1F}\(homeUser)"
    }

    func token(account: String, homeUser: String) -> String? {
        secureStore.string(for: entryKey(account: account, homeUser: homeUser))
    }

    func discoverToken(account: String, homeUser: String) -> String? {
        secureStore.string(for: discoverKey(account: account, homeUser: homeUser))
    }

    func storeDiscoverToken(_ token: String, account: String, homeUser: String) {
        try? secureStore.setString(token, for: discoverKey(account: account, homeUser: homeUser))
        recordEntry(account: account, homeUser: homeUser)
    }

    private func discoverKey(account: String, homeUser: String) -> String {
        entryKey(account: account, homeUser: homeUser) + "\u{1F}discover"
    }

    func store(token: String, account: String, homeUser: String) {
        try? secureStore.setString(token, for: entryKey(account: account, homeUser: homeUser))
        recordEntry(account: account, homeUser: homeUser)
    }

    private func recordEntry(account: String, homeUser: String) {
        var index = loadIndex()
        index[account, default: []].insert(homeUser)
        saveIndex(index)
    }

    func remove(account: String, homeUser: String) {
        try? secureStore.removeValue(for: entryKey(account: account, homeUser: homeUser))
        try? secureStore.removeValue(for: discoverKey(account: account, homeUser: homeUser))
        var index = loadIndex()
        if var users = index[account] {
            users.remove(homeUser)
            if users.isEmpty { index[account] = nil } else { index[account] = users }
            saveIndex(index)
        }
    }

    func removeAll(account: String) {
        var index = loadIndex()
        for homeUser in index[account] ?? [] {
            try? secureStore.removeValue(for: entryKey(account: account, homeUser: homeUser))
            try? secureStore.removeValue(for: discoverKey(account: account, homeUser: homeUser))
        }
        index[account] = nil
        saveIndex(index)
    }

    func removeAll() {
        let index = loadIndex()
        for (account, users) in index {
            for homeUser in users {
                try? secureStore.removeValue(for: entryKey(account: account, homeUser: homeUser))
                try? secureStore.removeValue(for: discoverKey(account: account, homeUser: homeUser))
            }
        }
        try? secureStore.removeValue(for: Self.indexKey)
    }

    // MARK: Index

    private func loadIndex() -> [String: Set<String>] {
        guard let raw = secureStore.string(for: Self.indexKey),
              let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: [String]].self, from: data)
        else { return [:] }
        return decoded.mapValues(Set.init)
    }

    private func saveIndex(_ index: [String: Set<String>]) {
        let encodable = index.mapValues(Array.init)
        guard let data = try? JSONEncoder().encode(encodable),
              let raw = String(data: data, encoding: .utf8)
        else { return }
        try? secureStore.setString(raw, for: Self.indexKey)
    }
}
