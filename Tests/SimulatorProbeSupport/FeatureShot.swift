#if !os(macOS)
import CoreUI
#endif
import SwiftUI

/// Test-only entry point for production views that have no navigation path yet.
struct FeatureShot: View {
    let name: String
    let mounted: () -> Void

    var body: some View {
        switch name {
        #if os(tvOS)
        case "view.player-legacy", "view.player-solid", "view.player-glass":
            PlayerMotionReview(name: name, mounted: mounted)
        case "view.music-rail": ready(MusicAlbumProbe(style: .rail))
        case "view.music-top": ready(MusicAlbumProbe(style: .tabBar))
        case "view.music-sidebar": ready(MusicAlbumProbe(style: .sidebar))
        #endif
        #if !os(macOS)
        case "view.music-artists":
            ready(MusicArtistGridFixture())
        case "view.music-search":
            ready(MusicSearchFixture())
        case "view.music-search-video":
            ready(MusicSearchFixture(query: "Aurora Borealis"))
        #endif
        case "view.tracker-status":
            ready(TrackerConnectedStatus(username: "Viewer"))
        #if os(tvOS)
        case "view.search-results", "view.search-results-seerr":
            AllSearchScopesFixture(onResults: mounted)
                .environment(\.plozzSeerConnected, name.hasSuffix("-seerr"))
        #elseif os(iOS)
        case "view.search-results", "view.search-results-seerr":
            ready(MusicSearchFixture.availabilityResults
                .environment(\.plozzSeerConnected, name.hasSuffix("-seerr")))
        #endif
        default:
            EmptyView()
        }
    }

    // Decorative components may have neither a focus target nor an accessibility element.
    private func ready(_ content: some View) -> some View {
        content.onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width > 0 && proxy.size.height > 0
        } action: { visible in
            if visible { mounted() }
        }
    }
}
