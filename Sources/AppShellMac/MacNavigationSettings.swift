#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

extension MacLibrary {
    var navigationLibraries: [AggregatedLibrary] {
        let owners = ([self] + additional).filter(\.active)
        let entries = owners.flatMap { owner in
            owner.accountLibraries.filter { !$0.library.isMusic || owner.provider is any MusicProvider }
        }
        return NavigationRailPlan.includedLibraries(entries, accountIDs: Set(owners.map(\.account.id)),
                                                    visibility: home.visibility)
    }
}

/// The editor and the sidebar resolve the same live inventory. Music and Live TV
/// each have one layout preference, but keep a distinct route for each source.
@MainActor
struct MacNavigationPlan {
    typealias Destination = MacBrowser.Destination
    private typealias Key = NavigationLibraryLayout

    struct Row: Identifiable {
        let id: Destination
        var title: Text?
        var source: String?
    }

    struct Shortcut: Identifiable {
        let id: String
        let title: Text
        let symbol: String
        let rows: [Row]
        var showsHeader: Bool { id == NavigationLibraryLayout.liveTVKey && rows.count > 1 }
        var tableRowCount: Int { rows.count + (showsHeader ? 1 : 0) }
    }

    let navigation: NavigationStyleSettingsModel
    let libraries: [AggregatedLibrary]
    let sections: OrderedVisibilityList.Sections<String>
    let shortcuts: [String: Shortcut]
    let visible: [Shortcut]
    private let available: [String]
    private let automaticallyHidden: Set<String>

    init(library: MacLibrary, including explicit: Destination? = nil) {
        let owners = ([library] + library.additional).filter(\.active)
        let entries = library.navigationLibraries
        let music = entries.filter(\.library.isMusic)
        let video = NavigationRailPlan.browsableLibraries(entries)
        let navigation = library.viewer.navigation
        let layout = navigation.libraryLayout
        var items: [String: Shortcut] = [:]
        func add(_ key: String, _ name: Text, _ symbol: String, _ rows: [Row]) {
            guard !rows.isEmpty else { return }
            let custom = layout.customName(for: key, homeVisibility: library.home.visibility)
            items[key] = Shortcut(id: key, title: custom.map { Text(verbatim: $0) } ?? name, symbol: symbol, rows: rows)
        }
        let hasVideoSource = owners.contains { $0.provider.kind != .subsonic }
        if hasVideoSource || music.isEmpty {
            add(Key.homeKey, Text("Home"), "house", [.init(id: .home)])
        }
        if hasVideoSource {
            add(Key.searchKey, Text("Search"), "magnifyingglass", [.init(id: .search)])
            if !library.downloadSources.isEmpty {
                add(Key.downloadsKey, Text("Downloads"), "arrow.down.circle", [.init(id: .downloads)])
            }
            if library.hasWatchlist {
                add(Key.watchlistKey, Text(HomeGlobalRow.watchlist.title), "bookmark", [.init(id: .watchlist)])
            }
            let live = library.liveTVAccounts
            add(Key.liveTVKey, Text("Live TV"), "antenna.radiowaves.left.and.right", live.map { owner in
                Row(id: .live(owner.account.id), title: live.count > 1
                    ? Text(verbatim: owner.sourceLabel) : nil)
            })
        }
        let showLibrarySource = Set(entries.map(\.accountID)).count > 1
        func row(_ entry: AggregatedLibrary, title: Text? = nil) -> Row {
            Row(id: .library(entry.accountID, entry.library.id), title: title,
                source: showLibrarySource ? "\(entry.serverName) · \(entry.accountName)" : nil)
        }
        let musicTitle = music.count == 1 ? music[0].library.displayName : Text("Music")
        add(Key.musicKey, musicTitle, "music.note", music.map {
            row($0, title: music.count > 1 ? $0.library.displayName : nil)
        })
        if video.count > 1 {
            add(Key.allLibrariesKey, Text(AllLibrariesBrowse.title), "square.stack.3d.up", [.init(id: .allLibraries)])
        }
        for entry in video {
            add(entry.key, entry.library.displayName, entry.library.navigationSymbolName, [row(entry)])
        }

        // Keep the Mac's existing Watchlist, Live TV and trailing music libraries.
        // Library shortcuts opt in just like iPad; Settings stays in the footer.
        var keys = NavigationDestinationDefaults.iOS(visibleLibraries: video).filter { items[$0] != nil }
        if !music.isEmpty { keys.append(Key.musicKey) }
        let hidden = NavigationDestinationDefaults.iOSAutomaticallyHiddenKeys(available: keys)
            .subtracting([Key.watchlistKey, Key.liveTVKey])
        var sections = navigation.librarySections(available: keys, automaticallyHiddenKeys: hidden)
        // A synced arrangement can contain only destinations unavailable on this Mac.
        // Don't write that temporary fallback into the profile.
        if sections.enabled.isEmpty, let first = keys.first {
            sections = OrderedVisibilityList.enabling(first, in: sections)
        }
        self.navigation = navigation
        libraries = video
        shortcuts = items
        available = keys
        automaticallyHidden = hidden
        self.sections = sections
        var visible = sections.enabled.compactMap { items[$0] }
        // A Home tile or a music link can open content without pinning its shortcut.
        if let explicit, let item = sections.disabled.compactMap({ items[$0] }).first(where: {
            $0.rows.contains { $0.id == explicit }
        }) {
            visible.append(item)
        }
        self.visible = visible
    }

    var destinations: [Destination] { visible.flatMap { $0.rows.map(\.id) } }
    var availableDestinations: Set<Destination> { Set(shortcuts.values.flatMap { $0.rows.map(\.id) }) }

    func shortcut(for destination: Destination) -> Shortcut? {
        shortcuts.values.first { $0.rows.contains { $0.id == destination } }
    }

    func resolvedSelection(_ selected: Destination?) -> Destination {
        let choices = destinations
        if let selected, choices.contains(selected) { return selected }
        return choices.first ?? .home
    }

    func apply(_ action: OrderedVisibilityList.Action, to key: String) {
        let live = navigation.librarySections(available: available, automaticallyHiddenKeys: automaticallyHidden)
        guard let edit = OrderedVisibilityList.applying(action, to: key, in: live),
              !edit.sections.enabled.isEmpty else { return }
        navigation.applyLibrarySections(edit.sections, available: available, automaticallyHiddenKeys: automaticallyHidden)
    }

    func move(from offsets: IndexSet, to destination: Int) {
        guard offsets.allSatisfy(sections.enabled.indices.contains), destination <= sections.enabled.count else { return }
        let next = OrderedVisibilityList.moving(fromOffsets: offsets, toOffset: destination, in: sections)
        guard next != sections, !next.enabled.isEmpty else { return }
        navigation.applyLibrarySections(next, available: available, automaticallyHiddenKeys: automaticallyHidden)
    }

    @discardableResult
    func move(_ key: String, to target: String, session: MacSession, library: MacLibrary) -> Bool {
        guard MacNavigationSettings.canEdit(session), session.library === library,
              library.viewer.navigation === navigation, MacNavigationPlan(library: library).sections == sections,
              key != target, let from = sections.enabled.firstIndex(of: key),
              let to = sections.enabled.firstIndex(of: target) else { return false }
        move(from: IndexSet(integer: from), to: from < to ? to + 1 : to)
        return true
    }
}

struct MacNavigationSettings: View {
    let session: MacSession

    static func canEdit(_ session: MacSession) -> Bool {
        guard !session.switchingProfile, let library = session.library, library.active else { return false }
        return session.viewer === library.viewer && session.activeProfile?.id == library.profileID
    }

    var body: some View {
        Form {
            if let viewer = session.viewer, viewer.discovery?.authorized == true {
                @Bindable var navigation = viewer.navigation
                Toggle("Show Discover in Search", isOn: $navigation.showsDiscoverInSearch)
                    .toggleStyle(MacSettingsSwitchStyle())
                    .macSetting("discover-in-search")
            }
            if Self.canEdit(session), let library = session.library {
                if Bundle.main.bundleIdentifier == "com.thatcube.Plozz.Mac" {
                    @Bindable var viewer = library.viewer
                    Picker("Page Motion", selection: $viewer.pageMotion) {
                        Text("A · Dissolve").tag(MacPageMotion.dissolve)
                        Text("B · Lift").tag(MacPageMotion.lift)
                        Text("C · Glide").tag(MacPageMotion.glide)
                    }
                    .pickerStyle(.menu)
                }
                MacNavigationEditor(session: session, library: library, plan: MacNavigationPlan(library: library))
                    .id(ObjectIdentifier(library.viewer.navigation))
            }
        }
    }
}

private struct MacNavigationEditor: View {
    let session: MacSession
    let library: MacLibrary
    let plan: MacNavigationPlan
    @State private var reorder = MacNavigationReorder()
    @State private var renaming: MacNavigationPlan.Shortcut?
    @State private var name = ""
    @State private var resetting = false

    var body: some View {
        Group {
            MacSettingsSection(title: "Show in Sidebar", systemImage: "sidebar.left") {
                VStack(spacing: 0) {
                    ForEach(reorder.displayed(plan.visible)) { item in
                        row(item, enabled: true)
                            .padding(.vertical, 7)
                            .opacity(reorder.lift?.key == item.id ? 0 : 1)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                                reorder.settingsFrames[item.id] = $0
                            }
                            .overlay(alignment: .bottom) {
                                if item.id != plan.visible.last?.id && reorder.lift == nil { Divider() }
                            }
                    }
                }
                .modifier(MacNavigationLift(reorder: reorder, plan: plan) { item in
                    row(item, enabled: true)
                })
            }
            .macSetting("navigation-order")
            if !plan.sections.disabled.isEmpty {
                MacSettingsSection(title: "Hidden", systemImage: "eye.slash") {
                    ForEach(plan.sections.disabled, id: \.self) { key in
                        if let item = plan.shortcuts[key] { row(item, enabled: false) }
                    }
                }
            }
            Section {
                Button("Reset Navigation", role: .destructive) { resetting = true }
                    .confirmationDialog("Reset navigation order and visibility?", isPresented: $resetting,
                                        titleVisibility: .visible) {
                        Button("Reset Navigation", role: .destructive) {
                            if isCurrent { plan.navigation.resetLibraryLayout() }
                        }
                    }
            }
        }
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { item in
            TextField("Name", text: $name, prompt: item.title)
                .accessibilityIdentifier("navigation-name-input")
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                guard isCurrent, MacNavigationPlan(library: library).shortcuts[item.id] != nil else { return }
                plan.navigation.renameDestination(item.id, to: name, homeVisibility: library.home)
            }
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("navigation-name-save")
        } message: { _ in
            Text("Leave the name blank to restore the default.")
        }
    }

    private var isCurrent: Bool {
        MacNavigationSettings.canEdit(session) && session.library === library && library.viewer.navigation === plan.navigation
    }

    private func row(_ item: MacNavigationPlan.Shortcut, enabled: Bool) -> some View {
        let key = item.id
        let first = plan.sections.enabled.first == key
        let last = plan.sections.enabled.last == key
        func move(_ action: OrderedVisibilityList.Action) {
            guard isCurrent else { return }
            MacNavigationPlan(library: library).apply(action, to: key)
        }
        @ViewBuilder func reorderActions() -> some View {
            if enabled && !first { Button("Move Up") { move(.moveUp) } }
            if enabled && !last { Button("Move Down") { move(.moveDown) } }
        }
        return HStack(spacing: 10) {
            if enabled && plan.sections.enabled.count > 1 {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(.rect)
                    .overlay {
                        MacNavigationGrip(reorder: reorder, key: key, plan: plan) { target in
                            plan.move(key, to: target, session: session, library: library)
                        }
                    }
                    .help("Drag to reorder")
                    .accessibilityHidden(true)
            }
            Toggle(isOn: Binding(get: { enabled }, set: { move($0 ? .show : .hide) })) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        item.title
                        if item.rows.count == 1, let source = item.rows.first?.source {
                            Text(verbatim: source).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                } icon: { Image(systemName: item.symbol) }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(enabled && plan.sections.enabled.count == 1)
            .accessibilityIdentifier("navigation-visible-\(key)")
            .accessibilityActions { reorderActions() }
            Button("Rename", systemImage: "pencil") {
                name = plan.navigation.libraryLayout.customName(for: key, homeVisibility: library.home.visibility) ?? ""
                renaming = item
            }
            .labelStyle(.iconOnly).help("Rename").accessibilityHint(item.title)
        }
        .contentShape(.rect)
        .contextMenu { reorderActions() }
    }
}
#endif
