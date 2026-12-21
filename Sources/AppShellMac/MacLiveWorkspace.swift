#if os(macOS)
import CoreModels
import EnginePlozzigenMac
import FeatureLiveTVCore
import SwiftUI

struct MacLiveWorkspace: View {
    let playback: MacLivePlayback
    @Environment(MacSession.self) private var session
    @State private var choosing = false
    @State private var replacing: UUID?
    @State private var hovering = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private var coordinator: LiveTVMultiviewCoordinator { playback.coordinator }

    var body: some View {
        let tiled = coordinator.isEnabled
        let ids = coordinator.panes.map(\.id)
        let order = [coordinator.primaryPaneID] + ids.filter { $0 != coordinator.primaryPaneID }
        let expanded = coordinator.expandedPaneID
        let controls = session.player?.showsVideoControls == true || hovering || focused || voiceOver
            || coordinator.isEditingLayout || playback.players.isEmpty
        GeometryReader { proxy in
            let area = CGRect(origin: .zero, size: proxy.size)
            ZStack(alignment: .topLeading) {
                Color.black
                ForEach(coordinator.panes) { pane in
                    let index = order.firstIndex(of: pane.id) ?? 0
                    let hidden = expanded != nil && expanded != pane.id
                    let slot = expanded != nil ? area : coordinator.layout.slot(
                        index: index, count: ids.count, in: area, corner: coordinator.corner, insetSize: coordinator.insetSize)
                    picture(pane, tiled: tiled, controls: controls)
                        .frame(width: slot.width, height: slot.height)
                        .clipped()
                        .position(x: slot.midX, y: slot.midY)
                        .opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).accessibilityHidden(hidden)
                        .zIndex(index == 0 ? 0 : 1)
                }
            }
            .overlay(alignment: .bottom) {
                if tiled && controls {
                    MacMultiviewBar(playback: playback, portrait: proxy.size.height > proxy.size.width,
                                    choose: choose)
                        .focused($focused)
                        .onHover { hovering = $0 }
                        .padding(20)
                }
            }
        }
        .onContinuousHover { phase in
            if tiled, case .active = phase { session.player?.reveal() }
        }
        .onChange(of: coordinator.panes.map { $0.preparation.current?.id }) { playback.synchronize() }
        .onChange(of: coordinator.audiblePaneID) { playback.synchronize() }
        .onChange(of: coordinator.audiblePane?.preparation.failure) { playback.synchronize() }
        .onChange(of: playback.catalog.model.effectiveHiddenChannelIDs) { session.recheckLiveTVAccess() }
        .onChange(of: session.library?.liveTVAccounts.map(\.liveAuthorizationID)) { session.recheckLiveTVAccess() }
        .onChange(of: tiled) {
            hovering = false
            session.player?.pointerOverControls = false
            session.player?.reveal()
        }
        .sheet(isPresented: $choosing, onDismiss: {
            if coordinator.panes.count == 1, coordinator.isEditingLayout { playback.exit() }
        }) {
            MacMultiviewPicker(playback: playback, replacing: replacing)
                .macAppearance(session.appearance)
        }
        .alert("Multiview", isPresented: Binding(get: { coordinator.issue != nil },
            set: { if !$0 { coordinator.dismissIssue() } })) {
            Button("OK") { coordinator.dismissIssue() }
        } message: {
            if let issue = coordinator.issue { Text(issue) }
        }
    }

    private func choose(_ id: UUID?) {
        replacing = id
        choosing = true
    }

    private func back() {
        if coordinator.expandedPaneID != nil { coordinator.collapse() }
        else if coordinator.isEnabled { playback.exit() }
        else { session.closePlayer() }
    }

    @ViewBuilder
    private func picture(_ pane: LiveTVMultiviewPane, tiled: Bool, controls: Bool) -> some View {
        let audible = pane.id == coordinator.audiblePaneID
        if let stream = pane.preparation.current, let player = playback.players[stream.id] {
            MacPlayerView(player: player, close: back, ended: {
                if coordinator.isEnabled { coordinator.playbackFailed(pane.id, preparedID: stream.id) }
                else { session.finished(player) }
            }, tiled: tiled, acceptsKeys: audible, multiview: {
                if coordinator.begin() { choose(nil) }
            })
            .id(stream.id)
            .onChange(of: player.failed) {
                if player.failed, coordinator.isEnabled { coordinator.playbackFailed(pane.id, preparedID: stream.id) }
            }
            .overlay {
                if tiled {
                    Button {
                        coordinator.selectAudio(pane.id)
                        player.reveal()
                    } label: {
                        Color.clear.contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: stream.channel.name))
                    .accessibilityHint("Audio")
                    .accessibilityAddTraits(audible ? .isSelected : [])
                    .contextMenu {
                        paneActions(pane)
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if tiled, controls {
                    Menu { paneActions(pane) } label: {
                        Label { Text(verbatim: stream.channel.name).lineLimit(1) } icon: {
                            Image(systemName: audible ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                } else if !tiled {
                    MacPlaybackDiagnostics(player: player)
                }
            }
            .overlay {
                if pane.preparation.isPreparing { ProgressView() }
            }
            .overlay(alignment: .bottom) {
                if let failure = pane.preparation.failure {
                    Text(failure.userDescription).padding().background(.regularMaterial).padding(.bottom, 76)
                }
            }
        } else if let failure = pane.preparation.failure {
            VStack {
                Text(failure.userDescription)
                HStack {
                    if pane.requestedChannel != nil { Button("Retry") { coordinator.retry(pane.id) } }
                    Button("Replace") { choose(pane.id) }
                    if coordinator.panes.count > 1 { Button("Remove") { coordinator.remove(pane.id) } }
                }
            }
            .environment(\.colorScheme, .dark)
        } else {
            ProgressView()
        }
    }

    @ViewBuilder private func paneActions(_ pane: LiveTVMultiviewPane) -> some View {
        Button("Audio", systemImage: "speaker.wave.2") { coordinator.selectAudio(pane.id) }
        if coordinator.expandedPaneID == nil {
            Button("Expand", systemImage: "arrow.up.left.and.arrow.down.right") {
                coordinator.selectAudio(pane.id)
                coordinator.expand(pane.id)
            }
        } else {
            Button("Show all") { coordinator.collapse() }
        }
        if coordinator.primaryPaneID != pane.id {
            Button("Make main") { coordinator.promote(pane.id) }
        }
        Button("Replace") { choose(pane.id) }
        if coordinator.panes.count > 1 {
            Button("Remove", role: .destructive) { coordinator.remove(pane.id) }
        }
    }
}

private struct MacMultiviewBar: View {
    let playback: MacLivePlayback
    let portrait: Bool
    let choose: (UUID?) -> Void
    @Environment(MacSession.self) private var session

    var body: some View {
        @Bindable var coordinator = playback.coordinator
        let model = playback.catalog.model
        HStack(spacing: 8) {
            Button("Close Multiview", systemImage: "xmark", action: playback.exit).help("Close Multiview")
            if let player = session.player, coordinator.audiblePane?.preparation.current != nil {
                Button(player.playing ? "Pause" : "Play", systemImage: player.playing ? "pause.fill" : "play.fill",
                       action: player.toggle).help(player.playing ? "Pause" : "Play")
                MacPlayerVolumeButton(player: player)
            }
            if coordinator.expandedPaneID != nil {
                Button("Show all", systemImage: "rectangle.split.2x2", action: coordinator.collapse).help("Show all")
            } else {
                Button("Add channel", systemImage: "plus") { choose(nil) }.help("Add channel").disabled(!coordinator.canAdd)
                Menu("Layout", systemImage: "rectangle.split.2x2") {
                    Picker("Layout", selection: $coordinator.layout) {
                        ForEach(LiveTVMultiviewLayout.allCases, id: \.self) { layout in
                            Text(layout.title(count: coordinator.panes.count, isPortrait: portrait)).tag(layout)
                        }
                    }
                    if coordinator.layout == .corner {
                        Picker("Corner", selection: $coordinator.corner) {
                            ForEach(LiveTVMultiviewCorner.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        Picker("Size", selection: $coordinator.insetSize) {
                            ForEach(LiveTVMultiviewInsetSize.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                }.help("Layout")
                let saved = model.favoriteMultiviews.first(where: coordinator.matches)
                Button(saved == nil ? "Favorite" : "Unfavorite", systemImage: saved == nil ? "star" : "star.fill") {
                    guard session.livePlayback === playback, !session.switchingProfile else { return }
                    if let saved { model.removeMultiviewFavorite(saved.id) }
                    else if let snapshot = coordinator.favoriteSnapshot() { model.saveMultiviewFavorite(snapshot) }
                    if model.preferencesIssue != nil { session.failure = "Couldn’t save changes." }
                }
                .disabled(coordinator.favoriteSnapshot() == nil)
                .help(saved == nil ? "Favorite" : "Unfavorite")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(MacVideoButtonStyle())
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 12).padding(.vertical, 4)
        .modifier(MacPlayerGlass())
        .environment(\.colorScheme, .dark)
        .tint(.primary)
    }
}

private struct MacMultiviewPicker: View {
    let playback: MacLivePlayback
    let replacing: UUID?
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var source: String?
    @State private var restoring: LiveTVMultiviewFavorite?

    var body: some View {
        let owners = session.library?.liveTVAccounts ?? []
        let owner = owners.first { $0.account.id == source } ?? owners.first
        let coordinator = playback.coordinator
        NavigationStack {
            if let owner, let provider = owner.provider as? any ServerLiveTVProviding {
                MacLiveTV(owner: owner, catalog: playback.catalog, pageSize: provider.usesPerChannelLiveTVGuide ? 8 : 30) { route in
                    playback.choose(route, replacing: replacing)
                    dismiss()
                }
                .background { MacPageBackground() }
                .id(owner.contextID)
                .disabled(restoring != nil)
                .overlay { if restoring != nil { ProgressView() } }
                .toolbar {
                    if owners.count > 1 {
                        Picker("Source", selection: Binding(get: { owner.account.id }, set: { source = $0 })) {
                            ForEach(owners, id: \.account.id) { Text(verbatim: $0.sourceLabel).tag($0.account.id) }
                        }
                    }
                    let model = playback.catalog.model
                    if replacing == nil, coordinator.panes.count == 1, !model.favoriteMultiviews.isEmpty {
                        Menu("Multiviews") {
                            ForEach(model.favoriteMultiviews) { favorite in
                                Button { restoring = favorite } label: { Text(verbatim: favorite.name) }
                            }
                        }
                    }
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            } else {
                ContentUnavailableView("No channels", systemImage: "tv")
            }
        }
        .frame(minWidth: 680, minHeight: 400)
        .task(id: restoring) {
            guard let restoring else { return }
            await playback.restore(restoring)
            if !Task.isCancelled { dismiss() }
        }
    }
}
#endif
