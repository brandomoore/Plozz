#if os(macOS)
import AppKit
import CoreModels
import CoreNetworking
import DiscoveryBrowseKit
import EnginePlozzigenMac
import FeatureLiveTVCore
import FeatureSearchCore
import HeroKit
import HomeBrowseKit
import MetadataKit
import PlaybackSelectionKit
import SeerService
import SharedRendering
import SwiftUI
import TrackerSettingsUI

struct MacProfilePicker: View {
    @Environment(MacSession.self) private var session

    var body: some View {
        Picker("Profile", selection: Binding(get: { session.profileID }, set: { session.select(profile: $0) })) {
            ForEach(session.selectableProfiles, id: \.id) { profile in
                Label { Text(verbatim: profile.name) } icon: {
                    MacProfileAvatar.menuImage(for: profile, photo: session.portraits[profile])
                }.tag(profile.id)
            }
        }
    }
}

struct MacTitleRoute: Hashable {
    let item: MediaItem
    var playlistOrigin: VideoPlaylistPlaybackOrigin?
    var opensSeries = false
    var homeOpening: MacHeroOpening?
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item.stablePresentationID == rhs.item.stablePresentationID && lhs.item.kind == rhs.item.kind
            && lhs.playlistOrigin == rhs.playlistOrigin && lhs.opensSeries == rhs.opensSeries
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(item.stablePresentationID)
        hasher.combine(item.kind)
        hasher.combine(playlistOrigin)
        hasher.combine(opensSeries)
    }
}

extension Binding {
    /// Animate user navigation only. Access changes and profile resets use the original binding.
    func macPageSelection(reduceMotion: Bool) -> Self {
        animation(reduceMotion ? nil : .easeInOut(duration: 0.18))
    }
}

struct MacBrowser: View {
    enum Destination: Hashable {
        case home, search, watchlist, live(String), downloads, allLibraries, library(String, String)
    }

    let library: MacLibrary
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection: Destination = .home
    @State private var temporary: Destination?
    @State private var stackID = UUID()
    @State private var sidebar: MacSidebarPresentation
    @State private var musicInset: CGFloat = 0
    @State private var paths: [Destination: NavigationPath] = [:]
    @State private var pendingHeroStack: UUID?
    @State private var sharesHomeHero = false
    @State private var heroScroll = MacHeroScroll()
    @State private var search = MacSearchState()
    @State private var addingProfile = false
    @State private var managingProfiles = false
    @State private var editingProfile: Profile?
    private enum PINAction: Int, Identifiable {
        case create, change, remove
        var id: Int { rawValue }
    }
    @State private var pinAction: PINAction?
    @State private var plexSelection: (PlexHomeUser, Account)?
    @State private var signingOut = false
    @State private var removingEverywhere = false

    init(library: MacLibrary, sidebar: MacSidebarPresentation? = nil) {
        self.library = library
        _sidebar = State(initialValue: sidebar ?? MacSidebarPresentation())
    }

    var body: some View {
        let plan = MacNavigationPlan(library: library, including: temporary)
        let current = plan.resolvedSelection(selection)
        let activation = stackID
        // A path change can precede the native destination by a layout pass.
        // Keep Home painted until the title page mounts, not until its data loads.
        let openingHero = current == .home && pendingHeroStack == activation && paths[.home]?.count == 1
        let presentedDepth = openingHero ? 0 : paths[current]?.count ?? 0
        let page = Binding<Destination?>(get: { current }, set: { next, transaction in
            guard activation == stackID, let next, selection != next, let item = plan.shortcut(for: next) else { return }
            withTransaction(transaction) {
                stackID = UUID()
                temporary = plan.sections.disabled.contains(item.id) ? next : nil
                selection = next
            }
        }).macPageSelection(reduceMotion: reduceMotion)
        let rows = MacNavigationSidebar(library: library, plan: plan, page: page)
            .listStyle(.plain)
            .contentMargins(.top, 0, for: .scrollContent)
            .foregroundStyle(palette.primaryText)
            .tint(palette.accent)
            .macBrowseSidebar {
                let profile = session.roster.first { $0.id == session.profileID }
                let profileMenu = Menu {
                    if session.selectableProfiles.count > 1 {
                        MacProfilePicker()
                            .disabled(session.player != nil)
                    }
                    if profile?.lock != nil || library.plexGrant != nil {
                        Button("Lock Profile", action: session.lockCurrentProfile).disabled(session.player != nil)
                    }
                    if session.canManageProfiles {
                        if plan.shortcut(for: .home) != nil {
                            Button("Edit Home", systemImage: "rectangle.grid.1x2") {
                                if session.canEditHome(in: library) { library.editHomeRequested = true }
                            }
                            .disabled(!session.canEditHome(in: library))
                        }
                        Group {
                            Button("Edit Profile") { editingProfile = profile }
                            Button("Add Profile") { addingProfile = true }
                            Button("Manage Profiles") { managingProfiles = true }
                            if profile?.lock != nil {
                                Button { pinAction = .change } label: { Text(ProfileLockCopy.editPIN) }
                                Button { pinAction = .remove } label: { Text(ProfileLockCopy.delete) }
                            } else {
                                Button { pinAction = .create } label: { Text(ProfileLockCopy.create) }
                            }
                        }.disabled(session.player != nil)
                    }
                    Divider()
                    Picker("Server", selection: Binding(get: { library.account.id }, set: {
                        session.select(profile: session.profileID, account: $0)
                    })) {
                        ForEach(session.accounts, id: \.id) { account in
                            if let owner = library.source(account.id) {
                                Text(verbatim: owner.sourceLabel).tag(account.id)
                            }
                        }
                    }.disabled(session.player != nil)
                    if session.canManageProfiles {
                        Button("Connect a server") { session.choosingServer = true }.disabled(session.player != nil)
                        Button("Open File…") { session.importing = true }.disabled(session.player != nil)
                    }
                    if !plan.sections.disabled.isEmpty {
                        Menu("Go to") {
                            ForEach(plan.sections.disabled, id: \.self) { key in
                                if let item = plan.shortcuts[key] {
                                    ForEach(item.rows) { row in
                                        Button { page.wrappedValue = row.id } label: {
                                            MacSidebarLabel(item: item, row: row)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    Menu("Playback") {
                        @Bindable var playback = library.playback
                        Toggle("Autoplay next episode", isOn: $playback.settings.autoPlayNextEpisode)
                        Toggle("Show Skip Buttons", isOn: Binding(
                            get: { playback.settings.skipMarkersEnabled },
                            set: { playback.settings.setSkipMarkersEnabled($0) }
                        ))
                    }
                    if !library.downloadSources.isEmpty && OfflineMode.shared.isAvailable {
                        Button("Offline Mode", systemImage: "wifi.slash") { session.setOfflineMode(true) }
                            .disabled(session.player != nil || session.busy)
                    }
                    SettingsLink()
                    if session.canManageProfiles {
                        Divider()
                        Button("Sign Out") { signingOut = true }.disabled(session.player != nil)
                    }
                } label: {
                    Label {
                        Text(verbatim: profile?.name ?? library.account.userName)
                            .font(.headline)
                    } icon: {
                        if let profile { MacProfileAvatar.menuImage(for: profile, photo: session.portraits[profile]) }
                        else { Image(systemName: "person.crop.circle") }
                    }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .help("Profile and server")
                HStack(spacing: 8) {
                    profileMenu
                        .frame(maxWidth: .infinity, alignment: .leading)
                    SettingsLink {
                        Label("Settings", systemImage: "gearshape")
                            .labelStyle(.iconOnly)
                            .font(.title3)
                            .frame(width: MacPageLayout.headerHeight, height: MacPageLayout.headerHeight)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.borderless)
                    .help("Settings")
                }
                .controlSize(.large)
                .padding(.leading, 14)
                .padding(.trailing, 10)
                .padding(.vertical, 6)
            }
        let navigation = rows
            .padding(.top, MacSidebarHeader.height)
            .macContentScheme()
        let pop: () -> Bool = {
            guard activation == stackID, selection == current, paths[current]?.isEmpty == false else { return false }
            paths[current]?.removeLast()
            return true
        }
        let browser = MacSidebarSplit(presentation: sidebar, navigation: navigation) {
            let path = Binding(get: { paths[current] ?? NavigationPath() }, set: { path in
                // An outgoing stack can still publish an empty path after a rapid return to the same tab.
                guard stackID == activation, selection == current, path != (paths[current] ?? NavigationPath()) else { return }
                paths[current] = path
            })
            NavigationStack(path: path) {
                Group {
                    switch current {
                    case .home:
                        MacHome(library: library, obscured: presentedDepth > 0 || editingProfile != nil
                                || addingProfile || managingProfiles || signingOut || pinAction != nil, openDetails: { item in
                            paths[.home, default: NavigationPath()].append(MacTitleRoute(item: item, opensSeries: true))
                        }) { entry in
                            page.wrappedValue = .library(entry.accountID, entry.library.id)
                        }
                        .environment(\.macHeroScroll, heroScroll)
                        .environment(\.macOpenHomeHero, { item, opening in
                            guard activation == stackID, selection == .home, paths[.home]?.isEmpty != false else { return }
                            pendingHeroStack = activation
                            sharesHomeHero = true
                            paths[.home, default: NavigationPath()].append(
                                MacTitleRoute(item: item, opensSeries: true, homeOpening: opening)
                            )
                        })
                    case .search: MacSearch(library: library, search: search)
                    case .watchlist: MacWatchlist(library: library)
                    case .downloads:
                        if let downloads = library.downloadSources.first {
                            MacDownloadsView(downloads: downloads)
                        }
                    case .allLibraries:
                        MacAllLibraries(library: library, entries: plan.libraries)
                            .id(plan.libraries)
                    case .live(let accountID):
                        if let owner = library.source(accountID), let source = owner.provider as? any ServerLiveTVProviding,
                           owner.liveTV?.supportsPlayback == true {
                            MacLiveTV(owner: owner, catalog: library.liveCatalog,
                                      pageSize: source.usesPerChannelLiveTVGuide ? 8 : 30)
                        } else {
                            ContentUnavailableView("Server unavailable", systemImage: "externaldrive.badge.xmark")
                        }
                    case .library(let accountID, let id):
                        if let owner = library.source(accountID), owner.authorized,
                           let section = library.visibleLibraries(of: owner).first(where: { $0.id == id }) {
                            if section.isMusic, let music = owner.provider as? any MusicProvider {
                                MacMusic(provider: music, accountID: accountID, section: section)
                            } else {
                                MacSection(owner: owner, section: section)
                            }
                        } else {
                            ContentUnavailableView("Library unavailable", systemImage: "externaldrive.badge.xmark")
                        }
                    }
                }
                // AppKit can expose the retained root during split-view resizing.
                // Keep its scroll state, but only the current page may paint or receive input.
                .opacity(presentedDepth == 0 ? 1 : 0)
                .allowsHitTesting(path.wrappedValue.isEmpty)
                .accessibilityHidden(!path.wrappedValue.isEmpty)
                .navigationDestination(for: MacMusicRoute.self) { route in
                    MacLinkedMusicPage(route: route)
                }
                .navigationDestination(for: MacTitleRoute.self) { route in
                    titleDestination(route, path: path)
                        .onAppear {
                            if pendingHeroStack == activation { pendingHeroStack = nil }
                        }
                }
                .navigationDestination(for: MacPersonRoute.self) { route in
                    MacPersonDetail(library: library, route: route)
                }
                .navigationDestination(for: MacDiscoverRoute.self) { route in
                    MacDiscoverDestination(library: library, route: route)
                        .environment(\.macBrowserPath, path)
                }
                .navigationDestination(for: HomeRowBrowseModel.self) { model in
                    MacTagGrid(library: library, model: model)
                }
                .navigationDestination(for: MacHomeBrowseRoute.self) { route in
                    MacHomeBrowseDestination(library: library, route: route)
                }
                .navigationDestination(for: MacRailRoute.self) { route in
                    route.destination(in: library)
                }
            }
            .environment(\.macBrowserPath, path)
            .navigationBarBackButtonHidden(sidebar.columns == .detailOnly)
            .macContentScheme()
            .safeAreaPadding(.bottom, musicInset)
            .environment(sidebar)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sidebar.layoutDetail($0) }
            .id(current)
            .id(activation)
            .transition(.opacity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background {
            MacPageBackground()
            MacPageTransition(stack: activation, depth: presentedDepth,
                              sharesHomeHero: current == .home && sharesHomeHero, heroScroll: heroScroll)
            Button("Toggle Sidebar") { sidebar.toggle(reduceMotion: reduceMotion) }
                .keyboardShortcut("s", modifiers: [.control, .command])
                .frame(width: 0, height: 0).clipped().accessibilityHidden(true).allowsHitTesting(false)
        }
        // Keep the dock outside the keyed stacks so navigation never replaces the active timeline.
        .overlay(alignment: .bottomTrailing) {
            MacSidebarDock(sidebar: sidebar)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { musicInset = $0 }
        }
        .modifier(MacSidebarPeek(presentation: sidebar, sidebar: navigation,
                                 showsSearch: current == .search && paths[.search]?.isEmpty != false,
                                 search: search, prompt: library.searchPrompt,
                                 back: paths[current]?.isEmpty == false ? { _ = pop() } : nil))

        // The native column and temporary overlay share a single presentation and discovery lifetime.
        let presented = browser.sheet(item: $pinAction) { action in
            MacProfilePIN(request: nil, editing: action != .create, removing: action == .remove)
                .environment(session)
        }
        .sheet(item: $editingProfile) { profile in
            MacProfileEditor(profile: profile) { editingProfile = nil }
                .environment(session).padding(24).frame(width: 648)
        }
        .sheet(isPresented: $managingProfiles, onDismiss: {
            guard let (user, source) = plexSelection, session.library === library else { return }
            plexSelection = nil
            do { try session.addPlexProfile(user, from: source) }
            catch { session.failure = "Couldn’t add this profile." }
        }) {
            MacProfileManagement(session: session) { plexSelection = ($0, $1) }
        }
        .sheet(isPresented: $addingProfile) { MacNewProfile(session: session) }
        .confirmationDialog("Sign out of this account for all profiles?", isPresented: $signingOut, titleVisibility: .visible) {
            if session.cloud.enabled && session.canManageSync {
                Button("This Device Only", role: .destructive) { session.disconnect() }
                Button("All Devices", role: .destructive) { removingEverywhere = true }
            } else {
                Button("Sign Out", role: .destructive) { session.disconnect() }
            }
        }
        .confirmationDialog("Remove this account from all devices?", isPresented: $removingEverywhere,
                            titleVisibility: .visible) {
            Button("Remove from All Devices", role: .destructive) {
                guard session.library === library else { return }
                session.disconnect(everywhere: true)
            }
        }
        .task(id: library.liveTVRevision) { await library.discoverLiveTV() }
        .onReceive(NotificationCenter.default.publisher(for: .plozzLiveTVPortableStateDidApply)
            .receive(on: DispatchQueue.main)) { notification in
            guard session.library === library, notification.object as? String == library.profileID else { return }
            library.liveCatalog.model.reloadPreferences()
            session.recheckLiveTVAccess()
        }
        .onReceive(NotificationCenter.default.publisher(for: .plozzLiveTVPortableStateDidChange)
            .receive(on: DispatchQueue.main)) { notification in
            guard session.library === library, notification.object as? String == library.profileID else { return }
            session.recheckLiveTVAccess()
        }
        .onReceive(NotificationCenter.default.publisher(for: .plozzLiveTVPreferencesDidChange)
            .receive(on: DispatchQueue.main)) { notification in
            guard session.library === library,
                  library.liveCatalog.acceptsPreferencesChange(notification) else { return }
            library.liveCatalog.model.reloadPreferences()
        }
        presented.background {
            MacBrowseEscape(session: session, dismissPeek: {
                guard sidebar.isPeeking else { return false }
                sidebar.dismissPeek()
                return true
            }, pop: pop)
        }
        .task(id: session.mediaLinks.widgetRequest(in: session)) {
            guard let tap = session.mediaLinks.widgetRequest(in: session) else { return }
            let destination = current
            let count = paths[destination]?.count
            await session.mediaLinks.resolveWidget(tap, in: session, isCurrent: {
                current == destination && paths[destination]?.count == count
            }) { item in
                paths[destination, default: NavigationPath()].append(MacTitleRoute(item: item))
            }
        }
        .task(id: session.mediaLinks.request?.id) { [request = session.mediaLinks.request] in
            guard let request, request === session.mediaLinks.request else { return }
            let destination = current
            let activation = stackID
            let count = paths[destination]?.count
            await session.mediaLinks.resolve(in: session, isCurrent: {
                stackID == activation && library === session.library && paths[destination]?.count == count
            }) { item in
                paths[destination, default: NavigationPath()].append(MacTitleRoute(item: item))
            }
        }
        .onChange(of: stackID) { session.mediaLinks.cancel() }
        .onChange(of: library.editHomeRequested, initial: true) { _, requested in
            guard requested else { return }
            guard session.canEditHome(in: library), plan.shortcut(for: .home) != nil else {
                library.editHomeRequested = false
                return
            }
            if paths[.home]?.isEmpty == false { paths[.home] = nil }
            page.wrappedValue = .home
        }
        .onChange(of: paths[.home]?.isEmpty != false) { _, atHome in
            if atHome {
                pendingHeroStack = nil
                sharesHomeHero = false
            }
        }
        .onChange(of: session.voice.search?.id, initial: true) { _, _ in
            guard let request = session.voice.search else { return }
            session.voice.search = nil
            guard session.library === library, session.authorizesLinks(to: library),
                  request.scope == session.linkContext.scope, session.linkContext.ready else { return }
            paths[.search] = nil
            search.query = request.term
            page.wrappedValue = .search
        }
        .task(id: session.downloadPresentationID) {
            guard !Task.isCancelled, !session.offlineMode, let path = session.claimDownloadPath(in: library) else { return }
            paths[.downloads] = path
            stackID = UUID()
            temporary = .downloads
            selection = .downloads
        }
        .onChange(of: session.musicNavigation) { _, route in
            guard let route else { return }
            session.musicNavigation = nil
            guard route.scope(in: session) != nil else { return }
            let destination = Destination.library(route.accountID, route.sectionID)
            paths[destination, default: NavigationPath()].append(route)
            page.wrappedValue = destination
        }
        .onChange(of: library.home.visibility.disabledKeys) {
            paths[.search] = nil
            search.invalidate()
        }
        .onChange(of: plan.destinations, initial: true) { _, destinations in
            if activation == stackID, !destinations.contains(selection) {
                stackID = UUID()
                temporary = nil
                selection = plan.resolvedSelection(selection)
            }
        }
        .onChange(of: plan.sections.enabled) { _, enabled in
            if let temporary, let item = plan.shortcut(for: temporary), enabled.contains(item.id) {
                self.temporary = nil
            }
        }
        .onChange(of: Set(plan.libraries.map(\.key))) { paths[.allLibraries] = nil }
        .onChange(of: plan.availableDestinations) { _, available in
            paths = paths.filter { available.contains($0.key) }
        }
        .onChange(of: [library.home.visibility.intent.separatesNextUp, library.home.visibility.intent.mergesNextUpRows,
                       library.home.visibility.hideWatchedRecentlyAdded]) { _, _ in library.revision = UUID() }
    }

    @ViewBuilder private func titleDestination(_ route: MacTitleRoute, path: Binding<NavigationPath>) -> some View {
        let item = route.item
        if let owner = library.source(item.sourceAccountID), owner.authorized,
           item.editionOpeningSource == nil || library.discoveryScope.allows(accountID: owner.account.id, libraryID: item.libraryID) {
            if item.kind == .folder, owner.provider is any MediaFileBrowsing {
                MacSection(owner: owner, section: MediaLibrary(
                    id: item.id, title: item.title, kind: .folder, sourceAccountID: owner.account.id
                ))
            } else if item.kind == .playlist {
                MacVideoPlaylistMembers(owner: owner, playlist: item)
            } else if item.kind == .collection {
                MacSectionPage(owner: owner, section: .init(id: item.id, title: item.title, kind: .collection,
                                                          sourceAccountID: owner.account.id),
                               request: .init(), mode: .titles, collectionMembers: true, clearFilters: {})
                    .id(item.stablePresentationID)
            } else {
                MacSourceDetail(root: library, owner: owner, item: item, opensSeries: route.opensSeries)
                    .environment(sidebar)
                    .environment(\.macOpeningHero, route.homeOpening)
                    .environment(\.macHeroScroll, route.homeOpening == nil ? nil : heroScroll)
                    .environment(\.macBrowserPath, path)
                    .environment(\.macPlaylistOrigin, route.playlistOrigin)
            }
        } else {
            ContentUnavailableView("Server unavailable", systemImage: "externaldrive.badge.xmark")
        }
    }
}

private struct MacNavigationSidebar: View {
    let library: MacLibrary
    let plan: MacNavigationPlan
    let page: Binding<MacBrowser.Destination?>
    @Environment(MacSession.self) private var session
    @State private var reorder = MacNavigationReorder()

    var body: some View {
        let editable = MacNavigationSettings.canEdit(session) && session.library === library && plan.sections.enabled.count > 1
        return List(selection: page) {
            ForEach(reorder.displayed(plan.visible, id: \.id)) { item in
                if item.showsHeader {
                    Section {
                        ForEach(item.rows) { row in
                            shortcut(item, row: row, editable: editable)
                        }
                    } header: {
                        item.title.font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            .opacity(reorder.lift?.key == item.id ? 0 : 1)
                    }
                } else {
                    ForEach(item.rows) { row in
                        shortcut(item, row: row, editable: editable)
                    }
                }
            }
        }
        .modifier(MacRowLift(reorder: reorder) { key in
            if let item = plan.shortcuts[key] { liftedShortcut(item) }
        })
        .onChange(of: plan.sections) { reorder.cancel() }
        .onChange(of: ObjectIdentifier(plan.navigation)) { reorder.cancel() }
        .onChange(of: editable) { if !editable { reorder.cancel() } }
    }

    private func liftedShortcut(_ item: MacNavigationPlan.Shortcut) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if item.showsHeader {
                item.title.font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .frame(maxHeight: .infinity)
            }
            ForEach(item.rows) { row in
                MacSidebarLabel(item: item, row: row)
                    .labelStyle(MacSidebarLabelStyle())
                    .fontWeight(row.id == page.wrappedValue ? .semibold : .regular)
                    .padding(.vertical, item.rows.count > 1 ? 4 : 0)
                    .frame(minHeight: item.rows.count > 1 ? MacPageLayout.sidebarRowHeight + 8 : nil)
            }
        }
    }

    private func shortcut(_ item: MacNavigationPlan.Shortcut, row: MacNavigationPlan.Row, editable: Bool) -> some View {
        MacSidebarRow(item: item, row: row, selected: page.wrappedValue == row.id, dragging: reorder.lift != nil)
            .opacity(reorder.lift?.key == item.id ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                reorder.sidebarFrames[row.id] = $0
            }
            .overlay {
                if editable && plan.sections.enabled.contains(item.id) {
                    MacReorderGrip(reorder: reorder, key: item.id, select: { page.wrappedValue = row.id }) { grip in
                        reorder.begin(key: item.id, plan: plan, grip: grip, destination: row.id)
                    } commit: { target in
                        plan.move(item.id, to: target, session: session, library: library)
                    }
                    .padding(.horizontal, -6)
                }
            }
            .tag(row.id)
            .listRowInsets(.init(top: 2, leading: 6, bottom: 2, trailing: 6))
            .listRowSeparator(.hidden)
            .accessibilityActions {
                if editable, let index = plan.sections.enabled.firstIndex(of: item.id) {
                    if index > 0 {
                        Button("Move Up") {
                            plan.move(item.id, to: plan.sections.enabled[index - 1], session: session, library: library)
                        }
                    }
                    if index + 1 < plan.sections.enabled.count {
                        Button("Move Down") {
                            plan.move(item.id, to: plan.sections.enabled[index + 1], session: session, library: library)
                        }
                    }
                }
            }
    }
}

private struct MacSidebarRow: View {
    let item: MacNavigationPlan.Shortcut
    let row: MacNavigationPlan.Row
    let selected: Bool
    let dragging: Bool
    @State private var hovered = false
    @Environment(\.themePalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let highlighted = hovered && !dragging
        let opacity = selected ? (highlighted ? 0.16 : 0.12) : (highlighted ? 0.07 : 0)
        MacSidebarLabel(item: item, row: row)
            .labelStyle(MacSidebarLabelStyle())
            .fontWeight(selected ? .semibold : .regular)
            .frame(maxWidth: .infinity, minHeight: MacPageLayout.sidebarRowHeight, alignment: .leading)
            .padding(.vertical, 2)
            .contentShape(.rect)
            .background {
                RoundedRectangle(cornerRadius: 9)
                    .fill(palette.primaryText.opacity(contrast == .increased ? opacity * 1.8 : opacity))
                    .padding(.horizontal, -6)
                if selected { MacSidebarSelectionStyle() }
            }
            .onHover { hovered = $0 }
            .help(row.title ?? item.title)
    }
}

private struct MacSidebarLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 7) {
            configuration.icon.frame(width: 18)
            configuration.title
        }
        .font(.body)
        .imageScale(.medium)
    }
}

private struct MacSidebarLabel: View {
    let item: MacNavigationPlan.Shortcut
    let row: MacNavigationPlan.Row
    @Environment(\.themePalette) private var palette

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                (row.title ?? item.title).foregroundStyle(palette.primaryText)
                if let source = row.source {
                    Text(verbatim: source).font(.caption).foregroundStyle(palette.secondaryText)
                }
            }
        } icon: { Image(systemName: item.symbol).foregroundStyle(palette.primaryText) }
    }
}

private struct MacAllLibraries: View {
    let library: MacLibrary
    let entries: [AggregatedLibrary]
    @Environment(MacSession.self) private var session
    @Environment(\.locale) private var locale
    @State private var model: HomeRowBrowseModel?

    var body: some View {
        let heading = library.allLibrariesHeading(locale: locale)
        Group {
            if let model { MacRowGrid(library: library, model: model).id(model.id) }
            else {
                VStack(alignment: .leading, spacing: MacPageLayout.spacing) {
                    MacPageHeader(Text(verbatim: heading))
                    MacPosterGridLoading()
                }
                .padding(.vertical, MacPageLayout.verticalInset)
            }
        }
        .task(id: heading) {
            if let model, model.scopeIsCurrent, model.title == heading { return }
            model = library.allLibrariesGrid(locale: locale, entries: entries, session: session)
        }
    }
}

extension MacLibrary {
    fileprivate func allLibrariesHeading(locale: Locale) -> String {
        viewer.navigation.libraryLayout.customNames[NavigationLibraryLayout.allLibrariesKey]
            ?? AllLibrariesBrowse.title.macString(locale: locale)
    }

    func allLibrariesGrid(locale: Locale, entries: [AggregatedLibrary], session: MacSession) -> HomeRowBrowseModel {
        let ids = Set(entries.map(\.accountID))
        let isCurrent: @MainActor @Sendable () -> Bool = { [weak self, weak session] in
            guard let self, let session, session.library === self, !session.switchingProfile,
                  session.profileID == profileID, ids.allSatisfy({ self.source($0)?.authorized == true })
            else { return false }
            return NavigationRailPlan.browsableLibraries(navigationLibraries) == entries
        }
        let provider = resolveAllLibrariesBrowse(
            libraries: entries, in: customRowAccounts, identitySources: homeIdentitySources,
            identityRevision: trackers?.identityIndex.identityRevisionProvider ?? { @Sendable in 0 }
        )
        let grid = HomeRowBrowseModel(title: allLibrariesHeading(locale: locale), loaders: [{ start, limit in
            guard await isCurrent() else { throw CancellationError() }
            guard let provider else { throw AppError.notFound }
            let page = try await provider.items(in: AllLibrariesBrowse.containerID, kind: .unknown,
                                                page: .init(startIndex: start, limit: limit))
            return try HomeRowPage(page)
        }], isCurrent: isCurrent)
        for id in ids { source(id)?.rowBrowsers.add(grid) }
        return grid
    }
}

struct MacLiveTV: View {
    let owner: MacLibrary
    let catalog: MacLiveCatalog
    let pageSize: Int
    var choose: ((HomeLiveTVRoute) -> Void)?
    private typealias Filter = LiveTVPrototypeModel.ChannelList
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette
    @State private var selection: HomeLiveTVRoute?
    @State private var usesColumns = false
    @State private var sourceID: String?
    @State private var results: (request: ChannelRequest, ids: [String])?
    @State private var filter = Filter.all
    @State private var query = ""
    @State private var failure: LocalizedStringResource?
    @State private var page = 0
    @State private var reload: UUID?
    @State private var refreshing = false
    @State private var guideFailure = false
    @State private var displayedGuide: GuideRequest?
    @State private var generation = UUID()
    @State private var forcedGeneration: UUID?

    private struct ChannelRequest: Equatable {
        let sourceID: String?
        let revision: Int
        let filter: Filter
        let query: String
    }

    private struct GuideRequest: Equatable {
        let generation: UUID
        let ids: [String]
    }

    private var channelFilter: some View {
        Menu {
            Picker("Channels", selection: $filter) {
                Text("All channels").tag(Filter.all)
                Text("Favorites").tag(Filter.favorites)
                Text("Recent").tag(Filter.recent)
                Text("Hidden").tag(Filter.hidden)
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            switch filter {
            case .all: Label("All channels", systemImage: "line.3.horizontal.decrease")
            case .favorites: Label("Favorites", systemImage: "star")
            case .recent: Label("Recent", systemImage: "clock")
            case .hidden: Label("Hidden", systemImage: "eye.slash")
            }
        }.menuStyle(.borderlessButton).fixedSize().help("Channels")
    }

    private struct GuideNotice: View {
        let message: LocalizedStringResource
        let retry: () -> Void
        @Environment(\.themePalette) private var palette

        var body: some View {
            HStack {
                Label {
                    Text(message)
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(palette.errorText)
                }
                Spacer()
                Button("Retry", action: retry).buttonStyle(.bordered)
            }
        }
    }

    private var emptyChannels: some View {
        HStack {
            if !query.isEmpty {
                Label("No matching channels", systemImage: "magnifyingglass")
                Spacer()
                Button("Clear search") { query = "" }.buttonStyle(.borderless)
            } else {
                switch filter {
                case .all: Label("No channels available", systemImage: "tv")
                case .favorites: Label("Star a channel to add it to Favorites.", systemImage: "star")
                case .recent: Label("Channels you watch appear here.", systemImage: "clock")
                case .hidden: Label("No hidden channels", systemImage: "eye.slash")
                }
                if filter != .all {
                    Spacer()
                    Button("All channels") { filter = .all }.buttonStyle(.borderless)
                }
            }
        }
        .controlSize(.small)
    }

    var body: some View {
        let model = catalog.model
        let hidden = model.effectiveHiddenChannelIDs
        let activeSource = sourceID.flatMap { catalog.displaysGuide($0, for: owner) ? $0 : nil }
        let channels = ChannelRequest(sourceID: model.preferencesIssue == nil ? activeSource : nil,
                                      revision: model.guideChannelsRevision, filter: filter, query: query)
        let matches = results.flatMap { result in
            result.request.sourceID == channels.sourceID && result.request.filter == filter
                && result.request.query == query ? result.ids : nil
        }
        let ids = matches ?? []
        let visible = ids.dropFirst(page * pageSize).prefix(pageSize).compactMap { id -> LiveTVPrototypeChannel? in
            guard (filter == .hidden) == hidden.contains(id), let channel = model.channel(id: id),
                  channel.configuredSourceID == sourceID else { return nil }
            return channel
        }
        let request = GuideRequest(generation: generation, ids: filter == .hidden ? [] : visible.map(\.id))
        let loading = refreshing || (channels.sourceID != nil && matches == nil && failure == nil)
        let loadingGuide = owner.liveTV?.supportsGuide == true && !request.ids.isEmpty
            && displayedGuide != request && !guideFailure && failure == nil
        let source = Text(verbatim: owner.sourceLabel)
        List(selection: $selection) {
            MacPageHeader(Text("Live TV"), subtitle: source) {
                if loading || loadingGuide {
                    let status = loading ? Text("Loading channels") : Text("Loading guide")
                    ProgressView().controlSize(.small).accessibilityLabel(status).help(status)
                } else if ids.count > pageSize {
                    Text("\(page * pageSize + 1)–\(min((page + 1) * pageSize, ids.count)) of \(ids.count)")
                        .font(.callout.monospacedDigit()).foregroundStyle(palette.secondaryText)
                }
                channelFilter
            }
            .listRow()
            .selectionDisabled()
            if let failure {
                GuideNotice(message: failure) { reload = UUID() }.disabled(refreshing).selectionDisabled()
            } else if guideFailure {
                GuideNotice(message: "Couldn’t load the guide.") { reload = UUID() }.disabled(refreshing).selectionDisabled()
            }
            if let issue = model.preferencesIssue {
                GuideNotice(message: issue == .loadFailed
                    ? "Couldn’t load channel preferences." : "Couldn’t save channel preferences.") {
                    model.retryPreferences()
                }.selectionDisabled()
            } else if matches?.isEmpty == true && failure == nil && !loading {
                emptyChannels.selectionDisabled()
            }
            ForEach(visible) { channel in
                if filter == .hidden {
                    HStack(spacing: 16) {
                        Image(systemName: "eye.slash").font(.title2).foregroundStyle(palette.secondaryText)
                            .frame(width: 64, height: 46).accessibilityHidden(true)
                        MacLiveChannelRow.Station(channel: channel)
                        Spacer()
                        Button("Show channel") { model.showChannel(channel.id) }
                            .buttonStyle(.bordered)
                            .disabled(model.scanHiddenChannelIDs.contains(channel.id))
                    }.padding(.vertical, 8).selectionDisabled()
                } else if let route = catalog.route(for: channel.id) {
                    MacLiveChannelRow(channel: channel, route: route, model: model, usesColumns: usesColumns) {
                        selection = route
                        (choose ?? session.tune)(route)
                    }
                    .tag(route)
                }
            }
            .listRowInsets(MacPageLayout.listRowInsets)
        }
        .listStyle(.plain)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .tint(palette.accent)
        .onChange(of: request.ids) {
            if let selection, !request.ids.contains(selection.channelID) { self.selection = nil }
        }
        .onKeyPress(.return, phases: .down) { press in
            guard press.modifiers.isEmpty, let selection, request.ids.contains(selection.channelID),
                  selection.accountID == owner.account.id, catalog.route(for: selection.channelID) == selection else {
                return .ignored
            }
            (choose ?? session.tune)(selection)
            return .handled
        }
        .onGeometryChange(for: Bool.self) { $0.size.width - 2 * MacPageLayout.inset >= 640 } action: { usesColumns = $0 }
        .scrollContentBackground(.hidden)
        .searchable(text: $query, prompt: "Find a channel")
        .onChange(of: query) { page = 0 }
        .onChange(of: filter) { page = 0 }
        .onChange(of: model.sort) { page = 0 }
        .task(id: channels) {
            guard let id = channels.sourceID else { results = nil; return }
            do {
                let result = try await model.channelIDs(sourceID: id, list: channels.filter, query: channels.query)
                try Task.checkCancellation()
                guard channels.revision == model.guideChannelsRevision, catalog.displaysGuide(id, for: owner) else { return }
                page = min(page, max(0, result.count - 1) / pageSize)
                results = (channels, result)
            } catch is CancellationError {
                return
            } catch {
                failure = "Couldn’t load channels."
            }
        }
        .toolbar {
            if ids.count > pageSize {
                Button("Previous", systemImage: "chevron.left") { page -= 1 }.disabled(page == 0).help("Previous")
                Button("Next", systemImage: "chevron.right") { page += 1 }.disabled((page + 1) * pageSize >= ids.count).help("Next")
            }
            Button("Refresh", systemImage: refreshing ? "hourglass" : "arrow.clockwise") { reload = UUID() }
                .keyboardShortcut("r").disabled(refreshing)
                .help(refreshing ? Text("Loading channels") : Text("Refresh"))
        }
        .task(id: reload) {
            failure = nil
            refreshing = true
            defer { if !Task.isCancelled { refreshing = false } }
            do {
                let discovery = try await owner.guideDiscovery(refresh: reload != nil)
                try Task.checkCancellation()
                let provider = try owner.liveTVProvider()
                let availability = discovery.availability
                guard availability.supportsPlayback else {
                    if availability.status != .serviceUnavailable {
                        sourceID = try await catalog.guide([], for: owner, supportsGuide: false)
                    }
                    if availability.status == .permissionDenied || availability.status == .subscriptionRequired {
                        owner.liveTV = availability
                    }
                    if availability.status != .noChannels { failure = "Couldn’t load channels." }
                    return
                }
                let result = try await discovery.lineup(from: provider)
                try Task.checkCancellation()
                _ = try owner.liveTVProvider()
                sourceID = try await catalog.guide(result, for: owner, supportsGuide: availability.supportsGuide)
                owner.liveTV = availability
                page = 0
                generation = UUID()
                forcedGeneration = reload == nil ? nil : generation
            } catch {
                guard !Task.isCancelled else { return }
                discardIfUnauthorized(error)
                failure = "Couldn’t load channels."
            }
        }
        .task(id: request) {
            guideFailure = false
            guard owner.liveTV?.supportsGuide == true, !request.ids.isEmpty else { return }
            while !Task.isCancelled {
                do {
                    let force = forcedGeneration == request.generation
                    try await catalog.loadListings(request.ids, for: owner, from: .now, force: force)
                    if !Task.isCancelled && displayedGuide != request { displayedGuide = request }
                    if force && !Task.isCancelled && forcedGeneration == request.generation { forcedGeneration = nil }
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    guard !Task.isCancelled else { return }
                    discardIfUnauthorized(error)
                    guideFailure = true
                    return
                }
            }
        }
    }

    private func discardIfUnauthorized(_ error: Error) {
        switch error {
        case AppError.accessRestricted, AppError.unauthorized, ServerLiveTVError.permissionDenied,
             ServerLiveTVError.subscriptionRequired, LiveTVServerImportError.permissionDenied,
             LiveTVServerImportError.subscriptionRequired, LiveTVServerImportError.accountUnavailable: break
        default:
            do { _ = try owner.liveTVProvider(); return }
            catch { PlozzLog.playback.error("Lost access to Live TV during guide refresh.") }
        }
        sourceID = nil
        owner.liveTV = nil
    }
}

private struct MacLiveChannelRow: View {
    let channel: LiveTVPrototypeChannel
    let route: HomeLiveTVRoute
    let model: LiveTVPrototypeModel
    let usesColumns: Bool
    let watch: () -> Void
    @Environment(MacSession.self) private var session

    struct Station: View {
        let channel: LiveTVPrototypeChannel
        var hovered = false

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: channel.name).font(.title3.weight(.semibold))
                    .underline(hovered).lineLimit(1).help(channel.name)
                HStack {
                    Label {
                        Text(verbatim: channel.displayNumber).monospacedDigit()
                    } icon: {
                        Image(systemName: channel.symbol)
                    }
                    .accessibilityLabel("Channel \(channel.displayNumber)")
                    if let group = channel.groups?.first, !group.isEmpty, group != channel.name {
                        Text(verbatim: group).help(group)
                    }
                }
                .lineLimit(1).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private struct Listings: View {
        let programs: [LiveTVPrototypeProgram]

        var body: some View {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let now = context.date
                let slots = LiveTVGuideTimeline.slots(programs: programs, from: now, to: now.addingTimeInterval(7200))
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                    ForEach(slots.filter { $0.program != nil }.prefix(2)) { slot in
                        if let show = slot.program {
                            let current = slot.start <= now && now < slot.end
                            GridRow {
                                if current {
                                    Text("Now").font(.callout.bold())
                                } else {
                                    Text(slot.start, format: .dateTime.hour().minute())
                                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                Text(verbatim: show.title).font(current ? .headline : .body)
                                    .lineLimit(1).help(show.title)
                            }
                            if current {
                                GridRow {
                                    ProgressView(value: show.progress(at: now))
                                        .progressViewStyle(.linear).controlSize(.small)
                                        .tint(ThemePalette.brandBlue).frame(width: 64)
                                        .accessibilityLabel("Program progress")
                                    (Text(show.start, format: .dateTime.hour().minute()) + Text(verbatim: " – ")
                                        + Text(show.end, format: .dateTime.hour().minute()))
                                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private struct WatchButton: View {
        let channel: LiveTVPrototypeChannel
        let programs: [LiveTVPrototypeProgram]
        let usesColumns: Bool
        let watch: () -> Void
        @Environment(\.themePalette) private var palette
        @State private var hovered = false

        var body: some View {
            let layout = usesColumns ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(alignment: .leading))
            Button(action: watch) {
                HStack(spacing: 16) {
                    MacArtwork(url: channel.logoURL, maxPixels: 160) { image in
                        if let image { image.resizable().scaledToFit() }
                        else {
                            let initials = channel.name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)
                            Text(verbatim: String(initials).uppercased()).font(.title2.bold())
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                    .padding(6).frame(width: 64, height: 46)
                    .background(palette.fill, in: .rect(cornerRadius: 6)).accessibilityHidden(true)
                    layout {
                        Station(channel: channel, hovered: hovered)
                            .frame(width: usesColumns && !programs.isEmpty ? 200 : nil, alignment: .leading)
                        if !programs.isEmpty { Listings(programs: programs) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: hovered ? "play.circle.fill" : "play.circle").font(.title2).frame(width: 36, height: 36)
                        .accessibilityHidden(true).help("Watch this channel")
                }.padding(.vertical, 6).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { hovered = $0 }
            .accessibilityHint("Watch this channel")
        }
    }

    private struct FavoriteButton: View {
        let favorite: Bool
        let title: Text
        let toggle: () -> Void
        @State private var hovered = false

        var body: some View {
            Button(action: toggle) {
                Image(systemName: favorite ? "star.fill" : "star")
                    .font(.title3.weight(hovered ? .bold : .regular))
                    .foregroundStyle(hovered || favorite ? .primary : .secondary)
                    .frame(width: 36, height: 36).contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .onHover { hovered = $0 }
            .accessibilityLabel(title).help(title)
            .accessibilityAddTraits(favorite ? .isSelected : [])
        }
    }

    var body: some View {
        let favorite = model.favoriteIDs.contains(route.channelID)
        let title = favorite ? Text("Remove from Favorites") : Text("Add to Favorites")
        HStack(spacing: 0) {
            WatchButton(channel: channel, programs: model.programs(for: channel.id, from: .now, hours: 2),
                        usesColumns: usesColumns, watch: watch)
            FavoriteButton(favorite: favorite, title: title, toggle: toggleFavorite)
                .accessibilityValue(Text(verbatim: channel.name))
            Menu { actions(title) } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Channel Options").help("Channel Options")
                .accessibilityValue(Text(verbatim: channel.name))
        }
        .contextMenu { actions(title) }
    }

    private var editableChannel: LiveTVPrototypeChannel? {
        // A contextual menu may outlive the lineup it was opened from.
        guard let catalog = session.library?.liveCatalog, catalog.model === model,
              catalog.route(for: route.channelID) == route, !model.effectiveHiddenChannelIDs.contains(route.channelID)
        else { return nil }
        return model.channel(id: route.channelID)
    }

    private func toggleFavorite() {
        if let editableChannel { model.toggleFavorite(editableChannel.id) }
    }

    @ViewBuilder private func actions(_ favoriteTitle: Text) -> some View {
        Button("Watch this channel", systemImage: "play.fill", action: watch)
        Button(action: toggleFavorite) {
            Label { favoriteTitle } icon: { Image(systemName: "star") }
        }
        Divider()
        Button("Hide channel", systemImage: "eye.slash") {
            if let editableChannel { model.hideChannel(editableChannel) }
        }
    }
}

struct MacHomeActions: View {
    let library: MacLibrary
    let session: MacSession
    let upcoming: Binding<NavigationPath>?

    private var available: Bool { session.canUseHomeActions(in: library) }

    var body: some View {
        if available {
            if session.canManageProfiles {
                Button("Edit Home") {
                    guard session.canEditHome(in: library) else { return }
                    library.editHomeRequested = true
                }
            }
            if let upcoming {
                Button("Upcoming") {
                    guard available else { return }
                    upcoming.wrappedValue.append(MacRailRoute(.upcoming))
                }
            }
            Button("Refresh") {
                guard available else { return }
                library.upcoming.refreshRevision += 1
                library.revision = UUID()
            }.keyboardShortcut("r")
        }
    }
}

struct MacHome: View {
    let library: MacLibrary
    var obscured = false
    let openDetails: (MediaItem) -> Void
    let openLibrary: (AggregatedLibrary) -> Void
    @Environment(MacSession.self) private var session
    @Environment(\.macBrowserPath) private var path
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @State private var selectedID: String?
    @State private var curated: (request: MacHeroSourceRequest, result: HeroCurationResult)?
    @State private var editor: MacHomeEditor?
    @Environment(\.scenePhase) private var phase
    static func choices(for library: MacLibrary, issues: [HomeSectionIssue]? = nil) -> [HomeRowChoice] {
        let libraries = library.homeLibraries
        let available = library.homeCatalog.availableChoices(in: library.home.visibility).filter {
            $0.id == .global(.continueWatching) || $0.id == .global(.recentlyAdded) || $0.id.isUpcoming
                || ($0.id == .global(.watchlist) && library.hasWatchlist)
                || ($0.id == .liveTV && !library.liveTVAccounts.isEmpty)
                || ($0.id == .libraries && (!libraries.isEmpty || library.pendingHomeFeeds.contains(.libraries)))
                || $0.id.libraryKey != nil || $0.collectionSection != nil
                || $0.serverRow != nil
        }
        let known = Set(available.map(\.id))
        return available + (issues ?? library.homeIssues).compactMap {
            $0.id.libraryKey != nil && !known.contains($0.id) ? $0.choice : nil
        }
    }

    var body: some View {
        let issues = library.homeIssues
        let choices = Self.choices(for: library, issues: issues)
        let editing = editor.flatMap { $0.isCurrent(in: library) ? $0 : nil }
        let customizing = editing != nil
        let arrangement = editing.map {
            MacHomeArrangement(editor: $0, choices: choices, issues: issues, locale: locale, reduceMotion: reduceMotion)
        }
        let visibility = library.home.visibility
        let rows = arrangement?.sections.enabled ?? visibility.presentedRowOrder(visibility.rowSections(choices: choices).enabled)
        let actions = !obscured && !customizing
            ? MacHomeActions(library: library, session: session, upcoming: path) : nil
        let requests = library.shelfRequests(discovering: customizing)
        let settings = library.hero.effectiveSettings
        let showsSaved = rows.contains(.global(.watchlist))
            || (library.hasWatchlist && settings.isActive && settings.isEnabled(.watchlist))
        let saved = showsSaved ? library.feeds.watchlist : nil
        let savedFailed = showsSaved && library.feeds.watchlistFailed
        let feeds = library.pendingHomeFeeds
        let homeRows = library.homePresentations(saved: saved ?? [], issues: issues, loadingRows: feeds)
        let presentations = Dictionary(homeRows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let heroRequest = MacHeroSourceRequest(library)
        let visible = !obscured && !customizing && phase == .active
        let refreshHero = settings.isActive && visible && session.player == nil
        let listDeadline = visible && session.player?.isMusic != false && session.musicPanel == nil
            && session.unlockRequest == nil && !session.switchingProfile ? library.feeds.nextMDBListRefresh : nil
        let external = heroRequest.flatMap { request in
            curated?.request.hasSameAccessAndContent(as: request) == true ? curated?.result : nil
        }
        let titles = library.featuredTitles(saved: saved ?? [], external: external?.candidatePool ?? .empty,
                                            retaining: selectedID)
        let pending = library.awaitingHeroFeeds || (heroRequest != nil && curated?.request != heroRequest)
        let heroSlot = HomeHeroSlotState.resolve(settings: settings, hasItems: !titles.isEmpty, recomputeComplete: !pending)
        let finishEditing = {
            if let editing, editing.reorder.lift != nil {
                editing.reorder.cancel()
            } else {
                withAnimation(reduceMotion ? nil : MacHomeEditor.motion) { editor = nil }
            }
        }
        let content = ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if heroSlot != .hidden || (customizing && library.hero.settings.isEnabled) {
                    MacHomeEditCard(arrangement: arrangement, choice: nil) {
                        if heroSlot == .content {
                            MacHomeCarousel(titles: titles, settings: settings, obscured: obscured || customizing,
                                            reduceMotion: reduceMotion, selectedID: $selectedID)
                        } else if heroSlot == .placeholder {
                            Color.clear.containerRelativeFrame(.vertical) { height, _ in
                                MacHomeEditor.heroHeight(in: height, editing: customizing)
                            }
                            .overlay { ProgressView() }
                        } else {
                            Label("Hero", systemImage: "rectangle.stack").macRailHeading()
                                .frame(maxWidth: .infinity, minHeight: MacPageLayout.inset)
                        }
                    }
                }
                ForEach(editing?.reorder.displayed(rows, id: \.self) ?? rows, id: \.self) { row in
                    let choice = arrangement?.entries[row] ?? choices.first { $0.id == row }
                    if let choice, customizing || presentations[row] != nil || row == .libraries || row == .liveTV
                        || choice.collectionSection != nil || (row.isUpcoming && library.upcoming.isLoading) {
                        MacHomeEditCard(arrangement: arrangement, choice: choice) {
                            rail(choice, presentation: presentations[row], feeds: feeds, editing: customizing)
                        }
                    }
                }
                .environment(\.macHomeRailLayout, true)
                if let arrangement {
                    MacHomeEditStatus(arrangement: arrangement)
                        .padding(.bottom, MacPageLayout.sectionSpacing)
                } else {
                    messages(rows: rows, issues: issues, presentations: presentations, external: external,
                             heroSlot: heroSlot, pending: pending, hasTitles: !titles.isEmpty, savedFailed: savedFailed)
                        .padding(.bottom, MacPageLayout.sectionSpacing)
                }
            }
            // Keep the first card clear of the toolbar even when the hero collapses.
            .padding(.top, customizing ? MacHomeEditor.topInset : (heroSlot == .hidden ? MacPageLayout.verticalInset : 0))
            .padding(.bottom, customizing ? MacPageLayout.headerHeight + MacPageLayout.spacing : 0)
        }
        .ignoresSafeArea(.container, edges: customizing || heroSlot != .hidden ? .top : [])
        .overlay(alignment: .topTrailing) {
            if !obscured, !customizing, library.active, library.viewer === session.viewer {
                MacHomeDiagnostics()
            }
        }
        .overlay(alignment: .bottom) {
            if let arrangement {
                MacHomeEditControls(arrangement: arrangement, done: finishEditing)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onExitCommand(perform: customizing ? finishEditing : nil)
        .onChange(of: library.editHomeRequested && !obscured, initial: true) { _, requested in
            guard requested else { return }
            library.editHomeRequested = false
            guard session.canEditHome(in: library), editor == nil else { return }
            withAnimation(reduceMotion ? nil : MacHomeEditor.motion) {
                editor = MacHomeEditor(library: library, session: session)
            }
        }
        .onChange(of: editor != nil && !customizing) { _, invalid in
            if invalid { editor = nil }
        }
        .contextMenu { actions }
        .focusedSceneValue(\.macHomeActions, actions)

        content
            .task(id: requests) { await library.shelves.load(requests, for: library) }
            .task(id: rows.contains(.liveTV) ? library.liveTVAccounts.map(\.liveAuthorizationID) : []) {
                if rows.contains(.liveTV) { await library.liveCatalog.loadHome() }
            }
            .task(id: heroRequest) {
                guard let heroRequest else { curated = nil; return }
                let result = await library.heroSourceContent(heroRequest)
                guard !Task.isCancelled, heroRequest == MacHeroSourceRequest(library) else { return }
                curated = (heroRequest, result ?? .empty)
            }
            .task(id: refreshHero) {
                if refreshHero { await library.feeds.heroRefresh.runWhileVisible() }
            }
            .task(id: listDeadline) {
                guard let listDeadline else { return }
                do { try await Task.sleep(for: .seconds(max(0, listDeadline.timeIntervalSinceNow))) }
                catch { return }
                guard !Task.isCancelled, session.library === library, library.activeMDBList != nil else { return }
                library.feeds.refreshMDBListsIfDue(at: listDeadline)
            }
            .task(id: library.feeds.heroRefresh.revision) {
                if settings.isActive, settings.watchlistDiscoveryEnabled, settings.isEnabled(.watchlist) {
                    await library.feeds.prepareExposureHistory(in: library)
                }
            }
            .task(id: showsSaved ? library.revision : nil) {
                if showsSaved { await library.feeds.loadWatchlist(in: library) }
            }
    }

    @ViewBuilder
    private func rail(_ choice: HomeRowChoice, presentation: HomePresentationRow?, feeds: Set<HomeRowKind>, editing: Bool) -> some View {
        let row = choice.id
        let name = library.home.visibility.homeRowName(for: row)
        let appearance = library.home.visibility.homeRowAppearance(for: row)
        if let saved = choice.collectionSection {
            let section = library.presentedRow(saved)
            MacCustomRowResults(library: library, section: section)
                .id(MacCustomRowRequest(library: library, section: section))
        } else if row.isUpcoming {
            if editing && presentation == nil && !library.upcoming.isLoading {
                emptyHeading(choice)
            } else {
                MacUpcomingRail(library: library, source: presentation?.source, name: name, appearance: appearance)
            }
        } else if let presentation, case .library(let shelf) = presentation.source,
                  let issue = shelf.issue {
            if editing { emptyHeading(choice) }
            else { MacHomeIssueView(library: library, issue: issue).padding(.horizontal, MacPageLayout.inset) }
        } else if editing && row == .liveTV && library.liveCatalog.snapshot.channels.isEmpty && !library.liveCatalog.loading {
            emptyHeading(choice)
        } else if row == .liveTV {
            MacLiveRail(catalog: library.liveCatalog, name: name, style: appearance.style ?? .landscape)
        } else if row == .libraries {
            let entries = library.homeLibraries
            MacCardRail(title: Text("Libraries"), customTitle: name,
                        preferredWidth: (appearance.style ?? .landscape).macWidth,
                        loadingCard: entries.isEmpty && feeds.contains(.libraries)
                            ? .init(style: appearance.style ?? .landscape, showsSubtitle: !library.additional.isEmpty,
                                    layout: .library(aspect: appearance.style?.macAspect ?? 1 / 0.6)) : nil) { width in
                ForEach(entries) { entry in
                    Button { openLibrary(entry) } label: {
                        MacLibraryCard(entry: entry, width: width, showServer: !library.additional.isEmpty,
                                       style: appearance.style)
                    }.modifier(MacBrowseCardInteraction())
                }
            }
        } else if let presentation, case let .library(shelf) = presentation.source,
                  !shelf.section.items.isEmpty || shelf.isLoading {
            let section = shelf.section
            let title = name.map { Text(verbatim: $0) } ?? choice.macTitle
            let browse = browseAction(for: presentation, title: title)
            let landscape = section.style.forMediaGroup(section.items) == .landscape
            if presentation.isWatchHistoryRow && landscape && appearance.style == nil {
                MacContinueWatchingRail(title: title, items: section.items, style: .thumbnail,
                    details: library.home.continueWatchingPlaybackDetails,
                    action: library.home.continueWatchingAction, openDetails: openDetails, browse: browse)
            } else {
                let layout = appearance.style == nil && landscape ? HomeRowAppearance(style: .landscape) : appearance
                MacCardRail(title: title, customTitle: nil,
                            preferredWidth: (layout.style ?? .poster).macWidth, browse: browse,
                            loadingCard: shelf.isLoading ? .init(style: layout.style ?? .poster, titleLogo: layout.titleLogo) : nil) { width in
                    ForEach(section.items, id: \.stablePresentationID) { item in
                        MacPoster(item: item, appearance: layout).frame(width: width)
                    }
                }
            }
        } else if case .global(let kind) = row, let presentation,
                  case let .home(shelf) = presentation.source, !shelf.items.isEmpty || shelf.loadingPlaceholderCount > 0 {
            let title = name.map { Text(verbatim: $0) } ?? Text(kind.title)
            let browse = browseAction(for: presentation, title: title)
            if kind == .continueWatching {
                MacContinueWatchingRail(title: title, items: shelf.items,
                    style: library.home.continueWatchingArtworkStyle,
                    details: library.home.continueWatchingPlaybackDetails,
                    action: library.home.continueWatchingAction, openDetails: openDetails, browse: browse)
            } else {
                MacRail(title: kind.title, items: shelf.items, customTitle: name, appearance: appearance, browse: browse)
            }
        } else if editing {
            emptyHeading(choice)
        }
    }

    private func emptyHeading(_ choice: HomeRowChoice) -> some View {
        (library.home.visibility.homeRowName(for: choice.id).map { Text(verbatim: $0) } ?? choice.macTitle)
            .macRailHeading().lineLimit(1).macHomeRailHeading(editing: true)
    }

    @ViewBuilder
    private func messages(rows: [HomeRowID], issues: [HomeSectionIssue], presentations: [HomeRowID: HomePresentationRow],
                          external: HeroCurationResult?, heroSlot: HomeHeroSlotState, pending: Bool,
                          hasTitles: Bool, savedFailed: Bool) -> some View {
        if case .failed(let error) = external?.collectionState {
            HStack {
                Text(error.userMessage)
                Button("Retry") { library.revision = UUID() }
            }.padding(.horizontal, MacPageLayout.inset)
        }
        if rows.contains(where: \.isUpcoming) {
            if library.upcoming.failedSourceCount > 0 {
                MacUpcomingFailure(model: library.upcoming).padding(.horizontal, MacPageLayout.inset)
            }
            if library.upcoming.lastHiddenTitle != nil {
                Button("Undo hide") { library.upcoming.undoHide() }.padding(.horizontal, MacPageLayout.inset)
            }
        }
        if savedFailed {
            HStack {
                Text("Some Watchlists couldn’t load.")
                Button("Retry") { library.revision = UUID() }
            }.padding(.horizontal, MacPageLayout.inset)
        }
        if let failure = library.failure ?? (library.shelves.failures.isEmpty && !library.serverRowsFailed
                                            ? nil : "Some server rows couldn’t load.") {
            VStack(alignment: .leading, spacing: 8) {
                if !issues.contains(where: { if case .failed = $0.reason { true } else { false } })
                    || issues.contains(where: { presentations[$0.id]?.showsHomeMedia == true }) {
                    Text(failure)
                    Button("Retry") { library.revision = UUID() }
                }
            }
            .padding(.horizontal, MacPageLayout.inset)
        } else if heroSlot == .placeholder {
            EmptyView()
        } else if !library.loaded || (!hasTitles && (library.shelves.loading || library.shelves.loadingServerRows || pending)) {
            if presentations.isEmpty && !rows.contains(.libraries) {
                ProgressView().frame(maxWidth: .infinity, minHeight: 300)
            }
        } else if !hasTitles && rows.isEmpty {
            ContentUnavailableView("Home rows are hidden", systemImage: "eye.slash")
        } else if !hasTitles && !savedFailed && !rows.contains(.libraries) && !rows.contains(.liveTV)
            && !library.upcoming.isLoading && issues.isEmpty
            && rows.allSatisfy({ row in
                if case .section = row { return false }
                return presentations[row]?.showsHomeMedia != true
            }) {
            ContentUnavailableView("No videos to show", systemImage: "film")
        }
    }

    private func browseAction(for row: HomePresentationRow, title: Text) -> MacRailDestination? {
        guard MacHomeBrowseRoute.supports(row) else { return nil }
        return .home {
            guard let path, let route = MacHomeBrowseRoute(
                row: row, title: title, library: library, session: session
            ) else { return }
            path.wrappedValue.append(route)
        }
    }
}

struct MacHomeRowEditor: View {
    enum Preview {
        case live(HomeLiveTVChannel)
        case library(AggregatedLibrary, showServer: Bool)
        case media(HomeRowLayoutSample)
    }

    let choice: HomeRowChoice
    let home: HomeLibraryVisibilityModel
    let sample: Preview?
    let library: MacLibrary?
    @State private var resumeDraft: MacContinueWatchingDraft?
    @State private var name: String
    @State private var appearance: HomeRowAppearance
    @State private var categories: Set<UpcomingHomeCategory>
    @State private var cover: CollectionCoverLayout
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette

    init(choice: HomeRowChoice, home: HomeLibraryVisibilityModel, sample: Preview?, library: MacLibrary? = nil) {
        self.choice = choice
        self.home = home
        self.sample = sample
        self.library = library
        if choice.id == .global(.continueWatching), let library {
            _resumeDraft = State(initialValue: MacContinueWatchingDraft(library: library))
        }
        _name = State(initialValue: home.visibility.homeRowName(for: choice.id) ?? "")
        _appearance = State(initialValue: home.visibility.homeRowAppearance(for: choice.id))
        _categories = State(initialValue: home.visibility.upcomingCategories(for: choice.id))
        let address = LibraryPresentationSettings.collectionCoverAddress(for: choice.id)
        _cover = State(initialValue: library?.homePresentation.settings.collectionCoverLayout(at: address) ?? .default)
    }

    var body: some View {
        VStack(spacing: 16) {
            choice.macTitle.font(.title2.bold()).multilineTextAlignment(.center).lineLimit(2).help(choice.macTitle)
            Grid(alignment: .leading, verticalSpacing: 12) {
                GridRow {
                    Text("Name")
                    TextField("Name", text: $name, prompt: choice.macTitle).labelsHidden()
                }
                if choice.id != .global(.continueWatching) {
                    GridRow {
                        Text("Layout")
                        MacHomeLayoutPicker(style: Binding(get: { appearance.style }, set: { style in
                            if let style { appearance.style = style } else { appearance = .init() }
                        }))
                    }
                    if choice.hasCollectionCovers, appearance.style == nil, library != nil {
                        GridRow {
                            Text("Collection covers")
                            Picker("Collection covers", selection: $cover) {
                                ForEach(CollectionCoverLayout.allCases, id: \.self) { Text($0.title).tag($0) }
                            }.labelsHidden().pickerStyle(.segmented)
                        }
                    }
                    if appearance.style == .landscape && choice.id != .libraries && choice.id != .liveTV {
                        GridRow {
                            Text("Logo")
                            Toggle("Logo", isOn: Binding(get: { appearance.titleLogo == .on },
                                                         set: { appearance.titleLogo = $0 ? .on : .off }))
                                .labelsHidden().toggleStyle(MacSettingsSwitchStyle())
                        }
                    }
                }
            }
            if choice.id.isUpcoming, let library {
                MacUpcomingCategories(included: $categories)
                MacUpcomingPreview(library: library, categories: categories, appearance: appearance)
            } else if let resumeDraft, let library {
                Form {
                    MacContinueWatchingSettings(library: library, home: resumeDraft.home, cards: resumeDraft.cards)
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .frame(height: 372)
            } else if let sample, choice.id != .global(.continueWatching) {
                switch sample {
                case .live(let channel):
                    MacLiveCard(channel: channel, style: appearance.style ?? .landscape,
                                width: appearance.style == .poster ? 124 : appearance.style == .featured ? 168 : 240)
                        .frame(height: 200)
                case let .library(entry, showServer):
                    MacLibraryCard(entry: entry, width: appearance.style == .poster ? 100 : appearance.style == .featured ? 132 : 240,
                                   showServer: showServer, style: appearance.style)
                        .frame(height: 200)
                case .media(let sample):
                    if let item = sample.items.first {
                        let style = appearance.style ?? (choice.hasCollectionCovers
                            ? (cover.style(for: sample.items) == .landscape ? .landscape : .poster) : sample.nativeStyle)
                        if choice.id.libraryKind == .nextUp && appearance.style == nil && style == .landscape {
                            MacContinueWatchingCard(item: item, style: .thumbnail, details: home.continueWatchingPlaybackDetails,
                                                    action: home.continueWatchingAction, openDetails: {})
                                .frame(width: 250, height: 200).disabled(true).accessibilityHidden(true)
                        } else {
                            MacCardFace(item: item, style: style, titleLogo: appearance.titleLogo)
                                .frame(width: style == .poster ? 132 : style == .featured ? 176 : 260)
                                .frame(height: 200)
                        }
                    }
                }
            }
            if home.visibility.dismissedEmptyHomeRows.contains(choice.id) {
                Button("Show empty message") { home.setEmptyHomeRowDismissed(false, id: choice.id) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard library?.active != false else { return }
                    if let resumeDraft, let library { resumeDraft.apply(to: library) }
                    home.setHomeRowName(name, for: choice.id)
                    home.setHomeRowAppearance(appearance, for: choice.id)
                    if choice.id.isUpcoming { home.setUpcomingCategories(categories, for: choice.id) }
                    if choice.hasCollectionCovers, let library {
                        let address = LibraryPresentationSettings.collectionCoverAddress(for: choice.id)
                        library.homePresentation.settings.collectionCoverLayouts[address] = cover
                    }
                    dismiss()
                }.buttonStyle(.borderedProminent).tint(palette.primaryText).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: resumeDraft == nil ? 460 : 560).macSheetSurface(settings: true)
    }
}

extension CollectionSection.CardStyle {
    var macWidth: CGFloat {
        switch self {
        case .poster: 144
        case .landscape: 260
        case .featured: 340
        }
    }

    var macAspect: CGFloat {
        switch self {
        case .poster: 2 / 3
        case .landscape: 16 / 9
        case .featured: 4 / 5
        }
    }
}

extension HomeRowChoice {
    var macName: Text { localizedTitle.map { Text($0) } ?? Text(verbatim: title) }

    var macTitle: Text {
        guard let library else { return macName }
        return macName + Text(verbatim: " · ") + library.library.displayName + Text(verbatim: " · \(library.serverName)")
    }
}

extension SpoilerSettings {
    func title(for item: MediaItem) -> String {
        shouldHideText(for: item) ? maskedTitle(for: item).macString(locale: .current) : item.title
    }
}

struct MacEpisodeArtwork: Equatable {
    let candidates: [ArtworkReference]
    let blurred: Bool

    @MainActor init(hero item: MediaItem, session: MacSession, detail: Bool = false) {
        let settings = session.viewer?.cards.artwork ?? .default
        let candidates = settings.artworkReferences(for: item, placement: detail ? .detailBackdrop : .homeHero,
                                                     in: detail ? .details : .home)
        self.init(item, candidates: candidates, spoilers: session.spoilers)
    }

    init(_ item: MediaItem, candidates: [ArtworkReference], spoilers: SpoilerSettings, portrait: Bool = false) {
        let hidden = spoilers.shouldHideThumbnail(for: item)
        blurred = hidden && spoilers.mode == .blur
        if hidden && spoilers.mode == .placeholder {
            self.candidates = item.protectedSeriesArtworkReferences(prefersPortrait: portrait)
        } else {
            self.candidates = candidates.uniqueArtwork
        }
    }
}

struct MacHeroPager: View {
    private typealias Metrics = HeroPagingIndicatorMetrics
    let index: Int
    let titles: [MediaItem]
    var spoilers: SpoilerSettings = .default
    var gauge = HeroGaugeState(fraction: 1, remaining: nil)
    let select: (MediaItem) -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: String?

    var body: some View {
        let dots = HeroPagingDots.layout(count: titles.count, index: index,
                                         maxVisible: Metrics.maxVisible, edgeShrink: Metrics.edgeShrink)
        HStack(spacing: 0) {
            ForEach(dots) { dot in
                let item = titles[dot.index]
                let selected = dot.index == index
                let width = selected ? Metrics.activeWidth : Metrics.dotSize
                let label = Text("\(dot.index + 1) of \(titles.count)") + Text(verbatim: ": \(spoilers.title(for: item))")
                Button {
                    select(item)
                } label: {
                    Capsule()
                        .fill(palette.primaryText.opacity(selected ? 0.28 : hovered == item.stablePresentationID ? 0.85 : 0.55))
                        .frame(width: width, height: Metrics.dotSize)
                        .overlay {
                            if selected {
                                MacHeroProgress(gauge: gauge, tint: palette.primaryText)
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .scaleEffect(Metrics.scale(for: dot.size))
                        .frame(width: width + Metrics.dotSpacing, height: 32)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { inside in hovered = inside ? item.stablePresentationID : nil }
                .help(label)
                .accessibilityLabel(label)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: Metrics.morphDuration), value: index)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Hero item")
    }
}

private struct MacHeroSidebarExtension: ViewModifier {
    @Environment(\.macReduceTransparency) private var opaque
    @Environment(\.macEditingHome) private var editingHome
    let stillDetail: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26, *), stillDetail {
            // The system mirror loses its source as soon as Back removes the detail.
            // Reflect the same masked still inside the outgoing page, never a second player.
            content.background {
                if !opaque {
                    content.scaleEffect(x: -1, y: 1, anchor: .leading)
                }
            }
        } else if #available(macOS 26, *) {
            content.backgroundExtensionEffect(isEnabled: !opaque && !editingHome)
        } else {
            content
        }
    }
}

private struct MacHeroPull: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.macEditingHome) private var editingHome

    func body(content: Content) -> some View {
        let stationary = reduceMotion
        let editing = editingHome
        content.visualEffect { artwork, geometry in
            let pull = editing ? 0 : max(0, geometry.frame(in: .scrollView(axis: .vertical)).minY)
            // Extend the masked artwork only; text and buttons keep their native scroll positions.
            let scale = 1 + (stationary ? 0 : pull / max(1, geometry.size.height))
            return artwork
                .scaleEffect(scale, anchor: .bottom)
                .offset(y: stationary ? -pull : (pull > 0 ? -2 : 0))
        }
    }
}

struct MacHero: View {
    @Environment(\.macEditingHome) private var editingHome
    @Environment(\.supplementalRatings) private var supplementalRatings
    let item: MediaItem
    let detail: Bool
    var detailWidth: CGFloat = .infinity
    var libraryTarget: MediaItem?
    var movieUnavailable = false
    var version: MediaVersion?
    var quality: StreamingQuality?
    var detailActions: MacDetailActions?
    var awaitingDetail = false
    var preparedBackdrop: MacHeroPicture?
    var pager: MacHeroPager?
    var slide: MacHeroSlide?
    var ambientEnabled = false
    var foregroundVisible = true
    var finishSlide: ((MacHeroSlide) -> Void)?
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.macOpenHomeHero) private var openHomeHero
    @Environment(\.macOpeningHero) private var openingHero
    @Environment(\.macHeroScroll) private var heroScroll
    @Environment(\.locale) private var locale

    static func detailHeight(width: CGFloat, viewport: CGFloat) -> CGFloat {
        // Keep some of the next section in view. A tall, narrow window shouldn't
        // zoom a landscape backdrop to fill the entire height of the window.
        let available = max(1, viewport - DesktopHomeHero.minimumPeek)
        return min(LandscapeDetailHero.height(in: available), max(440, width * 9 / 16))
    }

    var body: some View {
        let artwork = MacEpisodeArtwork(hero: item, session: session, detail: detail)
        let fromHome = detail && openingHero != nil
        let seed = fromHome ? openingHero?.seed?.image(for: item, session: session, locale: locale) : nil
        // The sparse slide can nominate a cached alternate that the full title never uses.
        let loading: MacPreferredArtworkLoading = if preparedBackdrop != nil || (fromHome && awaitingDetail) {
            .skipLookup
        } else {
            fromHome ? .waitForSelection : .showLibraryWhilePending
        }
        MacPreferredArtwork(item: item, area: detail ? .details : .home,
                            placements: [detail ? .detailBackdrop : .homeHero], local: artwork.candidates,
                            loading: loading) { candidates in
            MacArtwork(candidates: candidates, maxPixels: 2560, blurred: artwork.blurred, prefersLandscape: true) { bitmap, reference, _ in
                let selected = preparedBackdrop ?? MacHeroPicture(bitmap, reference)
                stage(picture: selected ?? seed)
            }
        }
    }

    private func stage(picture: MacHeroPicture?) -> some View {
        // Keep the stage and actions aligned even after the detail replaces the opening bitmap.
        let usesHomeLayout = !detail || openingHero != nil
        let spoilers = session.spoilers
        let target = libraryTarget ?? item
        let trailer = session.ambient.trailer
        let showingTrailer = ambientEnabled && slide == nil &&
            trailer.showsVideo(on: detail ? .detail : .home, itemID: target.stablePresentationID)
        let openingPicture = showingTrailer || slide != nil ? nil : picture
        let hero = session.viewer?.hero.effectiveSettings ?? .default
        let preferences = detail ? session.viewer?.detailPage.settings ?? .default : hero.ratingPreferences
        let logoSize = detail ? preferences.logoSize : hero.logoSize
        let textSize = detail ? preferences.textSize : hero.textSize
        let hidesRatings = detail ? spoilers.shouldHideRatings(for: item) : !hero.shouldShowRatings(for: item, spoilerSettings: spoilers)
        let ratings = preferences.headerRatings(
            from: detail && !supplementalRatings.isEmpty ? supplementalRatings.mergedWithAuthoritative(item.ratings) : item.ratings,
            kind: item.kind, isAnime: item.isAnimeForPresentation,
            hidesRatings: hidesRatings
        )
        return Color.clear
            .containerRelativeFrame(.vertical) { height, _ in
                usesHomeLayout ? MacHomeEditor.heroHeight(in: height, editing: editingHome)
                    : Self.detailHeight(width: detailWidth, viewport: height)
            }
            .overlay {
                let scrimScale = textSize.scrimHeightScale(logoSize: logoSize, descriptionLines: detail ? 3 : 2)
                if detail && !showingTrailer {
                    // An empty opening item can still acquire artwork from the full detail response.
                    MacPosterReveal(image: picture?.bitmap, unavailable: false) { bitmap in
                        if let bitmap {
                            backdrop(Image(decorative: bitmap, scale: 1), reference: picture?.reference,
                                     showingTrailer: false, scrimScale: scrimScale)
                        }
                    }
                } else if picture != nil || slide != nil || showingTrailer {
                    backdrop(picture?.image, showingTrailer: showingTrailer, scrimScale: scrimScale)
                }
            }
            .modifier(MacHeroPull())
            .background {
                if usesHomeLayout, let heroScroll {
                    MacHeroScrollMarker(scroll: heroScroll, detail: detail)
                }
            }
            .allowsHitTesting(false)
            .overlay {
                if !detail, openHomeHero != nil, slide == nil, picture != nil || showingTrailer {
                    detailsButton(target: target, picture: openingPicture) {
                        Color.clear.contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottomLeading) {
                HStack(alignment: .bottom, spacing: 32) {
                    VStack(alignment: .leading, spacing: 12) {
                        let credits = hero.discoveryAttributionSources(for: item)
                        if !detail, !credits.isEmpty {
                            Text(verbatim: credits.map(\.displayName).joined(separator: " · ")).font(.subheadline)
                        }
                        MacHeroMetadata(item: target, detail: detail, spoilers: spoilers,
                                        ratings: ratings, logoSize: logoSize, textSize: textSize, version: version,
                                        awaitingDetail: awaitingDetail,
                                        familyGuidanceAge: preferences.headerFamilyGuidanceAge(
                                            from: item.familyGuidance?.recommendedAge, hidesRatings: hidesRatings),
                                        backdrop: picture?.bitmap)
                        HStack(spacing: MacHeroButton.spacing) {
                            if !movieUnavailable, [.movie, .episode, .video, .series, .season].contains(target.kind),
                               target.heroCTA(seerConnected: false) == .play, !target.opensExternalSource, !target.isUpcomingUnaired {
                                MacHeroPlay(item: target, detail: detail, version: version, quality: quality,
                                            versionPicker: detailActions?.versionPicker)
                                    .id(target.stablePresentationID)
                            }
                            if detail {
                                detailActions
                            } else {
                                if let owner = session.library?.source(item.sourceAccountID), owner.supportsFavorites,
                                   item.sourceAccountID != nil || owner.canToggleFavorite(item),
                                   [.movie, .series].contains(item.watchlistSubject.kind),
                                   owner.universal != nil || owner.provider.kind != .plex || item.providerIDs["PlexGuid"] != nil || item.seriesID != nil {
                                    MacHeroWatchlist(owner: owner, item: item).id(item.stablePresentationID)
                                        .fixedSize()
                                }
                                detailsButton(target: target, picture: openingPicture) {
                                    Label("Details", systemImage: "info.circle")
                                }
                                .modifier(MacHeroButton(.icon))
                                .labelStyle(.iconOnly)
                                .help("Details")
                                .fixedSize()
                            }
                        }
                        .environment(\.macHeroControlSize, MacHeroButtonMetrics.controlSize)
                        .opacity(editingHome ? 0 : 1)
                        .overlay(alignment: .leading) {
                            if editingHome {
                                Label { Text("Edit \(Text("Hero"))") } icon: { Image(systemName: "pencil") }
                                    .font(.headline)
                            }
                        }
                        .layoutPriority(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if detail, detailWidth >= 920, !spoilers.shouldHideText(for: target) {
                        MacHeroCredits(item: target, textSize: textSize, width: min(280, detailWidth * 0.24))
                    }
                }
                .padding(.horizontal, editingHome ? MacPageLayout.spacing : MacPageLayout.inset)
                .padding(.bottom, usesHomeLayout ? 40 : 24)
                .opacity(foregroundVisible ? 1 : 0)
                .allowsHitTesting(slide == nil)
                .accessibilityHidden(slide != nil)
            }
            .overlay(alignment: .bottom) { pager.opacity(editingHome ? 0 : 1) }
            .modifier(MacHeroAmbient(item: target, detail: detail, enabled: ambientEnabled && slide == nil))
    }

    @ViewBuilder private func detailsButton<Content: View>(
        target: MediaItem, picture: MacHeroPicture?, @ViewBuilder label: () -> Content
    ) -> some View {
        if let openHomeHero {
            Button {
                let opening = MacHeroOpening(libraryTarget == nil ? picture : nil, item: item, session: session, locale: locale)
                openHomeHero(target, opening)
            } label: { label() }
        } else {
            NavigationLink(value: MacTitleRoute(item: target, opensSeries: true)) { label() }
        }
    }

    private func backdrop(_ image: Image?, reference: ArtworkReference? = nil,
                          showingTrailer: Bool, scrimScale: CGFloat) -> some View {
        ZStack {
            if let slide {
                MacSlidingBackdrop(slide: slide, outgoing: image) { finishSlide?(slide) }.id(slide.id)
            } else if let image {
                if let reference {
                    // Add the two complementary opacities before applying the common scrim and mirror.
                    // An ordinary source-over dissolve briefly shows the page behind both images.
                    ZStack {
                        DesktopHomeHero.artwork(image)
                            .blendMode(.plusLighter)
                            .transition(.opacity)
                            .id(reference)
                    }
                    .compositingGroup()
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: reference)
                } else {
                    DesktopHomeHero.artwork(image)
                }
            }
            if showingTrailer { MacTrailerLayer(player: session.ambient.trailer.player) }
        }
        .overlay {
            HeroLegibilityScrim.landscape(isLight: palette.isLight, extendsArtwork: true,
                                         wash: contrast == .increased ? 0.36 : 0.12)
                .environment(\.heroScrimHeightScale, scrimScale)
        }
        .mask {
            HeroArtworkFade.gradient(isLight: palette.isLight, start: HeroArtworkFade.start(isLight: palette.isLight))
        }
        .clipShape(.rect(cornerRadius: editingHome ? CardGeometry.radius : 0))
        .modifier(MacHeroSidebarExtension(stillDetail: detail && !showingTrailer && slide == nil))
        .accessibilityHidden(true)
    }
}

struct MacHeroCopy {
    let title: String // l10n:content — resolved media title
    let summary: String?
    let details: String
    let genres: String
    var facts: String { [details, genres].filter { !$0.isEmpty }.joined(separator: "  ·  ") }
    let logoReferences: [ArtworkReference]

    static func formats(for item: MediaItem, version: MediaVersion?) -> [MediaBadge] {
        guard [.movie, .episode, .video].contains(item.kind),
              item.locallyValidatedPlayableSource, !item.opensExternalSource else { return [] }
        let versions = PlayerVersionSelection.versions(for: item)
        if let version {
            // A file with no reported formats must not inherit the default file's badges.
            return versions.contains(version) ? version.technicalBadges : []
        }
        if let id = item.selectedVersionID {
            return versions.first {
                $0.id == id || PlayerVersionSelection.isSelected($0, item: item, mediaSourceID: id)
            }?.technicalBadges ?? []
        }
        guard let first = versions.first else {
            return item.versions.isEmpty ? item.technicalBadges : []
        }
        if versions.count > 1 || item.versions.count > 1 || first.sourceMetadata != nil
            || (first.sourceItemID ?? item.id) != item.id {
            return first.technicalBadges
        }
        let badges = item.technicalBadges
        return badges.isEmpty ? first.technicalBadges : badges
    }

    static func safeMetadata(_ item: MediaItem) -> MediaItem {
        var metadata = item
        if let runtime = item.runtime, !runtime.isFinite || runtime >= Double(Int.max) { metadata.runtime = nil }
        return metadata
    }

    init(item: MediaItem, detail: Bool, spoilers: SpoilerSettings) {
        let hidden = spoilers.shouldHideText(for: item)
        if hidden {
            title = item.parentTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? HeroPresentation.normalizedTitle(for: item) : spoilers.title(for: item)
        } else {
            title = detail ? item.title : HeroPresentation.normalizedTitle(for: item)
        }
        logoReferences = hidden ? [] : item.artworkReferences(for: .logo)

        let metadata = Self.safeMetadata(item)
        details = ([item.seasonEpisodeLabel].compactMap { $0 } + metadata.metadataComponents(maxGenres: 0))
            .joined(separator: "  ·  ")
        genres = hidden ? "" : GenreDisplayFormatter.displayNames(for: Array(item.genres.prefix(3))).joined(separator: "  ·  ")

        let candidates: [String?]
        if hidden {
            candidates = []
        } else if detail {
            candidates = [item.overview, item.tagline]
        } else {
            let presentation = HeroPresentation(item: metadata, artworkStyle: .landscape, surface: .home)
            candidates = [HeroContentPolicy.homeDescription(for: presentation)]
        }
        summary = candidates.lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }.map { $0.contains("[") ? $0.overviewPlainText : $0 }
    }
}

private struct MacHeroCredits: View {
    let item: MediaItem
    let textSize: HeroTextSize
    let width: CGFloat
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .subheadline) private var pointSize: CGFloat = 13

    var body: some View {
        let root = HeroPresentation(item: MacHeroCopy.safeMetadata(item), artworkStyle: .landscape, surface: .detail)
        let stars = !root.isAnime && [.movie, .series].contains(root.kind) ? root.starringNames : []
        let directors = !root.isAnime && root.kind == .movie ? root.directorNames : []
        let studios = root.isAnime ? root.studios : []
        let material = root.isAnime ? root.sourceMaterial : nil
        if !stars.isEmpty || !directors.isEmpty || !studios.isEmpty || material != nil {
            VStack(alignment: .leading, spacing: 7) {
                credit("Starring", stars)
                credit("Director", directors)
                credit("Studio", studios)
                if let material { credit("Based on", [material]) }
            }
            .font(.system(size: pointSize * textSize.scale, weight: .medium))
            .frame(width: width, alignment: .trailing)
            .shadow(color: (palette.isLight ? Color.white : .black).opacity(0.65), radius: 3, y: 1)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func credit(_ label: LocalizedStringResource, _ names: [String]) -> some View {
        if !names.isEmpty {
            (Text(label).foregroundStyle(palette.secondaryText) + Text(verbatim: " " + names.formatted()).foregroundStyle(palette.primaryText))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct MacHeroMetadata: View {
    let item: MediaItem
    let detail: Bool
    let spoilers: SpoilerSettings
    let ratings: [ExternalRating]
    let logoSize: HeroLogoSize
    let textSize: HeroTextSize
    var version: MediaVersion?
    var awaitingDetail = false
    var familyGuidanceAge: Double?
    var backdrop: CGImage?
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize = MacPageLayout.heroTitleSize
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 15

    var body: some View {
        let copy = MacHeroCopy(item: item, detail: detail, spoilers: spoilers)
        let font = Font.system(size: bodySize * textSize.scale)
        let copyWidth = detail ? 480 : max(420, 320 * logoSize.scale)
        VStack(alignment: .leading, spacing: 9) {
            MacHeroWordmark(item: item, area: detail ? .details : .home, title: copy.title,
                            candidates: copy.logoReferences, size: logoSize, backdrop: backdrop,
                            showsLogo: !spoilers.shouldHideText(for: item))
                .id(item.stablePresentationID)
                .frame(maxWidth: copyWidth, alignment: .leading)
                .font(.system(size: titleSize * textSize.scale, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            let certificate = showsContentRatings ? item.ratingBadge : nil
            if certificate != nil || !copy.genres.isEmpty {
                HStack(spacing: 10) {
                    if let badge = certificate {
                        MacHeroCertificate(badge: badge, scale: textSize.scale * 0.8)
                            .layoutPriority(1)
                    }
                    if !copy.genres.isEmpty {
                        Text(verbatim: copy.genres).font(font.weight(.medium)).help(copy.genres)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: copyWidth, alignment: .leading)
            } else if awaitingDetail, [.movie, .series].contains(item.kind), !spoilers.shouldHideText(for: item) {
                // Sparse listings often omit genres. Keep the wordmark clear of the incoming line.
                Text(verbatim: " ").font(font.weight(.medium)).hidden()
            }
            if let summary = copy.summary {
                MacHeroOverview(title: copy.title, summary: summary, font: font,
                                lines: textSize.descriptionLineLimit(base: detail ? 3 : 2))
                    .frame(maxWidth: copyWidth, alignment: .leading)
            }
            MacHeroBadges(ratings: ratings, familyGuidanceAge: familyGuidanceAge,
                          formats: MacHeroCopy.formats(for: item, version: version),
                          textSize: textSize, facts: copy.details)
                .font(.system(size: bodySize * textSize.scale * 0.84, weight: .medium))
                .opacity(0.85)
        }
        .foregroundStyle(palette.primaryText)
        .shadow(color: (palette.isLight ? Color.white : .black).opacity(0.65), radius: 3, y: 1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MacHeroOverview: View {
    let title: String // l10n:content — media title
    let summary: String
    let font: Font
    let lines: Int
    @State private var visibleHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0
    @State private var moreWidth: CGFloat = 0
    @State private var expanded = false

    var body: some View {
        let text = Text(verbatim: summary).font(font).lineSpacing(2)
        let truncated = visibleHeight > 0 && fullHeight > visibleHeight + 1
        text.lineLimit(lines)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
            .background {
                text.fixedSize(horizontal: false, vertical: true).hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
            }
            .mask {
                if truncated {
                    InlineOverviewTailMask(moreWidth: moreWidth, lineCount: lines)
                } else {
                    Rectangle()
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if truncated {
                    Button("More") { expanded = true }
                        .buttonStyle(.plain).font(font.weight(.semibold))
                        .padding(.leading, 12)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { moreWidth = $0 }
                }
            }
            .sheet(isPresented: $expanded) {
                VStack(spacing: 16) {
                    MacSheetHeader(title: Text(verbatim: title), back: nil) { EmptyView() }
                    ScrollView {
                        text.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                .padding(20).frame(width: 500, height: 320)
                .macSheetSurface()
            }
            .onChange(of: summary) { expanded = false }
    }
}

struct MacHeroWordmark: View {
    let item: MediaItem
    let area: ArtworkArea
    let title: String // l10n:content — fallback for provider artwork
    let candidates: [ArtworkReference]
    let size: HeroLogoSize
    let backdrop: CGImage?
    var showsLogo = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let backgrounds = MacWordmarkSamples<HeroBackgroundSample> {
        ArtworkToneSampler.background($0, region: CGRect(x: 0, y: 0.28, width: 0.5, height: 0.4))
    }

    var body: some View {
        MacLogoArtwork(item: item, area: area, local: candidates, enabled: showsLogo) { logo, pending in
            let background = Self.backgrounds.sample(for: logo == nil ? nil : backdrop)
            ZStack(alignment: .bottomLeading) {
                if let logo {
                    MacWordmarkImage(logo: logo, bounds: CGSize(width: 320 * size.scale, height: 90 * size.scale),
                                     background: background?.value, hero: true)
                } else if !pending {
                    Text(verbatim: title).lineLimit(2).minimumScaleFactor(0.7)
                }
            }
            .frame(maxWidth: .infinity, alignment: .bottomLeading)
            .frame(height: 90 * size.scale, alignment: .bottomLeading)
            .animation(reduceMotion || logo == nil ? nil : MacDetail.revealAnimation, value: logo != nil)
            .task(id: background.map(ObjectIdentifier.init)) { await background?.resolve() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .help(title)
    }
}

struct MacPreparedLogo: Sendable {
    let image: CGImage
    let tone: ResolvedLogoTone

    @MainActor static let samples = MacWordmarkSamples<Self> { image in
        HeroLogoBitmap.prepare(image).map { Self(image: $0.image, tone: $0.tone) }
    }
}

struct MacLogoArtwork<Content: View>: View {
    let item: MediaItem
    let area: ArtworkArea
    let local: [ArtworkReference]
    var enabled = true
    @ViewBuilder let content: (MacPreparedLogo?, Bool) -> Content
    @Environment(MacSession.self) private var session
    @Environment(\.locale) private var locale

    private struct Request: Equatable {
        let owner: UUID
        let candidates: [ArtworkReference]
        let lookup: MacArtworkLookup?
        let onlineFirst: Bool
    }
    @State private var resolved: (request: Request, reference: ArtworkReference, logo: MacPreparedLogo)?
    @State private var unavailable: Request?

    var body: some View {
        let library = session.library
        let request = library.flatMap { owner -> Request? in
            let seriesLogo = MacResumeSource.usesSeriesLogo(item, in: area)
            guard enabled, owner.active, !owner.viewer.cards.artwork.usesPlainTextTitles,
                  seriesLogo || !session.spoilers.shouldHideText(for: item) else { return nil }
            for case let .networkFile(file) in local {
                guard owner.shares?.artwork.owner(for: file, in: owner) != nil else { return nil }
            }
            let lookup = MacArtworkLookup.lookup(item, area: area, placements: [.logo], local: local,
                                                 session: session, locale: locale)
            guard !local.isEmpty || lookup != nil else { return nil }
            let settings = session.viewer?.cards.artwork ?? .default
            return Request(owner: owner.artwork.id, candidates: local, lookup: lookup,
                           onlineFirst: lookup != nil && settings.prefersOnlineArtwork(in: area, placement: .logo))
        }
        let cached = request.flatMap { request -> MacPreparedLogo? in
            guard !request.onlineFirst, let first = request.candidates.first else { return nil }
            return MacPreparedLogo.samples.sample(for: library?.artwork.cachedBitmap(first, maxPixels: 920, blurred: false))?.value
        }
        let logo = resolved.flatMap { current -> MacPreparedLogo? in
            guard let request, request.owner == current.request.owner,
                  request.onlineFirst == current.request.onlineFirst else { return nil }
            if current.request == request { return current.logo }
            guard unavailable != request else { return nil }
            guard request.lookup == current.request.lookup, local.contains(current.reference) else { return nil }
            return current.logo
        } ?? cached
        // A caption can have no children until the lookup finishes. Keep its task mounted.
        ZStack { content(logo, logo == nil && request != nil && unavailable != request) }
            .task(id: request) { await resolve(request, in: library) }
    }

    private func resolve(_ request: Request?, in library: MacLibrary?) async {
        guard let request, let library else { resolved = nil; unavailable = nil; return }
        guard resolved?.request != request else { return }
        unavailable = nil
        let online: (@Sendable () async -> URL?)? = request.lookup.map { lookup in
            { @MainActor @Sendable [session, item, area] in
                await session.metadata.onlineArtwork(for: item, placements: [.logo],
                    language: lookup.locale, session: session, area: area)
            }
        }
        let selection: LogoResolver.Selection<MacPreparedLogo>? = await LogoResolver.resolve(
            library: request.candidates, prefersOnline: request.onlineFirst, online: online
        ) { @MainActor [session] reference in
            guard session.library === library, library.active else { return .stop }
            do {
                let image = try await library.artwork.image(reference: reference, maxPixels: 920, library: library)
                let sample = MacPreparedLogo.samples.sample(for: image)
                await sample?.resolve()
                guard let prepared = sample?.value else { return .unavailable }
                return .ready(prepared)
            } catch is CancellationError {
                return .stop
            } catch {
                guard !Task.isCancelled, session.library === library, library.active else { return .stop }
                PlozzLog.networking.error("Mac logo unavailable.")
                if (error as? AppError) == .unauthorized || (error as? AppError) == .accessRestricted { return .stop }
                return .unavailable
            }
        }
        guard !Task.isCancelled, session.library === library, library.active else { return }
        if let selection {
            resolved = (request, selection.reference, selection.logo)
        } else {
            unavailable = request
        }
    }
}

struct MacHeroButton: ViewModifier {
    static let spacing: CGFloat = 6
    static let circleDiameter: CGFloat = 34
    enum Kind { case play, secondary, icon, menu }
    let kind: Kind
    @Environment(\.themePalette) private var palette
    @Environment(\.macReduceTransparency) private var opaque
    @Environment(\.macHeroControlSize) private var controlSize

    init(_ kind: Kind) { self.kind = kind }

    func body(content: Content) -> some View {
        styled(content)
            .controlSize(controlSize)
            .buttonBorderShape(kind == .play || kind == .secondary ? .capsule : .circle)
            .font(MacHeroButtonMetrics.font)
            .lineLimit(1)
            // Native circle layout widths vary with the symbol, even when the bezels match.
            .frame(width: kind == .icon && controlSize == .extraLarge ? Self.circleDiameter : nil)
    }

    @ViewBuilder private func styled(_ content: Content) -> some View {
        if #available(macOS 26, *), !opaque {
            switch kind {
            case .play:
                content.buttonStyle(.glassProminent).tint(palette.accent)
            case .menu:
                content.menuStyle(.button).buttonStyle(GlassMenuTrigger()).tint(nil)
            case .icon, .secondary:
                content.buttonStyle(.glass).tint(nil)
            }
        } else if kind == .play {
            content.buttonStyle(.borderedProminent).tint(palette.accent)
        } else if kind == .menu {
            content.menuStyle(.button).buttonStyle(.bordered)
        } else {
            content.buttonStyle(.bordered)
        }
    }

    // Menu otherwise draws its own bezel. Size the trigger itself so the whole glass circle opens it.
    @available(macOS 26, *)
    private struct GlassMenuTrigger: ButtonStyle {
        @Environment(\.controlSize) private var controlSize

        func makeBody(configuration: Configuration) -> some View {
            let diameter: CGFloat = controlSize == .extraLarge ? MacHeroButton.circleDiameter : 28
            configuration.label
                .frame(width: diameter, height: diameter)
                .contentShape(.circle)
                .glassEffect(.regular.interactive(), in: .circle)
        }
    }
}

struct MacHeroVersionPicker: View {
    let library: MacLibrary
    let item: MediaItem
    let versions: [MediaVersion]
    @Binding var versionID: String?
    @Environment(MacSession.self) private var session

    var body: some View {
        Picker("Version", selection: $versionID) {
            if let mode = library.playback.settings.versionSelectionMode {
                Text(mode.title).tag(String?.none)
            } else {
                Text("Choose on first play").tag(String?.none)
            }
            ForEach(Array(versions.enumerated()), id: \.element.id) { index, version in
                if !session.spoilers.shouldHideText(for: item), let label = version.displayLabel {
                    Text(verbatim: label).tag(Optional(version.id))
                } else {
                    Text("Version \(index + 1)").tag(Optional(version.id))
                }
            }
        }.pickerStyle(.inline).labelsHidden()
    }
}

struct MacHeroPlay: View {
    let item: MediaItem
    let detail: Bool
    let version: MediaVersion?
    let quality: StreamingQuality?
    var versionPicker: MacHeroVersionPicker?
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette
    @Environment(\.appearsActive) private var active
    @Environment(\.macPlaylistOrigin) private var playlistOrigin
    @Environment(\.macDownloadOrigin) private var downloadOrigin
    @State private var resolver = MacHeroPlayback()
    @State private var requested = false

    var body: some View {
        let container = item.kind.needsPlaybackTargetResolution
        let target = container ? MacHeroPlayback.knownTarget(for: item, session: session) ?? item : item
        let extensionWidth = versionPicker == nil ? 0 : MacHeroButtonMetrics.height
        HStack(spacing: 0) {
            // Extend only the native button's bezel under the separate menu target.
            Button(action: play) {
                MacHeroPlayLabel(item: target, lightButton: lightButton)
                    .padding(.horizontal, 6)
                    .opacity(requested ? 0 : 1)
                    .overlay { if requested { ProgressView().controlSize(.small) } }
                    .padding(.trailing, extensionWidth)
            }
            .modifier(MacHeroButton(.play))
            .padding(.trailing, -extensionWidth)
            .contentShape([.interaction, .accessibility], .rect)
            .accessibilityIdentifier(detail ? "detail-hero-play" : "home-hero-play")
            if let versionPicker {
                Menu {
                    versionPicker
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.caption.bold())
                        .frame(width: MacHeroButtonMetrics.height, height: MacHeroButtonMetrics.height)
                        .overlay(alignment: .leading) {
                            Rectangle().opacity(0.3).frame(width: 1, height: 18)
                        }
                        .contentShape(.rect)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .foregroundStyle(lightButton ? Color.black : Color.white)
                .accessibilityLabel("Version")
                // AppKit otherwise reuses the split menu's previous checkmark.
                .id(version?.id)
            }
        }
        .layoutPriority(versionPicker == nil ? 0 : 1)
        .disabled(requested)
        .task(id: requested) {
            guard requested else { return }
            defer { requested = false }
            await resolver.play(item, session: session, quality: quality, detail: detail)
        }
    }

    private var lightButton: Bool { active ? !palette.isLight : palette.isLight }

    private func play() {
        if let origin = downloadOrigin, origin.matches(item, version: version) {
            Task { await origin.downloads.play(origin.record, session: session) }
        } else if item.kind.needsPlaybackTargetResolution {
            requested = true
        } else {
            session.play(item, version: version, quality: quality, playlistOrigin: playlistOrigin)
        }
    }
}

private struct MacHeroPlayLabel: View {
    let item: MediaItem
    let lightButton: Bool

    var body: some View {
        HStack {
            Image(systemName: "play.fill")
            if let progress = item.resumeProgressFraction, let remaining = item.resumeRemainingText {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        ResumeProgressCapsule(progress: progress, onLight: lightButton, width: 40, height: 5)
                        if let episode = item.seasonEpisodeLabel {
                            Text(verbatim: "\(episode) · \(remaining)").monospacedDigit()
                        } else {
                            Text(verbatim: remaining).monospacedDigit()
                        }
                    }.fixedSize()
                    Text("Resume")
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Resume")
                .accessibilityValue(Text("\(remaining) left"))
            } else {
                Text(item.playActionTitle)
                if let episode = item.seasonEpisodeLabel { Text(verbatim: episode).monospacedDigit() }
            }
        }
        .accessibilityElement(children: .combine)
        .lineLimit(1)
    }
}

private struct MacHeroWatchlist: View {
    private struct Load: Equatable {
        let root: UUID?
        let owner: UUID
        let favorite: Bool
        let retry: UUID
    }

    let owner: MacLibrary
    let item: MediaItem
    @Environment(MacSession.self) private var session
    @State private var resolved: MediaItem?
    @State private var pendingChange: MediaItem?
    @State private var failed = false
    @State private var retry = UUID()

    var body: some View {
        let saved = resolved?.isFavorite ?? false
        let action: MediaItemAction = saved ? .removeFromWatchlist : .addToWatchlist
        let label: LocalizedStringResource = failed ? "Retry" : action.title
        Button {
            if failed { retry = UUID() } else { pendingChange = resolved }
        } label: {
            Label { Text(label) } icon: {
                Image(systemName: failed ? "arrow.clockwise" : saved ? "bookmark.fill" : "bookmark")
            }
        }
        .modifier(MacHeroButton(.icon))
        .labelStyle(.iconOnly).help(Text(label))
        .disabled(pendingChange != nil || (!failed && resolved == nil))
        .task(id: Load(root: session.library?.revision, owner: owner.revision, favorite: item.isFavorite, retry: retry)) {
            failed = false
            resolved = nil
            do {
                let result = try await owner.heroWatchlistItem(item)
                try Task.checkCancellation()
                guard session.library?.source(owner.account.id) === owner else { return }
                resolved = result
            } catch { if !Task.isCancelled { failed = true } }
        }
        .task(id: pendingChange != nil) {
            guard let pendingChange else { return }
            defer { self.pendingChange = nil }
            guard !Task.isCancelled, session.library?.source(owner.account.id) === owner else { return }
            do {
                try await owner.toggle(pendingChange, favorite: true)
                guard !Task.isCancelled, session.library?.source(owner.account.id) === owner else { return }
                if session.library !== owner { session.library?.revision = UUID() }
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
                session.failure = .watchlistUpdateFailed
            }
        }
    }
}

private struct MacCardProgress: View {
    let progress: Double
    @ScaledMetric(relativeTo: .caption) private var height: CGFloat = 5

    var body: some View {
        ResumeProgressCapsule(progress: progress, onLight: false, width: .infinity,
                              height: height, flexesToFitRow: true)
            .accessibilityElement()
            .accessibilityLabel("Playback position")
            .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
    }
}

struct MacContinueWatchingRail: View {
    let title: Text
    var customTitle: String?
    let items: [MediaItem]
    let style: ContinueWatchingArtworkStyle
    let details: ContinueWatchingPlaybackDetails
    let action: ContinueWatchingAction
    let openDetails: (MediaItem) -> Void
    var browse: MacRailDestination?
    @Environment(MacSession.self) private var session

    var body: some View {
        let captions = style.showsCaptions(settings: session.viewer?.cards.captions ?? .default)
        let reservesSubtitle = captions && items.contains {
            $0.kind == .episode || $0.subtitle != nil || (details == .progressOnly && $0.cardRuntimeText != nil)
        }
        MacCardRail(title: title, customTitle: customTitle,
                    preferredWidth: (style.layout == .portrait ? CollectionSection.CardStyle.poster : .landscape).macWidth,
                    browse: browse, loadingCard: items.isEmpty ? .init(layout: .resume(style)) : nil) { width in
            ForEach(items, id: \.stablePresentationID) { item in
                MacContinueWatchingCard(item: item, style: style, details: details, action: action,
                                        openDetails: { openDetails(item) }, showsCaption: captions, reservesSubtitle: reservesSubtitle)
                    .frame(width: width)
            }
        }
    }
}

private struct MacContinueWatchingCard: View {
    let item: MediaItem
    let style: ContinueWatchingArtworkStyle
    let details: ContinueWatchingPlaybackDetails
    let action: ContinueWatchingAction
    let openDetails: () -> Void
    var showsCaption = true
    var reservesSubtitle = false
    @Environment(MacSession.self) private var session
    @Environment(\.locale) private var locale
    @State private var download: MacDownloadRequest?

    var body: some View {
        let playable = [.movie, .episode, .video].contains(item.kind)
            && item.locallyValidatedPlayableSource && !item.opensExternalSource
        let plays = playable && !item.isUpcomingUnaired && action == .play
        let spoilers = session.spoilers
        let title = item.posterCaptionText(spoilerSettings: spoilers)
        let value = item.posterCaptionSubtitle(continueWatchingSpoilers: spoilers, locale: locale)
        Button {
            if plays { session.play(item) } else { openDetails() }
        } label: {
            MacResumeCardFace(item: item, style: style, details: details, showsCaption: showsCaption,
                              reservesSubtitle: reservesSubtitle)
        }
        .modifier(MacBrowseCardInteraction())
        .accessibilityLabel(title)
        .accessibilityValue(Text(verbatim: value ?? ""))
        .help(value.map { title + Text(verbatim: " · \($0)") } ?? title)
        .accessibilityHint(plays ? Text("Play") : Text("Open detail page"))
        .contextMenu { MacContinueWatchingActions(item: item, openDetails: openDetails, download: $download) }
        .macDownloadPresentation($download)
    }
}

struct MacRail: View {
    let title: LocalizedStringResource
    let items: [MediaItem]
    var customTitle: String?
    var appearance = HomeRowAppearance()
    var captionView: CardCaptionView = .home
    var browse: MacRailDestination?

    var body: some View {
        MacCardRail(title: Text(title), customTitle: customTitle, preferredWidth: (appearance.style ?? .poster).macWidth,
                    browse: browse, loadingCard: items.isEmpty ? .init(style: appearance.style ?? .poster,
                        captionView: captionView, titleLogo: appearance.titleLogo) : nil) { width in
            ForEach(items, id: \.stablePresentationID) { item in
                MacPoster(item: item, appearance: appearance, captionView: captionView).frame(width: width)
            }
        }
    }
}

struct MacLibraryCard: View {
    let entry: AggregatedLibrary
    let width: CGFloat
    let showServer: Bool
    let style: CollectionSection.CardStyle?
    @Environment(MacSession.self) private var session
    private struct Cover: Hashable {
        let entry: AggregatedLibrary
        let owner: ObjectIdentifier
    }
    @State private var collage: (Cover, CGImage?)?

    private var caption: some View {
        VStack(alignment: .leading, spacing: 4) {
            entry.library.displayName.font(.headline).lineLimit(1)
            if showServer { Text(verbatim: entry.serverName).foregroundStyle(.secondary).lineLimit(1) }
        }
    }

    var body: some View {
        let library = session.library
        let cover = entry.library.imageURL == nil ? library.flatMap { $0.source(entry.accountID) }.flatMap { owner -> Cover? in
            guard owner.provider.kind != .mediaShare || owner.shares?.artwork.admits(owner) == true else { return nil }
            return Cover(entry: entry, owner: ObjectIdentifier(owner))
        } : nil
        let showsCaption = style != .featured && session.viewer?.cards.captions.showsLabels(in: .homeLibraries) != false
        let fallbackTitle = showsCaption || style == .featured ? nil : entry.library.displayName
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(.quaternary)
                .frame(width: width, height: style.map { width / $0.macAspect } ?? width * 0.6)
                .overlay {
                    if let url = entry.library.imageURL {
                        MacPosterArtwork(candidates: [.remote(url)], symbol: .media, title: fallbackTitle)
                    } else if let cover, let library {
                        let finished = collage?.0 == cover
                        let image = finished ? collage?.1 : library.artwork.cachedCollage(for: entry, library: library)
                        MacPosterReveal(image: image, unavailable: finished && image == nil) { bitmap in
                            if let bitmap { ArtworkFillImage(Image(decorative: bitmap, scale: 1)) }
                            else if finished && image == nil {
                                MediaArtworkPlaceholder(symbol: .media, cornerRadius: CardGeometry.radius, title: fallbackTitle)
                            } else { MediaArtworkSkeleton() }
                        }.id(cover)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if style == .featured {
                        MacFeaturedCaption { _ in caption }
                    }
                }
                .clipShape(CardGeometry.card)
            if showsCaption { caption }
        }
        .frame(width: width, alignment: .leading)
        .contentShape(.rect)
        .accessibilityLabel(entry.library.displayName)
        .accessibilityValue(Text(verbatim: showServer ? entry.serverName : ""))
        .help(entry.library.displayName + Text(verbatim: " · \(entry.serverName)"))
        .task(id: cover) {
            collage = nil
            guard let cover, let library else { return }
            do {
                let image = try await library.artwork.collage(for: entry, library: library)
                guard !Task.isCancelled, session.library === library else { return }
                collage = (cover, image)
            } catch is CancellationError {
                return
            } catch AppError.notFound {
                if !Task.isCancelled, session.library === library { collage = (cover, nil) }
            } catch {
                guard !Task.isCancelled, session.library === library else { return }
                collage = (cover, nil)
                PlozzLog.networking.error("Mac library cover unavailable.")
            }
        }
    }
}

private struct MacLiveRail: View {
    let catalog: MacLiveCatalog
    let name: String?
    let style: CollectionSection.CardStyle
    @Environment(MacSession.self) private var session

    var body: some View {
        let channels = catalog.snapshot.channels
        if !channels.isEmpty || catalog.loading {
            MacCardRail(title: Text("Live TV"), customTitle: name, preferredWidth: style.macWidth,
                        loadingCard: channels.isEmpty ? .init(layout: .artwork(aspect: style.macAspect)) : nil) { width in
                ForEach(channels) { channel in
                    Button { session.tune(channel.route) } label: {
                        MacLiveCard(channel: channel, style: style, width: width)
                    }.buttonStyle(MacHomeCardButtonStyle())
                        .accessibilityHint("Watch this channel")
                        .accessibilityIdentifier("home-live-channel-\(channel.route.channelID)")
                }
            }
        }
        if catalog.failed || catalog.model.preferencesIssue != nil {
            HStack {
                Text("Couldn’t load Live TV.")
                Button("Retry") {
                    catalog.model.retryPreferences()
                    Task { await catalog.loadHome() }
                }.disabled(catalog.loading)
            }.padding(.horizontal, MacPageLayout.inset)
        } else if channels.isEmpty && !catalog.loading {
            Text("No channels available").foregroundStyle(.secondary).padding(.horizontal, MacPageLayout.inset)
        }
    }
}

private struct MacLiveCard: View {
    let channel: HomeLiveTVChannel
    let style: CollectionSection.CardStyle
    let width: CGFloat
    @Environment(\.themePalette) private var palette

    var body: some View {
        HomeLiveTVCardContent(channel: channel, width: width, height: width / style.macAspect,
                              isPoster: style == .poster) { size in
            MacArtwork(url: channel.logoURL, maxPixels: 320) { image in
                if let image { image.resizable().scaledToFit() }
                else {
                    let initials = channel.name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)
                    Text(verbatim: String(initials).uppercased()).font(.title2.bold())
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            .padding(size.height * 0.15).frame(width: size.width, height: size.height)
            .background(.quaternary, in: CardGeometry.content).accessibilityHidden(true)
        }
        .background(palette.cardSurface, in: CardGeometry.card)
        .overlay { CardGeometry.card.strokeBorder(palette.cardBorder) }
        .contentShape(.rect)
        .help(Text(verbatim: "\(channel.name) · \(channel.sourceName)"))
    }
}

extension EnvironmentValues {
    @Entry var macHomeRailLayout = false
    @Entry var macBrowserPath: Binding<NavigationPath>? = nil
    @Entry var macHeroControlSize: ControlSize = .large
    @Entry var macPlaylistOrigin: VideoPlaylistPlaybackOrigin? = nil
}

struct MacRailLayout: Equatable {
    static let scrollerClearance: CGFloat = 16
    static let arrowWidth: CGFloat = 28
    static let inset: CGFloat = 48
    let count: Int
    let spacing: CGFloat
    let cardWidth: CGFloat
    let peekWidth: CGFloat
    var pitch: CGFloat { cardWidth + spacing }
    // Leave the peek empty on the final page so the last full card still snaps to the same column.
    var trailingInset: CGFloat { spacing + peekWidth }

    init(width: CGFloat, preferredWidth: CGFloat = CollectionSection.CardStyle.poster.macWidth,
         scale: CGFloat, gap: CGFloat = 20, home: Bool = false) {
        let spacing = gap * scale
        func fit(_ target: CGFloat, peek: CGFloat? = nil) -> (count: Int, width: CGFloat, spacing: CGFloat) {
            let preferred = target * scale
            let columns = MediaRailLayout.wholeCards(available: width, preferredSlot: preferred, spacing: spacing)
            return MediaRailLayout.fit(
                available: width, preferredCount: columns, spacing: spacing, maximumArtworkWidth: preferred * 1.25,
                peekWidth: peek, featured: target == CollectionSection.CardStyle.featured.macWidth
            )
        }
        let poster = CollectionSection.CardStyle.poster.macWidth
        let peek = home && preferredWidth != poster ? fit(poster).width * MediaRailLayout.peekFraction : nil
        let row = fit(preferredWidth, peek: peek)
        count = row.count
        cardWidth = row.width
        self.spacing = row.spacing
        peekWidth = peek ?? cardWidth * MediaRailLayout.peekFraction
    }
}

struct MacRailPaging: Equatable {
    let previous: Int?
    let next: Int?
    let nearEnd: Bool

    init(first: Int, total: Int, count: Int) {
        let end = max(0, total - count)
        let first = min(end, max(0, first))
        // The final page may overlap its predecessor. Back must restore that page's first card.
        let back = first == end ? max(0, first - 1) / count * count : max(0, first - count)
        previous = first > 0 ? back : nil
        next = first < end ? min(end, first + count) : nil
        nearEnd = end - first <= count / 2
    }
}

struct MacRailArrow: View {
    let forward: Bool
    let heading: Text
    let rowHovered: Bool
    let action: () -> Void
    @Environment(\.themePalette) private var palette
    @FocusState private var focused: Bool
    @State private var hovered = false

    var body: some View {
        let label = forward ? Text("Next") : Text("Previous")
        Button(action: action) {
            Image(systemName: forward ? "chevron.compact.right" : "chevron.compact.left")
                .flipsForRightToLeftLayoutDirection(true)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(palette.primaryText.opacity(hovered || focused ? 1 : 0.75))
                .frame(width: MacRailLayout.arrowWidth, height: 52)
                .background { Capsule().fill(.regularMaterial) }
                .opacity(rowHovered || hovered || focused ? 1 : 0)
                .frame(width: MacRailLayout.inset)
                // Keep the outer strip available to the expanding system scroller.
                .frame(width: MacRailLayout.inset - MacRailLayout.scrollerClearance,
                       alignment: forward ? .leading : .trailing)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($focused)
        .onHover { hovered = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityHint(heading)
        .padding(forward ? .trailing : .leading, MacRailLayout.scrollerClearance)
    }
}

// View-based pushes survive a sidebar switch outside the owning NavigationPath.
// Each See All visit keeps its own results and authorization scope in that path.
final class MacRailRoute: Hashable {
    enum Page {
        case custom(String)
        case related(LibraryMatchScope, [MediaItem])
        case filmography(MacPersonRoute, LocalizedStringResource, [MediaItem])
        case discovery(MacDiscovery.Audience, DiscoverBrowseModel, DiscoverFeed)
        case upcoming
    }

    let page: Page
    init(_ page: Page) { self.page = page }
    static func == (lhs: MacRailRoute, rhs: MacRailRoute) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    @MainActor @ViewBuilder
    func destination(in library: MacLibrary) -> some View {
        switch page {
        case .custom(let id): MacCustomRowDestination(library: library, id: id)
        case .related(let scope, let items): MacRelatedGrid(root: library, scope: scope, items: items)
        case .filmography(let person, let title, let items):
            MacFilmographyGrid(library: library, route: person, title: title, items: items)
        case .discovery(let scope, let model, let feed):
            MacDiscoverGrid(library: library, scope: scope, model: model, feed: feed)
        case .upcoming: MacUpcomingPage(library: library)
        }
    }
}

enum MacRailDestination {
    case home(@MainActor () -> Void)
    case page(MacRailRoute.Page)

    @MainActor @ViewBuilder
    func link<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        switch self {
        case .home(let open): Button(action: open, label: label)
        case .page(let page): NavigationLink(value: MacRailRoute(page), label: label)
        }
    }
}

private struct MacRailHitArea: Shape {
    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: MacRailLayout.scrollerClearance, dy: 0))
    }
}

struct MacCardRail<Cards: View>: View {
    let title: Text
    let customTitle: String?
    var preferredWidth: CGFloat = CollectionSection.CardStyle.poster.macWidth
    var showsHeading = true
    var initialIndex: Int?
    var browse: MacRailDestination?
    var loadingCard: MacPosterSkeleton?
    var loadMore: (@MainActor () async -> Void)?
    @State var hovered = false
    @ViewBuilder let cards: (CGFloat) -> Cards
    private var inset: CGFloat { editingHome ? MacPageLayout.spacing : MacRailLayout.inset }
    @Environment(\.macCardScale) private var scale
    @Environment(\.macHomeRailLayout) private var isHome
    @Environment(MacSidebarPresentation.self) private var sidebar: MacSidebarPresentation?
    @Environment(\.macEditingHome) private var editingHome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var leadingID: Subview.ID?
    @State private var layoutRevision = 0
    @State private var pagingAnimation = false
    @State private var pendingPage: Subview.ID?
    @State private var viewportWidth: CGFloat?
    @State private var visible = false

    var body: some View {
        let layout = MacRailLayout(width: viewportWidth ?? 900, preferredWidth: preferredWidth, scale: scale, home: isHome)
        let heading = customTitle.map { Text(verbatim: $0) } ?? title
        VStack(alignment: .leading, spacing: DesktopMediaRailLayout.headingSpacing) {
            if showsHeading {
                let titleLabel = heading.macRailHeading().lineLimit(1)
                Group {
                    if let browse, !editingHome {
                        browse.link {
                            HStack(spacing: 4) {
                                titleLabel
                                Image(systemName: "chevron.forward")
                                    .font(.title2.bold())
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(heading)
                        .accessibilityHint("See all")
                        .accessibilityAddTraits(.isHeader)
                    } else {
                        titleLabel
                    }
                }
                .help(heading)
                .macHomeRailHeading(editing: editingHome)
            }
            Group(subviews: cards(layout.cardWidth)) { cells in
                row(cells, layout: layout, heading: heading)
            }
        }
        .onHover { hovered = $0 }
    }

    private func row(_ cells: SubviewsCollection, layout: MacRailLayout, heading: Text) -> some View {
        let first = leadingID.flatMap { id in cells.firstIndex { $0.id == id } } ?? 0
        let paging = MacRailPaging(first: first, total: cells.count, count: layout.count)
        let placeholders = loadingCard == nil ? 0 : layout.count + 1
        let boundary = loadMore != nil && viewportWidth != nil && visible && paging.nearEnd ? cells.count : nil
        let target = editingHome ? nil : sidebar?.fittingWidth.map { $0 - inset }
        let waitForLanding = !isHome && viewportWidth != nil
        return ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: layout.spacing) {
                ForEach(cells) { $0 }
                if let loadingCard {
                    ForEach(0..<placeholders, id: \.self) { _ in
                        loadingCard.frame(width: layout.cardWidth)
                    }
                }
            }
            .scrollTargetLayout()
            .frame(width: max(0, CGFloat(cells.count + placeholders) * layout.pitch - layout.spacing), alignment: .leading)
            // A trailing scroll margin shifts the leading card on right-to-left resize.
            .padding(.trailing, layout.trailingInset)
        }
        .scrollDisabled(cells.isEmpty)
        .contentMargins(.leading, inset, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .scrollPosition(id: $leadingID, anchor: .leading)
        .id(layoutRevision)
        .contentShape(.interaction, MacRailHitArea())
        .onScrollPhaseChange { _, phase in
            pagingAnimation = phase == .animating
            guard !pagingAnimation, let target = pendingPage else { return }
            pendingPage = nil
            if phase == .idle { scroll(to: target) }
        }
        .onGeometryChange(for: CGFloat?.self) { proxy in
            let measured = proxy.size.width - inset
            // Refit to the measured width when the estimate clears, even if the
            // last geometry change arrived before the animation finished.
            guard let target else { return measured }
            if waitForLanding, abs(measured - target) >= 0.5 { return nil }
            return target
        } action: { width in
            guard let width, width != viewportWidth else { return }
            if viewportWidth == nil, let initialIndex, initialIndex > 0, !cells.isEmpty {
                let fitted = MacRailLayout(width: width, preferredWidth: preferredWidth, scale: scale, home: isHome)
                leadingID = cells[min(initialIndex, max(0, cells.count - fitted.count))].id
            }
            viewportWidth = width
        }
        .onChange(of: layout) { [first] _, layout in
            pendingPage = nil
            pagingAnimation = false
            guard first > 0, !cells.isEmpty else { return }
            // Restore the same card instead of AppKit's previous pixel offset.
            leadingID = cells[min(first, max(0, cells.count - layout.count))].id
            layoutRevision &+= 1
        }
        .onScrollVisibilityChange(threshold: 0.1) { visible = $0 }
        .task(id: boundary) {
            if boundary != nil { await loadMore?() }
        }
        .overlayPreferenceValue(MacPlayerArtworkBounds.self) { bounds in
            GeometryReader { proxy in
                let center = bounds.map { proxy[$0].midY } ?? proxy.size.height / 2
                HStack(spacing: 0) {
                    if let previous = paging.previous, !editingHome {
                        MacRailArrow(forward: false, heading: heading, rowHovered: hovered) {
                            scroll(to: cells[previous].id)
                        }
                    }
                    Spacer(minLength: 0)
                    if let next = paging.next, !editingHome {
                        MacRailArrow(forward: true, heading: heading, rowHovered: hovered) {
                            scroll(to: cells[next].id)
                        }
                    }
                }
                .position(x: proxy.size.width / 2, y: center)
            }
        }
    }

    private func scroll(to id: Subview.ID) {
        // SwiftUI can discard a reversal while the previous page is still settling.
        if pagingAnimation {
            pendingPage = id
            return
        }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) {
            leadingID = id
        }
    }
}

// Keep one label subtree through edit mode; swapping styles remounts loaded artwork.
private struct MacHomeCardButtonStyle: ButtonStyle {
    @Environment(\.macEditingHome) private var editing
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let opacity = configuration.isPressed ? 0.75 : 1.0
        configuration.label.opacity(enabled || editing ? opacity : 0.5)
    }
}

struct MacBrowseCardInteraction: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.macHomeRailLayout) private var isHome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        let highlighted = enabled && (hovered || focused)
        Group {
            if isHome { content.buttonStyle(MacHomeCardButtonStyle()) }
            else { content.buttonStyle(.plain) }
        }
        .focused($focused)
        .pointerStyle(.link)
        .brightness(highlighted ? (scheme == .dark ? 0.07 : -0.07) : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
        .onHover { [hovered = $hovered] inside in hovered.wrappedValue = inside }
    }
}

struct MacPoster: View {
    let item: MediaItem
    var source: String?
    var appearance = HomeRowAppearance()
    var captionView: CardCaptionView = .home
    var catalog: SeerService?
    var playlistOrigin: VideoPlaylistPlaybackOrigin?
    var open: ((MediaItem) -> Void)?
    @Environment(MacSession.self) private var session
    @Environment(\.plozzShowsUnwatchedEpisodeCount) private var showsCount
    @State private var download: MacDownloadRequest?

    func status(spoilers: SpoilerSettings, showsCount: Bool) -> (seerConnected: Bool, accessibilityValue: Text) {
        let playback = MediaPlaybackIndicatorState(item)
        let hidden = item.isUpcomingUnaired || spoilers.shouldHideThumbnail(for: item)
        let connected = playback.isNotInLibrary && catalog?.showsRequestMark(for: item) == true
        if let mark = playback.visibleLibraryMark(hidesStatus: hidden, seerConnected: connected) {
            return (connected, Text(mark.accessibilityLabel))
        }
        let subtitle = Text(verbatim: source ?? "")
        guard let count = playback.episodeCountAccessibilityLabel(enabled: showsCount, hidesStatus: hidden) else {
            return (false, subtitle)
        }
        return (false, source == nil ? Text(count) : subtitle + Text(verbatim: ", ") + Text(count))
    }

    var body: some View {
        let title = session.spoilers.title(for: item)
        let status = status(spoilers: session.spoilers, showsCount: showsCount)
        let style = appearance.style ?? .poster
        let captions = session.viewer?.cards.captions ?? .default
        let showsCaption = style != .featured && captions.showsLabels(
            in: captionView, hasArtworkTitle: style == .landscape && appearance.titleLogo == .on
        )
        let card = VStack(alignment: .leading, spacing: 8) {
            MacCardFace(item: item, style: style, titleLogo: appearance.titleLogo, showsCaption: showsCaption,
                        area: captionView.artworkArea, seerConnected: status.seerConnected)
                .anchorPreference(key: MacPlayerArtworkBounds.self, value: .bounds) { $0 }
            if showsCaption {
                Text(verbatim: title).font(.headline).lineLimit(1)
                if let source { Text(verbatim: source).lineLimit(1).foregroundStyle(.secondary) }
            }
        }
        .macCardPresentation(session.viewer?.cards.style ?? .default)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(.rect)
        Group {
            if let open {
                Button { open(item) } label: { card }
            } else {
                NavigationLink(value: MacTitleRoute(item: item, playlistOrigin: playlistOrigin)) { card }
            }
        }
        .modifier(MacBrowseCardInteraction())
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(status.accessibilityValue)
        .help([title, source].compactMap { $0 }.joined(separator: " · "))
        .contextMenu {
            MacDownloadMenuAction(item: item, request: $download)
            MacProviderActions(item: item)
        }
        .macDownloadPresentation($download)
    }
}

private struct MacFeaturedCaption<Caption: View>: View {
    var showsProgress = false
    @ViewBuilder let caption: (CGSize) -> Caption

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            caption(size)
                .foregroundStyle(.white)
                .padding(size.width * 0.065)
                .padding(.bottom, showsProgress ? 10 : 0)
                .frame(width: size.width, height: size.height, alignment: .bottomLeading)
                .background(FeaturedArtwork.scrim(height: size.height))
        }
        .allowsHitTesting(false)
    }
}

extension View {
    func macWatchStatus(_ item: MediaItem, spoilers: SpoilerSettings, visible: Bool = true,
                        seerConnected: Bool = false, cornerRadius: CGFloat = CardGeometry.radius) -> some View {
        overlay(alignment: .topTrailing) {
            if visible {
                MacCardWatchMark(item, spoilers: spoilers, seerConnected: seerConnected)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
    }
}

private struct MacCardWatchMark: View {
    private let playback: MediaPlaybackIndicatorState
    private let hidden: Bool
    private let seerConnected: Bool
    @Environment(\.plozzWatchStatusIndicator) private var indicator
    @Environment(\.plozzShowsUnwatchedEpisodeCount) private var showsCount
    @Environment(\.plozzEpisodeCountBadgeStyle) private var countStyle
    @Environment(\.macCardScale) private var scale
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1

    init(_ item: MediaItem, spoilers: SpoilerSettings, seerConnected: Bool) {
        playback = MediaPlaybackIndicatorState(item)
        hidden = item.isUpcomingUnaired || spoilers.shouldHideThumbnail(for: item)
        self.seerConnected = seerConnected
    }

    var body: some View {
        let factor = max(0.85, scale) * textScale / 2
        let size = MediaWatchIndicatorStyle.badgeSize * factor
        let inset = MediaWatchIndicatorStyle.floatingInset(for: size)
        switch MediaPlaybackIndicatorPresentation.status(for: playback, hidesStatus: hidden, indicator: indicator,
                                                        showsEpisodeCount: showsCount, seerConnected: seerConnected) {
        case .library(let mark):
            MediaArtworkChromeScrim(top: true, bottom: false)
                .overlay(alignment: .topTrailing) {
                    MediaLibraryMarkView(mark: mark, size: size).padding(inset)
                }
        case .episodeCount(let count):
            MediaEpisodeCountBadge(count: count, style: countStyle, size: size, cornerRadius: CardGeometry.radius)
                .padding(countStyle == .floating ? inset : 0)
        case .watched:
            MediaWatchedBadge(size: size).padding(inset)
        case .unwatched:
            MediaUnwatchedCorner(size: MediaWatchIndicatorStyle.flagSize * factor)
        case nil:
            EmptyView()
        }
    }
}

struct MacCardFace: View {
    let item: MediaItem
    let style: CollectionSection.CardStyle
    let titleLogo: LandscapeTitleLogo
    var showsCaption = true
    var area: ArtworkArea = .homeRows
    var showsStatus = true
    var seerConnected = false
    var featuredSubtitle: LocalizedStringResource?
    var cornerRadius = CardGeometry.radius
    @Environment(MacSession.self) private var session
    @Environment(\.plozzShowsProgressBars) private var progressBars
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings

    private var candidates: [ArtworkReference] {
        if style == .featured {
            return item.featuredArtworkReferences(spoilers: session.spoilers)
        }
        if style == .poster {
            if item.artworkSelections.isEmpty {
                return (item.posterURL ?? item.backdropURL).map { [.remote($0)] } ?? []
            }
            let placement: ArtworkPlacement = switch item.kind {
            case .episode: .seriesPoster
            case .season: .seasonPoster
            default: .poster
            }
            let references = item.artworkReferences(for: placement)
            let primary = placement == .poster ? [] : item.artworkReferences(for: .poster)
            return references + primary + (item.libraryArtworkURL(item.backdropURL).map { [.remote($0)] } ?? [])
        }
        let placements: [ArtworkPlacement] = item.kind == .episode && !item.artworkSelections.isEmpty
            ? [.episodeThumbnail, .landscapeCard, .homeHero, .poster] : [.landscapeCard, .homeHero, .poster]
        return placements.flatMap { item.artworkReferences(for: $0) }
    }

    var body: some View {
        let spoilers = session.spoilers
        let artwork = MacEpisodeArtwork(item, candidates: candidates, spoilers: spoilers, portrait: style == .poster)
        let placements: [ArtworkPlacement] = switch style {
        case .poster: [.poster]
        case .landscape: [.landscapeCard, .detailBackdrop]
        case .featured: [.homeHero]
        }
        let needsTitle = !showsCaption && style != .featured && !(style == .landscape && titleLogo == .on)
        let face = Color.clear.aspectRatio(style.macAspect, contentMode: .fit)
            .fixedSize(horizontal: false, vertical: true)
            .overlay {
                MacPreferredArtwork(item: item, area: area, placements: placements,
                                    local: artwork.candidates, prefersPortraitHero: style == .featured) { candidates in
                    let posterFallback = style == .featured && !spoilers.shouldHideThumbnail(for: item)
                        ? item.artworkReferences(for: .poster) : []
                    MacPosterArtwork(candidates: candidates + posterFallback, blurred: artwork.blurred, symbol: .init(for: item),
                                     title: needsTitle ? Text(verbatim: spoilers.title(for: item)) : nil,
                                     cornerRadius: cornerRadius)
                }
            }
        Group {
            if style == .poster, !progressBars || item.resumeProgressFraction == nil {
                face
            } else {
                decorated(face, spoilers: spoilers)
            }
        }
        .macWatchStatus(item, spoilers: spoilers, visible: showsStatus, seerConnected: seerConnected,
                        cornerRadius: cornerRadius)
    }

    private func decorated(_ face: some View, spoilers: SpoilerSettings) -> some View {
        let hidden = spoilers.shouldHideText(for: item)
        return face
            .overlay(alignment: .bottomLeading) {
                if style == .featured {
                    let title = spoilers.title(for: item)
                    MacFeaturedCaption(showsProgress: progressBars && item.resumeProgressFraction != nil) { size in
                        VStack(alignment: .leading, spacing: 8) {
                            MacLogoArtwork(item: item, area: area, local: item.artworkReferences(for: .logo)) { logo, pending in
                                if let logo {
                                    MacWordmarkImage(logo: logo, bounds: CGSize(width: size.width * 0.72, height: size.height * 0.19))
                                } else if !pending {
                                    Text(verbatim: title).font(.title2.bold()).lineLimit(2)
                                }
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(verbatim: title))
                            let rating = showsContentRatings ? item.ratingBadge.map { ContentRatingPresentation($0.label).text } : nil
                            let metadata = [item.seasonEpisodeLabel, hidden ? nil : item.genres.first,
                                            item.productionYear.map(String.init), rating].compactMap { $0 }
                            if let featuredSubtitle {
                                Text(featuredSubtitle).font(.subheadline.weight(.medium)).lineLimit(2)
                            } else if !metadata.isEmpty {
                                Text(verbatim: metadata.joined(separator: " · "))
                                    .font(.body.weight(.medium)).lineLimit(2)
                            }
                        }
                    }
                } else if style == .landscape, titleLogo == .on {
                    MacLogoArtwork(item: item, area: area, local: item.artworkReferences(for: .logo)) { logo, pending in
                        if let logo {
                            GeometryReader { proxy in
                                MacWordmarkImage(logo: logo, bounds: proxy.size)
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }.padding(24)
                        } else if !pending && !showsCaption {
                            Text(verbatim: spoilers.title(for: item)).font(.title2.bold()).foregroundStyle(.white)
                                .multilineTextAlignment(.center).lineLimit(2).padding()
                                .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.4))
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottom) {
                if progressBars, let progress = item.resumeProgressFraction {
                    MacCardProgress(progress: progress)
                        .padding([.horizontal, .bottom], 8)
                        .padding(.top, 16)
                        .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom))
                }
            }
    }
}

struct MacMediaGrid<Content: View>: View {
    var landscape = false
    @ViewBuilder let content: () -> Content
    @Environment(\.macCardScale) private var scale

    var body: some View {
        let layout = MacGridLayout(landscape: landscape, scale: scale)
        let size = GridItem.Size.adaptive(minimum: layout.minimum, maximum: layout.maximum)
        LazyVGrid(columns: [GridItem(size, spacing: layout.spacing, alignment: .topLeading)],
                  alignment: .leading, spacing: 20 * scale, content: content)
            .padding(.horizontal, layout.inset)
    }
}

struct MacGrid: View {
    let items: [MediaItem]
    var library: MacLibrary?
    var landscape = false
    var captionView: CardCaptionView = .browse
    var railTitle: Text?
    var browse: MacRailDestination?
    var focus: FocusState<String?>.Binding?
    var open: ((MediaItem) -> Void)?
    @Environment(\.locale) private var locale

    private func caption(for item: MediaItem) -> String? {
        if captionView == .search, let status = item.macDiscoveryStatus { return status.macString(locale: locale) }
        if let library, !library.additional.isEmpty, let id = item.sourceAccountID,
           let owner = library.source(id) {
            return owner.sourceLabel
        }
        let facts = item.metadataComponents(maxGenres: 0)
        if let episode = item.seasonEpisodeLabel { return episode }
        return facts.isEmpty ? nil : facts.joined(separator: " · ")
    }

    var body: some View {
        if let railTitle {
            MacCardRail(title: railTitle, customTitle: nil, browse: browse) { width in posters(width: width) }
        } else {
            MacMediaGrid(landscape: landscape) { posters() }
        }
    }

    private func posters(width: CGFloat? = nil) -> some View {
        let catalog = captionView == .search ? library?.searchDiscovery?.seer : nil
        return ForEach(items, id: \.stablePresentationID) { item in
            let poster = MacPoster(item: item, source: caption(for: item), appearance: .init(style: landscape ? .landscape : .poster),
                                   captionView: captionView, catalog: catalog, open: open)
                .frame(width: width)
            if let focus, let open {
                poster.focusable(true, interactions: .edit)
                    .focused(focus, equals: item.stablePresentationID)
                    .onKeyPress(keys: [.return, .space], phases: .down) { _ in open(item); return .handled }
            } else {
                poster
            }
        }
    }
}

struct MacBrowseFailure: View {
    let message: LocalizedStringResource
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Label { Text(message) } icon: { Image(systemName: "exclamationmark.circle") }
            Button("Retry", action: retry)
        }.padding(.horizontal, MacPageLayout.inset)
    }
}

private struct MacBrowseSort: View {
    @Binding var sort: CoreModels.SortDescriptor
    let fields: [SortField]

    var body: some View {
        Picker("Sort By", selection: Binding(get: { sort.field }, set: {
            sort = .init(field: $0, direction: $0.defaultDirection)
        })) {
            ForEach(fields, id: \.self) { Text($0.displayName).tag($0) }
        }
        if sort.field != .random {
            Picker("Order", selection: $sort.direction) {
                ForEach(SortDirection.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
        }
    }
}

private struct MacSection: View {
    let owner: MacLibrary
    private var provider: any MediaProvider { owner.provider }
    let section: MediaLibrary
    @State private var request = PageRequest()
    @State private var capabilities: LibraryQueryCapabilities?
    @State private var selection: LibraryContentMode?

    var body: some View {
        let modes = owner.homePresentation.settings.visibleModes(supported: LibraryContentMode.supported(for: section.kind, provider: provider))
        let initial = owner.homePresentation.settings.navigation.order.isEmpty && modes.contains(.titles) ? .titles : modes.first
        let mode = selection.flatMap { modes.contains($0) ? $0 : nil } ?? initial ?? .titles
        Group {
            if mode == .recommended {
                MacLibraryRecommendations(owner: owner, section: section)
            } else {
                MacSectionPage(owner: owner, section: section, request: request, mode: mode) { request.filters = .all }
            }
        }
            .id(mode)
            .id(owner.catalogRevision)
            .id([request.sort.field.rawValue, request.sort.direction.rawValue, request.filters.filter.rawValue])
            .toolbar {
                if section.kind != .folder, let files = (provider as? any MediaFileBrowsing)?.fileBrowserLibrary,
                   files.id != section.id {
                    NavigationLink(value: MacTitleRoute(item: MediaItem(
                        id: files.id, title: files.title, kind: .folder, allowsTitleBasedMetadataMatching: false,
                        sourceAccountID: owner.account.id
                    ))) {
                        Label("Browse Files", systemImage: "folder")
                    }
                }
                if modes.count > 1 {
                    Picker("Browse", selection: Binding(get: { mode }, set: { selection = $0 })) {
                        ForEach(modes, id: \.self) { Text($0.displayName).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden()
                }
                if mode == .titles, let capabilities, let query = provider as? any MediaLibraryQueryProviding {
                    Menu("Sort and Filter", systemImage: "line.3.horizontal.decrease") {
                        MacBrowseSort(sort: $request.sort, fields: query.supportedSortFields(in: section.id, kind: section.kind)
                            .filter { capabilities.nativeSortFields.contains($0) })
                        if capabilities.nativeFilters.count > 1 {
                            Picker("Filter", selection: $request.filters.filter) {
                                ForEach(capabilities.filters.filter { capabilities.nativeFilters.contains($0) }, id: \.self) { filter in
                                    switch filter.displayName {
                                    case .localized(let label): Text(label).tag(filter)
                                    case .format(let label): Text(verbatim: label).tag(filter)
                                    }
                                }
                            }
                        }
                    }.help("Sort and Filter")
                }
            }
            .task {
                guard let query = provider as? any MediaLibraryQueryProviding else { return }
                do {
                    try await query.prepareLibraryQueryCapabilities()
                    try Task.checkCancellation()
                    capabilities = query.libraryQueryCapabilities(in: section.id, kind: section.kind)
                } catch {
                    if !Task.isCancelled { PlozzLog.playback.error("Library query options unavailable.") }
                }
            }
    }
}

private struct MacSectionPage: View {
    let owner: MacLibrary
    let section: MediaLibrary
    let request: PageRequest
    let mode: LibraryContentMode
    var collectionMembers = false
    let clearFilters: () -> Void
    @State private var items: [MediaItem] = []
    @State private var total: Int?
    @State private var start = 0
    @State private var more = true
    @State private var failure: LocalizedStringResource?

    private var landscape: Bool {
        guard mode == .collections else { return false }
        let address = LibraryPresentationSettings.collectionCoverAddress(accountID: owner.account.id, libraryID: section.id)
        return owner.homePresentation.settings.collectionCoverLayout(at: address).style(for: items) == .landscape
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MacPageLayout.spacing) {
                MacPageHeader(mode == .titles ? section.displayName : Text(mode.displayName), count: total)
                if !items.isEmpty {
                    MacGrid(items: items, landscape: landscape, captionView: mode.cardCaptionView)
                }
                if let failure {
                    MacBrowseFailure(message: failure) { self.failure = nil }
                } else if more {
                    Group {
                        if items.isEmpty { MacPosterGridLoading(landscape: landscape, captionView: mode.cardCaptionView) }
                        else { ProgressView().frame(maxWidth: .infinity) }
                    }.task(id: start) {
                        do {
                            var next = request
                            next.startIndex = start
                            guard owner.authorized else { throw AppError.unauthorized }
                            let page: MediaPage
                            if mode == .playlists || mode == .collections {
                                let expected: MediaItemKind = mode == .playlists ? .playlist : .collection
                                if mode == .playlists {
                                    page = try await owner.provider.videoPlaylists(in: section.id, page: .init(startIndex: start))
                                } else {
                                    page = try await owner.provider.collections(in: section.id, page: .init(startIndex: start))
                                }
                                guard page.startIndex == start, page.items.count <= PageRequest.defaultLimit,
                                      page.totalCount >= page.endIndex, !page.items.isEmpty || !page.hasMore,
                                      page.items.allSatisfy({ !$0.id.isEmpty && $0.kind == expected
                                          && MacPlayerShelves.belongs($0, to: owner.account.id) }) else {
                                    throw AppError.invalidResponse
                                }
                            } else if collectionMembers {
                                page = try await owner.provider.collectionMembers(of: section.id, page: next)
                                guard page.startIndex == start, page.totalCount >= page.endIndex,
                                      !page.items.isEmpty || !page.hasMore else { throw AppError.invalidResponse }
                            } else if mode == .folders {
                                page = try await owner.provider.items(in: section.id, kind: .folder, page: .init(startIndex: start))
                            } else {
                                page = try await owner.provider.items(in: section.id, kind: section.kind, page: next)
                            }
                            try Task.checkCancellation()
                            guard owner.authorized, page.items.allSatisfy({ MacPlayerShelves.belongs($0, to: owner.account.id) }) else {
                                throw AppError.unauthorized
                            }
                            total = page.totalCount
                            var seen = Set(items.map(\.stablePresentationID))
                            items += page.items.map { $0.taggingSource(owner.account.id) }.filter { seen.insert($0.stablePresentationID).inserted }
                            more = page.hasMore && page.endIndex > start
                            start = page.endIndex
                        } catch {
                            if !Task.isCancelled { failure = (error as? AppError)?.userMessage ?? "Couldn’t load this library." }
                        }
                    }
                } else if items.isEmpty, mode == .playlists {
                    ContentUnavailableView("No playlists in this library.", systemImage: "list.and.film")
                } else if items.isEmpty, mode == .collections {
                    ContentUnavailableView("No collections in this library.", systemImage: "rectangle.stack")
                } else if items.isEmpty, mode == .titles, !request.filters.isEmpty {
                    ContentUnavailableView {
                        Label("No titles match these filters.", systemImage: "line.3.horizontal.decrease.circle")
                    } actions: {
                        Button("Clear Filters", action: clearFilters)
                    }
                } else if items.isEmpty {
                    ContentUnavailableView("No videos", systemImage: "film")
                }
            }.padding(.vertical, MacPageLayout.verticalInset)
        }
    }
}

private struct MacSearch: View {
    let library: MacLibrary
    @Bindable var search: MacSearchState

    var body: some View {
        let request = search.request(in: library)
        Group {
            if request.term.isEmpty {
                MacSearchLanding(library: library, prompt: library.searchPrompt) { search.focusRequest += 1 }
            } else {
                MacSearchResults(library: library, search: search, request: request)
                    .id(request.term)
            }
        }
        .toolbar { MacDetailToolbarSpacer() }
    }
}

extension MacLibrary {
    var searchPrompt: LocalizedStringResource {
        ([self] + additional).contains { $0.active && $0.provider is any LibraryStudioProviding }
            ? "Search titles, people, and studios" : "Search titles and people"
    }

    var searchSuggestions: [MediaItem] {
        guard home.isGlobalRowEnabled(.recentlyAdded) else { return [] }
        return HomeRecentlyAddedPolicy.items(visibleSearchItems(recent), hideWatched: home.visibility.hideWatchedRecentlyAdded)
    }

    func visibleSearchItems(_ items: [MediaItem]) -> [MediaItem] {
        guard active, !items.isEmpty else { return [] }
        let scope = discoveryScope
        let accounts = Set(([self] + additional).filter(\.authorized).map(\.account.id))
        // A cached merged title can still carry artwork or routes from a now-hidden copy.
        return items.filter { item in
            guard let id = item.sourceAccountID, accounts.contains(id),
                  scope.allows(accountID: id, libraryID: item.libraryID),
                  item.additionalSourceAccountIDs.allSatisfy(accounts.contains),
                  item.artworkSourceAccountIDsByURL.values.allSatisfy(accounts.contains) else { return false }
            return item.sources.allSatisfy {
                accounts.contains($0.accountID) && scope.allows(accountID: $0.accountID, libraryID: $0.libraryID)
            }
        }
    }
}

struct MacSearchLanding: View {
    let library: MacLibrary
    let prompt: LocalizedStringResource
    let focusSearch: () -> Void
    @Environment(MacSession.self) private var session
    @Environment(\.macBrowserPath) private var path
    @State private var audience: RecentSearchStore.Audience?
    @State private var selections: [RecentSearchResult] = []
    @State private var failed = false

    var body: some View {
        let suggestions = library.searchSuggestions
        let history = session.searchHistory(for: library)
        let recent = history?.audience == audience ? selections : []
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MacPageLayout.spacing) {
                if suggestions.isEmpty && recent.isEmpty && !failed && library.searchDiscovery == nil {
                    ContentUnavailableView {
                        Label { Text(prompt) } icon: { Image(systemName: "magnifyingglass") }
                    } description: {
                        Text("Results come from your selected libraries.")
                    }
                        .frame(maxWidth: .infinity)
                }
                if let history, !recent.isEmpty || failed {
                    HStack {
                        Text("Recently Searched").macRailHeading()
                        Spacer()
                        Button("Clear") {
                            guard let active = session.searchHistory(for: library), active.audience == history.audience else { return }
                            active.store.clear()
                            selections = []
                            failed = false
                            focusSearch()
                        }
                        .accessibilityLabel("Clear recent searches")
                    }
                    .padding(.horizontal, MacPageLayout.inset)
                    if failed { Text("Recent searches unavailable").padding(.horizontal, MacPageLayout.inset) }
                    ForEach(recent) { result in
                        switch result {
                        case .item(let item):
                            recentTitle(item, audience: history.audience)
                        case .person(let person):
                            MacSearchPeople(library: library, people: [person]) { hit in
                                reopen(.person(hit), audience: history.audience)
                            }
                        }
                    }
                }
                if let discovery = library.searchDiscovery, let scope = discovery.audience {
                    MacDiscoverBrowse(discovery: discovery, scope: scope).id(scope)
                } else if !suggestions.isEmpty {
                    Text("Recently Added").macRailHeading().padding(.horizontal, MacPageLayout.inset)
                    MacGrid(items: suggestions, library: library, captionView: .search)
                }
            }
            .padding(.vertical, MacPageLayout.verticalInset)
        }
        .onChange(of: history?.audience, initial: true) { _, next in
            audience = next
            load(history?.store)
        }
    }

    private func load(_ store: RecentSearchStore?) {
        do {
            selections = try store?.results() ?? []
            failed = false
        } catch {
            PlozzLog.app.error("Could not read local search selections.")
            selections = []
            failed = true
        }
    }

    private func reopen(_ result: RecentSearchResult, audience: RecentSearchStore.Audience) -> Bool {
        guard let active = session.searchHistory(for: library), active.audience == audience,
              selections.contains(where: { $0.id == result.id }) else { return false }
        session.recordSearchSelection(result, in: active.store)
        load(active.store)
        return true
    }

    private func recentTitle(_ item: MediaItem, audience: RecentSearchStore.Audience) -> some View {
        Button {
            guard let path, reopen(.item(item), audience: audience) else { return }
            library.openSearchItem(item, path: path)
        } label: {
            HStack(spacing: 14) {
                let width: CGFloat = 44
                MacCardFace(item: item, style: .poster, titleLogo: .off, area: .search, showsStatus: false,
                            cornerRadius: CardGeometry.compactSearchRadius(width: width))
                    .frame(width: width).frame(width: 54, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: session.spoilers.title(for: item)).font(.headline).lineLimit(2)
                    if let label = item.seasonEpisodeLabel ?? item.productionYear.map(String.init) {
                        Text(verbatim: label).foregroundStyle(.secondary)
                    }
                    if !library.additional.isEmpty, let owner = library.source(item.sourceAccountID) {
                        Text(verbatim: owner.sourceName).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Image(systemName: "chevron.forward").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .modifier(MacBrowseCardInteraction())
        .padding(.horizontal, MacPageLayout.inset)
    }
}

struct MacSearchResults: View {
    let library: MacLibrary
    let search: MacSearchState
    let request: MacSearchState.Request
    @Environment(MacSession.self) private var session
    @Environment(\.macBrowserPath) private var path

    var body: some View {
        let results = search.results(for: request, in: library)
        let scopes = results.scopes
        let selected = scopes.contains(search.selection) ? search.selection : .topResults
        let items = SearchSection.results(in: results.sections, scope: selected)
        let people = results.sections.first { $0.kind == selected }?.people ?? []
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MacPageLayout.spacing) {
                let count = people.count + items.count
                MacPageHeader(Text("Results for “\(request.term)”"), count: results.loading ? nil : count)
                if scopes.count > 1 {
                    let picker = Picker("Search results", selection: Binding(get: { selected }, set: { search.selection = $0 })) {
                        ForEach(scopes, id: \.self) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        picker.labelsHidden().pickerStyle(.segmented).fixedSize()
                        picker.labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
                        picker.labelsHidden().pickerStyle(.menu).fixedSize()
                    }.padding(.horizontal, MacPageLayout.inset)
                }
                if !items.isEmpty {
                    MacGrid(items: items, library: library, captionView: .search) { item in
                        guard let path, search.record(.item(item), for: request, in: library, session: session) else { return }
                        library.openSearchItem(item, path: path)
                    }
                }
                if !people.isEmpty {
                    MacSearchPeople(library: library, people: people) { hit in
                        search.record(.person(hit), for: request, in: library, session: session)
                    }
                }
                if let failure = results.failure {
                    MacBrowseFailure(message: failure) { search.invalidate() }
                } else if results.loading {
                    if count == 0 { MacPosterGridLoading(captionView: .search) }
                    else { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
                } else if results.items.isEmpty && results.people.isEmpty {
                    ContentUnavailableView.search(text: request.term)
                }
            }.padding(.vertical, MacPageLayout.verticalInset)
        }
        .task(id: request) { await search.load(request, in: library) }
    }
}

private extension MacLibrary {
    var watchlistTitle: Text {
        home.visibility.homeRowName(for: .global(.watchlist)).map { Text(verbatim: $0) }
            ?? Text(HomeGlobalRow.watchlist.title)
    }
}

private struct MacWatchlist: View {
    let library: MacLibrary

    var body: some View {
        @Bindable var browse = library.watchlistBrowse
        let items = library.feeds.watchlist
        let failed = library.feeds.watchlistFailed
        let query = browse.preferences
        let visible = query == .default ? items : items.map { query.items(from: $0) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MacPageLayout.spacing) {
                MacPageHeader(library.watchlistTitle, count: visible?.count)
                if failed {
                    MacBrowseFailure(message: "Some Watchlists couldn’t load.") { library.revision = UUID() }
                }
                if let visible, !visible.isEmpty {
                    MacGrid(items: visible, library: library, captionView: .watchlist)
                } else if !failed {
                    if items == nil {
                        MacPosterGridLoading(captionView: .watchlist)
                    } else if query.filter != .all, items?.isEmpty == false {
                        ContentUnavailableView {
                            Label("No titles match these filters.", systemImage: "line.3.horizontal.decrease.circle")
                        } actions: {
                            Button("Clear Filters") { browse.preferences.filter = .all }
                        }
                    } else {
                        ContentUnavailableView("No saved titles", systemImage: "bookmark",
                                               description: Text("Add a movie or show from its details page."))
                            .frame(maxWidth: .infinity)
                    }
                }
            }.padding(.vertical, MacPageLayout.verticalInset)
        }
        .toolbar {
            if (items?.count ?? 0) > 1 || query != .default {
                Menu("Sort and Filter", systemImage: "line.3.horizontal.decrease") {
                    MacBrowseSort(sort: $browse.preferences.sort, fields: WatchlistBrowsePreferences.sortFields)
                    Picker("Filter", selection: $browse.preferences.filter) {
                        ForEach(WatchlistMediaFilter.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                }.help("Sort and Filter")
            }
        }
        .task(id: library.revision) { await library.feeds.loadWatchlist(in: library) }
    }
}

struct MacDetailServerPicker: View {
    let root: MacLibrary
    let choices: [MediaSourceRef]
    @Binding var selection: String

    var body: some View {
        Picker("Server", selection: $selection) {
            ForEach(choices) { copy in
                if let source = root.source(copy.accountID) {
                    Text(verbatim: source.sourceLabel).tag(copy.id)
                }
            }
        }
    }
}

struct MacSourceDetail: View {
    let root: MacLibrary
    let owner: MacLibrary
    let item: MediaItem
    var opensSeries = false
    @State private var selection: String?

    var body: some View {
        let copies = item.sources.filter {
            $0.kind == item.kind && !item.rejectedSourceIDs.contains($0.id) && root.source($0.accountID)?.authorized == true
        }
        let preferred = copies.first { $0.accountID == owner.account.id && $0.itemID == item.id }
        let choices = DetailPlaybackSelection.serverChoices(from: preferred.map { [$0] + copies } ?? copies)
        let selected = choices.first { $0.id == selection }
        let library = selected.flatMap { root.source($0.accountID) } ?? owner
        let target = selected.map { item.selectingSource($0, explicit: true) } ?? item
        let picker = preferred.flatMap { preferred in
            choices.count > 1 ? MacDetailServerPicker(root: root, choices: choices, selection: Binding(
                get: { selected?.id ?? preferred.id }, set: { selection = $0 }
            )) : nil
        }
        Group {
            if opensSeries, target.kind == .episode {
                MacEpisodeDestination(library: library, original: item, episode: target, serverPicker: picker)
            } else {
                MacDetail(library: library, item: target, serverPicker: picker)
            }
        }
        .id(selected?.id ?? preferred?.id ?? target.stablePresentationID)
    }
}

struct MacEpisodeDestination: View {
    let library: MacLibrary
    let original: MediaItem
    let episode: MediaItem
    var serverPicker: MacDetailServerPicker?
    @State private var resolved: MediaItem?
    @State private var failure: LocalizedStringResource?

    var body: some View {
        let sameSource = original.sourceAccountID == episode.sourceAccountID && original.id == episode.id
        if let child = sameSource ? episode : resolved {
            MacDetail(library: library, item: SeriesEpisodeEntry.parent(for: child, originAccountID: library.account.id) ?? child,
                      serverPicker: serverPicker)
        } else if let failure {
            VStack {
                Text(failure)
                serverPicker
            }
        } else {
            // A merged episode's server picker carries episode IDs, not the other server's series ID.
            ProgressView().task {
                do {
                    let child = try await library.detail(for: episode)
                    guard child.id == episode.id, child.sourceAccountID == library.account.id else { throw AppError.invalidResponse }
                    resolved = child
                } catch {
                    if !Task.isCancelled { failure = (error as? AppError)?.userMessage ?? "Couldn’t load details." }
                }
            }
        }
    }
}

struct MacPersonalRatingAction: View {
    @Environment(\.personalRatingMenu) private var personalRatingMenu

    var body: some View {
        if let personalRatingMenu {
            personalRatingMenu.menuStyle(.button).modifier(MacHeroButton(.secondary))
        }
    }
}

struct MacDetailActions: View {
    let library: MacLibrary
    let item: MediaItem
    @Environment(\.macPlaylistOrigin) private var playlistOrigin
    @Environment(\.macDownloadOrigin) private var downloadOrigin
    let downloadVersion: MediaVersion?
    let trailer: MediaItem?
    let versions: [MediaVersion]
    let checkedVersions: Bool
    @Binding var versionID: String?
    @Binding var quality: StreamingQuality
    @Binding var loadingVersions: Bool
    let update: (MediaItem, Bool) -> Void
    var episodes: MacSeriesEpisodes?
    var serverPicker: MacDetailServerPicker?
    @State private var editing: StreamingQuality?
    @Environment(MacSession.self) private var session
    @Environment(\.personalRatingMenu) private var rating

    private var canPlay: Bool {
        item.locallyValidatedPlayableSource && !item.opensExternalSource && !item.isMetadataOnlyEpisode
    }

    private var video: Bool {
        canPlay && [.movie, .episode, .video].contains(item.kind)
    }

    var versionPicker: MacHeroVersionPicker? {
        guard video, versions.count > 1 else { return nil }
        return MacHeroVersionPicker(library: library, item: item, versions: versions, versionID: $versionID)
    }

    private enum Extra {
        case trailer(MediaItem), watched(MediaItem), watchlist, navigate(MediaItemAction, MediaItem)
    }

    var body: some View {
        // The request presenter stays mounted even when it has no button.
        HStack(spacing: 0) {
            downloadAndRequest
            otherActions
        }
    }

    @ViewBuilder private var otherActions: some View {
        let support = (library.provider as? any StreamingQualityProviding)?.streamingQualitySupport
        let checksVersions = library.provider.playbackInventoryRequiresEnrichment && item.kind != .video
        let players = video && [.jellyfin, .emby, .plex].contains(library.provider.kind)
            ? MacExternalPlayer.playWithOptions(session.externalPlayer.settings) : []
        let singleVersion = video && checksVersions && checkedVersions && versions.count <= 1
        let hasOptions = video && (!players.isEmpty || support != nil || singleVersion || (item.resumePosition ?? 0) > 0)
        let canCheck = video && checksVersions && !checkedVersions && versions.count <= 1
        let extras = actions()
        if item.watchlistSubject.id != item.id, library.supportsFavorites {
            MacHeroWatchlist(owner: library, item: item).id(item.stablePresentationID)
                .padding(.trailing, MacHeroButton.spacing)
        }
        ViewThatFits(in: .horizontal) {
            ForEach((0...extras.count).reversed(), id: \.self) { count in
                HStack(spacing: MacHeroButton.spacing) {
                    ForEach(0..<count, id: \.self) { index in
                        command(extras[index]).labelStyle(.iconOnly).modifier(MacHeroButton(.icon))
                    }
                    if serverPicker != nil || hasOptions || canCheck || rating != nil || count < extras.count {
                        Menu {
                            serverPicker
                            ForEach(count..<extras.count, id: \.self) { index in
                                command(extras[index])
                            }
                            if canCheck {
                                Button("Check Versions", systemImage: "square.stack") { loadingVersions = true }
                                    .disabled(loadingVersions).help("Check Versions")
                            }
                            rating
                            MacExternalPlayerActions(players: players) { player in
                                session.play(item.requestingExternalPlayer(player), version: versions.first { $0.id == versionID },
                                             quality: quality, playlistOrigin: playlistOrigin)
                            }
                            if video, (item.resumePosition ?? 0) > 0 {
                                Button("Start Over", systemImage: "arrow.counterclockwise", action: restart)
                            }
                            if singleVersion { Text("One version available") }
                            if video, let support {
                                Menu("Quality") { MacQualityChoices(support: support, selection: $quality, editing: $editing) }
                            }
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 14, height: 14)
                        }
                        .menuIndicator(.hidden).accessibilityLabel("More actions")
                        .modifier(MacHeroButton(.menu)).help("More actions")
                        .accessibilityIdentifier("detail-more-actions")
                    }
                }.fixedSize()
            }
        }
        .sheet(item: $editing) { value in
            if let support {
                MacCustomQualityEditor(quality: value, support: support) { quality = $0 }
                    .macAppearance(session.appearance)
            }
        }
    }

    @ViewBuilder private var downloadAndRequest: some View {
        if item.kind == .series {
            if let episodes, item.locallyValidatedPlayableSource, !item.opensExternalSource,
               item.sourceAccountID == library.account.id, let root = session.library,
               root.source(library.account.id) === library, session.profileID == library.profileID, library.authorized,
               library.discoveryScope.allows(accountID: library.account.id, libraryID: item.libraryID) {
                if let downloads = library.downloads, downloads.canSave {
                    MacDownloadAction(downloads: downloads, item: item, version: nil, seriesModel: episodes)
                        .id(item.stablePresentationID)
                        .padding(.trailing, MacHeroButton.spacing)
                }
                if !item.isPersonalVideo, let children = episodes.requestChildren(for: root.revision),
                   let discovery = library.viewer.discovery, let scope = discovery.audience,
                   scope.accounts.contains(library.account.id), discovery.seer.hasRequestDestination,
                   discovery.seer.hasRequestIdentity(for: item) {
                    MacRequestAction(discovery: discovery, item: item, children: children, episodes: episodes)
                        .id(scope)
                }
            }
        } else if let root = session.library,
                  let target = MacProviderActionTarget(item: item, root: root, session: session,
                                                       isCurrent: { root.source(item.sourceAccountID) === library }),
                  let downloads = target.downloads, downloads.canSave,
                  item.kind == .season || downloads.eligible(item, version: downloadVersion) {
            MacDownloadAction(downloads: downloads, item: item, version: downloadVersion)
                .id(downloadVersion?.id ?? item.stablePresentationID)
                .padding(.trailing, MacHeroButton.spacing)
        }
    }

    private func actions() -> [Extra] {
        var result: [Extra] = []
        if let trailer, trailer.youTubeTrailerWatchURL != nil ||
            (!trailer.isYouTubeTrailer && trailer.locallyValidatedPlayableSource && !trailer.opensExternalSource) {
            result.append(.trailer(trailer))
        }
        if !(item.watchlistSubject.id != item.id && library.supportsFavorites), library.canToggleFavorite(item) {
            result.append(.watchlist)
        }
        let target = item.kind.needsPlaybackTargetResolution ? MacHeroPlayback.knownTarget(for: item, session: session) : item
        if library.provider is any WatchStateProviding, canPlay, let target, [.movie, .episode].contains(target.kind),
           !library.playback.trackerWatchHistory.enabled ||
            MediaItemActionCatalog.supportsTrackerOnlyAction(target.isPlayed ? .markUnwatched : .markWatched,
                                                             item: target, history: library.playback.trackerWatchHistory) {
            result.append(.watched(target))
        }
        if library.provider is any MediaFileBrowsing, item.kind != .folder,
           let container = item.fileBrowserContainerID, !container.isEmpty {
            result.append(.navigate(.browseFiles, MediaItem(
                id: container, title: item.title, kind: .folder, allowsTitleBasedMetadataMatching: false,
                sourceAccountID: library.account.id
            )))
        }
        if item.kind == .episode, let series = SeriesEpisodeEntry.parent(for: item) {
            result.append(.navigate(.goToSeason, series))
        }
        return result
    }

    @ViewBuilder private func command(_ extra: Extra) -> some View {
        switch extra {
        case .watched(let target):
            let action: MediaItemAction = target.isPlayed ? .markUnwatched : .markWatched
            icon(action.title, symbol: target.isPlayed ? "checkmark.circle.fill" : "eye") { update(target, false) }
        case .watchlist:
            let saved = library.universal?.universalWatchlistMembership(item) ?? item.isFavorite
            let action: MediaItemAction = saved ? .removeFromWatchlist : .addToWatchlist
            icon(action.title, symbol: saved ? "bookmark.fill" : "bookmark") { update(item, true) }
                .accessibilityIdentifier("detail-watchlist")
        case .navigate(let action, let destination):
            NavigationLink(value: MacTitleRoute(item: destination)) {
                Label { Text(action.title) } icon: { Image(systemName: action.systemImage) }
            }.help(Text(action.title))
        case .trailer(let trailer):
            if let url = trailer.youTubeTrailerWatchURL {
                Link(destination: url) { Label("Watch on YouTube", systemImage: "film.fill") }
                    .help("Watch on YouTube")
            } else {
                icon(trailer.trailerActionTitle, symbol: "film.fill") { session.play(trailer) }
            }
        }
    }

    private func restart() {
        let version = versions.first { $0.id == versionID }
        if let origin = downloadOrigin, origin.matches(item, version: version) {
            Task { await origin.downloads.play(origin.record, session: session, restart: true) }
        } else {
            session.play(item, version: version, quality: quality, restart: true, playlistOrigin: playlistOrigin)
        }
    }

    private func icon(_ title: LocalizedStringResource, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label { Text(title) } icon: { Image(systemName: symbol) }
        }
        .help(Text(title))
    }
}

struct MacDetailCredits: View {
    let owner: MacLibrary
    let credits: [MediaPersonCredit]
    @Environment(\.locale) private var locale

    var body: some View {
        if !credits.isEmpty {
            MacBrowseLinks(key: \MacPersonRoute.linkID) { focus, open in
                MacCardRail(title: Text("Cast & Crew"), customTitle: nil, preferredWidth: 112) { width in
                    ForEach(credits) { credit in
                        let person = credit.person
                        MacPersonLink(route: MacPersonRoute(person: person, owner: owner), focus: focus, open: open) {
                            VStack(spacing: 6) {
                                MacPersonPortrait(person: person, size: width).padding(.bottom, 4)
                                Text(verbatim: person.name).font(.body.weight(.medium)).lineLimit(2).help(person.name)
                                let caption = credit.caption(locale: locale)
                                Text(verbatim: caption ?? " ").font(.body).foregroundStyle(.secondary)
                                    .lineLimit(2, reservesSpace: true).help(caption ?? person.name)
                                    .accessibilityHidden(caption == nil)
                            }
                            .frame(width: width)
                            .padding(.vertical, 5)
                            .multilineTextAlignment(.center)
                            .contentShape(.rect)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
        }
    }
}

private struct MacDetailChildren: View {
    let library: MacLibrary
    let subject: MediaItem
    let items: [MediaItem]
    let episodes: MacSeriesEpisodes

    var body: some View {
        if subject.kind == .series || subject.kind == .season {
            if subject.locallyValidatedPlayableSource, !subject.opensExternalSource {
                MacSeriesBrowser(library: library, subject: subject, route: { MacTitleRoute(item: $0) }, model: episodes)
                    .id(subject.stablePresentationID)
            }
        } else if !items.isEmpty {
            let episodes = items.allSatisfy { $0.kind == .episode }
            VStack(alignment: .leading, spacing: DesktopMediaRailLayout.headingSpacing) {
                if episodes {
                    Text("Episodes").macRailHeading().padding(.horizontal, MacDetail.pageInset)
                } else if items.allSatisfy({ $0.kind == .season }) {
                    Text("Seasons").macRailHeading().padding(.horizontal, MacDetail.pageInset)
                }
                MacGrid(items: items, landscape: episodes || LibrarySection.Style.poster.forMediaGroup(items) == .landscape)
            }
        }
    }
}

private struct MacDetailExtras: View {
    let extras: [MediaExtra]
    @Environment(MacSession.self) private var session

    var body: some View {
        VStack(alignment: .leading, spacing: DesktopMediaRailLayout.headingSpacing) {
            Text("Extras").macRailHeading()
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 340), spacing: 12)], alignment: .leading, spacing: 10) {
                ForEach(extras) { extra in
                    let title = session.spoilers.title(for: extra.item)
                    Button {
                        session.play(extra.playbackItem)
                    } label: {
                        Label {
                            Text(verbatim: title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        } icon: {
                            Image(systemName: "play.fill")
                        }
                    }
                    .macPageControl()
                    .help(title)
                    .accessibilityLabel("Play \(title)")
                }
            }
        }.padding(.horizontal, MacDetail.pageInset)
    }
}

struct MacDetailToolbarSpacer: ToolbarContent {
    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarSpacer(.flexible, placement: .primaryAction)
        } else {
            ToolbarItem(placement: .primaryAction) { Spacer() }
        }
    }
}

struct MacDetail: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let revealAnimation = Animation.easeInOut(duration: 0.18)
    private var reveal: Animation? { reduceMotion ? nil : Self.revealAnimation }
    static let pageInset = MacRailLayout.inset
    let library: MacLibrary
    private var provider: any MediaProvider { library.provider }
    let item: MediaItem
    var serverPicker: MacDetailServerPicker?
    @State private var resolved: MediaItem?
    @State private var children: [MediaItem] = []
    @State private var episodes = MacSeriesEpisodes()
    @State private var failure: LocalizedStringResource?
    @State private var updating = false
    @State private var versionID: String?
    @State private var download: MacDownloadRequest?
    @State private var inventory: MediaItem?
    @State private var loadingVersions = false
    @State private var versionError = false
    @State private var quality: StreamingQuality?
    @State private var extras: [MediaExtra] = []
    @Environment(\.locale) private var locale
    @Environment(MacSession.self) private var session

    private var versions: [MediaVersion] {
        PlayerVersionSelection.versions(for: heroItem)
    }

    @ViewBuilder private func detailRows(for resolved: MediaItem, extras: [MediaExtra], version: MediaVersion?) -> some View {
        MacDetailChildren(library: library, subject: resolved, items: children, episodes: episodes)
        if !session.spoilers.shouldHideText(for: resolved) {
            MacDetailCredits(owner: library, credits: resolved.detailCredits)
            if !extras.isEmpty { MacDetailExtras(extras: extras) }
            if library.hero.allowsDiscovery, session.viewer?.related.enabled == true, resolved.kind == .movie || resolved.kind == .series {
                MacRelatedTitles(owner: library, item: resolved)
                    .id(resolved.stablePresentationID)
            }
            if [.movie, .series, .episode, .video].contains(resolved.kind) {
                MacDetailInformation(item: resolved, version: version ?? heroItem.selectedVersion,
                                     spoilers: session.spoilers, tagLibrary: session.library, seed: item)
            }
        }
    }

    private var heroItem: MediaItem {
        PlayerVersionSelection.item(opened: resolved ?? item, resolved: inventory, authoritativeVersions: true)
    }

    var body: some View {
        GeometryReader { proxy in
            page(width: proxy.size.width)
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    private func page(width: CGFloat) -> some View {
        let selectedVersion = versions.first { $0.id == versionID }
        let downloadVersion = selectedVersion ?? (inventory != nil && versions.count == 1 ? versions.first : resolved?.selectedVersion)
        let selectedQuality = Binding(get: { quality ?? library.streamingOptions(for: heroItem).quality },
                                      set: { quality = $0 })
        let policy = library.viewer.heroBackground.settings.trailerSources
        let visibleExtras = extras.filter { $0.kind != .trailer || policy.allows($0.playbackItem) }
        let subject = resolved.map { media in
            // Sparse detail replies can inherit visibility only from the same library copy.
            let sameCopy = media.id == item.id && media.sourceAccountID == library.account.id && item.sourceAccountID == library.account.id
            return media.taggingLibrary(media.libraryID ?? (sameCopy ? item.libraryID : nil))
        }
        let actions = subject.map { media in
            MacDetailActions(
                library: library, item: media,
                downloadVersion: downloadVersion,
                trailer: session.spoilers.shouldHideText(for: media) ? nil : visibleExtras.first { $0.kind == .trailer }?.playbackItem,
                versions: versions, checkedVersions: inventory != nil, versionID: $versionID, quality: selectedQuality,
                loadingVersions: $loadingVersions, update: update, episodes: episodes, serverPicker: serverPicker
            )
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: MacPageLayout.sectionSpacing) {
                MacHero(item: heroItem, detail: true, detailWidth: width, version: selectedVersion, quality: quality, detailActions: actions,
                        awaitingDetail: resolved == nil && failure == nil, ambientEnabled: resolved != nil)
                    .contextMenu {
                        if let subject {
                            let current = { @MainActor [session, library] in session.library?.source(subject.sourceAccountID) === library }
                            MacDownloadMenuAction(item: subject, version: downloadVersion, request: $download, isCurrent: current)
                            MacProviderActions(item: subject, isCurrent: current)
                        }
                    }
                    .macDownloadPresentation($download)
                    .disabled(updating || (resolved == nil && item.explicitSourceSelection))
                    .task(id: loadingVersions) {
                        guard loadingVersions, let resolved else { return }
                        versionError = false
                        defer { loadingVersions = false }
                        do {
                            let full = try await library.playbackInventory(for: resolved)
                            let available = full.versions.filter {
                                !$0.isExternalSource && ($0.sourceAccountID == nil || $0.sourceAccountID == library.account.id)
                            }
                            guard full.versions.isEmpty || !available.isEmpty else { throw AppError.invalidResponse }
                            inventory = full
                            versionID = nil
                        } catch {
                            if !Task.isCancelled { versionError = true }
                        }
                    }
                if versionError { Text("Couldn't load versions").padding(.horizontal, Self.pageInset) }
                VStack(alignment: .leading, spacing: MacPageLayout.sectionSpacing) {
                    if let resolved = subject {
                        detailRows(for: resolved, extras: visibleExtras, version: selectedVersion)
                    }
                    if let failure {
                        HStack {
                            Text(failure)
                            if resolved == nil { serverPicker }
                        }.padding(.horizontal, Self.pageInset)
                    } else if resolved == nil {
                        ProgressView().frame(maxWidth: .infinity).transition(.identity)
                    }
                }
                .animation(subject == nil ? nil : reveal, value: subject != nil)
                .animation(children.isEmpty ? nil : reveal, value: children.isEmpty)
                .animation(visibleExtras.isEmpty ? nil : reveal, value: visibleExtras.isEmpty)
            }.padding(.bottom, 28)
        }
        .detailInventoryPreparation(prepareFile: session.preparePlaybackFile) {
            guard let subject, !session.switchingProfile, !session.offlineMode, !session.busy,
                  session.player == nil, !loadingVersions, inventory == nil,
                  session.library?.source(subject.sourceAccountID) === library,
                  let play = MacHeroPlayback.knownTarget(for: subject, session: session)
            else { return nil }
            return DetailInventoryTarget(play, provider: provider, profileID: session.profileID)
        }
        .mdbListDetailRatings(for: subject, spoilers: session.spoilers, settings: library.viewer.detailPage.settings) {
            guard let subject, let root = session.library, !session.switchingProfile, !session.offlineMode,
                  session.authorizesLinks(to: root), root.source(subject.sourceAccountID) === library,
                  library.authorized else { return false }
            if subject.sourceAccountID == nil, !subject.locallyValidatedPlayableSource {
                return library.permitsCatalogDetail(subject)
            }
            return root.discoveryScope.allows(accountID: library.account.id, libraryID: subject.libraryID)
        }
        .task(id: session.library?.revision) {
            failure = nil
            do {
                let full = try await library.detail(for: item)
                try Task.checkCancellation()
                resolved = full
                async let membership: Void = refreshMembership(full)
                async let enrichment = session.metadata.enrich(full, owner: library, session: session, language: locale.identifier)
                guard full.locallyValidatedPlayableSource else { await membership; return }
                if [.folder, .collection, .playlist].contains(full.kind) {
                    let results = try await provider.children(of: full.id)
                    try Task.checkCancellation()
                    children = results.map { $0.taggingSource(library.account.id) }
                }
                if [.movie, .series, .episode].contains(full.kind) {
                    let videos = try await provider.extras(for: full.id)
                    try Task.checkCancellation()
                    extras = MediaExtra.ordered(videos.map { $0.taggingSource(library.account.id) })
                }
                await membership
                let enriched = await enrichment
                guard !Task.isCancelled, session.library?.source(library.account.id) === library, library.authorized,
                      session.viewer === library.viewer, !session.switchingProfile,
                      session.library?.discoveryScope.allows(accountID: library.account.id, libraryID: full.libraryID ?? item.libraryID) == true,
                      resolved?.id == full.id else { return }
                var display = enriched
                display.isFavorite = resolved?.isFavorite ?? full.isFavorite
                resolved = display
            } catch {
                if !Task.isCancelled { failure = (error as? AppError)?.userMessage ?? "Couldn’t load details." }
            }
        }

    }

    private func refreshMembership(_ item: MediaItem) async {
        do {
            let updated = try await library.resolvingFavorite(item)
            try Task.checkCancellation()
            resolved = updated
        } catch {
            if !Task.isCancelled { failure = "Couldn’t load the Watchlist." }
        }
    }

    private func update(_ item: MediaItem, favorite: Bool) {
        updating = true
        Task {
            defer { updating = false }
            do {
                try await library.toggle(item, favorite: favorite)
                if session.library !== library, session.library?.source(library.account.id) === library {
                    session.library?.revision = UUID()
                }
                failure = nil
            } catch { failure = (error as? AppError)?.userMessage ?? "Couldn’t update this title." }
        }
    }
}
#endif
