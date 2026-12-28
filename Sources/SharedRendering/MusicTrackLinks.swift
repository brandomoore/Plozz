import CoreModels
import SwiftUI

package struct MusicTrackLinks: View {
    package enum Destination: Hashable {
        case album(MusicAlbum)
        case artist(MusicArtist)
    }

    let track: MusicTrack
    let open: (Destination) -> Void

    package init(track: MusicTrack, open: @escaping (Destination) -> Void) {
        self.track = track
        self.open = open
    }

    package static func available(for track: MusicTrack) -> Bool {
        track.sourceAccountID != nil && (track.linkedAlbum != nil || track.linkedArtist != nil)
    }

    package var body: some View {
        if track.sourceAccountID != nil {
            if let album = track.linkedAlbum {
                Button { open(.album(album)) } label: {
                    Label("Go to Album", systemImage: "square.stack")
                    #if os(iOS)
                    if let title = track.albumTitle { Text(verbatim: title) }
                    #endif
                }
            }
            if let artist = track.linkedArtist {
                Button { open(.artist(artist)) } label: {
                    Label("Go to Artist", systemImage: "music.mic")
                    #if os(iOS)
                    if let name = track.artistName { Text(verbatim: name) }
                    #endif
                }
            }
        }
    }
}
