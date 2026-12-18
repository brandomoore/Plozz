#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

struct MacTitleDrawer: View {
    let player: MacPlayer
    let info: MacPlayerInfo
    @State private var selected: PlayerOptionalTab?
    @State private var chapters: [MediaChapter] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
            HStack(spacing: 8) {
                if available.isEmpty {
                    Text("Info").font(.headline).accessibilityAddTraits(.isHeader)
                } else {
                    ViewThatFits(in: .horizontal) {
                        DrawerTabs(tabs: available, selected: $selected).fixedSize()
                        Picker("Player tabs", selection: $selected) {
                            Text("Info").tag(nil as PlayerOptionalTab?)
                            ForEach(available, id: \.self) { tab in
                                Text(tab.title).tag(Optional(tab))
                            }
                        }
                        .labelsHidden().pickerStyle(.menu).buttonStyle(.borderless)
                    }
                }
                Spacer(minLength: 0)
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
}

/// Fit each label independently instead of giving every tab the width of the longest translation.
private struct DrawerTabs: NSViewRepresentable {
    let tabs: [PlayerOptionalTab]
    @Binding var selected: PlayerOptionalTab?
    @Environment(\.locale) private var locale

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.trackingMode = .selectOne
        control.segmentDistribution = .fit
        control.segmentStyle = .rounded
        control.controlSize = .large
        if #available(macOS 26, *) { control.borderShape = .capsule }
        if #available(macOS 27, *) { control.role = .tabs }
        control.selectedSegmentBezelColor = .systemGray
        control.target = context.coordinator
        control.action = #selector(Coordinator.choose(_:))
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.drawer = self
        control.setAccessibilityLabel(LocalizedStringResource("Player tabs").macString(locale: locale))
        let labels = [LocalizedStringResource("Info")] + tabs.map(\.title)
        if control.segmentCount != labels.count { control.segmentCount = labels.count }
        for (index, label) in labels.enumerated() {
            let text = label.macString(locale: locale)
            if control.label(forSegment: index) != text { control.setLabel(text, forSegment: index) }
        }
        let index = selected.flatMap { tabs.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        if control.selectedSegment != index { control.selectedSegment = index }
    }

    @MainActor final class Coordinator: NSObject {
        var drawer: DrawerTabs
        init(_ drawer: DrawerTabs) { self.drawer = drawer }

        @objc func choose(_ control: NSSegmentedControl) {
            let index = control.selectedSegment
            guard (0...drawer.tabs.count).contains(index) else { return }
            drawer.selected = index == 0 ? nil : drawer.tabs[index - 1]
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
