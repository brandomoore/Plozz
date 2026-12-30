import Foundation
import CoreModels

public struct MediaShareAccountService: Sendable {
    private let runtime: any MediaShareRuntime

    public init(runtime: any MediaShareRuntime) {
        self.runtime = runtime
    }

    public func mediaShareAccountKey(for account: Account?) -> String? {
        guard let account, account.server.provider == .mediaShare else { return nil }
        return account.id
    }

    public func mediaShareAccountKeys(in accounts: [Account]) -> [String] {
        accounts
            .filter { $0.server.provider == .mediaShare }
            .map(\.id)
    }

    public func retireCredential(for account: Account) {
        guard account.server.provider == .mediaShare else { return }
        let runtime = self.runtime
        let accountID = account.id
        let credentialRevision = account.credentialRevision
        Task {
            await runtime.retire(
                accountID: accountID,
                credentialRevision: credentialRevision
            )
        }
    }

    public func invalidate(shareAccountKey: String) {
        let runtime = self.runtime
        Task {
            await runtime.invalidate(accountKey: shareAccountKey)
        }
    }
}
