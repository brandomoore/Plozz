#if os(macOS)
import AppKit
import CoreModels
import SwiftUI

package enum MacPlayerDrawerLayout {
    package static let shelfHeight: CGFloat = 155
    package static let cardSpacing: CGFloat = 10
    static let inset: CGFloat = 16
    static let tabHeight: CGFloat = 32
    static let tabFillInset: CGFloat = 2
}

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
        let height = available.isEmpty && info.artwork == nil ? nil : MacPlayerDrawerLayout.shelfHeight
        let tabGap = MacPlayerDrawerLayout.inset - MacPlayerDrawerLayout.tabFillInset
        VStack(alignment: .leading, spacing: tabGap) {
            HStack(spacing: 8) {
                if available.isEmpty {
                    Text("Info").font(.headline).accessibilityAddTraits(.isHeader)
                } else {
                    ViewThatFits(in: .horizontal) {
                        DrawerTabs(player: player, tabs: available, selected: $selected).fixedSize()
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
            .frame(minHeight: MacPlayerDrawerLayout.tabHeight)
            ZStack(alignment: .topLeading) {
                shelf(available, height: height)
                    .id(selected)
                    .transition(.opacity)
            }
            .frame(height: height, alignment: .topLeading)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selected)
        }
        .padding(.top, tabGap)
        .padding([.horizontal, .bottom], MacPlayerDrawerLayout.inset)
        .frame(maxWidth: 706)
        .modifier(MacPlayerGlass(RoundedRectangle(cornerRadius: 22)))
        .onChange(of: available) {
            if let selected, !available.contains(selected) { self.selected = nil }
        }
        .onReceive(player.drawerChapterUpdates) { chapters = $0 }
        .task { await player.panelContent?.load() }
    }

    @ViewBuilder private func shelf(_ available: [PlayerOptionalTab], height: CGFloat?) -> some View {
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
            PlayerInfoCard(player: player, info: info, height: height)
        }
    }
}

private struct DrawerTabs: View {
    let player: MacPlayer
    let tabs: [PlayerOptionalTab]
    @Binding var selected: PlayerOptionalTab?
    @Environment(\.layoutDirection) private var layoutDirection
    @FocusState private var focused: Int?
    @State private var keyboardFocus = false

    var body: some View {
        let choices: [PlayerOptionalTab?] = [nil] + tabs
        HStack(spacing: 2) {
            ForEach(Array(choices.enumerated()), id: \.element) { index, tab in
                let identifier = "player-tab-\(tab.map { String(describing: $0) } ?? "info")"
                Button {
                    selected = tab
                    // Return and Space are handled below without releasing keyboard focus.
                    keyboardFocus = false
                    focused = nil
                } label: {
                    Text(tab?.title ?? LocalizedStringResource("Info"))
                        .font(.body.weight(.semibold))
                        .padding(.horizontal, 11).frame(minHeight: MacPlayerDrawerLayout.tabHeight)
                        .contentShape(.capsule)
                }
                .buttonStyle(DrawerTabStyle(selected: tab == selected, identifier: identifier))
                .contentShape(.focusEffect, .capsule)
                .focusable(true, interactions: .edit)
                .focused($focused, equals: index)
                .focusEffectDisabled(!keyboardFocus)
                .onKeyPress(keys: [.return, .space], phases: .down) { _ in
                    keyboardFocus = true
                    selected = tab
                    return .handled
                }
                .accessibilityAddTraits(selected == tab ? .isSelected : [])
                .accessibilityIdentifier(identifier)
            }
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard let focused, press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return .ignored }
            keyboardFocus = true
            let forward = (press.key == .rightArrow) == (layoutDirection == .leftToRight)
            let next = focused + (forward ? 1 : -1)
            if choices.indices.contains(next) {
                self.focused = next
                selected = choices[next]
            }
            return .handled
        }
        .onChange(of: focused) {
            player.drawerTabsFocused = focused != nil
            keyboardFocus = focused != nil && NSApp.currentEvent?.type == .keyDown
        }
        .onDisappear { player.drawerTabsFocused = false }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Player tabs")
    }
}

private struct DrawerTabStyle: ButtonStyle {
    let selected: Bool
    let identifier: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed && !selected
        let opacity = selected ? 0.22 : down ? 0.20 : hovered ? 0.16 : 0
        let scale = down ? CGSize(width: 0.97, height: 0.91)
            : selected || hovered ? CGSize(width: 1, height: 1) : CGSize(width: 0.96, height: 0.90)
        let release = Animation.timingCurve(0.23, 0.78, 0.25, 1, duration: 0.135)
        let fade = Animation.easeOut(duration: selected ? 0.065 : down ? 0.045 : hovered ? 0.12 : 0.08)
        return configuration.label
            .background {
                Capsule().fill(scheme == .dark ? Color.white : Color.black)
                    .opacity(opacity)
                    .animation(reduceMotion ? nil : fade, value: opacity)
                    .scaleEffect(reduceMotion ? CGSize(width: 1, height: 1) : scale)
                    .animation(reduceMotion ? nil : selected ? release : .easeOut(duration: down ? 0.055 : 0.09), value: scale)
                    .padding(.vertical, MacPlayerDrawerLayout.tabFillInset)
                    .allowsHitTesting(false)
            }
            .background { MacPlayerTrackingArea(hovered: $hovered, identifier: identifier).accessibilityHidden(true) }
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
    let height: CGFloat?

    var body: some View {
        HStack(alignment: .top, spacing: MacPlayerDrawerLayout.inset) {
            if let art = info.artwork {
                PlayerArtwork(image: art, height: MacPlayerDrawerLayout.shelfHeight, radius: 10)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: info.name).font(.title2.bold()).lineLimit(2).help(info.name)
                if let facts = info.facts, !facts.isEmpty {
                    Text(verbatim: facts).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).help(facts)
                }
                if let overview = info.overview, !overview.isEmpty {
                    Text(verbatim: overview).lineLimit(4).help(overview).layoutPriority(-1)
                }
                if !player.isLive {
                    if height != nil { Spacer(minLength: 0) }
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
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height, alignment: .topLeading)
        }
    }
}
#endif
