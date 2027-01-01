#if os(macOS)
import AppKit
import CoreModels
import CoreNetworking
import DiscoveryBrowseKit
import EnginePlozzigenMac
import FeatureLiveTVCore
import HeroKit
import HomeBrowseKit
import SeerService
import SharedRendering
import SwiftUI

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
            if library.upcoming.canUndoHide {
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
    @State private var snapshot = ContinuousClock.now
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
        let item = session.library?.refreshedItem(self.item, since: snapshot) ?? self.item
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
        .onChange(of: self.item) { snapshot = .now }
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
    @Entry var macDetailRevealDeadline: Duration = .milliseconds(400)
    @Entry var macDetailCreditsDeadline: Duration = .seconds(2)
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
            // Lazy stacks cache removed cells, so discarded placeholders would keep shimmering.
            .id(cells.isEmpty)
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
    @State private var snapshot = ContinuousClock.now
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
        let item = session.library?.refreshedItem(self.item, since: snapshot) ?? self.item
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
        .onChange(of: self.item) { snapshot = .now }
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
                    .macCardDetail()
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
                                     cornerRadius: cornerRadius, fitsArtwork: item.isPersonalVideo)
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
#endif
