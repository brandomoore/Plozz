import CoreModels
import FeatureAuthCore

@MainActor
public final class FamilyGuidanceService: FamilyGuidanceLoading {
    private let accounts: AccountsProvidersModel
    private let profiles: ProfilesModel
    private let plexHome: PlexHomeUsersModel

    public init(accounts: AccountsProvidersModel, profiles: ProfilesModel, plexHome: PlexHomeUsersModel) {
        self.accounts = accounts
        self.profiles = profiles
        self.plexHome = plexHome
    }

    public var contextID: String {
        let revisions = accounts.accounts.filter { accounts.activeAccountIDs.contains($0.id) }
            .map { "\($0.id):\(accounts.credentialRevision($0).rawValue)" }.sorted().joined(separator: "|")
        return "\(profiles.activeProfileID)|\(plexHome.plexIdentityGeneration)|\(revisions)"
    }

    public func loadFamilyGuidance(for item: MediaItem) async throws -> FamilyGuidanceAvailability {
        guard let accountID = item.sourceAccountID else { throw AppError.unauthorized }
        let identity = contextID
        let homeUser = profiles.activeProfile.homeUserBinding(forPlexAccount: accountID)
        return try await FamilyGuidanceRequest.load(
            item, from: accounts.activeAccountIDs.contains(accountID) ? accounts.provider(forAccountID: accountID) : nil,
            homeUser: homeUser != nil, discoverToken: { plexHome.discoverToken(for: accountID) },
            recoverToken: { try await plexHome.resolveDiscoverToken(for: accountID) }
        ) { provider in
            identity == contextID && accounts.activeAccountIDs.contains(accountID)
                && accounts.tokenResolver(accountID) == provider.session.accessToken
        }
    }
}
