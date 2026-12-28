import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct LiveTVSourceProviderIcon: View {
    let source: LiveTVPrototypeSource?
    #if os(tvOS)
    var size: CGFloat = 40
    #else
    var size: CGFloat = 30
    #endif

    var provider: ProviderKind? {
        switch source {
        case .jellyfin: .jellyfin
        case .plex: .plex
        case .emby: .emby
        case .iptv: .iptv
        case .plozz, nil: nil
        }
    }

    var body: some View {
        if let provider {
            ProviderBrandMark(provider: provider, size: size)
        } else {
            Image(systemName: "server.rack")
                .font(.system(size: 22))
                .settingsRowIcon()
                .frame(width: size, height: size)
        }
    }
}

struct LiveTVPlaylistSourceIcon: View {
    let source: LiveTVPlaylistSource
    let size: CGFloat

    var body: some View {
        ProviderSiteIcon(url: source.playlistURL, size: size) {
            #if os(tvOS)
            Image(systemName: source.importedPlaylistID == nil ? "antenna.radiowaves.left.and.right" : "doc")
            #else
            Image(systemName: source.importedPlaylistID == nil ? "list.bullet.rectangle" : "doc")
            #endif
        }
    }
}
