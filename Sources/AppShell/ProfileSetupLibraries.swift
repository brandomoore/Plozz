#if canImport(SwiftUI)
import CoreModels
import FeatureSettings
import Foundation
import Observation

/// Library discovery for the new-profile setup step.
///
/// Settings discovers libraries inside `MainTabView`; the setup step is a cover
/// presented above everything, so it needs its own small loader rather than
/// reaching into that view's state. Same discovery model underneath — only the
/// ownership differs.
@MainActor
@Observable
final class ProfileSetupLibrariesLoader {
    var state: LoadState<[AggregatedLibrary]> = .idle
    var refreshingAccountIDs: Set<String> = []
    var unreachableAccountIDs: Set<String> = []
    var libraryFailures: [String: AppError] = [:]

    @ObservationIgnored private let discovery = LibraryDiscoveryModel()
    @ObservationIgnored private var revision = 0

    /// Rediscovers over the accounts the profile currently includes. Safe to call
    /// on every toggle: a newer call supersedes an in-flight one.
    func reload(appState: AppState, isCurrent: () -> Bool) async {
        revision += 1
        let mine = revision
        let authorization = appState.accountsProviders.liveTVAuthorizationID
        let scoped = appState.accountsProviders.resolvedActiveAccounts.filter {
            appState.profileFlow.isAccountIncludedInActiveProfile($0.account.id)
        }
        let accountIDs = Set(appState.accountsProviders.navigationAccounts.map(\.id))
        let cached = discovery.cachedLibraries(from: scoped)
        refreshingAccountIDs = accountIDs.subtracting(cached.accountIDs)
        state = cached.libraries.isEmpty
            ? (refreshingAccountIDs.isEmpty ? .empty : .loading)
            : .loaded(cached.libraries)
        unreachableAccountIDs = []
        libraryFailures = [:]
        defer { if mine == revision { refreshingAccountIDs = [] } }
        let discovered = await discovery.libraryDiscovery(from: scoped, expectedAccountIDs: accountIDs)
        guard !Task.isCancelled, mine == revision, isCurrent(),
              authorization == appState.accountsProviders.liveTVAuthorizationID else { return }
        unreachableAccountIDs = discovered.unreachableAccountIDs
        libraryFailures = discovered.failures
        state = .loaded(discovered.libraries)
    }
}

extension AppState {
    /// Builds the Libraries screen's dependencies from app state, so the setup
    /// step can render the real screen instead of a copy.
    func profileLibrariesScope(
        librariesStore: ProfileSetupLibrariesLoader
    ) -> ProfileLibrariesScope {
        let profileID = profilesModel.activeProfileID
        let visit = profileFlow.setupVisit
        let generation = profilesModel.selectionGeneration
        let ownsPage = { [weak self] in
            self?.state == .ready && self?.profileFlow.ownsSetup(for: profileID, visit: visit) == true
        }
        let permitsChange = { [weak self] in ownsPage() && self?.permitsSourceSetup(generation: generation) == true }
        let identityRevision = plexHomeUsers.plexIdentityGeneration
        let canDiscover = { [weak self] in ownsPage() && self?.plexHomeUsers.plexIdentityGeneration == identityRevision }
        return ProfileLibrariesScope(
            presentation: .profileSetup,
            accounts: accountsProviders.navigationAccounts,
            activeProfile: profilesModel.activeProfile,
            discoveredLibraries: librariesStore.state,
            refreshingLibraryAccountIDs: librariesStore.refreshingAccountIDs,
            unreachableLibraryAccountIDs: librariesStore.unreachableAccountIDs,
            libraryFailures: librariesStore.libraryFailures,
            discoveryRevision: ownsPage() ? identityRevision : nil,
            reloadLibraries: { [weak self] in
                guard let self, canDiscover() else { return }
                await librariesStore.reload(appState: self, isCurrent: canDiscover)
            },
            homeVisibility: profileSettings.homeLibraryVisibilityModel,
            isAccountIncludedInActiveProfile: { [weak self] in
                ownsPage() && self?.profileFlow.isAccountIncludedInActiveProfile($0) == true
            },
            onSetAccountIncluded: { [weak self] id, included in
                guard permitsChange() else { return }
                self?.profileFlow.setAccount(id, includedInActiveProfile: included)
            },
            onAddAccount: { [weak self] in if permitsChange() { self?.addAccount() } },
            onAddUser: { [weak self] server in if permitsChange() { self?.beginAddingUser(on: server) } },
            plexHomeUsersFetcher: { [weak self] accountID in
                guard permitsChange() else { return [] }
                let users = await self?.plexHomeUsers.plexHomeUsers(forAccountID: accountID) ?? []
                return permitsChange() ? users : []
            },
            onSelectPlexHomeUser: { [weak self] accountID, user in
                guard permitsChange() else { return }
                self?.plexHomeUsers.setPlexHomeUserForActiveProfile(accountID: accountID, user: user)
            }
        )
    }
}
#endif
