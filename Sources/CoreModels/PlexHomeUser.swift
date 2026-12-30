import Foundation

public struct PlexHomeUser: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let name: String
    public let requiresPIN: Bool
    public let pinRequirementVerified: Bool?
    public let isAdmin: Bool
    public let isRestricted: Bool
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
