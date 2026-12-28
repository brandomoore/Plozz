import CoreModels
import Observation
import SwiftUI

@MainActor
@Observable
public final class ManagedProviderSetupRouter {
    public struct Request: Identifiable {
        public let id = UUID()
        public let playlist: LiveTVPlaylistSource?
        public let account: Account?
        public let mode: IPTVCredential.Mode
    }

    public var request: Request?
    public var addressAccount: Account?
    public var reauthenticationAccount: Account? {
        didSet { profilePINOnly = false }
    }
    public private(set) var profilePINOnly = false
    public func unlockProfile(_ account: Account) {
        reauthenticationAccount = account
        profilePINOnly = true
    }
    public init() {}
    public func connectIPTV(
        playlist: LiveTVPlaylistSource? = nil, account: Account? = nil, mode: IPTVCredential.Mode = .playlist
    ) {
        request = Request(playlist: playlist, account: account, mode: mode)
    }
}

extension EnvironmentValues {
    @Entry public var managedProviderSetupRouter: ManagedProviderSetupRouter?
    @Entry public var profileUnlockAccount: (@MainActor (AppError) -> Account?)?
    @Entry public var profileSourceDestination: (@MainActor (String, @escaping @MainActor () -> Bool) -> AnyView)?
    @Entry public var profileSourcePlaylists: (@MainActor () -> AnyView)?
    @Entry public var profileSourceGuideStore: (@MainActor (String) -> LiveTVApprovalAwareSourcesStore?)?
}

public struct ProfileUnlockButton: View {
    let error: AppError
    @Environment(\.managedProviderSetupRouter) private var router
    @Environment(\.profileUnlockAccount) private var resolve

    public init(_ error: AppError) { self.error = error }

    public var body: some View {
        if case .profilePINRequired = error, let router, let resolve, resolve(error) != nil {
            Button("Unlock profile") {
                if let account = resolve(error) { router.unlockProfile(account) }
            }
        }
    }
}
