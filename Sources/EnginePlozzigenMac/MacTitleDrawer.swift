#if os(macOS)
import AetherEngine
import Combine
import CoreModels
import SwiftUI

struct MacTitleDrawer: View {
    let player: MacPlayer
    let info: MacPlayerInfo
    @State private var selected: PlayerOptionalTab?
    @State private var chapters: [MediaChapter] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selection

    private var tabs: [PlayerOptionalTab] {
        PlayerOptionalTab.allCases.filter { tab in
            guard player.panelSettings[keyPath: tab.visibilityKeyPath] else { return false }
            if tab == .chapters { return !chapters.isEmpty }
            return player.panelContent?.shelf(tab) != nil
        }
    }

    var body: some View {
        let available = tabs
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 2) {
                ScrollView(.horizontal) {
                    HStack(spacing: 2) {
                        tabButton(nil, title: "Info")
                        ForEach(available, id: \.self) { tab in
                            tabButton(tab, title: tab.title)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .fixedSize(horizontal: false, vertical: true)
                DrawerCloseButton(player: player)
            }
            ZStack(alignment: .topLeading) {
                if let selected, available.contains(selected) {
                    if selected == .chapters {
                        MacPlayerChapters(player: player, chapters: chapters,
                                          hideSpoilers: player.panelContent?.hideSpoilers == true) {
                            player.dismissPanel()
                        }
                    } else {
                        player.panelContent?.shelf(selected)
                    }
                } else {
                    PlayerInfoCard(player: player, info: info)
                }
            }
            .id(selected)
            .transition(.opacity)
        }
        .padding(16)
        .frame(maxWidth: 706)
        .modifier(MacPlayerGlass(RoundedRectangle(cornerRadius: 22)))
        .onChange(of: available) {
            if let selected, !available.contains(selected) { self.selected = nil }
        }
        .onReceive(player.drawerChapterUpdates) { chapters = $0 }
        .task { await player.panelContent?.load() }
    }

    private func tabButton(_ tab: PlayerOptionalTab?, title: LocalizedStringResource) -> some View {
        func select() {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { selected = tab }
        }
        return Button(action: select) {
            Text(title)
                .font(.body.weight(.semibold))
                .padding(.horizontal, 11)
                .frame(minHeight: 28)
                .background {
                    if selected == tab {
                        Capsule().fill(.primary.opacity(0.22))
                            .matchedGeometryEffect(id: "activeTab", in: selection)
                    }
                }
        }
        .buttonStyle(MacVideoButtonStyle(.pill))
        .focusable(true, interactions: .edit)
        .onKeyPress(.return, phases: .down) { _ in select(); return .handled }
        .accessibilityAddTraits(selected == tab ? .isSelected : [])
    }
}

struct DrawerCloseButton: View {
    let player: MacPlayer

    var body: some View {
        Button("Close", systemImage: "xmark") { player.dismissPanel() }
            .labelStyle(.iconOnly)
            .buttonStyle(MacVideoButtonStyle())
            .help("Close")
    }
}

private struct PlayerInfoCard: View {
    let player: MacPlayer
    let info: MacPlayerInfo

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            if let art = info.artwork {
                PlayerArtwork(image: art, height: 117, radius: 10)
                    .overlay(alignment: .bottom) {
                        PlayerInfoProgress(engine: player.engine).padding(10)
                    }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: info.name).font(.title2.bold()).lineLimit(2).help(info.name)
                if let facts = info.facts, !facts.isEmpty {
                    Text(verbatim: facts).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).help(facts)
                }
                if let overview = info.overview, !overview.isEmpty {
                    Text(verbatim: overview).lineLimit(3).help(overview)
                }
                if !player.isLive {
                    HStack {
                        Button("Restart", systemImage: "arrow.counterclockwise") {
                            if player.seek(0) != nil { player.dismissPanel() }
                        }
                        .modifier(MacPlayerRollover())
                        if let previous = player.panelContent?.previous {
                            Button("Previous Episode", systemImage: "backward.end.fill", action: previous)
                                .labelStyle(.iconOnly).help("Previous Episode")
                                .modifier(MacPlayerRollover())
                        }
                        if let next = player.panelContent?.next {
                            Button("Next Episode", systemImage: "forward.end.fill", action: next)
                                .modifier(MacPlayerRollover())
                        }
                    }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
                    .disabled(!player.canChangeStream)
                    .padding(.top, 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct PlayerInfoProgress: View {
    let engine: AetherEngine
    @State private var progress = 0.0

    var body: some View {
        Capsule().fill(.white.opacity(0.38))
            .frame(height: 3)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(.white).frame(width: proxy.size.width * progress)
                }
            }
            .opacity(progress > 0 ? 1 : 0)
            .accessibilityHidden(true)
            .onReceive(engine.clock.$currentTime.map { $0.rounded(.down) }.removeDuplicates()) { time in
                let duration = engine.duration
                progress = duration > 0 && time.isFinite ? min(1, max(0, time / duration)) : 0
            }
    }
}
#endif
