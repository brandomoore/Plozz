import Foundation
import CoreModels
import CoreNetworking
import ProviderJellyfin

public struct ServerNameRefresher: Sendable {
    private let accountStore: AccountPersisting
    private let http: HTTPClient

    public init(accountStore: AccountPersisting, http: HTTPClient = URLSessionHTTPClient()) {
        self.accountStore = accountStore
        self.http = http
    }

    @discardableResult
    public func refresh() async -> Int {
        let accounts = accountStore.loadAccounts()
        let deviceID = accountStore.deviceID()
        var updated = 0

        for account in accounts where account.server.provider.usesMediaBrowserAPI {
            let client = JellyfinClient(
                baseURL: account.server.baseURL,
                deviceProfile: JellyfinDeviceProfile(deviceID: deviceID),
                providerKind: account.server.provider,
                http: http
            )
            let info: MediaServer
            do {
                try Task.checkCancellation()
                info = try await client.publicSystemInfo()
                try Task.checkCancellation()
            } catch {
                if error is CancellationError || (error as? AppError) == .cancelled { return updated }
                PlozzLog.auth.info("Server metadata refresh failed: \(String(describing: error))")
                continue
            }
            let addressChanged = info.baseURL != account.server.baseURL
            if addressChanged, info.id != account.server.id {
                PlozzLog.auth.error("Server metadata refresh rejected a redirected server identity mismatch")
                continue
            }
            guard !info.name.isEmpty,
                  info.name != account.server.name || addressChanged else { continue }

            var server = account.server
            server.name = info.name
            server.baseURL = info.baseURL
            if server.version == nil { server.version = info.version }
            do {
                try accountStore.updateServerMetadata(expected: account, server: server)
                updated += 1
                PlozzLog.auth.info("Server metadata refreshed addressChanged=\(addressChanged)")
            } catch {
                PlozzLog.auth.error("ServerNameRefresher: failed to update \(account.id): \(error.localizedDescription)")
            }
        }
        return updated
    }
}
