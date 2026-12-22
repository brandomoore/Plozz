#if os(macOS)
import CoreModels
import CoreNetworking
import FeatureAuthCore
import ProviderJellyfin
import ProviderSilo
import ProviderSubsonic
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

/// Keep chooser artwork separate from persisted profile edits and PIN challenges.
@MainActor @Observable
final class MacProfilePortraits {
    struct Scope: Equatable {
        let profiles: [Profile]
        let accounts: [Account]
        let offline: Bool
        let store: ObjectIdentifier?
        let revision: Int

        @MainActor init(_ session: MacSession) {
            profiles = session.selectableProfiles
            accounts = session.accounts
            offline = session.offlineMode
            store = session.store.map(ObjectIdentifier.init)
            revision = session.portraits.revision
        }
    }

    private var images: [Profile: NSImage] = [:]
    private var revision = 0
    subscript(profile: Profile) -> NSImage? { images[profile] }

    func invalidate() {
        images.removeAll()
        revision &+= 1
    }

    static func source(for profile: Profile, members: [Account]) -> ProfilePhotoSource? {
        guard profile.avatarPhotoDeclined != true else { return nil }
        if let source = profile.avatarPhotoSource {
            guard let account = members.first(where: { $0.id == source.accountID || $0.mediaLinkSourceID == source.accountID })
            else { return nil }
            return .init(accountID: account.id, homeUserID: source.homeUserID)
        }
        guard profile.awaitsServerPhoto else { return nil }
        for account in members where account.server.provider == .plex {
            if let binding = profile.homeUserBinding(forPlexAccount: account.id) {
                return .init(accountID: account.id, homeUserID: binding.homeUserID)
            }
            if let imported = profile.plexHomeImportIdentity, imported.ownerUserID == account.userID {
                return .init(accountID: account.id, homeUserID: imported.homeUserID)
            }
        }
        guard profile.plexHomeUserID == nil, profile.plexHomeUserBindings?.isEmpty != false,
              profile.plexHomeImportIdentity == nil else { return nil }
        if let id = profile.linkedAccountID, let account = members.first(where: { $0.id == id || $0.mediaLinkSourceID == id }) {
            return .init(accountID: account.id)
        }
        guard profile.avatarPhotoDeclined == false, members.count == 1, let account = members.first,
              account.server.provider != .plex else { return nil }
        return .init(accountID: account.id)
    }

    func load(_ session: MacSession) async {
        let scope = Scope(session)
        images = images.filter { scope.profiles.contains($0.key) }
        guard let store = session.store, !scope.offline, !OfflineMode.shared.isEnabled else { return }
        let missing = scope.profiles.filter {
            images[$0] == nil && ($0.avatarPhotoSource != nil || $0.awaitsServerPhoto || $0.avatarImageURL != nil)
                && MacProfileAvatar.cachedImage($0) == nil
        }
        guard !missing.isEmpty else { return }
        let accounts = store.loadAccounts()
        await withTaskGroup(of: Void.self) { group in
            for (index, profile) in missing.enumerated() {
                if index >= 4 { await group.next() }
                guard !Task.isCancelled else { return }
                group.addTask { @MainActor in
                    await self.load(profile, accounts: accounts, store: store, session: session, scope: scope)
                }
            }
        }
    }

    private func load(_ profile: Profile, accounts: [Account], store: AccountStore, session: MacSession, scope: Scope) async {
        guard !Task.isCancelled, Scope(session) == scope else { return }
        do {
            let ids = try session.profiles.readActiveAccountIDs(forProfile: profile.id) ?? []
            let members = accounts.filter { ids.contains($0.id) }
            let source = Self.source(for: profile, members: members)
            let account = members.first { $0.id == source?.accountID }
            let photo: ServerProfilePhoto?
            if let account, let source, account.server.provider != .plex {
                photo = try await Self.photo(account, source: source, store: store)
            } else if let url = MacProfileAvatar.publicURL(profile) {
                photo = .publicURL(url)
            } else if let account, let source {
                let url: URL?
                if let id = source.homeUserID {
                    let binding = profile.homeUserBinding(forPlexAccount: account.id)
                    let fallback = binding?.homeUserID == id ? binding?.avatarURL.flatMap(URL.init(string:)) : nil
                    url = account.homePhotoURL(userID: id, fallback: fallback)
                } else {
                    url = account.displayPhotoURL
                }
                photo = url.map(ServerProfilePhoto.publicURL)
            } else { return }
            guard let photo else { return }
            if case .publicURL(let url) = photo, !MacAvatarPhoto.usable(url) { return }
            let snapshot = try await ProfilePhotoCache.shared.prepare(photo, source: source ?? .init(accountID: profile.id))
            try Task.checkCancellation()
            guard Scope(session) == scope, !OfflineMode.shared.isEnabled,
                  try session.profiles.readProfiles().contains(profile),
                  (try session.profiles.readActiveAccountIDs(forProfile: profile.id) ?? []) == ids,
                  account.map({ store.loadAccounts().contains($0) }) ?? true else { return }
            images[profile] = NSImage(data: snapshot.thumbnail)
        } catch is CancellationError { return }
        catch { PlozzLog.auth.info("Profile photo unavailable; keeping the local avatar.") }
    }

    private static func photo(_ account: Account, source: ProfilePhotoSource, store: AccountStore) async throws -> ServerProfilePhoto? {
        guard account.server.provider.suppliesProfilePhoto, source.homeUserID == nil else { return nil }
        let session = try MacLibrary.session(for: account, store: store)
        let context = ProviderResolutionContext(session: session, accountID: account.id, credentialRevision: account.credentialRevision)
        let provider: any ServerProfilePhotoProviding
        switch account.server.provider {
        case .jellyfin, .emby: provider = JellyfinProvider(session: session, accountID: account.id, credentialRevision: account.credentialRevision)
        case .silo: provider = try SiloProvider(context: context, credentials: store)
        case .subsonic: provider = try SubsonicProvider(context: context)
        default: return nil
        }
        return try await provider.currentProfilePhoto()
    }
}

struct MacServerPortrait: View {
    let name: String // l10n:content — server user name
    let url: URL?
    let source: ProfilePhotoSource
    var size: CGFloat = 44
    @State private var loaded: (URL, ProfilePhotoSource, NSImage)?

    var body: some View {
        Group {
            if let loaded, loaded.0 == url, loaded.1 == source {
                Image(nsImage: loaded.2).resizable().scaledToFill()
            } else {
                Circle().fill(.primary.opacity(0.1))
                    .overlay { Text(verbatim: String(name.prefix(1)).uppercased()).font(.title2.bold()) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url else { return }
            do {
                let cache = ProfilePhotoCache.shared
                let data: Data
                if ProfilePhotoSource.isCachedPhotoURL(url.absoluteString) {
                    data = try cache.read(url, for: source)
                } else {
                    guard MacAvatarPhoto.usable(url), !OfflineMode.shared.isEnabled else { return }
                    data = try await cache.prepare(.publicURL(url), source: source).thumbnail
                }
                try Task.checkCancellation()
                if let image = NSImage(data: data) { loaded = (url, source, image) }
            } catch {
                if !Task.isCancelled { PlozzLog.auth.info("Server portrait unavailable; using the viewer’s initial.") }
            }
        }
        .id(source)
    }
}

struct MacProfileAvatar: View {
    let profile: Profile
    let size: CGFloat
    var photo: NSImage?

    static func publicURL(_ profile: Profile) -> URL? {
        guard profile.avatarPhotoDeclined != true else { return nil }
        return [profile.avatarImageURL, profile.avatarPhotoFallbackURL].compactMap { $0.flatMap(URL.init(string:)) }
            .first { $0.scheme == "https" && MacAvatarPhoto.usable($0) }
    }

    static func cachedImage(_ profile: Profile) -> NSImage? {
        guard let raw = profile.avatarImageURL, ProfilePhotoSource.isCachedPhotoURL(raw),
              let source = profile.avatarPhotoSource, let url = URL(string: raw),
              let data = try? ProfilePhotoCache.shared.read(url, for: source) else { return nil }
        return NSImage(data: data)
    }

    var body: some View {
        Group {
            if let image = photo ?? Self.cachedImage(profile) {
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
    static func menuImage(for profile: Profile, photo: NSImage? = nil) -> Image {
        guard ThemeMesh.supportsMesh else { return Image(systemName: profile.avatarSymbol) }
        let renderer = ImageRenderer(content: Self(profile: profile, size: 20, photo: photo))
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
