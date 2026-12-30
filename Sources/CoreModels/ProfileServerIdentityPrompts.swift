import Foundation

public enum ProfileServerIdentityPolicy {
    public static func importPlexAccountIDs(in accounts: [ResolvedAccount]) -> [String] {
        accounts.filter { $0.account.server.provider == .plex }.map(\.account.id)
    }

    public static func shouldAsk(
        provider: ProviderKind,
        hasExistingBinding: Bool
    ) -> Bool {
        provider == .plex && !hasExistingBinding
    }
}

extension Profile {
    @discardableResult
    public mutating func noteAccountAwaitingIdentity(_ accountID: String) -> Bool {
        var pending = pendingIdentityAccountIDs
        guard !pending.contains(accountID) else { return false }
        pending.append(accountID)
        accountsAwaitingIdentity = pending.sorted()
        return true
    }

    @discardableResult
    public mutating func resolveAccountAwaitingIdentity(_ accountID: String) -> Bool {
        let pending = pendingIdentityAccountIDs
        guard pending.contains(accountID) else { return false }
        let remaining = pending.filter { $0 != accountID }
        // Sync compares bytes, so an empty array cannot replace an omitted key.
        accountsAwaitingIdentity = remaining.isEmpty ? nil : remaining
        return true
    }

    @discardableResult
    public mutating func declineAccountWatchlist(_ accountID: String) -> Bool {
        var changed = resolveAccountAwaitingIdentity(accountID)
        var declined = declinedWatchlistAccountIDs
        if !declined.contains(accountID) {
            declined.append(accountID)
            watchlistDeclinedAccountIDs = declined.sorted()
            changed = true
        }
        return changed
    }

    @discardableResult
    public mutating func clearWatchlistDecline(_ accountID: String) -> Bool {
        let declined = declinedWatchlistAccountIDs
        guard declined.contains(accountID) else { return false }
        let remaining = declined.filter { $0 != accountID }
        watchlistDeclinedAccountIDs = remaining.isEmpty ? nil : remaining
        return true
    }
}

@MainActor
public extension ProfilesModel {
    func actionableIdentityAccountIDs(
        forProfile profileID: String,
        importAccountIDs: [String]
    ) -> [String] {
        guard let profile = profiles.first(where: { $0.id == profileID }) else { return [] }
        let pending = Set(profile.pendingIdentityAccountIDs)
        guard !pending.isEmpty else { return [] }
        return importAccountIDs.filter { pending.contains($0) }.sorted()
    }

    func applySyncedMembership(
        _ accountIDs: [String],
        forProfile profileID: String,
        knownNonPlexAccountIDs: Set<String>
    ) {
        let previous = Set(storedActiveAccountIDs(for: profileID) ?? [])
        setActiveAccountIDs(accountIDs, for: profileID)
        let newlyEnabled = Set(accountIDs).subtracting(previous)
        noteIdentityQuestions(
            for: newlyEnabled,
            forProfile: profileID,
            knownNonPlexAccountIDs: knownNonPlexAccountIDs
        )
    }

    /// A synced account with an unknown provider can later arrive as Plex. Record the question
    /// now, but gate imports only for active Plex accounts present here.
    func noteIdentityQuestions(
        for accountIDs: some Collection<String>,
        forProfile profileID: String,
        knownNonPlexAccountIDs: Set<String>
    ) {
        guard !accountIDs.isEmpty,
              var profile = profiles.first(where: { $0.id == profileID })
        else { return }
        var changed = false
        for accountID in accountIDs where !knownNonPlexAccountIDs.contains(accountID) {
            changed = profile.clearWatchlistDecline(accountID) || changed
            guard ProfileServerIdentityPolicy.shouldAsk(
                provider: .plex,
                hasExistingBinding: profile.homeUserBinding(forPlexAccount: accountID) != nil
            ) else { continue }
            changed = profile.noteAccountAwaitingIdentity(accountID) || changed
        }
        if changed { update(profile) }
    }

    func clearInferredWatchlistDeclines() {
        let key = "plozz.watchlist.declines.repaired.v1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        for profile in profiles {
            var updated = profile
            var changed = false
            for accountID in profile.declinedWatchlistAccountIDs {
                changed = updated.clearWatchlistDecline(accountID) || changed
            }
            if changed { update(updated) }
        }
    }

    func declinedWatchlistAccountIDs(forProfile profileID: String) -> Set<String> {
        Set(
            profiles.first { $0.id == profileID }?
                .declinedWatchlistAccountIDs ?? []
        )
    }

    /// Membership can sync before the profile exists to hold its identity questions. Replaying
    /// identical membership does not count as newly enabling those accounts.
    func noteIdentityQuestionsForArrivedProfile(
        _ profileID: String,
        knownNonPlexAccountIDs: Set<String>
    ) {
        noteIdentityQuestions(
            for: storedActiveAccountIDs(for: profileID) ?? [],
            forProfile: profileID,
            knownNonPlexAccountIDs: knownNonPlexAccountIDs
        )
    }

    @discardableResult
    func withdrawIdentityQuestions(forAccount accountID: String) -> Bool {
        var activeChanged = false
        for profile in profiles {
            var updated = profile
            guard updated.resolveAccountAwaitingIdentity(accountID) else { continue }
            update(updated)
            if profile.id == activeProfileID { activeChanged = true }
        }
        return activeChanged
    }
}
