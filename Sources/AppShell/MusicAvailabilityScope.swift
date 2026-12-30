#if canImport(SwiftUI)
import CoreModels
import CoreUI
import FeatureMusic
import SwiftUI

struct MusicAvailabilityScope: View {
    let availability: MusicAvailabilityModel
    let accounts: [ResolvedAccount]
    let profileID: String
    let controller: AudioPlaybackController
    let authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving
    let appTheme: AppTheme
    let musicPlayer: MusicPlayerSettingsModel
    @Binding var showNowPlaying: Bool

    var body: some View {
        MusicTabView(
            accounts: availability.currentDetectedAccounts(in: accounts),
            profileID: profileID,
            visibleLibraryIDs: availability.visibleLibraryIDs,
            controller: controller,
            authenticatedHTTPResolver: authenticatedHTTPResolver,
            appTheme: appTheme,
            musicPlayer: musicPlayer,
            showNowPlaying: $showNowPlaying
        )
    }
}
#endif
