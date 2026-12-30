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
        if let latest = try? cache.latest(for: source), NSImage(data: latest.thumbnail) != nil {
            return Self(account: account, url: latest.url)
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
        guard let snapshot = try await cache.refresh(photo, source: source, check: checkAccess) else { return nil }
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
        requestRefresh()
    }

    func requestRefresh() { revision &+= 1 }

    static func source(for profile: Profile, members: [Account], membership: [String]? = nil,
                       aliases: ProfilePhotoAliases? = nil, localAccountIDs: Set<String>? = nil) -> ProfilePhotoSource? {
        guard profile.avatarPhotoDeclined != true else { return nil }
        let ids = membership ?? members.map(\.id)
        if let source = profile.avatarPhotoSource ?? aliases?.source(for: profile.avatarImageURL) {
            if members.contains(where: { $0.id == source.accountID }) { return source }
            let local = localAccountIDs ?? Set(ids)
            let matches = members.compactMap { account -> ProfilePhotoSource? in
                let candidate = ProfilePhotoSource(accountID: account.id, homeUserID: source.homeUserID)
                return candidate.relinks(source, account: account, localAccountIDs: local) ? candidate : nil
            }
            return matches.count == 1 ? matches.first : nil
        }
        return members.lazy.compactMap { ProfilePhotoSource.suggested(for: profile, account: $0, membership: ids) }.first
    }

    private struct Request {
        let profile: Profile
        let membership: [String]
        let source: ProfilePhotoSource
        let account: Account?
    }

    func load(_ session: MacSession) async {
        let scope = Scope(session)
        guard let store = session.store else { images.removeAll(); return }
        let removed = RemovedAccountsStore(defaults: session.cloud.defaults).removedIDs
        let accounts = store.loadAccounts().filter { !removed.contains($0.id) }
        let localIDs = Set(accounts.map(\.id))
        let aliases = ProfilePhotoAliases(accounts: accounts, profiles: scope.profiles)
        var requests: [Request] = []
        var cached: [Profile: NSImage] = [:]
        for profile in scope.profiles where profile.avatarPhotoDeclined != true {
            do {
                let ids = try session.profiles.readActiveAccountIDs(forProfile: profile.id) ?? []
                let members = accounts.filter { ids.contains($0.id) && $0.server.provider.suppliesProfilePhoto }
                let source = Self.source(for: profile, members: members, membership: ids,
                                         aliases: aliases, localAccountIDs: localIDs)
                let account = members.first { $0.id == source?.accountID }
                guard source != nil || (profile.avatarPhotoSource == nil && aliases.source(for: profile.avatarImageURL) == nil
                    && MacProfileAvatar.publicURL(profile) != nil) else { continue }
                let key = source ?? .init(accountID: profile.id)
                requests.append(Request(profile: profile, membership: ids, source: key, account: account))
                if account == nil {
                    cached[profile] = images[profile]
                } else if let snapshot = try ProfilePhotoCache.shared.latest(for: key) {
                    cached[profile] = NSImage(data: snapshot.thumbnail)
                }
            } catch { PlozzLog.auth.info("Couldn’t restore a local profile thumbnail.") }
        }
        images = cached
        guard !scope.offline, !OfflineMode.shared.isEnabled else { return }
        let groups = Dictionary(grouping: requests, by: { $0.account?.id ?? "legacy:\($0.profile.id)" })
        await withTaskGroup(of: Void.self) { group in
            for (index, batch) in groups.values.enumerated() {
                if index >= 4 { await group.next() }
                guard !Task.isCancelled else { return }
                group.addTask { @MainActor in
                    await self.load(batch, aliases: aliases, store: store, session: session, scope: scope)
                }
            }
        }
    }

    private func load(_ batch: [Request], aliases: ProfilePhotoAliases, store: AccountStore,
                      session: MacSession, scope: Scope) async {
        guard let first = batch.first else { return }
        @MainActor func check() throws {
            try Task.checkCancellation()
            guard Scope(session) == scope, !OfflineMode.shared.isEnabled else { throw CancellationError() }
            if let account = first.account {
                guard !RemovedAccountsStore(defaults: session.cloud.defaults).isRemoved(account.id),
                      store.sessionAccounts().contains(account) else { throw CancellationError() }
            }
            let roster = try session.profiles.readProfiles()
            for request in batch {
                guard roster.contains(request.profile),
                      (try session.profiles.readActiveAccountIDs(forProfile: request.profile.id) ?? []) == request.membership
                else { throw CancellationError() }
            }
        }
        @MainActor func receive(_ photo: ServerProfilePhoto?, source: ProfilePhotoSource) async throws {
            if case .publicURL(let url) = photo, SyncURLSanitizer.sanitize(url) != url { throw AppError.invalidResponse }
            let snapshot = try await ProfilePhotoCache.shared.refresh(photo, source: source, check: check)
            try check()
            let image = snapshot.flatMap { NSImage(data: $0.thumbnail) }
            for request in batch where request.source == source { images[request.profile] = image }
        }
        do {
            try check()
            if let account = first.account {
                if account.server.provider == .plex {
                    guard let token = store.plexAccountToken(for: account.id) else { throw AppError.unauthorized }
                    try await PlexProfilePhotos.refresh(account: account, token: token, client: session.plexHome.client(account.deviceID),
                                                        profiles: scope.profiles, aliases: aliases,
                                                        requested: Set(batch.map(\.source)), check: check) { photo, source, _ in
                        try await receive(photo, source: source)
                    }
                } else if let source = batch.first(where: { $0.source.homeUserID == nil })?.source {
                    try await receive(Self.photo(account, store: store), source: source)
                }
            } else if let url = MacProfileAvatar.publicURL(first.profile) {
                let snapshot = try await ProfilePhotoCache.shared.prepare(.publicURL(url), source: first.source)
                try check()
                images[first.profile] = NSImage(data: snapshot.thumbnail)
            }
        } catch is CancellationError { return }
        catch { PlozzLog.auth.info("Profile photo unavailable; keeping the local avatar.") }
    }

    private static func photo(_ account: Account, store: AccountStore) async throws -> ServerProfilePhoto? {
        let session = try MacLibrary.session(for: account, store: store)
        let context = ProviderResolutionContext(session: session, accountID: account.id, credentialRevision: account.credentialRevision)
        let provider: any ServerProfilePhotoProviding
        switch account.server.provider {
        case .jellyfin, .emby: provider = JellyfinProvider(session: session, accountID: account.id, credentialRevision: account.credentialRevision)
        case .silo: provider = try SiloProvider(context: context, credentials: store)
        case .subsonic: provider = try SubsonicProvider(context: context)
        case .plex, .mediaShare, .iptv: throw AppError.invalidResponse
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
