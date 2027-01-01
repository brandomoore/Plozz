import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit
@testable import AppShell
@testable import FeatureLiveTV

/// `--live-tv-remote-nav`: the production menu row (`PrototypeGlassHero`: heading, Multiview, Favourite, Info and Watch) above
/// the production guide (`LiveTVBrowser`), inside the real pinned sidebar shell, on a fixed clock with offline data.
/// Nothing plays. Probes the remote test reads:
/// - `nav-action-probe`: the last action ("watch:<channel>", "plate:<channel>", "multiview", "favourite:on|off", "info", "heading", "hold").
/// - `nav-count-probe`: how many actions have run, so a press that did nothing is told from a repeated one.
struct LiveTVRemoteNavigationFixture: View {
    private static let canvas = CGSize(width: 1_920, height: 1_080)

    @State private var model = GuideNavigationFixture.makeModel(
        showsLongProgramme: false, showsLoopRun: false, benchmarksPagingDuration: false)
    @State private var imports = LiveTVImportModel()
    @State private var selection = LiveTVGuideHeroSelection(channelID: "channel-0", rowID: .init(channelID: "channel-0"))
    private var selectedID: String? { selection.channelID }
    private var focusedProgram: LiveTVProgram? { selection.program }
    @State private var hasFocus = false
    @State private var railActive = false
    @State private var restoring = true
    @State private var guideOffset: TimeInterval = 0
    @State private var timeAnchor = GuideNavigationFixture.now
    @State private var timelineOffset: CGFloat = 0
    @State private var plateRequest: PrototypeGuidePlateRequest?
    @State private var favourites: Set<String> = []
    @State private var lastAction = "none"
    @State private var actionCount = 0
    @FocusState private var menuRowFocus: LiveTVMenuRowItem?
    @Environment(\.plozzPinnedSidebarInteraction) private var sidebar
    @Environment(\.liveTVGlassLayout) private var glass

    private var channel: LiveTVChannel? {
        selectedID.flatMap { model.channel(id: $0) } ?? model.visibleChannels.first
    }

    private var program: LiveTVProgram? {
        if let focusedProgram, focusedProgram.channelID == channel?.id { return focusedProgram }
        return channel.flatMap { model.currentProgram(for: $0.id) }
    }

    var body: some View {
        let layout = LiveTVPreviewLayout(size: Self.canvas, navigationInset: 0, hidesSidebar: true, glass: glass)
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                PrototypeGlassHero(
                    channel: channel, program: program, layout: layout, inputs: inputs,
                    watch: { if let id = channel?.id { record("watch:\(id)") } })
                    .frame(width: layout.heroWidth, height: layout.heroHeight, alignment: layout.heroAlignment)
                HStack {
                    Text(verbatim: lastAction).accessibilityIdentifier("nav-action-probe")
                    Text(verbatim: "\(actionCount)").accessibilityIdentifier("nav-count-probe")
                }
                .font(.caption2)
                .opacity(0.01)
            }
            .frame(height: layout.heroHeight)
            LiveTVBrowser(
                model: model, imports: imports,
                selection: selection, railActive: $railActive, hasFocus: $hasFocus,
                topRequest: 0, nowRequest: 0,
                guideOffset: $guideOffset, timeAnchor: $timeAnchor, timelineOffset: $timelineOffset,
                restoreFocusRequest: 1, isPresented: true, isRestoringFocus: restoring,
                restoresPlaybackFocus: true, watchOrigin: .init(channelID: "channel-0"),
                focusRestored: { _ in restoring = false },
                tune: { record("watch:\($0.channelID)") }, details: { _ in }, openControls: {}, openSources: {},
                openGuideTime: {}, openToolbar: nil, isLoading: false, loadFailed: false, reload: {},
                leadingExit: { menuRowFocus = .smartGuide },
                topExit: { menuRowFocus = .watch },
                plateRequest: $plateRequest,
                // As on the screen: Select on a plate opens the channel panel (Info), it does not tune.
                onChannelSelect: { record("plate:\($0.id)") }
            )
        }
        .frame(width: Self.canvas.width, height: Self.canvas.height, alignment: .top)
        .environment(\.themePalette, .dark)
        .environment(\.colorScheme, .dark)
        .onPlayPauseCommand { playPause() }
        .background {
            LiveTVSelectHoldInput(
                resolve: { LiveTVSelectHold.resolve(.init(isCovered: sidebar?.railIsExpanded == true), presentation: .none) },
                open: { record("hold") })
        }
        // As on the screen: the shell asks the page first, so Back on the menu row goes to the guide in either delivery order.
        .onAppear {
            sidebar?.pageBackHandler = { _ in
                guard menuRowFocus != nil else { return false }
                TVBackConsumption.closePanel("menuRow") { menuRowFocus = nil; plateRequest = .lastFocusedItem }
                return true
            }
        }
        .onDisappear { sidebar?.pageBackHandler = nil }
    }

    private var inputs: PrototypeGlassHeroInputs {
        let id = channel?.id
        return PrototypeGlassHeroInputs(
            headingTitle: "My Channels", isHeadingOpen: false,
            openHeading: { record("heading") }, focusScope: nil,
            navigation: .init(
                focus: $menuRowFocus,
                openSidebar: { sidebar?.requestOpen() },
                requestPlate: { request in
                    menuRowFocus = nil
                    plateRequest = request
                }),
            isPlaying: false, now: model.now,
            isFavorite: id.map { favourites.contains($0) } ?? false,
            toggleFavorite: {
                guard let id else { return }
                if favourites.remove(id) != nil { record("favourite:off") } else {
                    favourites.insert(id)
                    record("favourite:on")
                }
            },
            multiview: { record("multiview") },
            info: { record("info") })
    }

    /// Play/Pause is the Watch action wherever the guide owns the press (G8, R7, I2): the production route table decides.
    private func playPause() {
        let actions = LiveTVHeroActions(program: program, isPlayingChannel: false, now: model.now)
        let route = LiveTVPlayPauseRoute.resolve(
            isActive: true, showsPreviewIntroduction: false, isFullScreenPicture: false, isMultiview: false,
            ownsGuide: true, presentation: .none, hasWatchAction: channel != nil && actions.primary != .none)
        guard route == .watch, let id = channel?.id else { return }
        record("watch:\(id)")
    }

    private func record(_ action: String) {
        lastAction = action
        actionCount += 1
    }
}

/// The pinned sidebar around `LiveTVRemoteNavigationFixture`.
struct LiveTVRemoteNavigationShellFixture: View {
    @State private var selection = NavigationRailDestination.liveTV
    @State private var chrome = NavigationChromeModel()
    @State private var profile = Profile(name: "Viewer")

    var body: some View {
        NavigationRailShell(
            profile: profile, entries: [], destinations: [.home, .liveTV, .settings],
            selection: $selection, onOpenProfileSwitcher: {}, chrome: chrome,
            content: LiveTVRemoteNavigationFixture(),
            contentDestination: .liveTV
        )
        .environment(\.liveTVGlassLayout, .hd1080)
    }
}
