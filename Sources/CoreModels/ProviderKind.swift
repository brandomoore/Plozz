import Foundation

public enum ProviderKind: String, Codable, Sendable, CaseIterable {
    case jellyfin
    case plex
    case emby
    case silo
    case iptv
    case mediaShare
    case subsonic

    public var displayName: String {  // l10n:content — brand/format name (Jellyfin/Emby/Plex), never translated; "Media Share" is grouped in for a uniform type
        switch self {
        case .jellyfin: return "Jellyfin"
        case .emby: return "Emby"
        case .plex: return "Plex"
        case .silo: return "Silo"
        case .subsonic: return "Navidrome (Subsonic)"
        case .iptv: return "IPTV"
        case .mediaShare: return "Media Share"
        }
    }

    public var metadataRichnessRank: Int {
        switch self {
        case .jellyfin, .emby, .plex, .silo, .subsonic: return 1
        case .mediaShare, .iptv: return 0
        }
    }

    public var usesMediaBrowserAPI: Bool {
        self == .jellyfin || self == .emby
    }

    public var supportsAccountReauthentication: Bool {
        switch self {
        case .jellyfin, .emby, .plex, .silo, .subsonic: true
        case .iptv, .mediaShare: false
        }
    }

    /// Silo rotates refresh tokens per installation, so devices sharing a token would race to
    /// refresh the same login.
    public var permitsCredentialTransfer: Bool { self != .silo }

    /// Jellyfin and Emby issue a new PlaySessionId on each PlaybackInfo POST and may start a
    /// transcode, so eager prefetch can orphan a session.
    public var playbackInfoIsIdempotent: Bool {
        switch self {
        case .plex, .mediaShare, .subsonic: return true
        case .jellyfin, .emby, .silo, .iptv: return false
        }
    }
}
extension ProviderKind {
    public var supportsVideoHistoryProjection: Bool {
        switch self {
        case .plex, .jellyfin, .emby, .silo, .mediaShare, .iptv: true
        case .subsonic: false
        }
    }
}
