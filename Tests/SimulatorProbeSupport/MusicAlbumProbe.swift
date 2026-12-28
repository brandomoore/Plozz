#if os(tvOS)
@testable import AppShell
import AVFoundation
import CoreModels
import CoreUI
import FeatureMusic
import MediaPlayer
import SwiftUI

struct MusicAlbumProbe: View {
    let style: NavigationStyle
    @State private var selection = NavigationRailDestination.music
    @State private var chrome = NavigationChromeModel()
    @State private var handoff = NavigationDestinationFocusHandoff()
    @State private var showPlayer = false
    @State private var controller = AudioPlaybackController(nowPlayingPublisher: SilentPublisher())
    @State private var settings = MusicPlayerSettingsModel()
    private let profile = Profile(name: "Listener")
    private let account: ResolvedAccount

    init(style: NavigationStyle) {
        self.style = style
        let provider = ArtistProvider(albumPlayback: true)
        account = ResolvedAccount(account: Account(id: "music", from: provider.session), provider: provider)
    }

    var body: some View {
        shell
            .environment(\.plozzNavigationStyle, style)
            .plozzFullScreenCover(isPresented: $showPlayer) {
                NowPlayingView(controller: controller, musicPlayer: settings)
            }
            .tvBackButtonGuard()
            .preferredColorScheme(.dark)
    }

    @ViewBuilder private var shell: some View {
        switch style {
        case .rail:
            NavigationRailShell(
                profile: profile, entries: [], destinations: [.home, .music, .settings],
                selection: $selection, onOpenProfileSwitcher: {}, chrome: chrome,
                content: page(selection), contentDestination: selection
            )
            .environment(chrome)
        case .tabBar:
            TopBarNavigation(
                destinations: [.home, .music, .settings], selection: $selection, preventsAccidentalExit: true,
                content: { destination, _ in AnyView(page(destination)) },
                label: { AnyView(Label($0.storageValue.capitalized, systemImage: $0 == .music ? "music.note" : "circle")) },
                chrome: chrome
            )
        case .sidebar:
            NativeSidebarNavigation(selection: selection, handoff: handoff, content: TabView(selection: $selection) {
                Tab("Home", systemImage: "house", value: NavigationRailDestination.home) { page(.home) }
                Tab("Music", systemImage: "music.note", value: NavigationRailDestination.music) {
                    NativeSidebarFocusDestination(
                        destination: .music, selection: selection, handoff: handoff, content: page(.music)
                    )
                    .tvNavigationExitProtectionContent()
                }
            }
            .tabViewStyle(.sidebarAdaptable)
            .tvNavigationExitProtection(isEnabled: true))
        }
    }

    @ViewBuilder private func page(_ destination: NavigationRailDestination) -> some View {
        if destination == .music {
            MusicTabView(
                accounts: [account], profileID: profile.id, controller: controller,
                authenticatedHTTPResolver: SilentResolver(), musicPlayer: settings, showNowPlaying: $showPlayer
            )
        } else {
            Text(verbatim: destination.storageValue)
        }
    }

    private struct SilentResolver: AuthenticatedHTTPResourceResolving {
        func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL {
            let url = URL.temporaryDirectory.appendingPathComponent("album-silence.caf")
            if !FileManager.default.fileExists(atPath: url.path) {
                let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
                let file = try AVAudioFile(forWriting: url, settings: format.settings)
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100)!
                buffer.frameLength = buffer.frameCapacity
                buffer.floatChannelData![0].initialize(repeating: 0, count: Int(buffer.frameLength))
                for _ in 0..<120 { try file.write(from: buffer) }
            }
            return url
        }
    }

    private final class SilentPublisher: NowPlayingPublishing {
        var isActive = false
        func bind(player: AVPlayer?) { player?.isMuted = true }
        func activate(
            onCommand: @escaping @MainActor (NowPlayingCommand) -> Void, onResigned: @escaping @MainActor () -> Void
        ) { isActive = true }
        func publish(_ info: [String: Any], state: MPNowPlayingPlaybackState, transport: NowPlayingTransport) {}
        func invalidate() { isActive = false }
    }
}
#endif
