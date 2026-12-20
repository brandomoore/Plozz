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
