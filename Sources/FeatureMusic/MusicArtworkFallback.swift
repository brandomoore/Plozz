import Foundation
import CoreModels
import CoreUI
import MetadataKit

enum MusicArtworkFallback {
    static func trackIdentity(_ track: MusicTrack) -> String {
        let account = track.sourceAccountID ?? ""
        return "\(account.utf8.count):\(account)\(track.id)"
    }

    #if canImport(UIKit)
    static func resolveTrack(_ track: MusicTrack, policy: ArtworkPresentationPolicy) async -> FirstPaintArtwork? {
        await ArtworkFirstPaintResolver.resolve(
            references: track.artworkURL.map { [.remote($0)] } ?? [],
            variant: .heroBackdrop,
            asyncOnlineURL: trackCover(title: track.title, album: track.albumTitle, artist: track.artistName),
            prefersOnlineArtwork: policy.prefersOnlineArtwork
        )
    }
    #endif

    static func albumCover(title: String, artist: String?) -> (@Sendable () async -> URL?)? {   // l10n:content — album/track name used for artwork lookup
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return nil }
        let cleanArtist = artist?.trimmingCharacters(in: .whitespacesAndNewlines)
        let artistQuery = (cleanArtist?.isEmpty == false) ? cleanArtist : nil
        return {
            await ArtworkRouter.shared.albumCoverURL(artist: artistQuery, album: cleanTitle)
        }
    }

    static func artistImage(name: String) -> (@Sendable () async -> URL?)? {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return nil }
        return {
            await ArtworkRouter.shared.artistImageURL(artist: cleanName)
        }
    }

    static func trackCover(title: String, album: String?, artist: String?) -> (@Sendable () async -> URL?)? {   // l10n:content — album/track name used for artwork lookup
        let cleanAlbum = album?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanAlbum, !cleanAlbum.isEmpty {
            return albumCover(title: cleanAlbum, artist: artist)
        }
        return albumCover(title: title, artist: artist)
    }
}
