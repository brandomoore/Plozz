@_exported import TrackerRuntime

extension AccountsProvidersModel: TrackerHistoryHost, WatchlistAccountsProviding {
    public func plexAccountToken(for accountID: String) -> String? { accountStore.plexAccountToken(for: accountID) }
}
