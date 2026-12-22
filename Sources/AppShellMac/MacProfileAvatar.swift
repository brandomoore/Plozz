#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

enum MacAvatarChoice {
    case symbol(String, color: Int)
    case emoji(String, color: Int?)
    case photo(MacAvatarPhoto)

    func apply(to profile: inout Profile) {
        switch self {
        case .symbol(let name, let color):
            profile.avatarSymbol = name
            profile.colorIndex = color
            profile.avatarEmoji = nil
            profile.avatarEmojiColorIndex = nil
        case .emoji(let value, let color):
            profile.avatarEmoji = value
            profile.avatarEmojiColorIndex = color
        case .photo(let photo):
            profile.setAvatarPhoto(photo.url.absoluteString, source: .init(accountID: photo.id))
            return
        }
        profile.setAvatarPhoto(nil, source: nil)
        profile.avatarPhotoDeclined = true
    }
}

struct MacAvatarPhoto: Identifiable {
    let account: Account
    let url: URL
    var id: String { account.id }

    static func eligible(_ account: Account) -> Bool {
        guard account.server.provider.suppliesProfilePhoto else { return false }
        if account.server.provider == .plex {
            guard let url = account.displayPhotoURL else { return false }
            return ProfilePhotoSource.isCachedPhotoURL(url.absoluteString) || usable(url)
        }
        return true
    }

    static func usable(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host != nil &&
            url.user == nil && url.password == nil && url.fragment == nil &&
            SyncURLSanitizer.sanitize(url) == url && !ServerProfilePhoto.isDefaultAvatar(url)
    }

    @MainActor
    static func load(from owner: MacLibrary, session: MacSession, profile: Profile) async throws -> Self? {
        let account = owner.account
        func checkAccess() throws {
            try Task.checkCancellation()
            guard session.viewer?.profileID == profile.id, session.unlockRequest == nil,
                  session.library?.source(account.id) === owner, owner.authorized, eligible(account)
            else { throw AppError.accessRestricted }
        }
        try checkAccess()
        let source = ProfilePhotoSource(accountID: account.id)
        let cache = ProfilePhotoCache.shared
        // A cache slot holds one revision. Don't invalidate a saved avatar by
        // refreshing the same slot just because someone browsed this tab.
        let saved = session.roster.filter { $0.avatarPhotoSource == source }
            .compactMap { $0.avatarImageURL.flatMap(URL.init(string:)) }
        for url in saved + [account.displayPhotoURL].compactMap({ $0 }) {
            if ProfilePhotoSource.isCachedPhotoURL(url.absoluteString), (try? cache.read(url, for: source)) != nil {
                return Self(account: account, url: url)
            }
        }
        let photo: ServerProfilePhoto
        if let provider = owner.provider as? any ServerProfilePhotoProviding {
            guard let result = try await provider.currentProfilePhoto() else { return nil }
            try checkAccess()
            photo = result
        } else if account.server.provider == .plex, let url = account.displayPhotoURL {
            photo = .publicURL(url)
        } else { return nil }
        if case .publicURL(let url) = photo, !usable(url) { return nil }
        let snapshot = try await cache.prepare(photo, source: source)
        try checkAccess()
        try cache.save(snapshot)
        return Self(account: account, url: snapshot.url)
    }
}

struct MacProfileAvatar: View {
    let profile: Profile
    let size: CGFloat

    var body: some View {
        Group {
            if let raw = profile.avatarImageURL, ProfilePhotoSource.isCachedPhotoURL(raw),
               let source = profile.avatarPhotoSource, let url = URL(string: raw),
               let data = try? ProfilePhotoCache.shared.read(url, for: source),
               let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFill()
            } else if let emoji = profile.avatarEmoji, !emoji.isEmpty {
                Circle().fill(profile.avatarEmojiColorIndex.map(ProfileTileColor.color(forIndex:)) ?? .gray.opacity(0.35))
                    .overlay { Text(verbatim: emoji).font(.system(size: size * 0.56)) }
            } else {
                Circle().fill(ProfileTileColor.color(for: profile))
                    .overlay {
                        Image(systemName: profile.avatarSymbol)
                            .font(.system(size: size * 0.5, weight: .medium))
                            .foregroundStyle(ProfileTileColor.legibleForeground(for: profile))
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
    }

    // AppKit menu items accept a single image, not a composed SwiftUI label.
    static func menuImage(for profile: Profile) -> Image {
        guard ThemeMesh.supportsMesh else { return Image(systemName: profile.avatarSymbol) }
        let renderer = ImageRenderer(content: Self(profile: profile, size: 20))
        renderer.scale = 2
        if let image = renderer.nsImage { return Image(nsImage: image).renderingMode(.original) }
        return Image(systemName: profile.avatarSymbol)
    }
}

struct MacAvatarBackground: View {
    let profile: Profile
    let accounts: [Account]
    @Binding var selection: MacAvatarChoice?
    @Environment(\.themePalette) private var palette

    private var colorName: LocalizedStringResource {
        if profile.avatarEmoji == nil {
            return ProfileTileColor.accessibilityName(forIndex: profile.clampedColorIndex)
        }
        guard let index = profile.avatarEmojiColorIndex else { return "Neutral background" }
        return ProfileTileColor.accessibilityName(forIndex: index)
    }

    var body: some View {
        VStack {
            if profile.avatarPhotoSource == nil && profile.avatarImageURL == nil {
                HStack {
                    Text("Background").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(colorName).font(.subheadline).foregroundStyle(palette.secondaryText)
                }
                MacAvatarColors(profile: profile, selection: $selection)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Background")
            } else if let source = profile.avatarPhotoSource,
                      let account = accounts.first(where: { $0.id == source.accountID }) {
                Label("Account photo", systemImage: "photo").font(.headline)
                Text(verbatim: "\(account.userName) · \(profile.sourceDisplayName(for: account))")
                    .multilineTextAlignment(.center).foregroundStyle(palette.secondaryText)
            } else {
                Text("Account photo unavailable.").foregroundStyle(palette.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 76)
    }
}
#endif
