import Foundation

public struct Profile: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var avatarSymbol: String
    public var colorIndex: Int
    public var createdAt: Date
    package internal(set) var pendingSyncedDeletion: Bool? = nil
    /// Missing membership on a profile received during a blocked migration does not grant
    /// access to local household sources.
    package internal(set) var excludesLegacySourceInheritance: Bool? = nil
    public var linkedAccountID: String?
    public var sourceNames: [String: String]?

    public func sourceDisplayName(for account: Account, enrolledName: String? = nil) -> String {
        sourceNames?[account.id] ?? enrolledName ?? account.server.name
    }
    public var plexHomeUserID: String?
    public var plexHomeUserName: String?
    public var plexHomeUserAccountID: String?
    public var plexHomeUserRequiresPIN: Bool?
    public var plexHomeUserAvatarURL: String?

    public var plexHomeUserBindings: [String: PlexHomeUserBinding]?
    /// A matching Plex Home import identity permits profile reuse after explicit import, not
    /// sign-in.
    public var plexHomeImportIdentity: PlexHomeImportIdentity?

    public var avatarImageURL: String?
    public var avatarPhotoSource: ProfilePhotoSource?
    public var avatarPhotoFallbackURL: String?
    public var avatarPhotoDeclined: Bool?
    var omitsSyncedPhotoChoice: Bool?
    var omitsSyncedPhotoFallback: Bool?

    public var avatarEmoji: String?

    public var avatarEmojiColorIndex: Int?

    public var seerrUserID: Int?
    /// A saved Seerr user without a server binding needs confirmation before making requests.
    public var seerrServerIdentity: SeerServerIdentity?
    public var seerrUserName: String?
    public var seerrUserAvatarURL: String?

    public var lock: ProfileLock?
    public var lockRevision: ProfileLockRevision?

    /// Keep the household PIN on the first profile. Older peers omit unknown record kinds from
    /// authoritative sync snapshots, which would delete a standalone PIN record.
    public var parentalPIN: ParentalPIN?
    public var parentalPINRevision: ProfileLockRevision?

    /// Preserve nil rather than writing false so profiles from peers that omit the Kids flag
    /// round-trip byte for byte.
    public var isKidsProfile: Bool?
    public var kidsProfileRevision: ProfileLockRevision?

    public var isAwaitingSetup: Bool?

    /// Persist unanswered identity prompts across launches. Without a Plex Home binding, a
    /// watchlist import reads the account owner's list.
    public var accountsAwaitingIdentity: [String]?

    public var watchlistDeclinedAccountIDs: [String]?

    public var pendingIdentityAccountIDs: [String] {
        accountsAwaitingIdentity ?? []
    }

    public var declinedWatchlistAccountIDs: [String] {
        watchlistDeclinedAccountIDs ?? []
    }

    public var needsSetup: Bool {
        get { isAwaitingSetup == true }
        set { isAwaitingSetup = newValue ? true : nil }
    }

    public var playsAsPINProtectedPlexUser: Bool {
        if plexHomeUserRequiresPIN == true { return true }
        return plexHomeUserBindings?.values.contains { $0.requiresPIN == true } ?? false
    }

    public var showsPINLock: Bool {
        var accountIDs = Set(plexHomeUserBindings?.keys.map { $0 } ?? [])
        if let plexHomeUserAccountID { accountIDs.insert(plexHomeUserAccountID) }
        return showsPINLock(activePlexAccountIDs: accountIDs)
    }

    public func showsPINLock(activePlexAccountIDs: Set<String>) -> Bool {
        isLocked || activePlexAccountIDs.contains {
            homeUserBinding(forPlexAccount: $0)?.requiresPIN == true
        }
    }

    public var effectiveLockRevision: ProfileLockRevision? {
        lockRevision ?? lock.map { ProfileLockRevision.legacy(for: $0) }
    }

    public var effectiveKidsProfileRevision: ProfileLockRevision? {
        kidsProfileRevision ?? isKidsProfile.map { ProfileLockRevision(counter: 0, nonce: $0 ? "kids" : "not-kids") }
    }

    public mutating func replaceKidsProfile(with isKids: Bool?) {
        kidsProfileRevision = .next(after: effectiveKidsProfileRevision)
        isKidsProfile = isKids
    }

    public mutating func replaceLock(with newLock: ProfileLock?) {
        lockRevision = .next(after: effectiveLockRevision)
        lock = newLock
    }

    public var effectiveParentalPINRevision: ProfileLockRevision? {
        parentalPINRevision ?? parentalPIN.map {
            ProfileLockRevision(counter: 0, nonce: $0.verifier)
        }
    }

    public mutating func replaceParentalPIN(with newPIN: ParentalPIN?) {
        parentalPINRevision = .next(after: effectiveParentalPINRevision)
        parentalPIN = newPIN
    }

    public func awaitsIdentity(amongAccounts accountIDs: some Collection<String>) -> Bool {
        let pending = pendingIdentityAccountIDs
        guard !pending.isEmpty else { return false }
        return accountIDs.contains { pending.contains($0) }
    }

    public var isKids: Bool {
        get { isKidsProfile == true }
        set { replaceKidsProfile(with: newValue ? true : nil) }
    }

    public init(
        id: String = UUID().uuidString,
        name: String,
        avatarSymbol: String = Profile.defaultAvatarSymbols[0],
        colorIndex: Int = 0,
        createdAt: Date = Date(),
        linkedAccountID: String? = nil,
        plexHomeUserID: String? = nil,
        plexHomeUserName: String? = nil,
        plexHomeUserAccountID: String? = nil,
        plexHomeUserRequiresPIN: Bool? = nil,
        plexHomeUserAvatarURL: String? = nil,
        plexHomeUserBindings: [String: PlexHomeUserBinding]? = nil,
        avatarImageURL: String? = nil,
        avatarPhotoSource: ProfilePhotoSource? = nil,
        avatarEmoji: String? = nil,
        avatarEmojiColorIndex: Int? = nil,
        seerrUserID: Int? = nil,
        seerrUserName: String? = nil,
        seerrUserAvatarURL: String? = nil,
        seerrServerIdentity: SeerServerIdentity? = nil,
        lock: ProfileLock? = nil,
        lockRevision: ProfileLockRevision? = nil,
        parentalPIN: ParentalPIN? = nil,
        parentalPINRevision: ProfileLockRevision? = nil,
        kidsProfileRevision: ProfileLockRevision? = nil,
        isKidsProfile: Bool? = nil,
        isAwaitingSetup: Bool? = nil,
        plexHomeImportIdentity: PlexHomeImportIdentity? = nil
    ) {
        self.id = id
        self.name = name
        self.avatarSymbol = avatarSymbol
        self.colorIndex = colorIndex
        self.createdAt = createdAt
        self.linkedAccountID = linkedAccountID
        self.plexHomeUserID = plexHomeUserID
        self.plexHomeUserName = plexHomeUserName
        self.plexHomeUserAccountID = plexHomeUserAccountID
        self.plexHomeUserRequiresPIN = plexHomeUserRequiresPIN
        self.plexHomeUserAvatarURL = plexHomeUserAvatarURL
        self.plexHomeUserBindings = plexHomeUserBindings
        self.avatarImageURL = avatarImageURL
        self.avatarPhotoSource = avatarPhotoSource
        self.avatarPhotoFallbackURL = Self.photoFallback(avatarImageURL, source: avatarPhotoSource, publicURL: nil)
        self.avatarEmoji = avatarEmoji
        self.avatarEmojiColorIndex = avatarEmojiColorIndex
        self.seerrUserID = seerrUserID
        self.seerrUserName = seerrUserName
        self.seerrUserAvatarURL = seerrUserAvatarURL
        self.seerrServerIdentity = seerrUserID == nil ? nil : seerrServerIdentity
        self.lock = lock
        self.lockRevision = lockRevision
        self.parentalPIN = parentalPIN
        self.parentalPINRevision = parentalPINRevision
        self.kidsProfileRevision = kidsProfileRevision
        self.isKidsProfile = isKidsProfile
        self.isAwaitingSetup = isAwaitingSetup
        self.plexHomeImportIdentity = plexHomeImportIdentity
    }

    public var isLocked: Bool { lock != nil }

    public func settingsNamespace(isDefault: Bool) -> String? {
        isDefault ? nil : id
    }
}

public struct PlexHomeImportIdentity: Codable, Hashable, Sendable {
    public let ownerUserID: String
    public let homeUserID: String

    public init(ownerUserID: String, homeUserID: String) {
        self.ownerUserID = ownerUserID
        self.homeUserID = homeUserID
    }
}

public struct AvatarSymbolCategory: Hashable, Sendable, Identifiable {
    public let id: String
    public let title: LocalizedStringResource
    public let symbols: [String]

    public init(id: String, title: LocalizedStringResource, symbols: [String]) {
        self.id = id
        self.title = title
        self.symbols = symbols
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

public struct AvatarEmoji: Hashable, Sendable, Identifiable {
    public var id: String { value }
    public let value: String
    public let minMajor: Int
    public let minMinor: Int

    public init(_ value: String, minMajor: Int = 0, minMinor: Int = 0) {
        self.value = value
        self.minMajor = minMajor
        self.minMinor = minMinor
    }

    public func isAvailable(osMajor: Int, osMinor: Int) -> Bool {
        if minMajor == 0 { return true }
        return (osMajor, osMinor) >= (minMajor, minMinor)
    }
}

public struct AvatarEmojiCategory: Hashable, Sendable, Identifiable {
    public let id: String
    public let title: LocalizedStringResource
    public let emojis: [AvatarEmoji]

    public init(id: String, title: LocalizedStringResource, emojis: [AvatarEmoji]) {
        self.id = id
        self.title = title
        self.emojis = emojis
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }


    public func availableEmojis(osMajor: Int, osMinor: Int) -> [AvatarEmoji] {
        emojis.filter { $0.isAvailable(osMajor: osMajor, osMinor: osMinor) }
    }
}

extension Profile {
    /// The first symbol doubles as the default avatar, so keep person.crop.circle.fill first.
    public static let avatarSymbolCategories: [AvatarSymbolCategory] = [
        AvatarSymbolCategory(id: "people", title: "People", symbols: [
            "person.crop.circle.fill",
            "person.fill",
            "person.2.fill",
            "figure.walk",
            "figure.and.child.holdinghands",
            "graduationcap.fill",
            "eyeglasses",
            "mustache.fill"
        ]),
        AvatarSymbolCategory(id: "faces-fun", title: "Faces & Fun", symbols: [
            "face.smiling.inverse",
            "sunglasses.fill",
            "heart.fill",
            "crown.fill",
            "sparkles",
            "party.popper.fill",
            "flame.fill",
            "wand.and.stars"
        ]),
        AvatarSymbolCategory(id: "sports-fitness", title: "Sports & Fitness", symbols: [
            "figure.run",
            "figure.basketball",
            "figure.american.football",
            "figure.boxing",
            "figure.golf",
            "dumbbell.fill",
            "soccerball",
            "trophy.fill"
        ]),
        AvatarSymbolCategory(id: "gaming-tech", title: "Gaming & Tech", symbols: [
            "gamecontroller.fill",
            "dpad.fill",
            "die.face.6",
            "puzzlepiece.fill",
            "keyboard.fill",
            "cpu",
            "desktopcomputer",
            "visionpro"
        ]),
        AvatarSymbolCategory(id: "music-audio", title: "Music & Audio", symbols: [
            "music.note",
            "music.mic",
            "guitars.fill",
            "headphones",
            "waveform",
            "radio.fill",
            "speaker.wave.3.fill",
            "tuningfork"
        ]),
        AvatarSymbolCategory(id: "movies-tv", title: "Movies & TV", symbols: [
            "film.fill",
            "tv.fill",
            "ticket.fill",
            "theatermasks.fill",
            "play.rectangle.fill",
            "rectangle.stack.fill",
            "star.fill",
            "camera.fill"
        ]),
        AvatarSymbolCategory(id: "food-drink", title: "Food & Drink", symbols: [
            "fork.knife",
            "birthday.cake.fill",
            "wineglass.fill",
            "mug.fill",
            "cup.and.saucer.fill",
            "carrot.fill",
            "takeoutbag.and.cup.and.straw.fill",
            "popcorn.fill"
        ]),
        AvatarSymbolCategory(id: "animals", title: "Animals", symbols: [
            "pawprint.fill",
            "dog.fill",
            "cat.fill",
            "bird.fill",
            "fish.fill",
            "hare.fill",
            "tortoise.fill",
            "lizard.fill"
        ]),
        AvatarSymbolCategory(id: "nature-weather", title: "Nature & Weather", symbols: [
            "leaf.fill",
            "tree.fill",
            "mountain.2.fill",
            "tent.fill",
            "cloud.sun.fill",
            "cloud.bolt.fill",
            "snowflake",
            "rainbow"
        ]),
        AvatarSymbolCategory(id: "space-science", title: "Space & Science", symbols: [
            "moon.stars.fill",
            "sun.max.fill",
            "atom",
            "brain.head.profile",
            "bolt.fill",
            "laser.burst",
            "antenna.radiowaves.left.and.right",
            "globe.americas.fill"
        ]),
        AvatarSymbolCategory(id: "travel-hobbies", title: "Travel & Hobbies", symbols: [
            "airplane",
            "car.fill",
            "bicycle",
            "tram.fill",
            "map.fill",
            "binoculars.fill",
            "paintpalette.fill",
            "book.fill"
        ])
    ]

    public static let defaultAvatarSymbols: [String] =
        avatarSymbolCategories.flatMap(\.symbols)

    public static let avatarEmojiCategories: [AvatarEmojiCategory] = [
        AvatarEmojiCategory(id: "faces", title: "Faces", emojis: [
            AvatarEmoji("😎"), AvatarEmoji("🤠"), AvatarEmoji("😈"), AvatarEmoji("🤓"),
            AvatarEmoji("🥴"), AvatarEmoji("🫠"), AvatarEmoji("🙃"), AvatarEmoji("🤨"),
            AvatarEmoji("😀"), AvatarEmoji("🥳"), AvatarEmoji("🤩"), AvatarEmoji("🧐"),
            AvatarEmoji("🥸"), AvatarEmoji("😴"), AvatarEmoji("🤯"), AvatarEmoji("🥶")
        ]),
        AvatarEmojiCategory(id: "reactions", title: "Reactions", emojis: [
            AvatarEmoji("💀"), AvatarEmoji("🗿"), AvatarEmoji("🤡"), AvatarEmoji("👀"),
            AvatarEmoji("🧢"), AvatarEmoji("😭"), AvatarEmoji("🫡"), AvatarEmoji("💯"),
            AvatarEmoji("✨"), AvatarEmoji("🤌"), AvatarEmoji("👏"), AvatarEmoji("🙌"),
            AvatarEmoji("🫶"), AvatarEmoji("🫣"), AvatarEmoji("🤪"), AvatarEmoji("😤")
        ]),
        AvatarEmojiCategory(id: "cute-animals", title: "Cute Animals", emojis: [
            AvatarEmoji("🐱"), AvatarEmoji("🐶"), AvatarEmoji("🐼"), AvatarEmoji("🦊"),
            AvatarEmoji("🐰"), AvatarEmoji("🐧"), AvatarEmoji("🦔"), AvatarEmoji("🪿"),
            AvatarEmoji("🐨"), AvatarEmoji("🐯"), AvatarEmoji("🐸"), AvatarEmoji("🐵"),
            AvatarEmoji("🐹"), AvatarEmoji("🦦"), AvatarEmoji("🦥"), AvatarEmoji("🐙")
        ]),
        AvatarEmojiCategory(id: "beasts", title: "Beasts", emojis: [
            AvatarEmoji("🦁"), AvatarEmoji("🐺"), AvatarEmoji("🦅"), AvatarEmoji("🦈"),
            AvatarEmoji("🦖"), AvatarEmoji("🐉"), AvatarEmoji("🐦‍🔥"), AvatarEmoji("🫎"),
            AvatarEmoji("🐻"), AvatarEmoji("🐗"), AvatarEmoji("🦬"), AvatarEmoji("🐊"),
            AvatarEmoji("🦂"), AvatarEmoji("🦍"), AvatarEmoji("🐲"), AvatarEmoji("🦇")
        ]),
        AvatarEmojiCategory(id: "fantasy-sci-fi", title: "Fantasy & Sci-Fi", emojis: [
            AvatarEmoji("👽"), AvatarEmoji("🤖"), AvatarEmoji("👾"), AvatarEmoji("🧙"),
            AvatarEmoji("🧛"), AvatarEmoji("🧟"), AvatarEmoji("🦄"), AvatarEmoji("👻"),
            AvatarEmoji("🧚"), AvatarEmoji("🧜"), AvatarEmoji("🧞"), AvatarEmoji("🧝"),
            AvatarEmoji("🥷"), AvatarEmoji("🦸"), AvatarEmoji("🦹"), AvatarEmoji("🧌")
        ]),
        AvatarEmojiCategory(id: "food-drink", title: "Food & Drink", emojis: [
            AvatarEmoji("🍕"), AvatarEmoji("🍔"), AvatarEmoji("🍣"), AvatarEmoji("🌮"),
            AvatarEmoji("🍦"), AvatarEmoji("🍩"), AvatarEmoji("🧋"), AvatarEmoji("🍿"),
            AvatarEmoji("🍓"), AvatarEmoji("🍉"), AvatarEmoji("🍪"), AvatarEmoji("🧁"),
            AvatarEmoji("🥐"), AvatarEmoji("🥑"), AvatarEmoji("🍜"), AvatarEmoji("🧀")
        ]),
        AvatarEmojiCategory(id: "play-hobbies", title: "Play & Hobbies", emojis: [
            AvatarEmoji("🎮"), AvatarEmoji("🏆"), AvatarEmoji("🎸"), AvatarEmoji("🎧"),
            AvatarEmoji("⚽"), AvatarEmoji("🏀"), AvatarEmoji("🎲"), AvatarEmoji("🎬"),
            AvatarEmoji("🏈"), AvatarEmoji("⚾"), AvatarEmoji("🏐"), AvatarEmoji("🎾"),
            AvatarEmoji("🛹"), AvatarEmoji("🎨"), AvatarEmoji("📚"), AvatarEmoji("🚀")
        ]),
        AvatarEmojiCategory(id: "nature-sky", title: "Nature & Sky", emojis: [
            AvatarEmoji("🌙"), AvatarEmoji("⭐"), AvatarEmoji("🌈"), AvatarEmoji("🪐"),
            AvatarEmoji("☀️"), AvatarEmoji("⚡"), AvatarEmoji("🌊"), AvatarEmoji("🪼"),
            AvatarEmoji("🌻"), AvatarEmoji("🌵"), AvatarEmoji("🍄"), AvatarEmoji("🌲"),
            AvatarEmoji("🌸"), AvatarEmoji("❄️"), AvatarEmoji("☁️"), AvatarEmoji("🌋")
        ]),
        AvatarEmojiCategory(id: "adventure", title: "Adventure", emojis: [
            AvatarEmoji("👑"), AvatarEmoji("💎"), AvatarEmoji("🔮"), AvatarEmoji("🗡️"),
            AvatarEmoji("🛡️"), AvatarEmoji("🏴‍☠️"), AvatarEmoji("🔥"), AvatarEmoji("🧭"),
            AvatarEmoji("🏕️"), AvatarEmoji("🗺️"), AvatarEmoji("⛵"), AvatarEmoji("🚁"),
            AvatarEmoji("🏎️"), AvatarEmoji("🎒"), AvatarEmoji("⚓"), AvatarEmoji("🪂")
        ]),
        AvatarEmojiCategory(id: "flair", title: "Flair", emojis: [
            AvatarEmoji("💅"), AvatarEmoji("🧊"), AvatarEmoji("🫧"), AvatarEmoji("🤙"),
            AvatarEmoji("💫"), AvatarEmoji("🪄"), AvatarEmoji("💥"), AvatarEmoji("🎀"),
            AvatarEmoji("🕶️"), AvatarEmoji("🎩"), AvatarEmoji("🪩"), AvatarEmoji("🎉"),
            AvatarEmoji("🎊"), AvatarEmoji("💡"), AvatarEmoji("🔔"), AvatarEmoji("🧿")
        ]),
        AvatarEmojiCategory(id: "hearts", title: "Hearts", emojis: [
            AvatarEmoji("❤️"), AvatarEmoji("🧡"), AvatarEmoji("💛"), AvatarEmoji("💚"),
            AvatarEmoji("💙"), AvatarEmoji("💜"), AvatarEmoji("🖤"), AvatarEmoji("🩷"),
            AvatarEmoji("🤍"), AvatarEmoji("🤎"), AvatarEmoji("💔"), AvatarEmoji("💕"),
            AvatarEmoji("💖"), AvatarEmoji("💘"), AvatarEmoji("💝"), AvatarEmoji("💞")
        ])
    ]

    public static func randomAvatarEmoji(excluding used: Set<String> = []) -> String {
        let pool = avatarEmojiCategories.flatMap(\.emojis).filter { $0.minMajor == 0 }
        let unused = pool.filter { !used.contains($0.value) }
        return (unused.isEmpty ? pool : unused).randomElement()?.value ?? "😎"
    }

    public static let tileColorCount = 40

    public var clampedColorIndex: Int {
        guard Profile.tileColorCount > 0 else { return 0 }
        return ((colorIndex % Profile.tileColorCount) + Profile.tileColorCount) % Profile.tileColorCount
    }

    public static func suggestedColorIndex(existingColorIndices: [Int]) -> Int {
        guard tileColorCount > 0 else { return 0 }
        let used = Set(existingColorIndices.map { ((($0 % tileColorCount) + tileColorCount) % tileColorCount) })
        for index in 0..<tileColorCount where !used.contains(index) {
            return index
        }
        return existingColorIndices.count % tileColorCount
    }
}

extension Profile: CustomStringConvertible {
    public var description: String {  // l10n:content — developer-facing diagnostic
        "Profile(id: \(id), name: \(name))"
    }
}

extension Profile {
    public func settingSeerrUser(
        id: Int?,
        name: String? = nil,
        avatarURL: String? = nil,
        serverIdentity: SeerServerIdentity? = nil
    ) -> Profile {
        var copy = self
        copy.seerrUserID = id
        copy.seerrUserName = id == nil ? nil : name
        copy.seerrUserAvatarURL = id == nil ? nil : avatarURL
        copy.seerrServerIdentity = id == nil ? nil : serverIdentity
        return copy
    }

    public var seerrRequestIdentity: SeerRequestIdentity {
        guard let seerrUserID else { return .admin }
        return .user(id: seerrUserID, server: seerrServerIdentity)
    }
}

public struct PlexHomeUserBinding: Codable, Hashable, Sendable {
    public var homeUserID: String
    public var name: String
    public var avatarURL: String?
    public var requiresPIN: Bool?
    /// A token-only Plex switch response does not prove PIN removal. Revalidate bindings with
    /// no verification marker before treating them as unprotected.
    public var pinRequirementVerified: Bool?
    /// Managed Plex Home users have no Discover watchlist, so their 401 or 403 responses to
    /// watchlist writes cannot be resolved by signing in again.
    public var isManaged: Bool?

    public init(
        homeUserID: String,
        name: String,
        avatarURL: String? = nil,
        requiresPIN: Bool? = nil,
        isManaged: Bool? = nil,
        pinRequirementVerified: Bool? = true
    ) {
        self.homeUserID = homeUserID
        self.name = name
        self.avatarURL = avatarURL
        self.requiresPIN = requiresPIN
        self.pinRequirementVerified = pinRequirementVerified
        self.isManaged = isManaged
    }
}

extension Profile {
    public func plexPlaybackIdentityKey(for accounts: [Account]) -> String {
        accounts
            .filter { $0.server.provider == .plex }
            .map { account in
                let homeUserID = homeUserBinding(forPlexAccount: account.id)?
                    .homeUserID ?? "owner"
                return "\(account.id)#\(homeUserID)"
            }
            .sorted()
            .joined(separator: "|")
    }

    public func homeUserBinding(forPlexAccount accountID: String) -> PlexHomeUserBinding? {
        if let dict = plexHomeUserBindings, let entry = dict[accountID] {
            return entry
        }
        guard plexHomeUserAccountID == accountID,
              let id = plexHomeUserID else { return nil }
        return PlexHomeUserBinding(
            homeUserID: id,
            name: plexHomeUserName ?? "",
            avatarURL: plexHomeUserAvatarURL,
            requiresPIN: plexHomeUserRequiresPIN,
            pinRequirementVerified: nil
        )
    }

    public mutating func setAvatarPhoto(_ url: String?, source: ProfilePhotoSource?, publicURL: String? = nil) {
        let fallback = Self.photoFallback(url, source: source, publicURL: publicURL)
        if source != avatarPhotoSource || url != avatarImageURL || fallback != avatarPhotoFallbackURL {
            omitsSyncedPhotoFallback = nil
        }
        omitsSyncedPhotoChoice = nil
        avatarImageURL = url
        avatarPhotoSource = source
        avatarPhotoFallbackURL = fallback
        if url != nil || source != nil { avatarPhotoDeclined = nil }
    }

    public var awaitsServerPhoto: Bool {
        guard avatarImageURL == nil, avatarPhotoSource == nil else { return false }
        if let avatarPhotoDeclined { return !avatarPhotoDeclined }
        return avatarEmoji == nil && avatarSymbol == Self.defaultAvatarSymbols[0]
    }

    private static func photoFallback(_ url: String?, source: ProfilePhotoSource?, publicURL: String?) -> String? {
        guard source != nil else { return nil }
        return SyncURLSanitizer.sanitize(string: publicURL ?? (ProfilePhotoSource.isCachedPhotoURL(url) ? nil : url))
    }

    public func settingHomeUserBinding(_ binding: PlexHomeUserBinding?, forPlexAccount accountID: String) -> Profile {
        var copy = self
        if let origin = copy.plexHomeImportIdentity, binding?.homeUserID != origin.homeUserID {
            copy.plexHomeImportIdentity = nil
        }
        var dict = copy.plexHomeUserBindings ?? [:]
        if copy.plexHomeUserBindings == nil,
           let legacyID = copy.plexHomeUserID,
           let legacyAcct = copy.plexHomeUserAccountID,
           dict[legacyAcct] == nil {
            dict[legacyAcct] = PlexHomeUserBinding(
                homeUserID: legacyID,
                name: copy.plexHomeUserName ?? "",
                avatarURL: copy.plexHomeUserAvatarURL,
                requiresPIN: copy.plexHomeUserRequiresPIN,
                pinRequirementVerified: nil
            )
        }
        if let binding {
            dict[accountID] = binding
            copy.plexHomeUserID = binding.homeUserID
            copy.plexHomeUserName = binding.name
            copy.plexHomeUserAccountID = accountID
            copy.plexHomeUserRequiresPIN = binding.requiresPIN
            copy.plexHomeUserAvatarURL = binding.avatarURL
        } else {
            dict.removeValue(forKey: accountID)
            if copy.plexHomeUserAccountID == accountID {
                copy.plexHomeUserID = nil
                copy.plexHomeUserName = nil
                copy.plexHomeUserAccountID = nil
                copy.plexHomeUserRequiresPIN = nil
                copy.plexHomeUserAvatarURL = nil
            }
            if copy.plexHomeUserAccountID == nil,
               let next = dict.sorted(by: { $0.key < $1.key }).first {
                copy.plexHomeUserAccountID = next.key
                copy.plexHomeUserID = next.value.homeUserID
                copy.plexHomeUserName = next.value.name
                copy.plexHomeUserAvatarURL = next.value.avatarURL
                copy.plexHomeUserRequiresPIN = next.value.requiresPIN
            }
        }
        copy.plexHomeUserBindings = dict.isEmpty ? nil : dict
        return copy
    }
}

extension Profile {
    public mutating func resolveSecurityFields(against local: Profile) {
        let localLock = local.effectiveLockRevision
        if let incoming = lockRevision {
            if let localLock, incoming <= localLock {
                lock = local.lock
                lockRevision = local.lockRevision
            }
        } else if localLock != nil {
            lock = local.lock
            lockRevision = local.lockRevision
        }

        let localPIN = local.effectiveParentalPINRevision
        if let incoming = parentalPINRevision {
            if let localPIN, incoming <= localPIN {
                parentalPIN = local.parentalPIN
                parentalPINRevision = local.parentalPINRevision
            }
        } else if localPIN != nil {
            parentalPIN = local.parentalPIN
            parentalPINRevision = local.parentalPINRevision
        }

        let localKids = local.effectiveKidsProfileRevision
        if let incoming = kidsProfileRevision {
            if let localKids, incoming <= localKids {
                isKidsProfile = local.isKidsProfile
                kidsProfileRevision = local.kidsProfileRevision
            }
        } else if localKids != nil {
            isKidsProfile = local.isKidsProfile
            kidsProfileRevision = local.kidsProfileRevision
        }
    }
}
