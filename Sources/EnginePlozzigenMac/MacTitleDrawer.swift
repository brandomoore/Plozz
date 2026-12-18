#if os(macOS)
import CoreModels
import SwiftUI

struct MacTitleDrawer: View {
    let player: MacPlayer
    let info: MacPlayerInfo
    @State private var selected: PlayerOptionalTab?
    @State private var chapters: [MediaChapter] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque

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
                    HStack(spacing: 6) {
                        tabButton(nil, title: "Info")
                        ForEach(available, id: \.self) { tab in
                            tabButton(tab, title: tab.title)
                        }
                    }
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                }
                .contentMargins(4, for: .scrollContent)
                .padding(-4)
                .scrollIndicators(.hidden)
                .fixedSize(horizontal: false, vertical: true)
                DrawerCloseButton(player: player)
            }
            ZStack(alignment: .topLeading) {
                shelf(available)
                    .id(selected)
                    .transition(.opacity)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selected)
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

    @ViewBuilder private func shelf(_ available: [PlayerOptionalTab]) -> some View {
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

    @ViewBuilder
    private func tabButton(_ tab: PlayerOptionalTab?, title: LocalizedStringResource) -> some View {
        let button = Button { selected = tab } label: {
            Text(title).font(.body.weight(.semibold)).underline(selected == tab)
        }
        .tint(nil)
        .focusable(true, interactions: .edit)
        .onKeyPress(.return, phases: .down) { _ in selected = tab; return .handled }
        .accessibilityAddTraits(selected == tab ? .isSelected : [])
        if #available(macOS 26, *), !opaque {
            button.buttonStyle(.glass)
        } else {
            button.buttonStyle(.bordered)
        }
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
#endif
