import CoreModels
import Foundation

/// Shared V3 wire projection. The host owns provider teardown and viewer authorization.
@MainActor
public struct HouseholdSyncRecords {
    private let profiles: ProfilesModel
    private let defaults: UserDefaults

    public init(profiles: ProfilesModel, defaults: UserDefaults = .standard) {
        self.profiles = profiles
        self.defaults = defaults
    }

    public func capture(accounts: [Account], deviceName: String, kind: String,
                        fallback: [SyncRecordID: Data]) -> [SyncRecordID: Data] {
        var descriptors: [String: SyncedAccountDescriptor] = [:]
        for pending in PendingSyncedServersStore(defaults: defaults).all {
            descriptors[pending.id] = pending.sanitizingURLs()
        }
        for account in accounts {
            descriptors[account.id] = SyncedAccountDescriptor(account: account).stampingOrigin(name: deviceName, kind: kind)
        }
        var out: [SyncRecordID: Data] = [:]
        let localProfileIDs = Set(profiles.profilesForSync.map(\.id))
        // Household-removed (tombstoned) accounts are excluded from descriptors and get
        // a `.removal` record instead, so peers sign them out and stop re-publishing.
        let removedStore = RemovedAccountsStore(defaults: defaults)
        let removedIDs = removedStore.removedIDs
        for d in descriptors.values where !removedIDs.contains(d.id) {
            let name = SyncRecordKey(kind: .descriptor, id: d.id).recordName
            if let bytes = Self.stableDescriptorBytes(d, fallback: fallback[name]) {
                out[name] = bytes
            }
        }
        for (id, epoch) in removedStore.all {
            if let data = CanonicalJSON.encode(AccountRemovalDTO(accountID: id, removedAtEpoch: epoch)) {
                out[SyncRecordKey(kind: .removal, id: id).recordName] = data
            }
        }
        let photoSources = ProfilePhotoSourceSyncMap(accounts: accounts)
        for p in profiles.profilesForSync {
            if let data = CanonicalJSON.encode(ProfileSyncDTO(profile: p, photoSources: photoSources)) {
                out[SyncRecordKey(kind: .profile, id: p.id).recordName] = data
            }
            let membershipKey = SyncRecordKey(kind: .membership, id: p.id).recordName
            out[membershipKey] = profiles.captureAccountMembership(for: p.id, fallback: fallback[membershipKey])
            let ns = p.settingsNamespace(isDefault: profiles.isDefault(p))
            for (baseKey, blob) in ProfileSettingsTransfer.capture(namespace: ns, defaults: defaults) {
                out[SyncRecordKey(kind: .setting, id: p.id, subkey: baseKey).recordName] = blob
            }
        }
        // C5: shared back-fill logic (out-of-order safe, no deleted-profile orphans).
        return SyncCaptureFallback.merge(live: out, fallback: fallback, localProfileIDs: localProfileIDs)
    }

    private static func stableDescriptorBytes(_ d: SyncedAccountDescriptor, fallback: Data?) -> Data? {
        if let fallback,
           let prev = CanonicalJSON.decode(SyncedAccountDescriptor.self, from: fallback) {
            // S7: sanitize the fallback before reuse so a legacy tokenized
            // candidateBaseURLs heals instead of being re-published.
            let cleanPrev = prev.sanitizingURLs()
            if cleanPrev.semanticallyEqualForSync(to: d) {
                // Preserve the original publisher's origin, but back-fill it once if the
                // stored record predates origin stamping and this device knows it.
                var merged = cleanPrev
                if merged.originDeviceName == nil, d.originDeviceName != nil {
                    merged.originDeviceName = d.originDeviceName
                    merged.originDeviceKind = d.originDeviceKind
                }
                return CanonicalJSON.encode(merged)
            }
            // Meaningful fields changed (e.g. a rename) → publish the new descriptor,
            // but keep the ORIGINAL publisher's origin rather than the editing device.
            var out = d
            if cleanPrev.originDeviceName != nil {
                out.originDeviceName = cleanPrev.originDeviceName
                out.originDeviceKind = cleanPrev.originDeviceKind
            }
            return CanonicalJSON.encode(out)
        }
        return CanonicalJSON.encode(d)
    }

    public struct Applied {
        public let descriptorsTouched: Bool
        public let settings: Set<String>
        public let memberships: Set<String>
        public let receivedProfiles: Set<String>
    }

    public func apply(_ changes: SyncLocalChanges, currentAccounts: () -> [Account],
                      removeAccount: (String) -> Void, applyShares: ([SyncedAccountDescriptor]) -> Void,
                      removeProfile: (String) -> Void) -> Applied {
        var profileUpserts: [String: ProfileSyncDTO] = [:]
        var profileDeletes: Set<String> = []
        var membershipSet: [String: [String]] = [:]
        var membershipClear: Set<String> = []
        var settingWrites: [(pid: String, key: String, blob: Data)] = []
        var settingRemoves: [(pid: String, key: String)] = []
        var descriptorsTouched = false
        var receivedDescriptors: [SyncedAccountDescriptor] = []
        var pendingStore = PendingSyncedServersStore(defaults: defaults)
        var removalUpserts: [String: Int] = [:]
        var removalClears: Set<String> = []

        for (name, value) in changes {
            guard let key = SyncRecordKey.parse(name) else { continue }
            switch key.kind {
            case .profile:
                if let value, let dto = CanonicalJSON.decode(ProfileSyncDTO.self, from: value) { profileUpserts[key.id] = dto }
                else if value == nil { profileDeletes.insert(key.id) }
            case .membership:
                if let value, let ids = CanonicalJSON.decode([String].self, from: value) { membershipSet[key.id] = ids }
                else if value == nil { membershipClear.insert(key.id) }
            case .setting:
                if let value { settingWrites.append((key.id, key.subkey, value)) }
                else { settingRemoves.append((key.id, key.subkey)) }
            case .descriptor:
                descriptorsTouched = true
                if let value, let d = CanonicalJSON.decode(SyncedAccountDescriptor.self, from: value) {
                    pendingStore.upsertSynced(d.sanitizingURLs())
                    receivedDescriptors.append(d.sanitizingURLs())
                }
                else if value == nil { pendingStore.removeSynced(key.id) }
            case .removal:
                if let value, let dto = CanonicalJSON.decode(AccountRemovalDTO.self, from: value) { removalUpserts[key.id] = dto.removedAtEpoch }
                else if value == nil { removalClears.insert(key.id) }
            }
        }

        // Household removals: record the tombstone, sign the account out here if this
        // device holds it, and drop it from the pending list. A cleared removal (the
        // server was re-added on a peer) lets its descriptor flow again.
        if !removalUpserts.isEmpty || !removalClears.isEmpty {
            descriptorsTouched = true   // re-add clears must refresh pending/auto-connect too
            var removed = RemovedAccountsStore(defaults: defaults)
            for (id, epoch) in removalUpserts {
                removed.markRemoved(id, at: epoch)
                pendingStore.removeSynced(id)
                removeAccount(id)
            }
            for id in removalClears { removed.clear(id) }
        }

        applyShares(receivedDescriptors)
        let accounts = currentAccounts()

        // Accounts this device KNOWS aren't Plex. Synced ids for servers not
        // signed in here have an unknown provider, and are deliberately treated
        // as possibly-Plex — see `noteIdentityQuestions`.
        let knownNonPlexAccountIDs = Set(
            accounts
                .filter { $0.server.provider != .plex }
                .map(\.id)
        )
        // Which profiles this device had BEFORE applying the upserts, so the
        // backfill below can tell a genuine first arrival from a cosmetic update
        // to one we already knew. Backfilling on every upsert would re-record
        // questions the user has already answered — or declined — and a remote
        // rename would silently re-gate their imports.
        let knownProfileIDs = Set(profiles.profiles.map(\.id))
        if !profileUpserts.isEmpty || !profileDeletes.isEmpty {
            for profileID in profileDeletes {
                removeProfile(profileID)
            }
            profiles.applySyncedProfileDTOs(
                profileUpserts, deletions: profileDeletes,
                photoSources: ProfilePhotoSourceSyncMap(accounts: accounts))
            // A profile can arrive in a LATER batch than its membership, so that
            // membership was applied with no profile to record the identity
            // question against — and being already persisted, an identical later
            // sync shows nothing newly enabled and never asks. Backfill on
            // arrival; a profile new to this device is exactly one nobody here
            // has been asked about.
            for dto in profileUpserts where !knownProfileIDs.contains(dto.key) {
                profiles.noteIdentityQuestionsForArrivedProfile(
                    dto.key,
                    knownNonPlexAccountIDs: knownNonPlexAccountIDs
                )
            }
        }
        for w in settingWrites {
            guard let ns = namespace(forProfileID: w.pid) else { continue }
            ProfileSettingsTransfer.applyOne(baseKey: w.key, blob: w.blob, namespace: ns, defaults: defaults)
        }
        for r in settingRemoves {
            guard let ns = namespace(forProfileID: r.pid) else { continue }
            ProfileSettingsTransfer.removeOne(baseKey: r.key, namespace: ns, defaults: defaults)
        }
        // Membership: store the EXACT synced id set (no filter) so capture==apply;
        // consumers intersect with signed-in accounts at the point of use.
        if !membershipSet.isEmpty || !membershipClear.isEmpty {
            // Applied through the shared path so a server the SYNC switches on
            // asks who you are there, exactly as the local toggle does — see
            // `applySyncedMembership`. Without it a profile set up correctly on
            // one device inherits the account owner's watchlist on another.
            for (pid, ids) in membershipSet {
                profiles.applySyncedMembership(
                    ids,
                    forProfile: pid,
                    knownNonPlexAccountIDs: knownNonPlexAccountIDs
                )
            }
            for pid in membershipClear { profiles.clearActiveAccountIDs(for: pid) }
        }
        return Applied(descriptorsTouched: descriptorsTouched,
                       settings: Set(settingWrites.map(\.pid) + settingRemoves.map(\.pid)),
                       memberships: Set(membershipSet.keys).union(membershipClear),
                       receivedProfiles: Set(profileUpserts.keys))
    }

    private func namespace(forProfileID pid: String) -> String?? {
        if let p = profiles.profiles.first(where: { $0.id == pid }) {
            return .some(p.settingsNamespace(isDefault: profiles.isDefault(p)))
        }
        // Apply even for a not-yet-local profile (cross-batch ordering, S5); the default
        // profile is always seeded locally, so an absent profile is non-default.
        return .some(pid)
    }
}
