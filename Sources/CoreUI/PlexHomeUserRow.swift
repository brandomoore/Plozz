#if canImport(SwiftUI)
import SwiftUI
import CoreModels

public struct PlexHomeUserAvatar: View {
    private let user: PlexHomeUser
    private let size: CGFloat

    public init(user: PlexHomeUser, size: CGFloat = 52) {
        self.user = user
        self.size = size
    }

    public var body: some View {
        ServerUserAvatar(provider: .plex, name: user.name, avatarURL: user.avatarURL, size: size)
    }
}

public struct PlexHomeUserRow: View {
    public typealias Accessory = ServerUserRow.Accessory

    private let user: PlexHomeUser
    private let showsOwnerBadge: Bool
    private let accessory: Accessory
    private let avatarURL: URL?

    public init(
        user: PlexHomeUser, account: Account? = nil,
        showsOwnerBadge: Bool = false,
        accessory: Accessory = .none
    ) {
        self.user = user
        self.avatarURL = account.map { $0.homePhotoURL(userID: user.id, fallback: user.avatarURL) } ?? user.avatarURL
        self.showsOwnerBadge = showsOwnerBadge
        self.accessory = accessory
    }

    public var body: some View {
        ServerUserRow(
            provider: .plex, name: user.name, avatarURL: avatarURL,
            showsOwnerBadge: showsOwnerBadge, requiresPIN: user.requiresPIN, accessory: accessory
        )
    }
}
#endif
