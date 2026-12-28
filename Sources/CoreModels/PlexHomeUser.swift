import Foundation

/// A Plex **Home** user ("Who's watching?") belonging to a signed-in Plex
/// account. Plozz maps an app `Profile` to one of these so switching the active
/// profile switches the Plex identity (its own watch state / On Deck /
/// restrictions).
///
/// Plain value type so it can cross module boundaries (ProviderPlex produces it,
/// AppShell + FeatureProfiles consume it) without leaking Plex transport types.
public struct PlexHomeUser: Identifiable, Hashable, Sendable, Codable {
    /// Plex Home user `uuid` — the id used to switch to this user.
    public let id: String
    /// Display name (Plex `title`).
    public let name: String
    /// Plex's Home PIN protection flag, distinct from the account password.
    public let requiresPIN: Bool
    /// Only explicit protection metadata can authorize a PIN prompt or PIN-less recovery.
    public let pinRequirementVerified: Bool?
    /// `true` for the Home's admin/owner user.
    public let isAdmin: Bool
    /// `true` for a managed (restricted) user, e.g. a kid profile.
    public let isRestricted: Bool
    /// Plex `thumb` URL — the Home user's avatar. Used by the linked-user picker
    /// in Settings so the row shows the Plex avatar, not just text + an icon.
    public let avatarURL: URL?

    package var profileBinding: PlexHomeUserBinding {
        .init(homeUserID: id, name: name, avatarURL: avatarURL?.absoluteString,
              requiresPIN: requiresPIN, isManaged: isRestricted, pinRequirementVerified: pinRequirementVerified)
    }

    public init(
        id: String,
        name: String,
        requiresPIN: Bool,
        isAdmin: Bool = false,
        isRestricted: Bool = false,
        avatarURL: URL? = nil,
        pinRequirementVerified: Bool? = true
    ) {
        self.id = id
        self.name = name
        self.requiresPIN = requiresPIN
        self.pinRequirementVerified = pinRequirementVerified
        self.isAdmin = isAdmin
        self.isRestricted = isRestricted
        self.avatarURL = avatarURL
    }
}
