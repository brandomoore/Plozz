import Foundation

public final class PlexDiscoverTokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var tokensByAccountID: [String: String] = [:]

    public init() {}

    public func token(for accountID: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return tokensByAccountID[accountID]
    }

    public func setToken(_ token: String?, for accountID: String) {
        lock.lock(); defer { lock.unlock() }
        tokensByAccountID[accountID] = token
    }

    public func removeAll() {
        lock.lock(); defer { lock.unlock() }
        tokensByAccountID.removeAll()
    }
}
