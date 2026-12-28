import XCTest
import CoreModels
import CoreUI
import CoreNetworking
import FeatureAuth
import FeatureProfiles
import Observation
import SeerService
import FeatureLiveTVCore
@testable import AppRuntime
@testable import AppShell

/// Unit tests for ``PlexHomeUsersModel`` — the Plex Home users / "who's watching"
/// facet split out of ``AppState``. Cover the facet's own deterministic behavior:
/// token resolution prefers a live override, the PIN-cancel fallback routes through
/// the injected `switchProfile`, and account-lifecycle hooks clear per-account
/// state. The full switch/prompt flow (with a stubbed PlexAuthClient) stays covered
/// by ServerToggleTests through AppState.
@MainActor
final class PlexHomeUsersModelTests: XCTestCase {

    private func makeDefaults() -> UserDefaults {
        let suite = "PlexHomeUsersModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func plexAccount(id: String) -> Account {
        Account(
            id: id,
            server: MediaServer(
                id: "srv-\(id)",
                name: "Plex \(id)",
                baseURL: URL(string: "https://\(id).plex.tv")!,
                provider: .plex
            ),
            userID: "user-\(id)",
            userName: "User \(id)",
            deviceID: "device"
        )
    }

    private func makeModel(
        accountIDs: [String] = [],
        samePlexLogin: Bool = false,
        profileStore: ProfileStore? = nil,
        cache: PlexHomeUserTokenCache = PlexHomeUserTokenCache(store: InMemorySecureStore()),
        switchProfile: @escaping @MainActor (String) -> Void = { _ in }
    ) throws -> (PlexHomeUsersModel, AccountsProvidersModel, ProfilesModel) {
        let store = AccountStore(secureStore: InMemorySecureStore())
        for id in accountIDs {
            var account = plexAccount(id: id)
            if samePlexLogin { account.userID = "shared-owner" }
            try store.add(account, token: "admin-\(id)")
        }
        let profiles = ProfilesModel(store: profileStore ?? ProfileStore(defaults: makeDefaults()))
        let hub = AccountsProvidersModel(
            accountStore: store,
            registry: ProviderRegistry(),
            profilesModel: profiles
        )
        hub.reloadAccounts()
        let model = PlexHomeUsersModel(
            accountsProviders: hub,
            profilesModel: profiles,
            plexHomeUserTokenCache: cache,
            automaticSignInStore: AutomaticSignInStore(defaults: makeDefaults(), secureStore: InMemorySecureStore()),
            offlineSignInStore: .init(secureStore: InMemorySecureStore()),
            switchProfile: switchProfile
        )
        model.plexHomeUsersFetch = { _, _ in throw URLError(.notConnectedToInternet) }
        model.plexHomeUserSwitch = { _, _, _, _ in throw AppError.unauthorized }
        return (model, hub, profiles)
    }

    func testUpgradeWithMissingPlexViewerAsksWithoutRelinkingTheServer() throws {
        let profileStore = ProfileStore(defaults: makeDefaults())
        let viewer = Profile(id: "viewer", name: "Viewer")
        let other = Profile(id: "other", name: "Other", plexHomeUserBindings: [
            "shared": .init(homeUserID: "managed", name: "Managed", requiresPIN: true),
            "disabled": .init(homeUserID: "managed", name: "Managed", requiresPIN: true)
        ])
        profileStore.saveProfiles([viewer, other])
        profileStore.setActiveProfileID(viewer.id)
        profileStore.setActiveAccountIDs(["shared", "ordinary"], forProfile: viewer.id)
        let (model, hub, profiles) = try makeModel(accountIDs: ["shared", "ordinary", "disabled"], profileStore: profileStore)
        model.ensurePlexIdentityForActiveProfile()
        XCTAssertEqual(hub.pendingIdentityAccount?.id, "shared")
        XCTAssertEqual(model.resolvedToken(for: "ordinary"), "admin-ordinary")
        XCTAssertNil(model.resolvedToken(for: "shared"))
        XCTAssertNil(model.resolvedToken(for: "disabled"))
        XCTAssertEqual(profiles.profiles.first { $0.id == other.id }, other)

        var declined = profiles.activeProfile
        declined.declineAccountWatchlist("shared")
        profiles.update(declined)
        model.activeAccountsDidChange()
        XCTAssertNil(hub.pendingIdentityAccount, "Dismissing the question must not trap the viewer in a loop.")
        XCTAssertNil(model.resolvedToken(for: "shared"))
    }

    func testLiveTVPlexHomeScopesAndUnbindingFailClosedUntilCredentialReconciliation() async throws {
        let (model, hub, profiles) = try makeModel(accountIDs: ["a"])
        hub.registry.register(.plex) { LiveTVAccountsTestProvider(session: $0.session) }
        hub.tokenResolver = { model.resolvedToken(for: $0) }
        hub.credentialRevision = { model.effectiveCredentialRevision(for: $0) }
        profiles.setActiveAccountIDs(["a"], for: profiles.activeProfileID)
        hub.reloadAccounts()
        let resolver = hub.liveTVProviderResolver()
        let owner = try XCTUnwrap(resolver("a"))
        let ownerScope = try XCTUnwrap(owner.viewerScopeID)
        XCTAssertFalse(ownerScope.isEmpty)
        var scopes: Set<String> = [ownerScope]
        var authorizations: Set<String> = [owner.authorizationID]
        for userID in ["managed-one", "managed-two"] {
            model.plexHomeUsersFetch = { _, _ in [.init(id: userID, name: userID, requiresPIN: true)] }
            model.plexHomeUserSwitch = { _, _, _, _ in "cloud-\(userID)" }
            model.plexServerTokenResolve = { _, _, _ in "server-\(userID)" }
            activateSavedUser(model, profiles: profiles, accountID: "a",
                              user: .init(id: userID, name: userID, requiresPIN: true))
            XCTAssertNil(resolver("a"), "Neither the owner nor the previous Home token authorizes a pending binding")
            await model.waitForPlexPINRequirementCheck()
            model.submitPlexPIN("2468")
            await model.waitForPlexPINRequirementCheck()
            let context = try XCTUnwrap(resolver("a"))
            let scope = try XCTUnwrap(context.viewerScopeID)
            XCTAssertFalse(scope.isEmpty)
            XCTAssertTrue(scopes.insert(scope).inserted, "Owner and each managed user need distinct durable scopes")
            XCTAssertTrue(authorizations.insert(context.authorizationID).inserted)
            XCTAssertEqual(resolver("a")?.viewerScopeID, scope)
            XCTAssertEqual((context.provider as? LiveTVAccountsTestProvider)?.session.accessToken, "server-\(userID)")
        }
        XCTAssertEqual(scopes.count, 3)

        let saved = profiles.activeProfile
        profiles.update(saved.settingHomeUserBinding(
            .init(homeUserID: "", name: "Incomplete", requiresPIN: true), forPlexAccount: "a"
        ))
        XCTAssertNil(model.resolvedToken(for: "a"), "An empty Home identity must fail closed")
        XCTAssertNil(resolver("a"))
        profiles.update(saved.settingHomeUserBinding(nil, forPlexAccount: "a"))
        // Deliberately inspect the real hub before ensurePlexIdentityForActiveProfile clears the override.
        XCTAssertNil(model.resolvedToken(for: "a"), "Unbinding cannot relabel the last managed token as owner")
        XCTAssertNil(resolver("a"))
        model.ensurePlexIdentityForActiveProfile()
        let reconciled = try XCTUnwrap(resolver("a"))
        XCTAssertEqual(reconciled.viewerScopeID, ownerScope)
        XCTAssertEqual((reconciled.provider as? LiveTVAccountsTestProvider)?.session.accessToken, "admin-a")
        XCTAssertEqual(model.resolvedToken(for: "a"), "admin-a")
    }

    func testSeerrEmbyUsernameSuggestionsStayWithinTheActiveProfileAccounts() throws {
        let (model, hub, profiles) = try makeModel(accountIDs: ["plex"])
        for id in ["first", "second"] {
            let account = Account(
                id: id,
                server: MediaServer(id: id, name: "Emby", baseURL: URL(string: "https://\(id).example")!, provider: .emby),
                userID: id, userName: "Emby \(id)", deviceID: "device"
            )
            try hub.accountStore.add(account, token: "fixture-\(id)")
        }
        hub.reloadAccounts()
        let service = SeerService(connectionStore: InMemorySeerConnectionStore())
        SeerProfileAuthentication.configure(service: service, profiles: profiles, accounts: hub, plex: model)
        profiles.setActiveAccountIDs(["first", "plex"], for: profiles.activeProfileID)
        XCTAssertEqual(service.embyUsernames(), ["Emby first"])
        XCTAssertEqual(Set(service.setupSources().map(\.mediaServerType)), [1, 3])
        profiles.setActiveAccountIDs(["second"], for: profiles.activeProfileID)
        XCTAssertEqual(service.embyUsernames(), ["Emby second"])
        XCTAssertEqual(service.setupSources().flatMap(\.urls), [URL(string: "https://second.example")!])
        XCTAssertEqual(service.setupSources().map(\.mediaServerType), [3])
        profiles.setActiveAccountIDs([], for: profiles.activeProfileID)
        XCTAssertTrue(service.embyUsernames().isEmpty)
        XCTAssertTrue(service.setupSources().isEmpty)
    }

    func testSeerrOffersTheExistingAccountWhenPlexAuthorizationFinishes() async throws {
        let (model, hub, profiles) = try makeModel(accountIDs: ["a"])
        profiles.update(profiles.activeProfile.settingHomeUserBinding(
            .init(homeUserID: "viewer", name: "Viewer", requiresPIN: true, pinRequirementVerified: true),
            forPlexAccount: "a"
        ))
        model.plexHomeUsersFetch = { _, _ in
            [PlexHomeUser(id: "viewer", name: "Viewer", requiresPIN: true)]
        }
        model.plexHomeUserSwitch = { user, pin, _, _ in
            XCTAssertEqual(user, "viewer")
            XCTAssertEqual(pin, "2468")
            return "viewer-cloud"
        }
        model.plexServerTokenResolve = { _, _, _ in "viewer-server" }
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(connection: nil))
        SeerProfileAuthentication.configure(service: service, profiles: profiles, accounts: hub, plex: model)
        model.ensurePlexIdentityForActiveProfile()
        await model.waitForPlexPINRequirementCheck()
        let refreshed = expectation(description: "Refresh Seerr sign-in choices after authorization")
        withObservationTracking {
            XCTAssertTrue(service.loginOptions().isEmpty, "Never offer the owner's credential before viewer authorization")
        } onChange: {
            refreshed.fulfill()
        }

        model.submitPlexPIN("2468")
        await model.waitForPlexPINRequirementCheck()

        XCTAssertEqual(service.loginOptions().map(\.name), ["Viewer"])
        await fulfillment(of: [refreshed], timeout: 1)
    }

    func testSeerrExistingJellyfinChoicesIdentifyServersWithinTheActiveProfile() throws {
        let (model, hub, profiles) = try makeModel(accountIDs: ["plex"])
        for id in ["first", "second", "excluded"] {
            try hub.accountStore.add(Account(
                id: id, server: MediaServer(
                    id: id, name: "Server \(id)", baseURL: URL(string: "https://\(id).example")!, provider: .jellyfin
                ), userID: id, userName: "Alex", deviceID: "device"
            ), token: "fixture-\(id)")
        }
        hub.reloadAccounts()
        profiles.setActiveAccountIDs(["first", "second"], for: profiles.activeProfileID)
        let service = SeerService(connectionStore: InMemorySeerConnectionStore())
        SeerProfileAuthentication.configure(service: service, profiles: profiles, accounts: hub, plex: model)
        let choices = service.loginOptions()
        XCTAssertEqual(Set(choices.map(\.id)), ["first", "second"])
        for choice in choices {
            XCTAssertEqual(choice.name, "Alex")
            XCTAssertEqual(choice.serverName, "Server \(choice.id)")
            XCTAssertEqual(choice.serverURL, URL(string: "https://\(choice.id).example")!)
        }
        profiles.setActiveAccountIDs(["second"], for: profiles.activeProfileID)
        XCTAssertEqual(service.loginOptions().map(\.id), ["second"])
    }

    func testOnePINAuthenticatesTheSameHomeUserAcrossServersWithDistinctServerTokens() async throws {
        for usesProfilePIN in [false, true] {
            let (model, hub, profiles) = try makeModel(accountIDs: ["a", "b", "c"], samePlexLogin: true)
            let switched = expectation(description: "One Home-user authentication per activation")
            switched.expectedFulfillmentCount = 2
            switched.assertForOverFulfill = true
            let resolved = expectation(description: "Resolve each server separately")
            resolved.expectedFulfillmentCount = 8
            resolved.assertForOverFulfill = true
            model.plexHomeUsersFetch = { _, _ in
                [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)]
            }
            model.plexHomeUserSwitch = { user, pin, _, _ in
                switched.fulfill()
                XCTAssertEqual(user, "parent")
                XCTAssertEqual(pin, "2468")
                return "parent-cloud"
            }
            model.plexServerTokenResolve = { server, token, _ in
                resolved.fulfill()
                XCTAssertEqual(token, "parent-cloud")
                return "parent-\(server)"
            }
            for id in ["a", "b", "c"] {
                profiles.update(profiles.activeProfile.settingHomeUserBinding(
                    .init(homeUserID: "parent", name: "Parent", requiresPIN: true), forPlexAccount: id
                ))
            }
            for _ in 0..<2 {
                model.beginExplicitProfileActivation()
                if usesProfilePIN { model.prefillPlexPIN("2468", forProfile: profiles.activeProfileID) }
                model.ensurePlexIdentityForActiveProfile()
                if !usesProfilePIN {
                    await model.waitForPlexPINRequirementCheck()
                    XCTAssertEqual(model.plexPINEntryAvailability, .available)
                    XCTAssertEqual(model.pendingPlexPINRequest?.accountID, "a")
                    model.submitPlexPIN("2468")
                }
                await model.waitForPlexPINRequirementCheck()
                await model.waitForPlexPINRequirementCheck()
                await model.waitForPlexPINRequirementCheck()
                XCTAssertNil(model.pendingPlexPINRequest, "A second server must never request the same PIN.")
                for id in ["a", "b", "c"] {
                    XCTAssertEqual(model.resolvedToken(for: id), "parent-srv-\(id)")
                    XCTAssertEqual(model.discoverToken(for: id), "parent-cloud")
                    XCTAssertTrue(model.hasResolvedWatchMutationIdentity(forAccountID: id))
                }
                model.ensurePlexIdentityForActiveProfile()
                XCTAssertNil(model.pendingPlexPINRequest)
                profiles.setActiveAccountIDs(["a", "c"], for: profiles.activeProfileID)
                hub.reloadAccounts()
                model.activeAccountsDidChange()
                XCTAssertNil(model.resolvedToken(for: "b"))
                profiles.setActiveAccountIDs(["a", "b", "c"], for: profiles.activeProfileID)
                hub.reloadAccounts()
                model.activeAccountsDidChange()
                await model.waitForPlexPINRequirementCheck()
                XCTAssertNil(model.pendingPlexPINRequest, "An enabled sibling still holds the authorized Home session.")
                XCTAssertEqual(model.resolvedToken(for: "b"), "parent-srv-b")
            }
            await fulfillment(of: [switched, resolved], timeout: 2)
        }
    }

    func testHomeAuthorizationDoesNotCrossPlexLoginsOrDifferentHomeUsers() async throws {
        for sameLogin in [false, true] {
            let (model, _, profiles) = try makeModel(accountIDs: ["a", "b"], samePlexLogin: sameLogin)
            let secondUser = sameLogin ? "different-user" : "parent"
            model.plexHomeUsersFetch = { _, _ in
                [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true),
                 PlexHomeUser(id: "different-user", name: "Different", requiresPIN: true)]
            }
            model.plexHomeUserSwitch = { user, _, _, _ in "cloud-\(user)" }
            model.plexServerTokenResolve = { server, _, _ in "token-\(server)" }
            for (id, user) in [("a", "parent"), ("b", secondUser)] {
                profiles.update(profiles.activeProfile.settingHomeUserBinding(
                    .init(homeUserID: user, name: user, requiresPIN: true), forPlexAccount: id
                ))
            }
            model.ensurePlexIdentityForActiveProfile()
            model.submitPlexPIN("2468")
            await model.waitForPlexPINRequirementCheck()
            await model.waitForPlexPINRequirementCheck()
            XCTAssertEqual(model.pendingPlexPINRequest?.accountID, "b")
            XCTAssertEqual(model.plexPINEntryAvailability, .available)
            XCTAssertNil(model.discoverToken(for: "b"))
            XCTAssertNil(model.resolvedToken(for: "b"))
        }
    }

    func testProviderCloudCredentialLookupUsesTheLiveHomeIdentityAndRejectsOldRevisions() async throws {
        let (model, hub, profiles) = try makeModel(accountIDs: ["a"])
        model.plexHomeUsersFetch = { _, _ in [.init(id: "parent", name: "Parent", requiresPIN: true)] }
        model.plexHomeUserSwitch = { _, _, _, _ in "parent-cloud" }
        model.plexServerTokenResolve = { _, _, _ in "parent-server" }
        activateSavedUser(model, profiles: profiles, accountID: "a",
                          user: .init(id: "parent", name: "Parent", requiresPIN: true))
        model.submitPlexPIN("2468")
        await model.waitForPlexPINRequirementCheck()
        hub.credentialRevision = { model.effectiveCredentialRevision(for: $0) }
        hub.cloudTokenResolver = { try await model.resolveCloudToken(for: $0, expectedRevision: $1) }
        let account = try XCTUnwrap(hub.accounts.first)
        let context = hub.providerResolutionContext(for: account, token: "parent-server")
        XCTAssertEqual(context.localMediaContext?.profileID, profiles.activeProfileID)
        XCTAssertEqual(context.localMediaContext?.accountID, account.id)
        XCTAssertEqual(context.localMediaContext?.serverUserID, "parent")
        let resolve = try XCTUnwrap(context.cloudTokenResolver)
        let token = try await resolve()
        XCTAssertEqual(token, "parent-cloud")
        let savedProfile = profiles.activeProfile
        profiles.update(savedProfile.settingHomeUserBinding(
            .init(homeUserID: "other", name: "Other", requiresPIN: true), forPlexAccount: "a"
        ))
        XCTAssertEqual(context.localMediaContext?.serverUserID, "parent")
        XCTAssertEqual(hub.providerResolutionContext(for: account, token: "other-server").localMediaContext?.serverUserID, "other")
        do {
            _ = try await resolve()
            XCTFail("A changed binding must invalidate the reader before reconciliation runs.")
        } catch is CancellationError {
        }
        profiles.update(savedProfile)
        model.beginExplicitProfileActivation()
        do {
            _ = try await resolve()
            XCTFail("A retained provider must not read a later profile activation's cloud credential.")
        } catch is CancellationError {
        }
    }

    func testSharedHomeAuthorizationCannotCommitAfterItsContextChanges() async throws {
        enum Mutation: CaseIterable {
            case sourceCredential, targetCredential, sourceRemoval, disableTarget, activation, profileBinding
        }
        for mutation in Mutation.allCases {
            let (model, hub, profiles) = try makeModel(accountIDs: ["a", "b"], samePlexLogin: true)
            model.plexHomeUsersFetch = { _, _ in
                [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)]
            }
            model.plexHomeUserSwitch = { _, _, _, _ in "parent-cloud" }
            model.plexServerTokenResolve = { server, _, _ in
                if server == "srv-b" {
                    await MainActor.run {
                        do {
                            switch mutation {
                            case .sourceCredential, .targetCredential:
                                let id = mutation == .sourceCredential ? "a" : "b"
                                let account = try XCTUnwrap(hub.accounts.first { $0.id == id })
                                try hub.accountStore.add(account, token: "rotated")
                                hub.reloadAccounts()
                            case .sourceRemoval:
                                model.forgetAccount("a")
                                try hub.accountStore.remove(id: "a")
                                hub.reloadAccounts()
                            case .disableTarget:
                                profiles.setActiveAccountIDs(["a"], for: profiles.activeProfileID)
                                hub.reloadAccounts()
                                model.activeAccountsDidChange()
                            case .activation:
                                model.beginExplicitProfileActivation()
                            case .profileBinding:
                                profiles.update(profiles.activeProfile.settingHomeUserBinding(
                                    .init(homeUserID: "other", name: "Other", requiresPIN: true), forPlexAccount: "b"
                                ))
                            }
                        } catch {
                            XCTFail("Unable to change the authorization fixture: \(error)")
                        }
                    }
                }
                return "server-\(server)"
            }
            for id in ["a", "b"] {
                profiles.update(profiles.activeProfile.settingHomeUserBinding(
                    .init(homeUserID: "parent", name: "Parent", requiresPIN: true), forPlexAccount: id
                ))
            }
            model.ensurePlexIdentityForActiveProfile()
            model.submitPlexPIN("2468")
            await model.waitForPlexPINRequirementCheck()
            await model.waitForPlexPINRequirementCheck()
            XCTAssertNil(model.discoverToken(for: "b"), "\(mutation)")
            XCTAssertNil(model.resolvedToken(for: "b"), "\(mutation)")
            XCTAssertFalse(model.hasResolvedWatchMutationIdentity(forAccountID: "b"), "\(mutation)")
        }
    }

    func testOnboardingImportsHomeMetadataWithoutAuthenticatingOtherProfiles() throws {
        for addAll in [false, true] {
            let (model, hub, profiles) = try makeModel(accountIDs: ["a", "b"], samePlexLogin: true)
            profiles.seedDefaultProfileIdentity(name: "Owner", avatarImageURL: "https://example.test/owner.png")
            let users = [
                PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true, isAdmin: true),
                PlexHomeUser(id: "child", name: "Child", requiresPIN: true, isRestricted: true,
                             avatarURL: URL(string: "https://example.test/child.png")),
                PlexHomeUser(id: "guest", name: "Guest", requiresPIN: false)
            ]
            model.plexHomeUsersFetch = { _, _ in XCTFail("Import must not fetch or authenticate other users."); return [] }
            model.plexHomeUserSwitch = { _, _, _, _ in XCTFail("Import must not grant a Home-user session."); return "" }
            model.presentUserSelection(.init(
                accountID: "a", serverName: "Plex", users: users, isFirstRun: true,
                applyToAccountIDs: ["a", "b"]
            ))
            XCTAssertTrue(model.selectOnboardingUser(users[0], addAllProfiles: addAll))
            XCTAssertEqual(profiles.profiles.count, addAll ? 3 : 1)
            XCTAssertEqual(profiles.activeProfileID, ProfileStore.defaultProfileID)
            XCTAssertNil(profiles.activeProfile.avatarImageURL, "A viewer without a photo must not inherit the owner's photo.")
            XCTAssertFalse(profiles.firstRunProfileSetupComplete)
            for id in ["a", "b"] {
                XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: id)?.homeUserID, "parent")
                XCTAssertNil(model.resolvedToken(for: id))
                XCTAssertNil(model.discoverToken(for: id))
            }
            if addAll {
                let child = try XCTUnwrap(profiles.profiles.first { $0.name == "Child" })
                XCTAssertEqual(child.avatarImageURL, users[1].avatarURL?.absoluteString)
                XCTAssertTrue(child.needsSetup)
                XCTAssertNil(child.lock, "Never create a separate local PIN from Plex protection.")
                XCTAssertEqual(Set(profiles.activeAccountIDs(for: child.id, fallback: [])), ["a", "b"])
                for id in ["a", "b"] {
                    let binding = child.homeUserBinding(forPlexAccount: id)
                    XCTAssertEqual(binding?.homeUserID, "child")
                    XCTAssertEqual(binding?.requiresPIN, true)
                    XCTAssertEqual(binding?.isManaged, true)
                }
                var customized = child
                customized.name = "Custom name"
                customized.replaceLock(with: ProfileLock.make(pin: "1234", iterations: 1))
                profiles.update(customized)
                XCTAssertTrue(model.selectOnboardingUser(users[0], addAllProfiles: true))
                XCTAssertEqual(profiles.profiles.count, 3)
                XCTAssertEqual(profiles.profiles.first { $0.id == child.id }, customized)
            }
            XCTAssertEqual(hub.accounts.count, 2, "Profiles share the existing server accounts.")
        }
    }

    func testOnboardingDoesNotBindServersFromAnotherPlexLogin() throws {
        let (model, _, profiles) = try makeModel(accountIDs: ["a", "b"])
        profiles.setActiveAccountIDs([], for: profiles.activeProfileID)
        let user = PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
        model.presentUserSelection(.init(
            accountID: "a", serverName: "Plex", users: [user], isFirstRun: true, applyToAccountIDs: ["a", "b"]
        ))
        XCTAssertTrue(model.selectOnboardingUser(user, addAllProfiles: true))
        XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "a")?.homeUserID, user.id)
        XCTAssertNil(profiles.activeProfile.homeUserBinding(forPlexAccount: "b"))
        XCTAssertFalse(model.selectOnboardingUser(
            .init(id: "unknown", name: "Unknown", requiresPIN: false), addAllProfiles: true
        ))
    }

    func testAllProfilesExistBeforeTheViewerIsChosenAndImportIsIdempotent() throws {
        let (model, _, profiles) = try makeModel(accountIDs: ["a", "b"], samePlexLogin: true)
        let users = [
            PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true, isAdmin: true),
            PlexHomeUser(id: "child", name: "Child", requiresPIN: false)
        ]
        model.presentUserSelection(.init(
            accountID: "a", serverName: "Plex", users: users, isFirstRun: true, applyToAccountIDs: ["a", "b"]
        ))
        XCTAssertEqual(model.importOnboardingProfiles(), .added)
        XCTAssertEqual(profiles.profiles.count, 2)
        XCTAssertTrue(profiles.profiles.allSatisfy(\.needsSetup))
        XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "a")?.homeUserID, "parent")
        let childID = try XCTUnwrap(model.importedOnboardingProfileID(for: users[1]))
        XCTAssertNotEqual(childID, profiles.activeProfileID)
        XCTAssertTrue(model.selectOnboardingUser(users[1], addAllProfiles: true))
        XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "a")?.homeUserID, "parent",
                       "Choosing an imported profile must not overwrite the default owner's identity.")
        XCTAssertEqual(model.importOnboardingProfiles(), .existing)
        XCTAssertEqual(model.importedOnboardingProfileID(for: users[1]), childID)
        XCTAssertEqual(profiles.profiles.count, 2)
        XCTAssertNil(model.resolvedToken(for: "a"))
    }

    func testResolvedTokenFallsBackToAdminTokenWithoutOverride() throws {
        let (model, _, _) = try makeModel(accountIDs: ["a"])
        // No override yet → the stored admin token is used.
        XCTAssertEqual(model.resolvedToken(for: "a"), "admin-a")
        // Unknown account → nil.
        XCTAssertNil(model.resolvedToken(for: "missing"))
    }

    func testCancelPINWithoutAlternateProfileClearsInsteadOfSwitching() throws {
        var switched: [String] = []
        let (model, _, _) = try makeModel(accountIDs: ["a"], switchProfile: { switched.append($0) })
        // With only the default profile, cancel can't switch away — it clears
        // overrides instead and never calls switchProfile.
        model.cancelPlexPIN()
        XCTAssertTrue(switched.isEmpty)
        XCTAssertNil(model.pendingPlexPINRequest)
        XCTAssertNil(model.plexPINError)
    }

    func testPresentAndClearUserSelection() throws {
        let (model, _, _) = try makeModel(accountIDs: ["a"])
        XCTAssertNil(model.pendingPlexUserSelection)
        model.presentUserSelection(
            .init(accountID: "a", serverName: "Plex a", users: [], isFirstRun: true)
        )
        XCTAssertEqual(model.pendingPlexUserSelection?.accountID, "a")
        model.clearUserSelection()
        XCTAssertNil(model.pendingPlexUserSelection)
    }

    func testResetAllForDebugClearsPendingState() throws {
        let (model, _, _) = try makeModel(accountIDs: ["a"])
        model.presentUserSelection(
            .init(accountID: "a", serverName: "Plex a", users: [], isFirstRun: false)
        )
        model.resetAllForDebug()
        XCTAssertNil(model.pendingPlexUserSelection)
        XCTAssertNil(model.pendingPlexPINRequest)
        XCTAssertNil(model.plexPINError)
    }

    func testForgetAccountIsSafeForUnknownID() throws {
        let (model, _, _) = try makeModel(accountIDs: ["a"])
        // Should not crash and should leave token resolution intact for others.
        model.forgetAccount("missing")
        XCTAssertEqual(model.resolvedToken(for: "a"), "admin-a")
    }

    func testLegacyHomeUserReconnectsUnderNewAccountKeyWithoutDuplicatingOrUnlocking() throws {
        let store = ProfileStore(defaults: makeDefaults())
        let (old, hub, profiles) = try makeModel(accountIDs: ["old"], samePlexLogin: true, profileStore: store)
        var saved = profiles.add(name: "Personal name")
        saved.plexHomeUserAccountID = "old"
        saved.plexHomeUserID = "child"
        saved.plexHomeUserRequiresPIN = true
        saved.replaceLock(with: ProfileLock.make(pin: "1234", iterations: 1))
        profiles.update(saved)
        old.preserveLegacyOrigins(beforeRemoving: ["old"])
        try hub.accountStore.remove(id: "old")
        old.forgetAccount("old")
        let (new, _, restarted) = try makeModel(accountIDs: ["new"], samePlexLogin: true, profileStore: store)
        let user = PlexHomeUser(id: "child", name: "New server name", requiresPIN: true)
        new.presentUserSelection(.init(accountID: "new", serverName: "Plex", users: [user],
                                       isFirstRun: false, applyToAccountIDs: ["new"]))
        XCTAssertEqual(new.importOnboardingProfiles(), .existing)
        XCTAssertEqual(new.importedOnboardingProfileID(for: user), saved.id)
        let restored = try XCTUnwrap(restarted.profiles.first { $0.id == saved.id })
        XCTAssertEqual(restored.name, saved.name)
        XCTAssertEqual(restored.lock, saved.lock)
        XCTAssertEqual(restored.homeUserBinding(forPlexAccount: "new")?.homeUserID, user.id)
        XCTAssertFalse(restarted.isProfileUnlocked(saved.id))
    }

    func testLegacyOriginsRequireOneConfirmedOwnerAndViewer() throws {
        let (model, _, profiles) = try makeModel(accountIDs: ["a", "b"])
        for second in ["b", "unavailable"] {
            let binding = PlexHomeUserBinding(homeUserID: "child", name: "Child", requiresPIN: true)
            let original = profiles.add(name: "Child", plexHomeUserBindings: ["a": binding, second: binding])
            model.preserveLegacyOrigins(beforeRemoving: ["a"])
            XCTAssertEqual(profiles.profiles.first { $0.id == original.id }, original)
        }
    }

    func testPlexImportAfterCloudRosterDoesNotDuplicateImportedPeople() throws {
        let (sender, _, source) = try makeModel(accountIDs: ["a", "b"], samePlexLogin: true)
        let users = [
            PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true, isAdmin: true),
            PlexHomeUser(id: "child", name: "Child", requiresPIN: false)
        ]
        sender.presentUserSelection(.init(
            accountID: "a", serverName: "Plex", users: users,
            isFirstRun: true, applyToAccountIDs: ["a", "b"]
        ))
        XCTAssertEqual(sender.importOnboardingProfiles(), .added)
        var customized = try XCTUnwrap(source.profiles.first { $0.name == "Child" })
        customized.name = "Personal name"
        customized.replaceLock(with: ProfileLock.make(pin: "1234", iterations: 1))
        customized.replaceKidsProfile(with: true)
        source.update(customized)
        let originalIDs = Set(source.profiles.map(\.id))
        let destinationStore = ProfileStore(defaults: makeDefaults())
        let (_, _, destination) = try makeModel(
            accountIDs: ["receiver-a", "receiver-b"], samePlexLogin: true, profileStore: destinationStore
        )
        let wire = try JSONEncoder().encode(source.profiles.map { ProfileSyncDTO(profile: $0) })
        let received = try JSONDecoder().decode([ProfileSyncDTO].self, from: wire)
        destination.applySyncedProfileDTOs(
            Dictionary(uniqueKeysWithValues: received.map { ($0.id, $0) }),
            deletions: []
        )
        XCTAssertEqual(Set(destination.profiles.map(\.id)), originalIDs)
        let (receiver, _, restarted) = try makeModel(
            accountIDs: ["receiver-a", "receiver-b"], samePlexLogin: true, profileStore: destinationStore
        )
        XCTAssertTrue(restarted.profiles.allSatisfy { $0.plexHomeUserBindings == nil })
        receiver.presentUserSelection(.init(
            accountID: "receiver-a", serverName: "Plex", users: users,
            isFirstRun: true, applyToAccountIDs: ["receiver-a", "receiver-b"]
        ))
        XCTAssertEqual(receiver.importOnboardingProfiles(), .existing)
        XCTAssertEqual(Set(restarted.profiles.map(\.id)), originalIDs)
        XCTAssertEqual(receiver.importedOnboardingProfileID(for: users[1]), customized.id)
        let child = try XCTUnwrap(restarted.profiles.first { $0.id == customized.id })
        XCTAssertEqual(child.name, customized.name)
        XCTAssertEqual(child.lock, customized.lock)
        XCTAssertTrue(child.isKids)
        XCTAssertTrue(child.needsSetup)
        XCTAssertFalse(restarted.isProfileUnlocked(child.id))
        for id in ["receiver-a", "receiver-b"] {
            XCTAssertEqual(child.homeUserBinding(forPlexAccount: id)?.homeUserID, "child")
            XCTAssertNil(receiver.resolvedToken(for: id), "Import must not authenticate the protected active parent.")
        }
        XCTAssertEqual(receiver.importOnboardingProfiles(), .existing)
        XCTAssertEqual(Set(destinationStore.loadProfiles().map(\.id)), originalIDs)
    }

    func testPlexImportDoesNotMergeNamesDifferentOwnersOrConflictingLocalBindings() throws {
        let cases: [(PlexHomeImportIdentity?, String?)] = [
            (nil, nil),
            (.init(ownerUserID: "another-owner", homeUserID: "child"), nil),
            (.init(ownerUserID: "shared-owner", homeUserID: "different-child"), nil),
            (.init(ownerUserID: "shared-owner", homeUserID: "child"), "different-child")
        ]
        for (origin, localUserID) in cases {
            let (model, _, profiles) = try makeModel(accountIDs: ["a"], samePlexLogin: true)
            let existing = profiles.add(
                name: "Child",
                plexHomeUserBindings: localUserID.map { [
                    "a": PlexHomeUserBinding(homeUserID: $0, name: "Child", requiresPIN: true)
                ] },
                plexHomeImportIdentity: origin
            )
            let user = PlexHomeUser(id: "child", name: "Child", requiresPIN: false)
            model.presentUserSelection(.init(
                accountID: "a", serverName: "Plex", users: [user], isFirstRun: false, applyToAccountIDs: ["a"]
            ))
            XCTAssertEqual(model.importOnboardingProfiles(), .added)
            XCTAssertEqual(profiles.profiles.count, 3)
            XCTAssertEqual(profiles.profiles.first { $0.id == existing.id }, existing)
            XCTAssertNotEqual(model.importedOnboardingProfileID(for: user), existing.id)
        }
    }

    func testSharedServerUsesSecondLoginsCloudTokenThenItsLibraryGrant() async throws {
        let (model, hub, profiles) = try makeModel(accountIDs: ["a"])
        let original = profiles.activeProfileID
        profiles.setActiveAccountIDs(["a"], for: original)
        let viewer = profiles.add(name: "Friend", activeAccountIDs: [])
        profiles.select(viewer.id)
        try hub.beginSourceAuthentication()
        let http = PlexRecoveryHTTP(userID: "friend")
        let service = PlexAuthService(deviceID: "device", http: http, probeHTTP: http)
        let servers = try await service.servers(authToken: "friend-cloud")
        let server = try XCTUnwrap(servers.first)
        XCTAssertFalse(server.isOwned)
        let session = try await service.makeSession(for: server, authToken: "friend-cloud")
        let account = try hub.accountStore.registerAuthenticatedSession(session).account
        hub.reloadAccounts()
        XCTAssertEqual(account.server.id, plexAccount(id: "a").server.id)
        XCTAssertNotEqual(account.id, "a")
        model.plexHomeUsersFetch = { token, _ in
            guard token == "friend-cloud" else { throw AppError.unauthorized }
            return []
        }
        let request = model.beginOnboarding(accountIDs: [account.id], intent: .profileSetup)
        guard case .libraries(let ids) = try await model.prepareOnboarding(request, isFirstRun: false) else {
            return XCTFail("An independent login with no Home should proceed to libraries")
        }
        XCTAssertEqual(ids, [account.id])
        XCTAssertEqual(model.resolvedToken(for: account.id), "SERVER-GRANT")
        XCTAssertNil(model.resolvedToken(for: "a"))
        XCTAssertEqual(profiles.storedActiveAccountIDs(for: original), ["a"])
        XCTAssertEqual(profiles.storedActiveAccountIDs(for: viewer.id), [account.id])
    }

    func testNewServerChoiceConnectsOnlyTheSelectedIdentityOrEveryIdentity() async throws {
        let sam = PlexHomeUser(id: "sam", name: "Sam", requiresPIN: true)
        let riley = PlexHomeUser(id: "riley", name: "Riley", requiresPIN: false)
        for choice in ["sam", "riley", "all"] {
            let (model, hub, profiles) = try makeModel(accountIDs: ["old", "new"], samePlexLogin: true)
            let initiator = profiles.activeProfile
            profiles.setActiveAccountIDs([], for: initiator.id)
            let existing = profiles.add(
                name: "My Sam", activeAccountIDs: ["old", "currently-signed-out"],
                plexHomeUserBindings: ["old": .init(homeUserID: sam.id, name: "Old name", requiresPIN: true)]
            )
            let unrelated = profiles.add(name: "Riley", plexHomeImportIdentity: .init(ownerUserID: "different-owner", homeUserID: riley.id))
            hub.refreshActiveAccountSelection()
            model.plexHomeUsersFetch = { _, _ in [sam, riley] }
            let request = model.beginOnboarding(accountIDs: ["new"])
            guard case .choose(let selection) = try await model.prepareOnboarding(request, isFirstRun: false) else {
                return XCTFail("A new server needs a scope choice")
            }
            XCTAssertEqual(selection.existingUserIDs, ["sam"])
            XCTAssertTrue(model.presentPreparedUserSelection(selection))
            if choice == "all" { XCTAssertEqual(model.importOnboardingProfiles(), .added) }
            let chosen = choice == "sam" ? sam : riley
            XCTAssertTrue(model.selectOnboardingUser(chosen, addAllProfiles: choice == "all"))
            XCTAssertEqual(profiles.activeProfile, initiator, "Committing the connection does not activate or repurpose the initiator")
            XCTAssertEqual(profiles.storedActiveAccountIDs(for: initiator.id), [])
            XCTAssertNil(model.resolvedToken(for: "new"))
            XCTAssertEqual(profiles.profiles.first { $0.id == unrelated.id }, unrelated)
            XCTAssertEqual(profiles.storedActiveAccountIDs(for: unrelated.id), [])
            let linked = try XCTUnwrap(profiles.profiles.first { $0.id == existing.id })
            XCTAssertEqual(linked.name, existing.name)
            XCTAssertEqual(linked.homeUserBinding(forPlexAccount: "old"), existing.homeUserBinding(forPlexAccount: "old"))
            XCTAssertEqual(linked.homeUserBinding(forPlexAccount: "new")?.homeUserID, choice == "riley" ? nil : "sam")
            XCTAssertEqual(Set(profiles.storedActiveAccountIDs(for: existing.id) ?? []),
                           choice == "riley" ? ["old", "currently-signed-out"] : ["old", "new", "currently-signed-out"])
            let chosenID = try XCTUnwrap(model.importedOnboardingProfileID(for: chosen))
            XCTAssertEqual(profiles.profiles.count, choice == "sam" ? 3 : 4)
            if choice == "sam" {
                XCTAssertEqual(chosenID, existing.id)
            } else {
                XCTAssertNotEqual(chosenID, unrelated.id)
                XCTAssertEqual(profiles.profiles.first { $0.id == chosenID }?.homeUserBinding(forPlexAccount: "new")?.homeUserID, "riley")
                XCTAssertEqual(profiles.storedActiveAccountIDs(for: chosenID), ["new"])
            }
            let previous = profiles.profiles
            let memberships = try profiles.confirmedAccountMemberships()
            model.plexHomeUsersFetch = { _, _ in XCTFail("Reconnect must not ask about scope again"); return [] }
            let reconnect = model.beginOnboarding(accountIDs: ["new"])
            guard case .restored = try await model.prepareOnboarding(reconnect, isFirstRun: false) else {
                return XCTFail("Restore the prior exact connections")
            }
            XCTAssertEqual(profiles.profiles, previous)
            XCTAssertEqual(try profiles.confirmedAccountMemberships(), memberships)
            XCTAssertNil(model.pendingPlexUserSelection)
        }
    }

    func testAddingSeveralServersWithAnEmptyRosterCannotGrantOwnerAccessToAProtectedSibling() async throws {
        let (model, hub, profiles) = try makeModel(accountIDs: ["new", "protected"], samePlexLogin: true)
        let viewer = profiles.activeProfileID
        profiles.setActiveAccountIDs([], for: viewer)
        let other = profiles.add(name: "Other", activeAccountIDs: ["protected"], plexHomeUserBindings: [
            "protected": .init(homeUserID: "managed", name: "Managed", requiresPIN: true)
        ])
        hub.refreshActiveAccountSelection()
        model.plexHomeUsersFetch = { _, _ in [] }
        let request = model.beginOnboarding(accountIDs: ["new", "protected"], intent: .addSource)
        do {
            _ = try await model.prepareOnboarding(request, isFirstRun: false)
            XCTFail("An empty roster must not grant either connection in this batch.")
        } catch let error as AppError {
            XCTAssertEqual(error, .unauthorized)
        }
        XCTAssertEqual(try profiles.confirmedSourceMembership(for: viewer), [])
        XCTAssertEqual(try profiles.confirmedSourceMembership(for: other.id), ["protected"])
        XCTAssertNil(model.resolvedToken(for: "protected"))
    }

    func testAddingKnownServerCannotGrantOwnerAccessWhenASavedHomeBindingChangesDuringLookup() async throws {
        let store = ProfileStore(defaults: makeDefaults())
        let (model, hub, profiles) = try makeModel(accountIDs: ["shared"], profileStore: store)
        let viewer = profiles.activeProfileID
        profiles.setActiveAccountIDs([], for: viewer)
        let other = profiles.add(name: "Other", activeAccountIDs: ["shared"])
        hub.refreshActiveAccountSelection()
        model.plexHomeUsersFetch = { _, _ in
            await MainActor.run {
                let changed = other.settingHomeUserBinding(
                    .init(homeUserID: "managed", name: "Managed", requiresPIN: true), forPlexAccount: "shared"
                )
                store.saveProfiles(profiles.profiles.map { $0.id == other.id ? changed : $0 })
            }
            return []
        }
        let request = model.beginOnboarding(accountIDs: ["shared"], intent: .addSource)
        do {
            _ = try await model.prepareOnboarding(request, isFirstRun: false)
            XCTFail("An empty Home response must not override a newer household binding.")
        } catch let error as AppError {
            XCTAssertEqual(error, .conflict)
        }
        XCTAssertEqual(try profiles.confirmedSourceMembership(for: viewer), [])
        XCTAssertNil(model.resolvedToken(for: "shared"))
    }

    func testRosterFailureAndViewerRoundTripDuringLookupCannotConnectTheOwner() async throws {
        for roundTrip in [true, false] {
            let (model, hub, profiles) = try makeModel(accountIDs: ["new"])
            let initial = profiles.activeProfileID
            let other = profiles.add(name: "Other")
            profiles.setActiveAccountIDs([], for: initial)
            hub.refreshActiveAccountSelection()
            model.plexHomeUsersFetch = { _, _ in
                if roundTrip {
                    await MainActor.run {
                        profiles.select(other.id)
                        profiles.select(initial)
                    }
                    return []
                }
                throw AppError.serverUnreachable
            }
            let request = model.beginOnboarding(accountIDs: ["new"])
            do {
                _ = try await model.prepareOnboarding(request, isFirstRun: false)
                XCTFail("Never convert a failed or superseded roster lookup into a normal owner sign-in")
            } catch is CancellationError {
                XCTAssertTrue(roundTrip)
            } catch let error as AppError {
                XCTAssertFalse(roundTrip)
                XCTAssertEqual(error, .serverUnreachable)
            }
            XCTAssertNil(model.pendingPlexUserSelection)
            XCTAssertEqual(profiles.storedActiveAccountIDs(for: initial), [])
            XCTAssertEqual(profiles.storedActiveAccountIDs(for: other.id), [])
            XCTAssertNil(model.resolvedToken(for: "new"))
        }
    }

    func testQueuedChooserAndUnavailableMembershipCannotWriteBindings() async throws {
        let defaults = makeDefaults()
        let (model, hub, profiles) = try makeModel(
            accountIDs: ["new"], samePlexLogin: true, profileStore: ProfileStore(defaults: defaults)
        )
        let initiator = profiles.activeProfileID
        let viewer = profiles.add(name: "Saved", plexHomeImportIdentity: .init(ownerUserID: "shared-owner", homeUserID: "viewer"))
        profiles.setActiveAccountIDs([], for: initiator)
        hub.refreshActiveAccountSelection()
        let user = PlexHomeUser(id: "viewer", name: "Viewer", requiresPIN: true)
        model.plexHomeUsersFetch = { _, _ in [user, .init(id: "second", name: "Second", requiresPIN: false)] }
        let request = model.beginOnboarding(accountIDs: ["new"])
        guard case .choose(let stale) = try await model.prepareOnboarding(request, isFirstRun: false) else { return XCTFail() }
        profiles.select(viewer.id)
        profiles.select(initiator)
        XCTAssertFalse(model.presentPreparedUserSelection(stale))
        let secondRequest = model.beginOnboarding(accountIDs: ["new"])
        guard case .choose(let selection) = try await model.prepareOnboarding(secondRequest, isFirstRun: false) else { return XCTFail() }
        XCTAssertTrue(model.presentPreparedUserSelection(selection))
        defaults.set(Data("unreadable".utf8), forKey: "com.plozz.profile.activeAccounts.\(viewer.id)")
        XCTAssertFalse(model.selectOnboardingUser(user, addAllProfiles: false))
        XCTAssertEqual(profiles.profiles.first { $0.id == viewer.id }, viewer)
        XCTAssertEqual(profiles.profiles.count, 2)
        XCTAssertNil(model.resolvedToken(for: "new"))
    }

    func testHomeRosterMembershipIsNotProofOfServerAccess() async throws {
        let (model, _, profiles) = try makeModel(accountIDs: ["new"])
        let user = PlexHomeUser(id: "viewer", name: "Viewer", requiresPIN: false)
        model.plexHomeUsersFetch = { _, _ in [user] }
        model.plexHomeUserSwitch = { _, _, _, _ in "viewer-cloud" }
        model.plexServerTokenResolve = { _, token, _ in
            XCTAssertEqual(token, "viewer-cloud")
            throw AppError.serverUnreachable
        }

        activateSavedUser(model, profiles: profiles, accountID: "new", user: user)
        await model.waitForPlexPINRequirementCheck()
        XCTAssertNil(model.resolvedToken(for: "new"))
        XCTAssertNil(model.discoverToken(for: "new"))
        XCTAssertEqual(model.plexPINEntryAvailability, .unavailable)
    }

    func testSharedPlexIdentityNeedsAnExplicitCurrentMatchBeforeBulkImportWrites() async throws {
        let (model, _, profiles) = try makeModel(accountIDs: ["new"])
        let user = PlexHomeUser(id: "shared", name: "Shared viewer", requiresPIN: true)
        let origin = PlexHomeImportIdentity(ownerUserID: "user-new", homeUserID: user.id)
        let first = profiles.add(name: "First", plexHomeImportIdentity: origin)
        var locked = profiles.add(name: "Second", plexHomeImportIdentity: origin)
        locked.replaceLock(with: ProfileLock.make(pin: "1234", iterations: 1))
        profiles.update(locked)
        let newUser = PlexHomeUser(id: "new-user", name: "New viewer", requiresPIN: false, isAdmin: true)
        let initialID = profiles.activeProfileID
        profiles.setActiveAccountIDs([], for: initialID)
        model.plexHomeUsersFetch = { _, _ in [newUser, user] }
        let request = model.beginOnboarding(accountIDs: ["new"])
        guard case .choose(let selection) = try await model.prepareOnboarding(request, isFirstRun: false) else {
            return XCTFail("Expected Plex Home import")
        }
        XCTAssertEqual(selection.profileChoices[user.id], [first.id: first.name, locked.id: locked.name])
        XCTAssertTrue(model.presentPreparedUserSelection(selection))
        let before = profiles.profiles
        XCTAssertEqual(model.importOnboardingProfiles(), .failed)
        XCTAssertEqual(model.importOnboardingProfiles(profileChoices: [user.id: initialID]), .failed)
        XCTAssertEqual(profiles.profiles, before)
        let third = profiles.add(name: "Third", plexHomeImportIdentity: origin)
        XCTAssertEqual(model.importOnboardingProfiles(profileChoices: [user.id: locked.id]), .failed)
        XCTAssertNil(model.importedOnboardingProfileID(for: newUser))
        let next = model.beginOnboarding(accountIDs: ["new"])
        guard case .choose(let refreshed) = try await model.prepareOnboarding(next, isFirstRun: false) else {
            return XCTFail("Expected refreshed choices")
        }
        XCTAssertTrue(model.presentPreparedUserSelection(refreshed))
        XCTAssertEqual(model.importOnboardingProfiles(profileChoices: [user.id: locked.id]), .added)
        XCTAssertEqual(model.importedOnboardingProfileID(for: user), locked.id)
        XCTAssertEqual(try profiles.confirmedSourceMembership(for: locked.id), ["new"])
        XCTAssertEqual(try profiles.confirmedSourceMembership(for: first.id), [])
        XCTAssertEqual(try profiles.confirmedSourceMembership(for: third.id), [])
        XCTAssertEqual(profiles.activeProfileID, initialID)
        XCTAssertFalse(profiles.isProfileUnlocked(locked.id))
        XCTAssertNil(model.resolvedToken(for: "new"))
    }

    func testOpenScopeChoiceDoesNotOverwriteAnotherConnectionOrStaleProfileRoster() async throws {
        let user = PlexHomeUser(id: "viewer", name: "Viewer", requiresPIN: false)
        for anotherConnection in [true, false] {
            let store = ProfileStore(defaults: makeDefaults())
            let (model, hub, profiles) = try makeModel(accountIDs: ["new"], profileStore: store)
            profiles.setActiveAccountIDs([], for: profiles.activeProfileID)
            let other = profiles.add(name: "Other")
            hub.refreshActiveAccountSelection()
            model.plexHomeUsersFetch = { _, _ in [user] }
            let request = model.beginOnboarding(accountIDs: ["new"])
            guard case .choose(let selection) = try await model.prepareOnboarding(request, isFirstRun: false) else {
                return XCTFail("Expected a new connection")
            }
            XCTAssertTrue(model.presentPreparedUserSelection(selection))
            if anotherConnection {
                store.setActiveAccountIDs(["new"], forProfile: other.id)
            } else {
                var renamed = other
                renamed.name = "Changed elsewhere"
                store.saveProfiles(profiles.profiles.map { $0.id == other.id ? renamed : $0 })
            }
            let durable = try store.readProfiles()
            XCTAssertFalse(model.selectOnboardingUser(user, addAllProfiles: false))
            XCTAssertEqual(try store.readProfiles(), durable)
            XCTAssertNil(model.importedOnboardingProfileID(for: user))
        }
    }

    func testSyncedMembershipWithoutItsLocalHomeIdentityCannotResolveOwnerCredentials() async throws {
        let (model, hub, profiles) = try makeModel(accountIDs: ["a"])
        var profile = profiles.activeProfile
        profile.noteAccountAwaitingIdentity("a")
        profiles.update(profile)
        profiles.setActiveAccountIDs(["a"], for: profile.id)
        hub.refreshActiveAccountSelection()
        XCTAssertNil(model.resolvedToken(for: "a"))
        XCTAssertFalse(model.hasResolvedWatchMutationIdentity(forAccountID: "a"))
        do {
            _ = try await model.resolveDiscoverToken(for: "a")
            XCTFail("Returning nil here could let the caller use the owner cloud credential")
        } catch let error as AppError { XCTAssertEqual(error, .unauthorized) }
    }

    func testDisabledPlexBindingsDoNotRequestAuthorization() async throws {
        let (model, hub, profiles) = try makeModel(accountIDs: ["a", "b"])
        for id in ["a", "b"] {
            profiles.update(profiles.activeProfile.settingHomeUserBinding(
                .init(homeUserID: "parent", name: "Parent", requiresPIN: true), forPlexAccount: id
            ))
        }
        profiles.setActiveAccountIDs(["b"], for: profiles.activeProfileID)
        hub.reloadAccounts()
        model.plexHomeUsersFetch = { token, _ in
            XCTAssertEqual(token, "admin-b", "A disabled source must not contact Plex.")
            return [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)]
        }
        model.ensurePlexIdentityForActiveProfile()
        await model.waitForPlexPINRequirementCheck()
        XCTAssertEqual(model.pendingPlexPINRequest?.accountID, "b")
        XCTAssertEqual(model.plexPINEntryAvailability, .available)
        XCTAssertNil(model.resolvedToken(for: "a"))
        XCTAssertFalse(model.hasResolvedWatchMutationIdentity(forAccountID: "a"))
        XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "a")?.homeUserID, "parent")

        profiles.setActiveAccountIDs([], for: profiles.activeProfileID)
        hub.reloadAccounts()
        model.ensurePlexIdentityForActiveProfile()
        XCTAssertNil(model.pendingPlexPINRequest)
        XCTAssertNil(model.plexPINError)
    }

    func testDisablingAnAuthorizedSourceRevokesCredentialsAndRequiresPINOnReenable() async throws {
        let (model, hub, profiles) = try makeModel(accountIDs: ["a"])
        model.plexHomeUsersFetch = { _, _ in
            [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)]
        }
        model.plexHomeUserSwitch = { _, pin, _, _ in
            XCTAssertEqual(pin, "2468")
            return "parent-cloud"
        }
        model.plexServerTokenResolve = { _, _, _ in "parent-server" }
        activateSavedUser(model, profiles: profiles, accountID: "a",
                          user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true))
        model.submitPlexPIN("2468")
        await model.waitForPlexPINRequirementCheck()
        XCTAssertEqual(model.resolvedToken(for: "a"), "parent-server")
        let binding = profiles.activeProfile.homeUserBinding(forPlexAccount: "a")

        profiles.setActiveAccountIDs([], for: profiles.activeProfileID)
        hub.reloadAccounts()
        model.ensurePlexIdentityForActiveProfile()
        XCTAssertNil(model.pendingPlexPINRequest)
        XCTAssertNil(model.resolvedToken(for: "a"))
        XCTAssertNil(model.discoverToken(for: "a"))
        XCTAssertNil(model.plexDiscoverTokens.token(for: "a"))
        XCTAssertFalse(model.hasResolvedWatchMutationIdentity(forAccountID: "a"))
        XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "a"), binding)

        profiles.setActiveAccountIDs(["a"], for: profiles.activeProfileID)
        hub.reloadAccounts()
        model.ensurePlexIdentityForActiveProfile()
        await model.waitForPlexPINRequirementCheck()
        XCTAssertEqual(model.pendingPlexPINRequest?.accountID, "a")
        XCTAssertEqual(model.plexPINEntryAvailability, .available)
        XCTAssertNil(model.resolvedToken(for: "a"), "Old PIN proof must not survive disabling the source.")
        model.submitPlexPIN("2468")
        await model.waitForPlexPINRequirementCheck()
        XCTAssertEqual(model.resolvedToken(for: "a"), "parent-server")
    }

    func testDisabledOwnerSourceCannotResolveCredentialsWithoutABinding() throws {
        let (model, hub, profiles) = try makeModel(accountIDs: ["a"])
        profiles.setActiveAccountIDs([], for: profiles.activeProfileID)
        hub.reloadAccounts()
        model.ensurePlexIdentityForActiveProfile()
        XCTAssertNil(model.resolvedToken(for: "a"))
        XCTAssertFalse(model.hasResolvedWatchMutationIdentity(forAccountID: "a"))
    }

    func testDisablingDuringMetadataCheckCannotRestoreThePINPrompt() async throws {
        let (model, hub, profiles) = try makeModel(accountIDs: ["a"])
        model.plexHomeUsersFetch = { _, _ in
            await MainActor.run {
                profiles.setActiveAccountIDs([], for: profiles.activeProfileID)
                hub.reloadAccounts()
                model.ensurePlexIdentityForActiveProfile()
            }
            return [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)]
        }
        activateSavedUser(model, profiles: profiles, accountID: "a",
                          user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true))
        await model.waitForPlexPINRequirementCheck()
        XCTAssertNil(model.pendingPlexPINRequest)
        XCTAssertNil(model.plexPINError)
        XCTAssertNil(model.discoverToken(for: "a"))
    }

    func testDisableAndReenableDuringPINSubmissionRejectsTheOldResponse() async throws {
        let (model, hub, profiles) = try makeModel(accountIDs: ["a"])
        model.plexHomeUsersFetch = { _, _ in
            [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)]
        }
        model.plexHomeUserSwitch = { _, _, _, _ in "stale-cloud" }
        model.plexServerTokenResolve = { _, _, _ in
            await MainActor.run {
                profiles.setActiveAccountIDs([], for: profiles.activeProfileID)
                hub.reloadAccounts()
                model.ensurePlexIdentityForActiveProfile()
                profiles.setActiveAccountIDs(["a"], for: profiles.activeProfileID)
                hub.reloadAccounts()
                model.ensurePlexIdentityForActiveProfile()
            }
            return "stale-server"
        }
        activateSavedUser(model, profiles: profiles, accountID: "a",
                          user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true))
        model.submitPlexPIN("2468")
        await model.waitForPlexPINRequirementCheck()
        await model.waitForPlexPINRequirementCheck()
        XCTAssertEqual(model.pendingPlexPINRequest?.accountID, "a")
        XCTAssertEqual(model.plexPINEntryAvailability, .available)
        XCTAssertNil(model.resolvedToken(for: "a"))
        XCTAssertNil(model.discoverToken(for: "a"))
        XCTAssertFalse(model.isSubmittingPlexPIN)
    }

    // MARK: Generation-guard regression (stale background-refresh race)

    /// Drains queued main-actor work so a `Task { … }` spawned by the model runs to
    /// completion. Deterministic on the single-threaded main actor.
    private func drainMainActor(_ iterations: Int = 200) async {
        for _ in 0..<iterations { await Task.yield() }
    }

    private func activateSavedUser(
        _ model: PlexHomeUsersModel, profiles: ProfilesModel, accountID: String, user: PlexHomeUser?
    ) {
        profiles.update(profiles.activeProfile.settingHomeUserBinding(user.map {
            .init(
                homeUserID: $0.id, name: $0.name, requiresPIN: $0.requiresPIN,
                pinRequirementVerified: $0.pinRequirementVerified
            )
        }, forPlexAccount: accountID))
        model.ensurePlexIdentityForActiveProfile()
    }

    /// Authenticates an unprotected user so a later re-scope has a live identity.
    private func installUnprotectedOverride(
        _ model: PlexHomeUsersModel,
        accountID: String,
        userID: String,
        token: String
    ) async {
        model.plexHomeUsersFetch = { _, _ in
            [PlexHomeUser(id: userID, name: userID, requiresPIN: false)]
        }
        model.plexHomeUserSwitch = { uuid, _, _, _ in "acct-\(uuid)" }
        model.plexServerTokenResolve = { _, _, _ in token }
        model.setPlexHomeUserForActiveProfile(
            accountID: accountID,
            user: PlexHomeUser(id: userID, name: userID, requiresPIN: false)
        )
        await drainMainActor()
    }

    /// A background token refresh whose profile was switched out from under it (the
    /// identity generation moved during its network window) must NOT re-install the
    /// old Home-user's token — the staleness guard drops the confirming write.
    func testStaleBackgroundRefreshDoesNotOverwriteNewerIdentity() async throws {
        let (model, _, profiles) = try makeModel(accountIDs: ["a"])
        // 1) Establish a live override for "old" (generation now > 0, override present).
        await installUnprotectedOverride(model, accountID: "a", userID: "old", token: "tok-old")
        XCTAssertEqual(model.resolvedToken(for: "a"), "tok-old")

        // 2) Re-scope to a DIFFERENT unprotected user, and — mid-refresh, from inside
        //    the injected server-token resolve (which runs right before the guarded
        //    write) — simulate the active profile's binding being dropped. That bumps
        //    the identity generation, so the in-flight refresh's captured generation
        //    goes stale.
        model.plexHomeUsersFetch = { _, _ in
            [PlexHomeUser(id: "new", name: "new", requiresPIN: false)]
        }
        model.plexHomeUserSwitch = { uuid, _, _, _ in "acct-\(uuid)" }
        model.plexServerTokenResolve = { [weak model] _, _, _ in
            await MainActor.run { model?.setPlexHomeUserForActiveProfile(accountID: "a", user: nil) }
            return "tok-new-STALE"
        }
        activateSavedUser(model, profiles: profiles,
            accountID: "a",
            user: PlexHomeUser(id: "new", name: "new", requiresPIN: false)
        )
        await drainMainActor()

        // The stale refresh dropped its write: the override is gone (fell back to the
        // admin token), and the stale "tok-new-STALE" was never installed.
        XCTAssertEqual(model.resolvedToken(for: "a"), "admin-a")
        XCTAssertNotEqual(model.resolvedToken(for: "a"), "tok-new-STALE")
    }

    /// The guard must NOT false-abort the common case: with no interleaving profile
    /// switch, the background refresh installs/confirms its token normally.
    func testHappyPathRefreshInstallsTokenWhenGenerationStable() async throws {
        let (model, _, profiles) = try makeModel(accountIDs: ["a"])
        model.plexHomeUsersFetch = { _, _ in
            [PlexHomeUser(id: "solo", name: "solo", requiresPIN: false)]
        }
        model.plexHomeUserSwitch = { uuid, _, _, _ in "acct-\(uuid)" }
        model.plexServerTokenResolve = { _, _, _ in "tok-happy" }
        activateSavedUser(model, profiles: profiles,
            accountID: "a",
            user: PlexHomeUser(id: "solo", name: "solo", requiresPIN: false)
        )
        await drainMainActor()

        // Generation was stable through the refresh → the confirming write proceeded.
        XCTAssertEqual(model.resolvedToken(for: "a"), "tok-happy")
    }

    func testPartialLegacyCacheDoesNotAuthorizeEntryBeforeFreshAuthentication() async throws {
        let cache = PlexHomeUserTokenCache(store: InMemorySecureStore())
        cache.store(token: "CACHED-CHILD-SERVER", account: "a", homeUser: "child")
        let (model, _, profiles) = try makeModel(accountIDs: ["a"], cache: cache)
        model.plexHomeUsersFetch = { _, _ in
            [PlexHomeUser(id: "child", name: "Child", requiresPIN: false)]
        }
        model.plexHomeUserSwitch = { user, _, _, _ in
            XCTAssertEqual(user, "child")
            return "FRESH-CHILD-CLOUD"
        }
        model.plexServerTokenResolve = { _, _, _ in nil }
        activateSavedUser(model, profiles: profiles,
            accountID: "a", user: PlexHomeUser(id: "child", name: "Child", requiresPIN: false)
        )
        let generation = model.plexIdentityGeneration
        XCTAssertNotNil(model.pendingPlexPINRequest)
        XCTAssertNil(model.resolvedToken(for: "a"))
        await drainMainActor()
        XCTAssertEqual(model.resolvedToken(for: "a"), "FRESH-CHILD-CLOUD")
        XCTAssertEqual(model.discoverToken(for: "a"), "FRESH-CHILD-CLOUD",
                       "A confirmed empty grant uses only the authenticated viewer for empty-library discovery.")
        XCTAssertNil(cache.token(account: "a", homeUser: "child"))
        XCTAssertNil(cache.discoverToken(account: "a", homeUser: "child"))
        XCTAssertGreaterThan(model.plexIdentityGeneration, generation, "Only the newly authorized identity is published.")
    }

    func testAlreadyResolvedUnprotectedUserRepairsMissingCloudHalf() async throws {
        let (model, _, _) = try makeModel(accountIDs: ["a"])
        await installUnprotectedOverride(model, accountID: "a", userID: "child", token: "CHILD-SERVER")
        model.plexDiscoverTokens.setToken(nil, for: "a")
        model.plexHomeUserSwitch = { _, _, _, _ in "REFRESHED-CHILD-CLOUD" }
        model.plexServerTokenResolve = { _, _, _ in nil }
        model.ensurePlexIdentityForActiveProfile()
        await drainMainActor()
        XCTAssertEqual(model.resolvedToken(for: "a"), "CHILD-SERVER")
        XCTAssertEqual(model.discoverToken(for: "a"), "REFRESHED-CHILD-CLOUD")
    }

    func testAwaitedCloudRecoveryPreservesServerIdentityAndPlozzLock() async throws {
        let cache = PlexHomeUserTokenCache(store: InMemorySecureStore())
        let (model, hub, profiles) = try makeModel(accountIDs: ["a"], cache: cache)
        await installUnprotectedOverride(model, accountID: "a", userID: "child", token: "CHILD-SERVER")
        var profile = profiles.activeProfile
        profile.replaceLock(with: ProfileLock.make(pin: "1357", iterations: 1))
        profiles.update(profile)
        model.plexDiscoverTokens.setToken(nil, for: "a")
        model.plexHomeUserSwitch = { user, pin, credential, _ in
            XCTAssertEqual(user, "child")
            XCTAssertNil(pin, "A Plozz profile PIN must not be sent to Plex.")
            XCTAssertEqual(credential, "admin-a", "The stored credential authorizes only the scoped switch.")
            return "RECOVERED-CHILD-CLOUD"
        }
        model.plexServerTokenResolve = { _, _, _ in
            XCTFail("Cloud-only recovery must not rotate a working library credential.")
            return "ROTATED-SERVER-CREDENTIAL"
        }
        let generation = model.plexIdentityGeneration
        let revision = model.effectiveCredentialRevision(for: hub.accounts[0])
        let token = try await model.resolveDiscoverToken(for: "a")
        XCTAssertEqual(token, "RECOVERED-CHILD-CLOUD")
        XCTAssertEqual(model.resolvedToken(for: "a"), "CHILD-SERVER")
        XCTAssertEqual(model.plexIdentityGeneration, generation)
        XCTAssertEqual(model.effectiveCredentialRevision(for: hub.accounts[0]), revision)
        XCTAssertEqual(profiles.activeProfile.lock, profile.lock)
        XCTAssertNil(model.pendingPlexPINRequest)
        XCTAssertNil(cache.discoverToken(account: "a", homeUser: "child"))
    }

    func testCloudRecoveryCannotSilentlyUnlockProtectedPlexUser() async throws {
        let cache = PlexHomeUserTokenCache(store: InMemorySecureStore())
        cache.store(token: "PROTECTED-SERVER", account: "a", homeUser: "parent")
        cache.storeDiscoverToken("PROTECTED-CLOUD", account: "a", homeUser: "parent")
        let (model, _, profiles) = try makeModel(accountIDs: ["a"], cache: cache)
        model.plexHomeUserSwitch = { _, pin, _, _ in
            XCTAssertNil(pin)
            throw AppError.unauthorized
        }
        activateSavedUser(model, profiles: profiles,
            accountID: "a", user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
        )
        do {
            _ = try await model.resolveDiscoverToken(for: "a")
            XCTFail("Expected normal Plex PIN authorization.")
        } catch let error as AppError {
            XCTAssertEqual(error, .unauthorized)
        }
        XCTAssertEqual(model.pendingPlexPINRequest?.homeUserID, "parent")
        XCTAssertNil(model.discoverToken(for: "a"))
        XCTAssertNil(cache.discoverToken(account: "a", homeUser: "parent"))
    }

    func testCloudRecoveryCannotAuthorizeAnUnresolvedPreviouslyUnprotectedUser() async throws {
        for explicitActivation in [false, true] {
            let cache = PlexHomeUserTokenCache(store: InMemorySecureStore())
            let (model, _, profiles) = try makeModel(accountIDs: ["a"], cache: cache)
            profiles.update(profiles.activeProfile.settingHomeUserBinding(
                PlexHomeUserBinding(homeUserID: "child", name: "Child", requiresPIN: false),
                forPlexAccount: "a"
            ))
            cache.store(token: "OLD-SERVER", account: "a", homeUser: "child")
            cache.storeDiscoverToken("OLD-CLOUD", account: "a", homeUser: "child")
            model.plexHomeUserSwitch = { _, _, _, _ in
                XCTFail("Cloud recovery cannot authenticate before profile entry verifies current protection.")
                return "CLOUD-ONLY-CHILD"
            }
            if explicitActivation { model.beginExplicitProfileActivation() }
            do {
                _ = try await model.resolveDiscoverToken(for: "a")
                XCTFail("An unresolved identity must remain gated.")
            } catch let error as AppError {
                XCTAssertEqual(error, .unauthorized)
            }
            XCTAssertNil(model.resolvedToken(for: "a"))
            XCTAssertNil(model.discoverToken(for: "a"))
            model.ensurePlexIdentityForActiveProfile()
            await model.waitForPlexPINRequirementCheck()
            XCTAssertNotNil(model.pendingPlexPINRequest)
            XCTAssertNil(cache.token(account: "a", homeUser: "child"))
            XCTAssertNil(cache.discoverToken(account: "a", homeUser: "child"))
        }
    }

    func testCloudRecoveryDoesNotDismissAnotherAccountsPINPrompt() async throws {
        let (model, _, profiles) = try makeModel(accountIDs: ["a", "b"])
        await installUnprotectedOverride(model, accountID: "a", userID: "child", token: "CHILD-SERVER")
        activateSavedUser(model, profiles: profiles,
            accountID: "b", user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
        )
        await model.waitForPlexPINRequirementCheck()
        model.plexDiscoverTokens.setToken(nil, for: "a")
        model.plexHomeUserSwitch = { user, pin, _, _ in
            XCTAssertEqual(user, "child")
            XCTAssertNil(pin)
            return "CHILD-CLOUD"
        }
        _ = try await model.resolveDiscoverToken(for: "a")
        XCTAssertEqual(model.pendingPlexPINRequest?.accountID, "b")
        XCTAssertEqual(model.pendingPlexPINRequest?.homeUserID, "parent")
    }

    func testCloudRecoveryRejectsSupersededAuthorizationBeforePublishing() async throws {
        enum Mutation: CaseIterable {
            case profile, binding, plexProtection, lock, accountRemoval, accountCredential, activation
        }
        for mutation in Mutation.allCases {
            let cache = PlexHomeUserTokenCache(store: InMemorySecureStore())
            let (model, hub, profiles) = try makeModel(accountIDs: ["a"], cache: cache)
            await installUnprotectedOverride(model, accountID: "a", userID: "child", token: "CHILD-SERVER")
            model.plexDiscoverTokens.setToken(nil, for: "a")
            model.plexHomeUserSwitch = { _, _, _, _ in
                try await MainActor.run {
                    switch mutation {
                    case .profile:
                        let other = profiles.add(name: "Other", avatarSymbol: "person", colorIndex: 1)
                        profiles.select(other.id)
                    case .binding:
                        profiles.update(profiles.activeProfile.settingHomeUserBinding(
                            PlexHomeUserBinding(homeUserID: "other", name: "Other", requiresPIN: false),
                            forPlexAccount: "a"
                        ))
                    case .plexProtection:
                        profiles.update(profiles.activeProfile.settingHomeUserBinding(
                            PlexHomeUserBinding(homeUserID: "child", name: "Child", requiresPIN: true),
                            forPlexAccount: "a"
                        ))
                    case .lock:
                        var profile = profiles.activeProfile
                        profile.replaceLock(with: ProfileLock.make(pin: "2468", iterations: 1))
                        profiles.update(profile)
                    case .accountRemoval:
                        model.forgetAccount("a")
                        try hub.accountStore.remove(id: "a")
                        hub.reloadAccounts()
                    case .accountCredential:
                        try hub.accountStore.add(hub.accounts[0], token: "NEW-ACCOUNT-CREDENTIAL")
                        hub.reloadAccounts()
                    case .activation:
                        model.beginExplicitProfileActivation()
                    }
                }
                return "STALE-CHILD-CLOUD"
            }
            model.plexServerTokenResolve = { _, _, _ in nil }
            do {
                _ = try await model.resolveDiscoverToken(for: "a")
                XCTFail("A superseded \(mutation) must cancel recovery.")
            } catch is CancellationError {}
            XCTAssertNil(model.discoverToken(for: "a"), "\(mutation)")
            XCTAssertNotEqual(cache.discoverToken(account: "a", homeUser: "child"), "STALE-CHILD-CLOUD", "\(mutation)")
        }
    }

    /// A failing Home-users fetch is logged (see PlozzLog.auth) but still honours the
    /// `[]` contract — an empty picker instead of a crash.
    func testPlexHomeUsersReturnsEmptyOnFetchFailure() async throws {
        struct FetchError: Error {}
        let (model, _, _) = try makeModel(accountIDs: ["a"])
        model.plexHomeUsersFetch = { _, _ in throw FetchError() }
        let users = await model.plexHomeUsers(forAccountID: "a")
        XCTAssertTrue(users.isEmpty)
    }

    func testRemovedPlexPINClearsOnlyPlexRequirementAfterAuthenticatedSwitch() async throws {
        let cache = PlexHomeUserTokenCache(store: InMemorySecureStore())
        let (model, _, profiles) = try makeModel(accountIDs: ["a"], cache: cache)
        var profile = profiles.activeProfile
        profile.replaceLock(with: ProfileLock.make(pin: "2468", matchesPlexPIN: true, iterations: 1))
        profiles.update(profile)
        model.plexHomeUsersFetch = { _, _ in
            [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: false)]
        }
        model.plexHomeUserSwitch = { user, pin, admin, _ in
            XCTAssertEqual(user, "parent")
            if let pin {
                XCTAssertEqual(pin, "2468")
                throw AppError.unauthorized
            }
            XCTAssertNil(pin)
            XCTAssertEqual(admin, "admin-a")
            await MainActor.run {
                XCTAssertNotNil(model.pendingPlexPINRequest, "The gate stays up until authentication finishes.")
                XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "a")?.requiresPIN, true)
                var renamed = profiles.activeProfile
                renamed.name = "Renamed during authentication"
                profiles.update(renamed)
            }
            return "PARENT-CLOUD"
        }
        model.plexServerTokenResolve = { _, _, _ in "PARENT-SERVER" }
        activateSavedUser(model, profiles: profiles,
            accountID: "a", user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
        )
        model.prefillPlexPIN("2468", forProfile: profile.id)
        model.ensurePlexIdentityForActiveProfile()
        await model.waitForPlexPINRequirementCheck()

        XCTAssertNil(model.pendingPlexPINRequest)
        XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "a")?.requiresPIN, false)
        XCTAssertEqual(profiles.activeProfile.plexHomeUserRequiresPIN, false)
        XCTAssertEqual(profiles.activeProfile.lock, profile.lock)
        XCTAssertEqual(profiles.activeProfile.lockRevision, profile.lockRevision)
        XCTAssertEqual(profiles.activeProfile.name, "Renamed during authentication")
        XCTAssertEqual(model.resolvedToken(for: "a"), "PARENT-SERVER")
        XCTAssertEqual(model.discoverToken(for: "a"), "PARENT-CLOUD")
        XCTAssertNil(cache.token(account: "a", homeUser: "parent"))
        model.plexHomeUserSwitch = { _, _, _, _ in "PARENT-CLOUD" }
        model.beginExplicitProfileActivation()
        model.ensurePlexIdentityForActiveProfile()
        XCTAssertNotNil(model.pendingPlexPINRequest, "Each activation must check for a newly added PIN.")
        XCTAssertEqual(model.plexPINEntryAvailability, .checking)
        XCTAssertFalse(model.isAutomaticallySignedIn(profiles.activeProfile))
        await drainMainActor()
        XCTAssertNil(model.pendingPlexPINRequest, "A still-unprotected user must authenticate without PIN entry.")
    }

    func testPlexPINRefreshFailsClosedWithoutPositiveAuthentication() async throws {
        enum Failure: CaseIterable, Equatable, Sendable { case unavailable, rejected, emptyToken }
        for failure in Failure.allCases {
            let (model, _, profiles) = try makeModel(accountIDs: ["a"])
            model.plexHomeUsersFetch = { _, _ in
                [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: false)]
            }
            model.plexHomeUserSwitch = { _, pin, _, _ in
                XCTAssertNil(pin)
                switch failure {
                case .unavailable: throw URLError(.notConnectedToInternet)
                case .rejected: throw AppError.unauthorized
                case .emptyToken: return ""
                }
            }
            activateSavedUser(model, profiles: profiles,
                accountID: "a", user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
            )
            await model.waitForPlexPINRequirementCheck()
            XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "a")?.requiresPIN, true, "\(failure)")
            XCTAssertEqual(model.pendingPlexPINRequest?.homeUserID, "parent", "\(failure)")
            XCTAssertNil(model.discoverToken(for: "a"), "\(failure)")
            XCTAssertEqual(model.plexPINEntryAvailability, .unavailable)
            XCTAssertNotNil(model.plexPINError)
            XCTAssertNotEqual(model.plexPINError, ProfileLockCopy.incorrectPIN)
        }
    }

    private enum MetadataState: CaseIterable, Sendable {
        case unavailable, missingUser, unknownProtection, protected, unprotected

        func users() throws -> [PlexHomeUser] {
            switch self {
            case .unavailable: throw URLError(.notConnectedToInternet)
            case .missingUser: return []
            case .unknownProtection:
                return [PlexHomeUser(
                    id: "parent", name: "Parent", requiresPIN: false, pinRequirementVerified: false
                )]
            case .protected, .unprotected:
                return [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: self == .protected)]
            }
        }
    }

    func testExplicitPINAuthenticatesIndependentlyOfHomeUserMetadata() async throws {
        for metadata in MetadataState.allCases {
            let (model, _, profiles) = try makeModel(accountIDs: ["a"])
            model.plexHomeUsersFetch = { _, _ in
                XCTFail("An entered PIN must go directly to Plex authentication: \(metadata)")
                return try metadata.users()
            }
            model.plexHomeUserSwitch = { _, pin, _, _ in
                XCTAssertEqual(pin, "2468")
                return "PARENT-CLOUD"
            }
            model.plexServerTokenResolve = { _, _, _ in "PARENT-SERVER" }
            model.setPlexHomeUserForActiveProfile(
                accountID: "a", user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
            )
            model.submitPlexPIN("2468")
            await model.waitForPlexPINRequirementCheck()
            XCTAssertNil(model.pendingPlexPINRequest, "\(metadata)")
            XCTAssertEqual(model.discoverToken(for: "a"), "PARENT-CLOUD", "\(metadata)")
            XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "a")?.requiresPIN, true)
        }
    }

    func testSuppliedPINNetworkFailureNeverLeavesUnconfirmedProtectionLoading() async throws {
        for confirmedProtection in [false, true] {
            let (model, _, profiles) = try makeModel(accountIDs: ["a"])
            model.plexHomeUsersFetch = { _, _ in
                [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)]
            }
            activateSavedUser(model, profiles: profiles,
                accountID: "a", user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
            )
            if confirmedProtection {
                await model.waitForPlexPINRequirementCheck()
                XCTAssertEqual(model.plexPINEntryAvailability, .available)
            } else {
                XCTAssertEqual(model.plexPINEntryAvailability, .checking)
            }
            model.plexHomeUsersFetch = { _, _ in
                XCTFail("A network failure must not replace the supplied PIN with a metadata request.")
                return []
            }
            model.plexHomeUserSwitch = { _, pin, _, _ in
                XCTAssertEqual(pin, "2468")
                throw URLError(.notConnectedToInternet)
            }
            model.prefillPlexPIN("2468", forProfile: profiles.activeProfileID)
            model.ensurePlexIdentityForActiveProfile()
            await model.waitForPlexPINRequirementCheck()

            XCTAssertEqual(model.plexPINEntryAvailability, confirmedProtection ? .available : .unavailable)
            XCTAssertNotNil(model.pendingPlexPINRequest)
            XCTAssertNotNil(model.plexPINError)
            XCTAssertFalse(model.isSubmittingPlexPIN)
            XCTAssertNil(model.discoverToken(for: "a"))
        }
    }

    func testPINlessSuccessCannotOverrideMissingOrProtectedHomeUserMetadata() async throws {
        for metadata in MetadataState.allCases {
            let (model, _, profiles) = try makeModel(accountIDs: ["a"])
            model.plexHomeUsersFetch = { _, _ in
                return try metadata.users()
            }
            model.plexHomeUserSwitch = { _, pin, _, _ in
                XCTAssertEqual(metadata, .unprotected, "Only confirmed PIN removal permits a PIN-less switch.")
                XCTAssertNil(pin)
                return "PARENT-CLOUD"
            }
            model.plexServerTokenResolve = { _, _, _ in "PARENT-SERVER" }
            activateSavedUser(model, profiles: profiles,
                accountID: "a", user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
            )
            XCTAssertEqual(model.plexPINEntryAvailability, .checking)
            await model.waitForPlexPINRequirementCheck()
            XCTAssertEqual(
                model.plexPINEntryAvailability,
                metadata == .protected ? .available : metadata == .unprotected ? .checking : .unavailable
            )
            if metadata == .unprotected {
                XCTAssertNil(model.pendingPlexPINRequest)
                XCTAssertEqual(model.discoverToken(for: "a"), "PARENT-CLOUD")
                XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "a")?.requiresPIN, false)
            } else {
                XCTAssertNotNil(model.pendingPlexPINRequest, "\(metadata)")
                XCTAssertNil(model.discoverToken(for: "a"), "\(metadata)")
                XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "a")?.requiresPIN, true)
            }
        }
    }

    func testRepeatedReconciliationDoesNotRepeatProtectionCheck() async throws {
        let (model, _, _) = try makeModel(accountIDs: ["a"])
        let checked = expectation(description: "One protection check")
        checked.assertForOverFulfill = true
        model.plexHomeUsersFetch = { _, _ in
            checked.fulfill()
            return [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)]
        }
        model.plexHomeUserSwitch = { _, _, _, _ in
            XCTFail("A protected user must not be probed without a PIN.")
            return "UNVERIFIED-CLOUD"
        }
        model.setPlexHomeUserForActiveProfile(
            accountID: "a", user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
        )
        for _ in 0..<4 { model.ensurePlexIdentityForActiveProfile() }
        await model.waitForPlexPINRequirementCheck()
        model.ensurePlexIdentityForActiveProfile()
        await model.waitForPlexPINRequirementCheck()
        await fulfillment(of: [checked], timeout: 1)
        XCTAssertNotNil(model.pendingPlexPINRequest)
    }

    func testMetadataRetryCanResolveAnUnprotectedUserWithoutPINEntry() async throws {
        let (model, _, _) = try makeModel(accountIDs: ["a"])
        model.setPlexHomeUserForActiveProfile(
            accountID: "a", user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
        )
        await model.waitForPlexPINRequirementCheck()
        XCTAssertEqual(model.plexPINEntryAvailability, .unavailable)
        model.plexHomeUsersFetch = { _, _ in
            [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: false)]
        }
        model.plexHomeUserSwitch = { _, pin, _, _ in
            XCTAssertNil(pin)
            await MainActor.run { XCTAssertEqual(model.plexPINEntryAvailability, .checking) }
            return "PARENT-CLOUD"
        }
        model.plexServerTokenResolve = { _, _, _ in "PARENT-SERVER" }
        model.retryPlexPINRequirement()
        XCTAssertEqual(model.plexPINEntryAvailability, .checking)
        await model.waitForPlexPINRequirementCheck()
        XCTAssertNil(model.pendingPlexPINRequest)
        XCTAssertEqual(model.plexPINEntryAvailability, .checking)
        XCTAssertEqual(model.discoverToken(for: "a"), "PARENT-CLOUD")
    }

    func testStalePINlessProbeCannotChangeNewerAuthorization() async throws {
        enum Mutation: CaseIterable, Equatable, Sendable {
            case cancel, activation, profile, binding, accountRemoval, accountCredential, lock, explicitPIN
        }
        for mutation in Mutation.allCases {
            let (model, hub, profiles) = try makeModel(accountIDs: ["a"])
            let originalID = profiles.activeProfileID
            model.plexHomeUsersFetch = { _, _ in
                [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: false)]
            }
            model.plexServerTokenResolve = { _, _, _ in "EXPLICIT-SERVER" }
            model.plexHomeUserSwitch = { _, pin, _, _ in
                XCTAssertNil(pin)
                try await MainActor.run {
                    switch mutation {
                    case .cancel: model.cancelPlexPIN()
                    case .activation: model.beginExplicitProfileActivation()
                    case .profile:
                        let other = profiles.add(name: "Other", avatarSymbol: "person", colorIndex: 1)
                        profiles.select(other.id)
                    case .binding:
                        profiles.update(profiles.activeProfile.settingHomeUserBinding(
                            .init(homeUserID: "other", name: "Other", requiresPIN: true), forPlexAccount: "a"
                        ))
                    case .accountRemoval:
                        model.forgetAccount("a")
                        try hub.accountStore.remove(id: "a")
                        hub.reloadAccounts()
                    case .accountCredential:
                        try hub.accountStore.add(hub.accounts[0], token: "ROTATED-CREDENTIAL")
                        hub.reloadAccounts()
                    case .lock:
                        var profile = profiles.activeProfile
                        profile.replaceLock(with: ProfileLock.make(pin: "1357", iterations: 1))
                        profiles.update(profile)
                    case .explicitPIN:
                        model.plexHomeUserSwitch = { _, pin, _, _ in
                            XCTAssertEqual(pin, "2468")
                            return "EXPLICIT-CLOUD"
                        }
                        model.submitPlexPIN("2468")
                    }
                }
                return "STALE-CLOUD"
            }
            activateSavedUser(model, profiles: profiles,
                accountID: "a", user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
            )
            await model.waitForPlexPINRequirementCheck()
            await model.waitForPlexPINRequirementCheck()
            let original = try XCTUnwrap(profiles.profiles.first { $0.id == originalID })
            XCTAssertEqual(original.homeUserBinding(forPlexAccount: "a")?.requiresPIN, true, "\(mutation)")
            if mutation == .explicitPIN {
                XCTAssertEqual(model.discoverToken(for: "a"), "EXPLICIT-CLOUD")
            } else {
                XCTAssertNil(model.discoverToken(for: "a"), "\(mutation)")
            }
        }
    }

    func testUnrelatedServerRefreshCannotDismissProtectedAccountsPrompt() async throws {
        let (model, _, profiles) = try makeModel(accountIDs: ["a", "b"])
        await installUnprotectedOverride(model, accountID: "a", userID: "child", token: "CHILD-SERVER")
        profiles.update(profiles.activeProfile.settingHomeUserBinding(
            .init(homeUserID: "parent", name: "Parent", requiresPIN: true), forPlexAccount: "b"
        ))
        model.plexHomeUsersFetch = { _, _ in
            [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)]
        }
        model.plexHomeUserSwitch = { user, _, _, _ in
            guard user == "child" else { throw AppError.unauthorized }
            return "CHILD-CLOUD"
        }
        model.plexServerTokenResolve = { _, _, _ in "CHILD-SERVER" }
        model.ensurePlexIdentityForActiveProfile()
        await model.waitForPlexPINRequirementCheck()
        let request = model.pendingPlexPINRequest
        model.plexDiscoverTokens.setToken(nil, for: "a")
        model.ensurePlexIdentityForActiveProfile()
        await drainMainActor()
        XCTAssertEqual(model.discoverToken(for: "a"), "CHILD-CLOUD")
        XCTAssertEqual(model.pendingPlexPINRequest, request)
        XCTAssertEqual(model.pendingPlexPINRequest?.accountID, "b")
        XCTAssertNil(model.discoverToken(for: "b"))
    }

    func testRemovedPINAdvancesToNextProtectedAccount() async throws {
        let (model, _, profiles) = try makeModel(accountIDs: ["a", "b"])
        var profile = profiles.activeProfile
        for accountID in ["a", "b"] {
            profile = profile.settingHomeUserBinding(
                .init(homeUserID: "parent-\(accountID)", name: "Parent", requiresPIN: true), forPlexAccount: accountID
            )
        }
        profiles.update(profile)
        model.plexHomeUsersFetch = { _, _ in
            [
                PlexHomeUser(id: "parent-a", name: "Parent A", requiresPIN: false),
                PlexHomeUser(id: "parent-b", name: "Parent B", requiresPIN: true)
            ]
        }
        model.plexHomeUserSwitch = { user, pin, _, _ in
            XCTAssertNil(pin)
            guard user == "parent-a" else { throw AppError.unauthorized }
            return "PARENT-A-CLOUD"
        }
        model.plexServerTokenResolve = { _, _, _ in "PARENT-A-SERVER" }
        model.ensurePlexIdentityForActiveProfile()
        await model.waitForPlexPINRequirementCheck()
        await model.waitForPlexPINRequirementCheck()
        XCTAssertEqual(model.pendingPlexPINRequest?.accountID, "b")
        XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "a")?.requiresPIN, false)
        XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "b")?.requiresPIN, true)
        XCTAssertNil(model.discoverToken(for: "b"))
    }

    func testCancelledMetadataRefreshCannotAuthorizeRemovedPIN() async throws {
        let (model, _, profiles) = try makeModel(accountIDs: ["a"])
        model.plexHomeUsersFetch = { _, _ in
            await MainActor.run { model.cancelPlexPIN() }
            return [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: false)]
        }
        model.plexHomeUserSwitch = { _, _, _, _ in
            XCTFail("Cancelled metadata must not authorize a later switch.")
            return "STALE-CLOUD"
        }
        activateSavedUser(model, profiles: profiles,
            accountID: "a", user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
        )
        await model.waitForPlexPINRequirementCheck()
        XCTAssertNotNil(model.pendingPlexPINRequest)
        XCTAssertNil(model.discoverToken(for: "a"))
        XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "a")?.requiresPIN, true)
    }

    func testSavedFalseRequirementCannotRestoreCachedProtectedCredentials() async throws {
        for (metadata, previouslyVerified) in MetadataState.allCases.flatMap({ state in
            [false, true].map { (state, $0) }
        }) {
            let cache = PlexHomeUserTokenCache(store: InMemorySecureStore())
            cache.store(token: "UNVERIFIED-SERVER", account: "a", homeUser: "parent")
            cache.storeDiscoverToken("UNVERIFIED-CLOUD", account: "a", homeUser: "parent")
            let (model, _, profiles) = try makeModel(accountIDs: ["a"], cache: cache)
            var legacy = try JSONDecoder().decode(PlexHomeUserBinding.self, from: Data(
                #"{"homeUserID":"parent","name":"Parent","requiresPIN":false}"#.utf8
            ))
            legacy.pinRequirementVerified = previouslyVerified ? true : nil
            profiles.update(profiles.activeProfile.settingHomeUserBinding(legacy, forPlexAccount: "a"))
            model.plexHomeUsersFetch = { _, _ in try metadata.users() }
            model.plexHomeUserSwitch = { _, pin, _, _ in
                XCTAssertEqual(metadata, .unprotected)
                XCTAssertNil(pin)
                return "CONFIRMED-CLOUD"
            }
            model.plexServerTokenResolve = { _, _, _ in "CONFIRMED-SERVER" }
            model.ensurePlexIdentityForActiveProfile()
            XCTAssertNotNil(model.pendingPlexPINRequest)
            XCTAssertNil(model.resolvedToken(for: "a"))
            XCTAssertNil(model.discoverToken(for: "a"))
            XCTAssertNil(cache.token(account: "a", homeUser: "parent"))
            await model.waitForPlexPINRequirementCheck()
            if metadata == .unprotected {
                XCTAssertNil(model.pendingPlexPINRequest)
                XCTAssertEqual(model.discoverToken(for: "a"), "CONFIRMED-CLOUD")
            } else {
                XCTAssertNotNil(model.pendingPlexPINRequest)
                XCTAssertNil(model.resolvedToken(for: "a"))
                XCTAssertNil(model.discoverToken(for: "a"))
            }
        }
    }

    func testRejectedPINCannotFallBackToOwnerAuthorizedSwitchForProtectedUser() async throws {
        let (model, _, profiles) = try makeModel(accountIDs: ["a"])
        model.plexHomeUsersFetch = { _, _ in
            [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)]
        }
        model.plexHomeUserSwitch = { _, pin, _, _ in
            if pin == "0000" { throw AppError.unauthorized }
            XCTFail("A rejected PIN must not trigger an owner-authorized PIN-less switch.")
            return "UNVERIFIED-CLOUD"
        }
        activateSavedUser(model, profiles: profiles,
            accountID: "a", user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
        )
        model.submitPlexPIN("0000")
        await model.waitForPlexPINRequirementCheck()
        XCTAssertNotNil(model.pendingPlexPINRequest)
        XCTAssertNotNil(model.plexPINError)
        XCTAssertNil(model.discoverToken(for: "a"))
        XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "a")?.requiresPIN, true)
    }

    func testRevokedPlexAccountShowsExpiredSessionAndCancelPreservesRecovery() async throws {
        let (model, hub, profiles) = try makeModel(accountIDs: ["a"])
        model.plexHomeUsersFetch = { _, _ in throw AppError.unauthorized }
        activateSavedUser(model, profiles: profiles, accountID: "a",
                          user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: false))
        await model.waitForPlexPINRequirementCheck()
        XCTAssertEqual(model.plexPINEntryAvailability, .unavailable)
        XCTAssertEqual(model.plexPINError, AppError.unauthorized.userMessage)
        let request = model.pendingPlexPINRequest
        model.cancelPlexPIN()
        XCTAssertEqual(model.pendingPlexPINRequest, request)
        XCTAssertEqual(model.plexPINError, AppError.unauthorized.userMessage)
        XCTAssertEqual(hub.accountStore.token(for: "a"), "admin-a")
        XCTAssertNil(model.resolvedToken(for: "a"))
        model.beginPlexReauthentication()
        XCTAssertNotNil(model.plexReauthentication)
        model.cancelPlexReauthentication()
        XCTAssertNil(model.plexReauthentication)
        XCTAssertEqual(model.pendingPlexPINRequest, request)
        XCTAssertEqual(model.plexPINEntryAvailability, .unavailable)
    }

    func testPlexRecoveryRechecksHomePINAndKeepsSavedBindings() async throws {
        for protected in [false, true] {
            let (model, hub, profiles) = try makeModel(accountIDs: ["a"])
            model.plexHomeUsersFetch = { token, _ in
                if token == "admin-a" { throw AppError.unauthorized }
                XCTAssertEqual(token, "LINKED")
                return [PlexHomeUser(id: "parent", name: "Parent", requiresPIN: protected)]
            }
            model.plexHomeUserSwitch = { _, pin, token, _ in
                XCTAssertEqual(token, "LINKED")
                XCTAssertEqual(pin, protected ? "2468" : nil)
                return "HOME-CLOUD"
            }
            model.plexServerTokenResolve = { _, _, _ in "HOME-SERVER" }
            activateSavedUser(model, profiles: profiles, accountID: "a",
                              user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: protected))
            await model.waitForPlexPINRequirementCheck()
            let original = try XCTUnwrap(hub.accounts.first)
            let selected = hub.activeAccountIDs
            let http = PlexRecoveryHTTP()
            model.beginPlexReauthentication(service: PlexAuthService(deviceID: "device", http: http, probeHTTP: http))
            let linking = try XCTUnwrap(model.plexReauthentication)
            linking.start()
            try await waitForRecovery(model)
            await model.waitForPlexPINRequirementCheck()
            XCTAssertEqual(hub.accounts.map(\.id), [original.id])
            XCTAssertEqual(hub.activeAccountIDs, selected)
            XCTAssertEqual(profiles.activeProfile.homeUserBinding(forPlexAccount: "a")?.homeUserID, "parent")
            XCTAssertEqual(hub.accountStore.token(for: "a"), "SERVER-GRANT")
            XCTAssertNotEqual(hub.accounts.first?.credentialRevision, original.credentialRevision)
            if protected {
                XCTAssertEqual(model.plexPINEntryAvailability, .available)
                XCTAssertNotNil(model.pendingPlexPINRequest)
                XCTAssertNil(model.resolvedToken(for: "a"), "Account linking is not Home-user PIN authorization.")
                model.submitPlexPIN("2468")
                await model.waitForPlexPINRequirementCheck()
            }
            XCTAssertNil(model.pendingPlexPINRequest)
            XCTAssertEqual(model.resolvedToken(for: "a"), "HOME-SERVER")
        }
    }

    func testCancelledPlexRecoveryCannotPublishLateCredentials() async throws {
        let (model, hub, profiles) = try makeModel(accountIDs: ["a"])
        model.plexHomeUsersFetch = { _, _ in throw AppError.unauthorized }
        activateSavedUser(model, profiles: profiles, accountID: "a",
                          user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true))
        await model.waitForPlexPINRequirementCheck()
        let http = PlexRecoveryHTTP(beforeUserResponse: {
            await MainActor.run { model.cancelPlexReauthentication() }
        })
        model.beginPlexReauthentication(service: PlexAuthService(deviceID: "device", http: http, probeHTTP: http))
        let linking = try XCTUnwrap(model.plexReauthentication)
        linking.start()
        try await waitForRecovery(model)
        XCTAssertEqual(hub.accountStore.token(for: "a"), "admin-a")
        XCTAssertNotNil(model.pendingPlexPINRequest)
        XCTAssertNil(model.resolvedToken(for: "a"))
    }

    private func waitForRecovery(_ model: PlexHomeUsersModel) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if model.plexReauthentication == nil { return }
            if case let .error(message) = model.plexReauthentication?.phase {
                XCTFail("Plex recovery failed: \(message)")
                model.cancelPlexReauthentication()
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Plex recovery did not complete.")
        model.cancelPlexReauthentication()
    }

    func testCancellingDefaultProfilePINRetainsTheUnresolvedGate() async throws {
        let (model, _, profiles) = try makeModel(accountIDs: ["a"])
        activateSavedUser(model, profiles: profiles,
            accountID: "a", user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
        )
        let request = model.pendingPlexPINRequest
        model.cancelPlexPIN()
        await model.waitForPlexPINRequirementCheck()
        XCTAssertEqual(model.pendingPlexPINRequest, request)
        XCTAssertNil(model.discoverToken(for: "a"))
        XCTAssertFalse(model.hasResolvedWatchMutationIdentity(forAccountID: "a"))
    }

    private actor PlexRecoveryHTTP: HTTPClient {
        let userID: String
        let beforeUserResponse: @Sendable () async -> Void

        init(userID: String = "user-a", beforeUserResponse: @escaping @Sendable () async -> Void = {}) {
            self.userID = userID
            self.beforeUserResponse = beforeUserResponse
        }

        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            let json: String
            switch endpoint.path {
            case "/api/v2/pins":
                json = #"{"id":1,"code":"CODE"}"#
            case "/api/v2/pins/1":
                json = #"{"id":1,"code":"CODE","authToken":"LINKED"}"#
            case "/api/v2/resources":
                json = #"[{"clientIdentifier":"srv-a","name":"Plex a","provides":"server","owned":false,"accessToken":"SERVER-GRANT","connections":[{"uri":"https://a.plex.tv","local":true}]}]"#
            case "/identity":
                json = "{}"
            case "/api/v2/user":
                await beforeUserResponse()
                json = #"{"uuid":"\#(userID)","username":"User a"}"#
            default:
                throw AppError.notFound
            }
            return (Data(json.utf8), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    func testCancelledSubmissionLeavesRetainedGateReadyForAnotherPIN() async throws {
        let (model, _, profiles) = try makeModel(accountIDs: ["a"])
        model.plexHomeUserSwitch = { _, pin, _, _ in
            XCTAssertEqual(pin, "2468")
            await MainActor.run {
                XCTAssertTrue(model.isSubmittingPlexPIN)
                model.cancelPlexPIN()
            }
            return "CANCELLED-CLOUD"
        }
        activateSavedUser(model, profiles: profiles,
            accountID: "a", user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
        )
        model.submitPlexPIN("2468")
        await model.waitForPlexPINRequirementCheck()
        XCTAssertFalse(model.isSubmittingPlexPIN)
        XCTAssertNotNil(model.pendingPlexPINRequest)
        model.plexHomeUserSwitch = { _, pin, _, _ in
            XCTAssertEqual(pin, "1357")
            return "RETRIED-CLOUD"
        }
        model.plexServerTokenResolve = { _, _, _ in "RETRIED-SERVER" }
        model.submitPlexPIN("1357")
        XCTAssertTrue(model.isSubmittingPlexPIN)
        await model.waitForPlexPINRequirementCheck()
        XCTAssertFalse(model.isSubmittingPlexPIN)
        XCTAssertNil(model.pendingPlexPINRequest)
        XCTAssertEqual(model.discoverToken(for: "a"), "RETRIED-CLOUD")
    }

    func testCancelledLockedFallbackCannotReleaseTheOriginalPlexGate() throws {
        var flow: ProfileFlowModel?
        let (model, hub, profiles) = try makeModel(
            accountIDs: ["a"], switchProfile: { flow?.switchProfile(to: $0) }
        )
        var fallback = profiles.activeProfile
        fallback.replaceLock(with: ProfileLock.make(pin: "2468", iterations: 1))
        profiles.update(fallback)
        let selected = profiles.add(name: "Selected", avatarSymbol: "person", colorIndex: 1, activeAccountIDs: ["a"])
        profiles.select(selected.id)
        hub.refreshActiveAccountSelection()
        flow = ProfileFlowModel(
            profilesModel: profiles, accountsProviders: hub, plexHomeUsers: model,
            profileSettings: .init(namespace: profiles.activeNamespace),
            audioController: .init(),
            updateTrackersForActiveProfile: {}, discardWatchReconciler: { _ in }
        )
        activateSavedUser(model, profiles: profiles,
            accountID: "a", user: PlexHomeUser(id: "parent", name: "Parent", requiresPIN: true)
        )
        let request = try XCTUnwrap(model.pendingPlexPINRequest)
        XCTAssertEqual(request.homeUserID, "parent")
        model.cancelPlexPIN()
        XCTAssertEqual(flow?.pendingLockedProfile?.id, fallback.id)
        flow?.cancelProfileLockPrompt()
        XCTAssertEqual(profiles.activeProfileID, selected.id)
        XCTAssertEqual(model.pendingPlexPINRequest, request)
        XCTAssertNil(model.resolvedToken(for: "a"))
        XCTAssertFalse(model.isSubmittingPlexPIN)
    }
}
