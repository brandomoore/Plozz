#if os(macOS)
import AppKit
import CoreModels
import CoreNetworking
import FeatureLiveTVCore
import FeatureSearchCore
import HeroKit
import HomeBrowseKit
import MetadataKit
import SeerService
import SharedRendering
import SwiftUI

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
    @Environment(MacSession.self) private var session
    @State private var snapshot = ContinuousClock.now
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
        return ForEach(items, id: \.stablePresentationID) { original in
            let item = session.library?.refreshedItem(original, since: snapshot) ?? original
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

struct MacSectionPage: View {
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

    var landscape: Bool {
        if mode == .titles, !collectionMembers, let query = owner.provider as? any MediaLibraryQueryProviding {
            return query.libraryQueryCapabilities(in: section.id, kind: section.kind).isPersonalVideoLibrary
        }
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
                    .id(request.attempt)
                    .id(request.revision)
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
#endif
