import Foundation

// MARK: - Sync record map (V3 wire schema)
// Recapturing an applied record must reproduce its exact bytes or the ledger treats the difference
// as a local edit and overwrites peers.

public enum SyncRecordKind: String, Sendable, CaseIterable {
    case descriptor, profile, membership, setting
    case removal
}

public struct SyncRecordKey: Hashable, Sendable {
    public let kind: SyncRecordKind
    public let id: String
    public let subkey: String
    public let deviceFamily: String?

    public init(kind: SyncRecordKind, id: String, subkey: String = "", deviceFamily: String? = nil) {
        self.kind = kind; self.id = id; self.subkey = subkey
        self.deviceFamily = deviceFamily
    }

    public var recordName: String {
        switch kind {
        case .setting:
            // Family first lets older clients retain these as settings for a not-yet-seen profile.
            let scope = deviceFamily.map { "family.\($0):" } ?? ""
            return "setting:\(scope)\(id):\(subkey)"
        default:       return "\(kind.rawValue):\(id)"
        }
    }

    /// Media share account IDs contain colons, including URL ports. Only settings have a
    /// colon-free profile ID followed by a separate key.
    public static func parse(_ recordName: String) -> SyncRecordKey? {
        guard let firstColon = recordName.firstIndex(of: ":") else { return nil }
        let kindRaw = String(recordName[..<firstColon])
        guard let kind = SyncRecordKind(rawValue: kindRaw) else { return nil }
        let remainder = String(recordName[recordName.index(after: firstColon)...])
        guard !remainder.isEmpty else { return nil }
        switch kind {
        case .setting:
            guard let sep = remainder.firstIndex(of: ":") else { return nil }
            let id = String(remainder[..<sep])
            let subkey = remainder[remainder.index(after: sep)...]
            guard !id.isEmpty else { return nil }
            if id.hasPrefix("family.") {
                let family = String(id.dropFirst("family.".count))
                guard !family.isEmpty, let split = subkey.firstIndex(of: ":"),
                      split != subkey.startIndex else { return nil }
                return SyncRecordKey(kind: .setting, id: String(subkey[..<split]),
                                     subkey: String(subkey[subkey.index(after: split)...]), deviceFamily: family)
            }
            return SyncRecordKey(kind: .setting, id: id, subkey: String(subkey))
        default:
            return SyncRecordKey(kind: kind, id: remainder)
        }
    }
}

public struct MediaStateRecordKey: Hashable, Sendable {
    public let profileID: String
    public let aliasID: MediaAliasID

    public init(profileID: String, aliasID: MediaAliasID) {
        self.profileID = profileID
        self.aliasID = aliasID
    }

    public var recordName: String {
        "alias:\(profileID):\(aliasID)"
    }

    public static func parse(_ recordName: String) -> Self? {
        let prefix = "alias:"
        guard recordName.hasPrefix(prefix) else { return nil }
        let remainder = recordName.dropFirst(prefix.count)
        guard let separator = remainder.lastIndex(of: ":") else { return nil }
        let profileID = String(remainder[..<separator])
        let rawAliasID = String(remainder[remainder.index(after: separator)...])
        guard !profileID.isEmpty,
              let aliasID = MediaAliasID(uuidString: rawAliasID) else {
            return nil
        }
        return Self(profileID: profileID, aliasID: aliasID)
    }
}

public struct WatchlistMediaStateRecordKey: Hashable, Sendable {
    public let profileID: String
    public let aliasID: MediaAliasID

    public init(profileID: String, aliasID: MediaAliasID) {
        self.profileID = profileID
        self.aliasID = aliasID
    }

    public var recordName: String {
        "watchlist:\(profileID):\(aliasID)"
    }

    public static func parse(_ recordName: String) -> Self? {
        let prefix = "watchlist:"
        guard recordName.hasPrefix(prefix) else { return nil }
        let remainder = recordName.dropFirst(prefix.count)
        guard let separator = remainder.lastIndex(of: ":") else { return nil }
        let profileID = String(remainder[..<separator])
        let rawAliasID = String(remainder[remainder.index(after: separator)...])
        guard !profileID.isEmpty,
              let aliasID = MediaAliasID(uuidString: rawAliasID) else {
            return nil
        }
        return Self(profileID: profileID, aliasID: aliasID)
    }
}

public struct MediaAliasSyncDTO: Codable, Hashable, Sendable {
    public var id: MediaAliasID
    public var kind: MediaItemKind
    public var createdAt: Date
    public var updatedAt: Date
    public var strongEvidence: [MediaAliasStrongEvidence]
    public var weakEvidence: [MediaAliasWeakEvidence]
    public var presentation: MediaAliasPresentation?
    public var bindingHints: [MediaAliasProviderBindingHint]
    public var redirectTarget: MediaAliasID?
    public var conflicts: [MediaAliasConflict]

    public init(record: MediaAliasRecord) {
        let record = record.canonicalized()
        id = record.id
        kind = record.kind
        createdAt = record.createdAt
        updatedAt = record.updatedAt
        strongEvidence = record.strongEvidence
        weakEvidence = record.weakEvidence
        presentation = record.presentation.map {
            MediaAliasPresentation(title: $0.title, year: $0.year)
        }
        bindingHints = record.bindingHints.compactMap { $0.syncProjection() }
        redirectTarget = record.redirectTarget
        conflicts = record.conflicts
    }

    public func applying(to existing: MediaAliasRecord?) -> MediaAliasRecord? {
        guard existing == nil || existing?.kind == kind else { return nil }

        let combinedStrong = (existing?.strongEvidence ?? []) + strongEvidence
        let strongByNamespace = Dictionary(grouping: combinedStrong, by: \.namespace)
        var mergedStrong: [MediaAliasStrongEvidence] = []
        var mergedConflicts = Set(existing?.conflicts ?? [])
        mergedConflicts.formUnion(conflicts)
        let conflictDate = max(existing?.updatedAt ?? updatedAt, updatedAt)
        for namespace in strongByNamespace.keys.sorted(by: {
            $0.rawValue < $1.rawValue
        }) {
            let values = Array(Set(
                strongByNamespace[namespace, default: []].map(\.value)
            )).sorted()
            guard let accepted = values.first,
                  let evidence = MediaAliasStrongEvidence(
                    kind: kind,
                    namespace: namespace,
                    value: accepted
                  ) else {
                continue
            }
            mergedStrong.append(evidence)
            for rejected in values.dropFirst() {
                mergedConflicts.insert(MediaAliasConflict(
                    kind: .strongEvidence,
                    namespace: namespace,
                    existingValue: accepted,
                    rejectedValue: rejected,
                    recordedAt: conflictDate
                ))
            }
        }

        var hintsByBinding = Dictionary(
            uniqueKeysWithValues: (existing?.bindingHints ?? []).map {
                ($0.binding, $0)
            }
        )
        for hint in bindingHints {
            if let current = hintsByBinding[hint.binding] {
                hintsByBinding[hint.binding] = min(current, hint)
            } else {
                hintsByBinding[hint.binding] = hint
            }
        }
        let mergedHints = hintsByBinding.values.sorted()
        let mergedBindings = Set(mergedHints.map(\.binding))
        let localValidation = existing?.locallyValidatedBindings
            .intersection(mergedBindings) ?? []

        var appliedPresentation = presentation.map {
            MediaAliasPresentation(title: $0.title, year: $0.year)
        }
        if let local = existing?.presentation {
            let localUpdatedAt = existing?.updatedAt ?? .distantPast
            if appliedPresentation == nil
                || localUpdatedAt > updatedAt
                || (localUpdatedAt == updatedAt
                    && Self.presentationPrecedes(local, appliedPresentation!)) {
                appliedPresentation = local
            } else {
                appliedPresentation?.artworkURL = local.artworkURL
                appliedPresentation?.backdropURL = local.backdropURL
            }
        }
        return MediaAliasRecord(
            id: id,
            kind: kind,
            createdAt: min(existing?.createdAt ?? createdAt, createdAt),
            updatedAt: max(existing?.updatedAt ?? updatedAt, updatedAt),
            strongEvidence: mergedStrong,
            weakEvidence: Array(Set(
                (existing?.weakEvidence ?? []) + weakEvidence
            )).sorted(),
            presentation: appliedPresentation,
            bindingHints: mergedHints,
            locallyValidatedBindings: localValidation,
            // Device-local sources can be the only way to find a title without a
            // catalog ID. A cloud merge must preserve them.
            localSources: existing?.localSources ?? [],
            redirectTarget: redirectTarget,
            conflicts: Array(mergedConflicts).sorted()
        )
    }

    private static func presentationPrecedes(
        _ lhs: MediaAliasPresentation,
        _ rhs: MediaAliasPresentation
    ) -> Bool {
        if lhs.title != rhs.title {
            return lhs.title < rhs.title
        }
        return (lhs.year ?? Int.min) <= (rhs.year ?? Int.min)
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, createdAt, updatedAt, strongEvidence, weakEvidence
        case presentation, bindingHints, redirectTarget, conflicts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(MediaAliasID.self, forKey: .id)
        let kind = try container.decode(MediaItemKind.self, forKey: .kind)
        let createdAt = try container.decode(Date.self, forKey: .createdAt)
        let updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        let strong = try container.decodeIfPresent(
            [MediaAliasStrongEvidence].self,
            forKey: .strongEvidence
        ) ?? []
        let weak = try container.decodeIfPresent(
            [MediaAliasWeakEvidence].self,
            forKey: .weakEvidence
        ) ?? []
        let presentation = try container.decodeIfPresent(
            MediaAliasPresentation.self,
            forKey: .presentation
        )
        let hints = try container.decodeIfPresent(
            [MediaAliasProviderBindingHint].self,
            forKey: .bindingHints
        ) ?? []
        let redirect = try container.decodeIfPresent(
            MediaAliasID.self,
            forKey: .redirectTarget
        )
        let conflicts = try container.decodeIfPresent(
            [MediaAliasConflict].self,
            forKey: .conflicts
        ) ?? []
        guard let record = MediaAliasRecord(
            id: id,
            kind: kind,
            createdAt: createdAt,
            updatedAt: updatedAt,
            strongEvidence: strong,
            weakEvidence: weak,
            presentation: presentation,
            bindingHints: hints,
            redirectTarget: redirect,
            conflicts: conflicts
        ) else {
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription: "Invalid media alias sync record."
            )
        }
        self.init(record: record)
    }

    public func encode(to encoder: Encoder) throws {
        guard let record = applying(to: nil) else {
            throw EncodingError.invalidValue(
                self,
                EncodingError.Context(
                    codingPath: encoder.codingPath,
                    debugDescription: "Invalid media alias sync record."
                )
            )
        }
        let value = MediaAliasSyncDTO(record: record)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(value.id, forKey: .id)
        try container.encode(value.kind, forKey: .kind)
        try container.encode(value.createdAt, forKey: .createdAt)
        try container.encode(value.updatedAt, forKey: .updatedAt)
        try container.encode(value.strongEvidence, forKey: .strongEvidence)
        try container.encode(value.weakEvidence, forKey: .weakEvidence)
        try container.encodeIfPresent(value.presentation, forKey: .presentation)
        try container.encode(value.bindingHints, forKey: .bindingHints)
        try container.encodeIfPresent(value.redirectTarget, forKey: .redirectTarget)
        try container.encode(value.conflicts, forKey: .conflicts)
    }
}

// MARK: - Capture fallback (out-of-order / deletion disambiguation)

public enum SyncCaptureFallback {
    public static func merge(
        live: [SyncRecordID: Data],
        fallback: [SyncRecordID: Data],
        localProfileIDs: Set<String>, deviceFamily: String? = nil
    ) -> [SyncRecordID: Data] {
        var out = live
        for (name, data) in fallback where out[name] == nil {
            guard let key = SyncRecordKey.parse(name) else { continue }
            switch key.kind {
            case .setting, .membership:
                let parent = SyncRecordKey(kind: .profile, id: key.id).recordName
                if localProfileIDs.contains(key.id) {
                    if let family = key.deviceFamily, family != deviceFamily { out[name] = data }
                } else if fallback[parent] == nil {
                    out[name] = data
                }
            case .profile, .descriptor, .removal:
                break   // authoritative on this device: absence is a genuine deletion
            }
        }
        return out
    }
}

// MARK: - Canonical JSON

public enum CanonicalJSON {
    public static func encode<T: Encodable>(_ value: T) -> Data? {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try? e.encode(value)
    }
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        try? JSONDecoder().decode(type, from: data)
    }
}

// MARK: - Profile sync DTO (cosmetic identity only)

/// Import provenance can identify a requested import but cannot establish an account binding, which
/// requires local sign-in.
public struct ProfileSyncDTO: Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var avatarSymbol: String
    public var colorIndex: Int
    public var createdAt: Date
    public var avatarImageURL: String?
    public var avatarPhotoSource: ProfilePhotoSource?
    public var avatarPhotoDeclined: Bool?
    public var avatarEmoji: String?
    public var avatarEmojiColorIndex: Int?
    public var lock: ProfileLock?
    public var lockRevision: ProfileLockRevision?
    /// The first profile carries the household's parental PIN verifier, never the PIN itself.
    public var parentalPIN: ParentalPIN?
    public var parentalPINRevision: ProfileLockRevision?
    public var isKidsProfile: Bool?
    public var kidsProfileRevision: ProfileLockRevision?
    public var isAwaitingSetup: Bool?
    public var plexHomeImportIdentity: PlexHomeImportIdentity?

    public init(profile p: Profile, photoSources: ProfilePhotoSourceSyncMap = .identity) {
        self.id = p.id
        self.name = p.name
        self.avatarSymbol = p.avatarSymbol
        self.colorIndex = p.colorIndex
        self.createdAt = p.createdAt
        // Jellyfin avatar URLs can contain a bearer token in the api_key query parameter.
        // Strip it before syncing.
        self.avatarImageURL = SyncURLSanitizer.sanitize(
            string: p.avatarPhotoSource == nil ? p.avatarImageURL
                : p.omitsSyncedPhotoFallback == true ? nil : p.avatarPhotoFallbackURL)
        avatarPhotoSource = photoSources.synced(p.avatarPhotoSource)
        avatarPhotoDeclined = p.omitsSyncedPhotoChoice == true ? nil : p.avatarPhotoDeclined
        self.avatarEmoji = p.avatarEmoji
        self.avatarEmojiColorIndex = p.avatarEmojiColorIndex
        self.lock = p.lock
        self.lockRevision = p.effectiveLockRevision
        self.parentalPIN = p.parentalPIN
        self.parentalPINRevision = p.effectiveParentalPINRevision
        self.isKidsProfile = p.isKidsProfile
        self.kidsProfileRevision = p.effectiveKidsProfileRevision
        self.isAwaitingSetup = p.isAwaitingSetup
        self.plexHomeImportIdentity = p.plexHomeImportIdentity
    }

    public func merged(into existing: Profile, photoSources: ProfilePhotoSourceSyncMap = .identity) -> Profile {
        let avatarPhotoSource = photoSources.local(avatarPhotoSource)
        var p = existing
        p.name = name
        p.avatarSymbol = avatarSymbol
        p.colorIndex = colorIndex
        p.createdAt = createdAt
        let cleanIncoming = SyncURLSanitizer.sanitize(string: avatarImageURL)
        if let avatarPhotoSource, avatarPhotoSource == existing.avatarPhotoSource {
            p.avatarImageURL = existing.avatarImageURL ?? cleanIncoming
        } else if let local = existing.avatarImageURL,
           SyncURLSanitizer.sanitize(string: local) == cleanIncoming {
            p.avatarImageURL = local
        } else {
            p.avatarImageURL = cleanIncoming
        }
        p.avatarEmoji = avatarEmoji
        p.avatarPhotoSource = avatarPhotoSource
        p.avatarPhotoFallbackURL = avatarPhotoSource == nil ? nil : cleanIncoming
        p.avatarPhotoDeclined = avatarPhotoDeclined
        p.omitsSyncedPhotoChoice = nil
        p.omitsSyncedPhotoFallback = nil
        if avatarPhotoDeclined == nil, avatarPhotoSource == nil, cleanIncoming == nil,
           existing.avatarPhotoSource == nil, existing.avatarImageURL == nil,
           avatarSymbol == existing.avatarSymbol, avatarEmoji == existing.avatarEmoji,
           let previous = existing.avatarPhotoDeclined {
            p.avatarPhotoDeclined = previous
            p.omitsSyncedPhotoChoice = true
        }
        if let avatarPhotoSource, avatarPhotoSource == existing.avatarPhotoSource, cleanIncoming == nil,
           let previous = existing.avatarPhotoFallbackURL {
            p.avatarPhotoFallbackURL = previous
            p.omitsSyncedPhotoFallback = true
        }
        p.avatarEmojiColorIndex = avatarEmojiColorIndex
        let localRevision = existing.effectiveLockRevision
        if let incomingRevision = lockRevision {
            if localRevision == nil || incomingRevision > localRevision! {
                p.lock = lock
                p.lockRevision = incomingRevision
            }
        } else if localRevision == nil {
            p.lock = lock
        }
        let localPINRevision = existing.effectiveParentalPINRevision
        if let incomingPINRevision = parentalPINRevision {
            if localPINRevision == nil || incomingPINRevision > localPINRevision! {
                p.parentalPIN = parentalPIN
                p.parentalPINRevision = incomingPINRevision
            }
        } else if localPINRevision == nil {
            p.parentalPIN = parentalPIN
        }
        // A stale peer's unrelated profile edit must not clear a newer Kids restriction.
        let localKidsRevision = existing.effectiveKidsProfileRevision
        if let incomingKidsRevision = kidsProfileRevision {
            if localKidsRevision == nil || incomingKidsRevision > localKidsRevision! {
                p.isKidsProfile = isKidsProfile
                p.kidsProfileRevision = incomingKidsRevision
            }
        } else if localKidsRevision == nil {
            p.isKidsProfile = isKidsProfile
        }
        p.isAwaitingSetup = isAwaitingSetup
        p.plexHomeImportIdentity = plexHomeImportIdentity
        return p
    }

    public func makeProfile(photoSources: ProfilePhotoSourceSyncMap = .identity) -> Profile {
        let avatarPhotoSource = photoSources.local(avatarPhotoSource)
        let avatarImageURL = SyncURLSanitizer.sanitize(string: avatarImageURL)
        var profile = Profile(
            id: id, name: name, avatarSymbol: avatarSymbol, colorIndex: colorIndex,
            createdAt: createdAt,
            avatarImageURL: avatarImageURL,
            avatarPhotoSource: avatarPhotoSource,
            avatarEmoji: avatarEmoji, avatarEmojiColorIndex: avatarEmojiColorIndex,
            lock: lock, lockRevision: lockRevision,
            parentalPIN: parentalPIN, parentalPINRevision: parentalPINRevision,
            kidsProfileRevision: kidsProfileRevision,
            isKidsProfile: isKidsProfile, isAwaitingSetup: isAwaitingSetup,
            plexHomeImportIdentity: plexHomeImportIdentity)
        if avatarPhotoSource != nil { profile.avatarPhotoFallbackURL = avatarImageURL }
        profile.avatarPhotoDeclined = avatarPhotoDeclined
        return profile
    }
}
