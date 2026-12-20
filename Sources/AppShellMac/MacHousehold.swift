#if os(macOS)
import CoreModels
import FeatureAuthCore
import Foundation

extension MacSession {
    /// Freeze the old Mac fallback before another sign-in can expand it. A missing
    /// selection in a protected household was never permission to use that fallback.
    func prepareHouseholdMemberships(using store: AccountStore) throws {
        guard !cloud.enabled, try !requiresExplicitMembership(roster) else { return }
        let model = try ProfilesModel(preparingForLaunch: profiles)
        let removed = RemovedAccountsStore(defaults: cloud.defaults).removedIDs
        try model.prepareSourceMemberships {
            let legacy = try store.legacySourceSelection()
            return (legacy.active.filter { !removed.contains($0) }, legacy.playlists)
        }
    }

    /// This capability must not authorize managing the household, opening files,
    /// adding accounts, or replacing the Plex identity with the owner's login.
    var canEditOwnPlexAppearance: Bool {
        guard !switchingProfile, let profile = activeProfile, viewer?.profileID == profile.id,
              let library, library.active else { return false }
        return accounts.contains { library.source($0.id)?.plexGrant != nil }
    }

    fileprivate func profileEditorModel() throws -> ProfilesModel {
        try Task.checkCancellation()
        guard !choosingServer, !importing, !cloud.status.isRecovering else { throw AppError.accessRestricted }
        if canManageProfiles { return try managementModel() }
        guard canEditOwnPlexAppearance, player == nil, !busy, let store, let profile = activeProfile,
              let ids = try profiles.readActiveAccountIDs(forProfile: profile.id),
              let library else { throw AppError.accessRestricted }
        let current = try profiles.readProfiles()
        try validate(current)
        let removed = RemovedAccountsStore(defaults: cloud.defaults).removedIDs
        let sources = try store.confirmedSyncAccounts().filter { ids.contains($0.id) && !removed.contains($0.id) }
        guard current == roster, sources.count == accounts.count, sources.allSatisfy({ source in
            guard let owner = library.source(source.id), owner.authorized, owner.resolvedAccount.account == source
            else { return false }
            return profile.homeUserBinding(forPlexAccount: source.id)?.homeUserID == owner.plexGrant?.user.id
        }) else { throw AppError.accessRestricted }
        return try ProfilesModel(preparingForLaunch: profiles)
    }

    func saveAccess(_ original: Profile, membership: [String], selected: Set<String>, kids: Bool,
                    libraryChanges: [String: Bool] = [:]) throws {
        let edit = try MacHousehold(session: self).edit(original)
        guard edit.membership == membership else { throw AppError.accessRestricted }
        try edit.save(in: self, name: original.name, selected: selected, kids: kids, libraryChanges: libraryChanges)
    }
}

/// A sheet is scoped to one activation, not just a profile ID. Returning to
/// the same viewer after a switch must not revive a prior editor's PIN proof.
@MainActor
final class MacHousehold {
    let viewer: MacViewer
    let profiles: [Profile]
    let accounts: [Account]
    let managesHousehold: Bool
    let hasParentalPIN: Bool
    private let roster: [Profile]
    private let memberships: [String: [String]]

    init(session: MacSession) throws {
        let model = try session.profileEditorModel()
        guard let viewer = session.viewer, model.activeProfileID == viewer.profileID,
              model.profiles == session.roster else { throw AppError.accessRestricted }
        self.viewer = viewer
        roster = model.profiles
        memberships = try model.confirmedAccountMemberships()
        accounts = session.accounts
        managesHousehold = session.canManageProfiles
        hasParentalPIN = model.parentalPIN != nil
        profiles = managesHousehold ? model.profilesByRecency.filter { MacSession.supports($0) } : [model.activeProfile]
    }

    func validate(in session: MacSession) throws {
        _ = try confirmedModel(in: session)
    }

    func renameSource(_ account: Account, to name: String, in session: MacSession) throws {
        guard managesHousehold, accounts.contains(account),
              session.library?.source(account.id)?.account == account else { throw AppError.accessRestricted }
        let model = try confirmedModel(in: session)
        try model.setSourceName(name, accountID: account.id, for: viewer.profileID)
        try session.finishProfileEdit(model, reactivate: false)
    }

    private func confirmedModel(in session: MacSession) throws -> ProfilesModel {
        guard session.viewer === viewer, session.accounts == accounts, session.canManageProfiles == managesHousehold
        else { throw AppError.accessRestricted }
        let model = try session.profileEditorModel()
        guard model.activeProfileID == viewer.profileID, model.profiles == roster,
              try model.confirmedAccountMemberships() == memberships else { throw AppError.accessRestricted }
        return model
    }

    func edit(_ profile: Profile) throws -> Edit {
        guard profiles.contains(profile) else { throw AppError.accessRestricted }
        return Edit(household: self, profile: profile)
    }

    @MainActor
    struct Edit {
        private let household: MacHousehold
        let profile: Profile
        private(set) var needsPIN: Bool
        var membership: [String]? { household.memberships[profile.id] }
        var canManage: Bool { household.managesHousehold && !needsPIN }
        var canEditAccess: Bool { canManage && membership != nil && profile.pendingIdentityAccountIDs.isEmpty }
        var canDelete: Bool {
            canManage && profile.id != ProfileStore.defaultProfileID && hasOtherManager
        }
        var hasOtherManager: Bool {
            household.profiles.contains { other in
                other.id != profile.id && !other.isKids && other.plexHomeUserID == nil &&
                    other.plexHomeUserBindings?.isEmpty != false && other.plexHomeImportIdentity == nil &&
                    other.pendingIdentityAccountIDs.isEmpty && household.memberships[other.id] != nil
            }
        }

        fileprivate init(household: MacHousehold, profile: Profile) {
            self.household = household
            self.profile = profile
            needsPIN = profile.isLocked && profile.id != household.viewer.profileID
        }

        func unlocked(in session: MacSession, pin: String) async throws -> Self {
            try household.validate(in: session)
            guard needsPIN, let lock = profile.lock else { throw AppError.accessRestricted }
            let matches = await lock.matchesOffMainActor(pin: pin)
            try Task.checkCancellation()
            guard matches else { throw AppError.accessRestricted }
            try household.validate(in: session)
            var authorized = self
            authorized.needsPIN = false
            return authorized
        }

        /// A mapped source represents a different server user. Do not lend the
        /// owner’s library list or let removing the source strip a Plex PIN.
        func isMapped(_ account: Account) -> Bool {
            profile.homeUserBinding(forPlexAccount: account.id) != nil ||
                (account.server.provider == .plex && profile.plexHomeImportIdentity?.ownerUserID == account.userID)
        }

        func canEditLibraries(of account: Account) -> Bool {
            !isMapped(account) && (account.server.provider != .plex || membership?.contains(account.id) == true)
        }

        func save(in session: MacSession, name: String, avatar: MacAvatarChoice? = nil,
                  selected: Set<String>, kids: Bool, libraryChanges: [String: Bool] = [:]) throws {
            let model = try household.confirmedModel(in: session)
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let previous = membership ?? []
            let changed = selected.symmetricDifference(previous)
            let editable = household.accounts.filter { !isMapped($0) }
            let accessChanged = !changed.isEmpty || kids != profile.isKids || !libraryChanges.isEmpty
            guard !needsPIN, !trimmed.isEmpty, !accessChanged || canEditAccess,
                  changed.isSubset(of: Set(editable.map(\.id))),
                  !kids || profile.isKids || hasOtherManager else { throw AppError.accessRestricted }
            let available = Set(editable.filter { selected.contains($0.id) && canEditLibraries(of: $0) }.flatMap {
                session.library?.source($0.id)?.accountLibraries.map(\.key) ?? []
            })
            guard Set(libraryChanges.keys).isSubset(of: available) else { throw AppError.accessRestricted }
            // Server photos are available only through the active viewer's
            // dedicated editor, which verifies the source and cached photo.
            if case .photo = avatar { throw AppError.accessRestricted }
            var updated = profile
            updated.name = trimmed
            avatar?.apply(to: &updated)
            if kids != profile.isKids { updated.replaceKidsProfile(with: kids) }
            let added = editable.filter { changed.contains($0.id) && selected.contains($0.id) }
            for account in added where ProfileServerIdentityPolicy.shouldAsk(
                provider: account.server.provider, hasExistingBinding: false
            ) {
                updated.noteAccountAwaitingIdentity(account.id)
            }
            // The identity gate must be durable before enabling a new Plex
            // account. An interrupted write must never expose the owner.
            do {
                if updated != profile {
                    model.update(updated)
                    try model.confirmPersistedProfile(updated)
                }
                if !changed.isEmpty {
                    let ids = previous.filter(selected.contains) + added.map(\.id)
                    model.setActiveAccountIDs(ids, for: profile.id)
                    guard try model.confirmedSourceMembership(for: profile.id) == ids else { throw AppError.invalidResponse }
                }
            } catch {
                if profile.id == session.profileID && accessChanged { session.suspendCloudViewer() }
                throw error
            }
            if !libraryChanges.isEmpty {
                let home = session.libraryAccess(for: updated)
                for (key, enabled) in libraryChanges { home.setEnabled(enabled, for: key) }
            }
            try session.finishProfileEdit(model, reactivate: profile.id == session.profileID && accessChanged)
        }

        func delete(in session: MacSession) throws {
            let model = try household.confirmedModel(in: session)
            guard canDelete else { throw AppError.accessRestricted }
            model.remove(profile.id)
            do {
                guard !model.profiles.contains(where: { $0.id == profile.id }),
                      try session.profiles.readProfiles() == model.profiles,
                      session.profiles.activeProfileID(in: model.profiles) == model.activeProfileID else {
                    throw AppError.invalidResponse
                }
            } catch {
                if profile.id == session.profileID { session.suspendCloudViewer() }
                throw error
            }
            session.profiles.clearActiveAccountIDs(forProfile: profile.id)
            try session.finishProfileEdit(model, reactivate: session.profileID == profile.id, removedID: profile.id)
        }
    }
}
#endif
