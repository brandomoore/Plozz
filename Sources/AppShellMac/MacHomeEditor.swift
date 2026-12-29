#if os(macOS)
import AppKit
import CoreModels
import HomeBrowseKit
import SharedRendering
import SwiftUI

extension MacSession {
    func canUseHomeActions(in library: MacLibrary) -> Bool {
        library.active && self.library === library && viewer === library.viewer && !switchingProfile
            && !offlineMode && player?.isMusic != false && musicPanel == nil && (!busy || preparingMusic)
    }

    func canEditHome(in library: MacLibrary) -> Bool {
        canUseHomeActions(in: library) && canManageProfiles
    }
}

extension EnvironmentValues {
    @Entry var macEditingHome = false
}

@MainActor @Observable
final class MacHomeEditor {
    enum Removal: Equatable {
        case hero
        case row(HomeRowChoice, index: Int)
    }

    enum Sheet: Identifiable {
        case hero, create, row(HomeRowChoice)

        var id: String {
            switch self {
            case .hero: "hero"
            case .create: "create"
            case .row(let choice): choice.id.presentationID
            }
        }
    }

    static let motion = Animation.smooth(duration: 0.46)
    static let topInset = MacSidebarHeader.height + CardGeometry.inset

    static func heroHeight(in viewport: CGFloat, editing: Bool) -> CGFloat {
        max(1, DesktopHomeHero.height(in: viewport) - (editing ? topInset : 0))
    }

    let library: MacLibrary
    let home: HomeLibraryVisibilityModel
    private let session: MacSession
    let discovery = HomeSectionCatalogModel()
    let reorder = MacRowReorder<HomeRowID>(lazy: true)
    var sheet: Sheet?
    var removal: Removal?

    init(library: MacLibrary, session: MacSession) {
        self.library = library
        self.session = session
        home = library.home
    }

    func isCurrent(in library: MacLibrary) -> Bool {
        self.library === library && home === library.home && session.canEditHome(in: library)
    }
}

/// Home may omit empty rows and shuffle the rest. Only the manual order
/// participates in a move, including when discovery finishes during a drag.
@MainActor
struct MacHomeArrangement {
    let editor: MacHomeEditor
    private let defaultsRevision: UUID
    let choices: [HomeRowChoice]
    let entries: [HomeRowID: HomeRowChoice]
    let sections: OrderedVisibilityList.Sections<HomeRowID>
    let issues: [HomeRowID: HomeSectionIssue]
    private(set) var handles: [HomeRowID: MacReorderActions] = [:]

    init(editor: MacHomeEditor, choices: [HomeRowChoice], issues: [HomeSectionIssue], locale: Locale, reduceMotion: Bool) {
        self.editor = editor
        let library = editor.library
        let home = editor.home
        defaultsRevision = home.rowDefaultsRevision
        let visibility = home.visibility
        var rows = choices.filter { $0.collectionSection == nil }
        if home.rowPreset != .matchServer {
            let known = Set(rows.map(\.id))
            let inventory = editor.discovery.currentCatalog(libraries: [], accounts: library.customRowAccounts, visibility: home)
            rows += inventory.availableChoices(in: visibility).filter { choice in
                guard let row = choice.serverRow, !known.contains(choice.id) else { return false }
                return library.source(row.accountID)?.active == true
            }
        }
        rows += visibility.collectionSections.map { section in
            HomeRowChoice(collectionSection: section, library: choices.first { $0.id == section.rowID }?.library)
        }
        if case .row(let hidden, _) = editor.removal, hidden.id.libraryKind == .hubs,
           library.homeLibraries.contains(where: { $0.key == hidden.id.libraryKey }), !rows.contains(where: { $0.id == hidden.id }) {
            rows.append(hidden)
        }
        self.choices = rows
        entries = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        sections = visibility.rowSections(choices: rows.filter { !visibility.isMergedHomeRow($0) })
        self.issues = Dictionary(issues.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        handles = editor.reorder.handles(order: sections.enabled, locale: locale, reduceMotion: reduceMotion, label: { id, locale in
            entries[id].map { rowName($0, locale: locale) }
        }, move: move)
    }

    func rowName(_ choice: HomeRowChoice, locale: Locale) -> String {
        let name = editor.home.visibility.homeRowName(for: choice.id) ?? choice.localizedTitle?.macString(locale: locale) ?? choice.title
        if let entry = choice.library {
            return "\(name) · \(entry.library.displayName(in: locale)) · \(entry.serverName)"
        }
        if let row = choice.serverRow { return "\(name) · \(editor.library.source(row.accountID)?.sourceName ?? row.serverName)" }
        return name
    }

    private var currentSections: OrderedVisibilityList.Sections<HomeRowID> {
        let visibility = editor.home.visibility
        return visibility.rowSections(choices: choices.filter { !visibility.isMergedHomeRow($0) })
    }

    private var current: Bool {
        editor.isCurrent(in: editor.library) && editor.home.rowDefaultsRevision == defaultsRevision
    }

    func move(_ offsets: IndexSet, to destination: Int) {
        guard current, sections == currentSections else { return }
        let updated = OrderedVisibilityList.moving(fromOffsets: offsets, toOffset: destination, in: sections)
        editor.home.applyRows(updated, choices: choices)
    }

    func setVisible(_ visible: Bool, choice: HomeRowChoice?) {
        guard current else { return }
        guard let choice else {
            editor.library.hero.settings.isEnabled = visible
            return
        }
        // Another card can finish collapsing first. Apply this ID to the latest order.
        let sections = currentSections
        guard let change = OrderedVisibilityList.applying(visible ? .show : .hide, to: choice.id, in: sections) else { return }
        if !visible, let index = sections.enabled.firstIndex(of: choice.id) {
            editor.removal = .row(choice, index: index)
        } else if case .row(let hidden, _) = editor.removal, hidden.id == choice.id {
            editor.removal = nil
        }
        editor.home.applyRows(change.sections, choices: choices)
    }

    var canUndo: Bool {
        switch editor.removal {
        case .hero: !editor.library.hero.settings.isEnabled
        case .row(let choice, _): sections.disabled.contains(choice.id)
        case nil: false
        }
    }

    func undo() {
        guard current, sections == currentSections, let removal = editor.removal else { return }
        switch removal {
        case .hero:
            editor.library.hero.settings.isEnabled = true
        case .row(let choice, let index):
            guard let updated = sections.restoring(choice.id, at: index) else { return }
            editor.home.applyRows(updated, choices: choices)
        }
        editor.removal = nil
    }
}

extension View {
    func macHomeRailHeading(editing: Bool) -> some View {
        padding(.leading, editing ? MacPageLayout.spacing : MacRailLayout.inset)
            .padding(.trailing, editing ? 3 * MacPageLayout.headerHeight + MacPageLayout.spacing : MacRailLayout.inset)
    }
}

/// The card margins replace the paging-arrow gutter, keeping the same
/// available width for the live posters and the trailing peek.
struct MacHomeEditCard<Content: View>: View {
    let arrangement: MacHomeArrangement?
    let choice: HomeRowChoice?
    @ViewBuilder let content: Content
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var removing = false
    @State private var height: CGFloat = 0

    var body: some View {
        let editing = arrangement != nil
        let hero = choice == nil
        let lift = arrangement?.editor.reorder.lift
        let lifted = lift != nil && lift?.key == choice?.id
        VStack(alignment: .leading, spacing: CardGeometry.inset) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.macEditingHome, editing)
                .disabled(editing)
                .allowsHitTesting(!editing)
                .accessibilityHidden(editing)
                .overlay {
                    if let arrangement {
                        MacHomeCardActions(arrangement: arrangement, choice: choice) {
                            remove(in: arrangement)
                        }
                        .onHover { hovered = $0 }
                    }
                }
            if let arrangement, let choice,
               let issue = arrangement.issues[choice.id] ?? arrangement.editor.library.shelves.customIssue(for: choice, in: arrangement.editor.library) {
                MacHomeIssueView(library: arrangement.editor.library, issue: issue, editor: true)
                    .padding(.horizontal, MacPageLayout.spacing)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if editing {
                CardGeometry.card.fill(lifted ? palette.opaqueGradientSurface.fill : palette.primaryText.opacity(hero ? 0 : 0.05))
                    .overlay { CardGeometry.card.strokeBorder(hovered || lifted ? palette.primaryText.opacity(0.45) : palette.cardBorder) }
                    .padding(.vertical, hero ? 0 : -CardGeometry.inset)
                    .shadow(color: .black.opacity(lifted ? 0.25 : 0), radius: MacPageLayout.spacing)
            }
        }
        .padding(.horizontal, editing ? MacPageLayout.spacing : 0)
        .overlay {
            if let arrangement {
                Color.clear.allowsHitTesting(false)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                        height = size.height
                        guard let choice else { return }
                        let frame = CGRect(origin: .zero, size: size).insetBy(dx: 0, dy: -MacPageLayout.sectionSpacing / 2)
                        arrangement.editor.reorder.measureLazyRow(choice.id, frame: frame)
                    }
            }
        }
        .offset(y: lifted ? lift?.inlineOffset ?? 0 : 0)
        .zIndex(lifted ? 1 : 0)
        .scaleEffect(removing ? 0.94 : 1)
        .opacity(removing ? 0 : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: removing)
        // Shrink the document with the gap so AppKit doesn't snap to a new bottom.
        .padding(.bottom, removing ? -height : MacPageLayout.sectionSpacing)
        .allowsHitTesting(!removing)
        .accessibilityHidden(removing)
        .transition(transition)
    }

    private var transition: AnyTransition {
        guard !reduceMotion else { return .identity }
        guard arrangement != nil else { return .opacity }
        return .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.16)), removal: .identity)
    }

    private func remove(in arrangement: MacHomeArrangement) {
        guard !removing else { return }
        if reduceMotion || height == 0 {
            arrangement.setVisible(false, choice: choice)
        } else {
            withAnimation(.easeInOut(duration: 0.28).delay(0.09)) {
                removing = true
            } completion: {
                arrangement.setVisible(false, choice: choice)
                removing = false
            }
        }
    }
}

private struct MacHomeCardActions: View {
    let arrangement: MacHomeArrangement
    let choice: HomeRowChoice?
    let remove: () -> Void

    private var editor: MacHomeEditor { arrangement.editor }

    var body: some View {
        let title = choice.map { editor.home.visibility.homeRowName(for: $0.id).map { Text(verbatim: $0) } ?? $0.macTitle } ?? Text("Hero")
        let actions = choice.flatMap { arrangement.handles[$0.id] }
        let pinned = choice.map { editor.home.visibility.shufflesRowsDaily && editor.home.visibility.isRowPinned($0.id) } == true
        let rotating = choice?.collectionSection?.rotatesDaily == true
        Button {
            guard editor.isCurrent(in: editor.library) else { return }
            editor.sheet = choice.map(MacHomeEditor.Sheet.row) ?? .hero
        } label: {
            Color.clear.contentShape(CardGeometry.card)
        }
        .buttonStyle(.plain)
        .help(Text("Edit \(title)"))
        .accessibilityLabel(Text("Edit \(title)"))
        .accessibilityIdentifier("home-edit-\(choice?.id.presentationID ?? "hero")")
        .accessibilityValue(status(pinned: pinned, rotating: rotating))
        .accessibilityActions { if let choice { commands(choice, pinned: pinned, actions: actions) } }
        .contextMenu { if let choice { commands(choice, pinned: pinned, actions: actions) } }
        .overlay(alignment: .topLeading) {
            let label = Text("Remove \(title) from Home")
            let side: CGFloat = 28
            let overhang = (side - CardGeometry.inset) / 2
            Button(action: remove) {
                Image(systemName: "minus.circle.fill")
                    .font(.title)
                    .frame(width: side, height: side)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label).help(label)
            .accessibilityIdentifier("home-remove-\(choice?.id.presentationID ?? "hero")")
            .padding([.leading, .top], -overhang)
            .padding(.top, choice == nil ? 0 : -CardGeometry.inset)
        }
        .overlay(alignment: .topTrailing) {
            if let choice {
                HStack(spacing: CardGeometry.inset) {
                    if pinned { Image(systemName: "pin.fill").help("Pinned").accessibilityHidden(true) }
                    if rotating { Image(systemName: "arrow.triangle.2.circlepath").help("Rotates daily").accessibilityHidden(true) }
                    if let actions {
                        MacRowHandle(reorder: editor.reorder, key: choice.id, order: arrangement.sections.enabled,
                                     actions: actions, move: arrangement.move)
                    }
                    Menu {
                        commands(choice, pinned: pinned, actions: actions)
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 14, height: 14)
                    }
                    .menuIndicator(.hidden).modifier(MacHeroButton(.menu)).fixedSize()
                    .accessibilityLabel("More options").accessibilityValue(title).help("More options")
                    .accessibilityIdentifier("home-options-\(choice.id.presentationID)")
                }
                .frame(height: DesktopMediaRailLayout.headingHeight)
                .padding(.trailing, CardGeometry.inset)
            }
        }
    }

    private func status(pinned: Bool, rotating: Bool) -> Text {
        switch (pinned, rotating) {
        case (true, true): Text("Pinned, rotates daily")
        case (true, false): Text("Pinned")
        case (false, true): Text("Rotates daily")
        case (false, false): Text(verbatim: "")
        }
    }

    @ViewBuilder private func commands(_ choice: HomeRowChoice, pinned: Bool, actions: MacReorderActions?) -> some View {
        Button("Edit", systemImage: "pencil") {
            guard editor.isCurrent(in: editor.library) else { return }
            editor.sheet = .row(choice)
        }
        if editor.home.visibility.shufflesRowsDaily {
            Button {
                guard editor.isCurrent(in: editor.library) else { return }
                editor.home.setRowPinned(choice.id, pinned: !pinned)
            } label: {
                if pinned { Label("Unpin", systemImage: "pin.slash") }
                else { Label("Pin", systemImage: "pin") }
            }
        }
        actions?.buttons
        Divider()
        Button("Hide", systemImage: "eye.slash", action: remove)
    }
}

struct MacHomeEditStatus: View {
    let arrangement: MacHomeArrangement

    var body: some View {
        let editor = arrangement.editor
        let library = editor.library
        let failures = editor.home.rowPreset == .matchServer ? editor.home.serverMatchFailures : editor.discovery.serverFailures
        if arrangement.sections.enabled.isEmpty && !library.hero.settings.isEnabled {
            ContentUnavailableView("Home rows are hidden", systemImage: "eye.slash")
        }
        if library.shelves.loading || editor.discovery.isLoading || library.shelves.loadingServerRows {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity)
        }
        if !library.shelves.failures.isEmpty || library.serverRowsFailed || !failures.isEmpty {
            HStack {
                if failures.isEmpty {
                    Text("Some server rows couldn’t load.")
                } else {
                    VStack(alignment: .leading) {
                        ForEach(failures.keys.sorted(), id: \.self) { id in
                            if let owner = library.source(id), let error = failures[id], error != .cancelled {
                                HomeSectionCatalogModel.failureMessage(server: owner.sourceName, error: error)
                            }
                        }
                    }
                }
                Button("Retry") { library.revision = UUID() }
            }.padding(.horizontal, MacPageLayout.inset)
        }
    }
}

struct MacHomeEditControls: View {
    let arrangement: MacHomeArrangement
    let done: () -> Void
    @State private var pendingPreset: HomeRowCustomization.Defaults?
    @FocusState private var doneFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var active
    @Environment(\.themePalette) private var palette
    @Environment(\.locale) private var locale

    var body: some View {
        @Bindable var editor = arrangement.editor
        let home = editor.home
        let library = editor.library
        let followsServer = home.rowPreset == .matchServer
        HStack(spacing: CardGeometry.inset) {
            Menu {
                Button("Custom row", systemImage: "plus") { editor.sheet = .create }
                if !library.hero.settings.isEnabled {
                    Button("Hero", systemImage: "rectangle.stack") { arrangement.setVisible(true, choice: nil) }
                }
                if !arrangement.sections.disabled.isEmpty {
                    Section("Available rows") {
                        ForEach(arrangement.sections.disabled, id: \.self) { id in
                            if let choice = arrangement.entries[id] {
                                Button {
                                    withAnimation(reduceMotion ? nil : .snappy) { arrangement.setVisible(true, choice: choice) }
                                } label: {
                                    Text(verbatim: arrangement.rowName(choice, locale: locale))
                                }
                            }
                        }
                    }
                }
            } label: { Label("Add row", systemImage: "plus") }
            .menuStyle(.button).menuIndicator(.hidden)
            .modifier(MacHeroButton(.secondary))
            .accessibilityIdentifier("home-add-row")
            Menu {
                HomeRowPresetSelection(visibility: home, pending: $pendingPreset)
                    .pickerStyle(.inline)
                    .accessibilityIdentifier("home-row-preset")
                Divider()
                Toggle("Shuffle rows", isOn: Binding(get: { home.visibility.shufflesRowsDaily }, set: home.setShufflesRowsDaily))
                    .accessibilityIdentifier("home-row-shuffle-daily")
                Toggle("Hide watched in Recently Added", isOn: Binding(
                    get: { home.visibility.hideWatchedRecentlyAdded }, set: home.setHideWatchedRecentlyAdded
                ))
                Toggle("Show hero", isOn: Binding(get: { library.hero.settings.isEnabled }, set: { library.hero.settings.isEnabled = $0 }))
            } label: { Label("Home options", systemImage: "slider.horizontal.3").labelStyle(.iconOnly) }
            .menuIndicator(.hidden).modifier(MacHeroButton(.menu)).help("Home options")
            .accessibilityIdentifier("home-edit-options")
            .homeRowPresetConfirmation(home, pending: $pendingPreset)
            if arrangement.canUndo {
                Button("Undo hide", systemImage: "arrow.uturn.backward") {
                    withAnimation(reduceMotion ? nil : .snappy) { arrangement.undo() }
                }
                .labelStyle(.iconOnly).help("Undo hide").keyboardShortcut("z").modifier(MacHeroButton(.icon))
            }
            Button("Done", action: done)
                .keyboardShortcut(.defaultAction).modifier(MacHeroButton(.play))
                .focused($doneFocused)
                .accessibilityIdentifier("home-edit-done")
        }
        .macPageControl()
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: arrangement.canUndo)
        .padding(.bottom, MacPageLayout.verticalInset)
        .onAppear { doneFocused = true }
        .onChange(of: active) { if active == .inactive { editor.reorder.cancel() } }
        .onChange(of: arrangement.sections) { editor.reorder.cancel() }
        .onChange(of: library.hero.settings.isEnabled) { _, enabled in
            if !enabled { editor.removal = .hero }
            else if case .hero = editor.removal { editor.removal = nil }
        }
        .onChange(of: editor.removal) { _, removal in
            guard let removal, arrangement.canUndo else { return }
            let name = switch removal {
            case .hero: LocalizedStringResource("Hero").macString(locale: locale)
            case .row(let choice, _): arrangement.rowName(choice, locale: locale)
            }
            AccessibilityNotification.Announcement(
                LocalizedStringResource("\(name) hidden from Home").macString(locale: locale)
            ).post()
        }
        .onChange(of: home.rowDefaultsRevision) { editor.removal = nil }
        .onDisappear { editor.reorder.cancel() }
        .task(id: followsServer ? nil : library.revision) {
            guard !followsServer, editor.isCurrent(in: library) else { return }
            await editor.discovery.load(libraries: [], accounts: library.customRowAccounts, visibility: home)
        }
        .sheet(item: $editor.sheet) { sheet in
            let serverRows = arrangement.choices.compactMap(\.serverRow)
            switch sheet {
            case .hero:
                VStack {
                    Form { MacHomeHeroSettings(library: library) }
                        .formStyle(.grouped).scrollContentBackground(.hidden)
                    Button("Done") { editor.sheet = nil }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity, alignment: .trailing).padding(MacPageLayout.spacing)
                }
                .frame(width: 520, height: 480).tint(palette.accent).macSheetSurface(settings: true)
            case .create:
                MacCustomRowEditor(library: library, section: nil, serverRows: serverRows)
            case .row(let choice):
                if let section = choice.collectionSection {
                    MacCustomRowEditor(library: library, section: section, serverRows: serverRows)
                } else {
                    MacHomeRowEditor(choice: choice, home: home, sample: library.homePreview(for: choice.id), library: library)
                }
            }
        }
    }
}

extension MacLibrary {
    func homePreview(for id: HomeRowID) -> MacHomeRowEditor.Preview? {
        if id == .liveTV { return liveCatalog.snapshot.channels.first.map { .live($0) } }
        if id == .libraries, let entry = homeLibraries.first {
            return .library(entry, showServer: !additional.isEmpty)
        }
        let row = homePresentations(saved: feeds.watchlist ?? []).first { $0.id == id }
        switch row?.source {
        case .home(let shelf) where !shelf.items.isEmpty:
            return .media(.init(items: Array(shelf.items.prefix(8)), nativeStyle: shelf.style == .landscape ? .landscape : .poster))
        case .library(let shelf) where !shelf.section.items.isEmpty:
            return .media(.init(items: Array(shelf.section.items.prefix(CollectionCoverLayout.sampleLimit)),
                                nativeStyle: shelf.cardStyle == .landscape ? .landscape : .poster))
        default: return nil
        }
    }
}

struct MacHomeLayoutPicker: View {
    @Binding var style: CollectionSection.CardStyle?

    var body: some View {
        Picker("Layout", selection: $style) {
            Text("Default").tag(CollectionSection.CardStyle?.none)
            ForEach(CollectionSection.CardStyle.allCases, id: \.self) { style in
                Text(style.title).tag(Optional(style))
            }
        }.labelsHidden().pickerStyle(.segmented)
    }
}

struct MacUpcomingCategories: View {
    @Binding var included: Set<UpcomingHomeCategory>

    var body: some View {
        VStack(alignment: .leading) {
            Text("Include").font(.headline)
            ForEach(UpcomingHomeCategory.allCases, id: \.self) { category in
                Toggle(isOn: Binding(get: { included.contains(category) }, set: { enabled in
                    if enabled { included.insert(category) } else { included.remove(category) }
                })) { Text(category.title) }
                .disabled(included == [category])
                .accessibilityIdentifier("upcoming-include-\(category.rawValue)")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MacUpcomingPreview: View {
    let library: MacLibrary
    let categories: Set<UpcomingHomeCategory>
    let appearance: HomeRowAppearance
    @Environment(\.macCardScale) private var scale

    var body: some View {
        let releases = library.homeReleases.releases(including: categories)
        if !releases.isEmpty {
            let spacing = 12 * scale
            let preferred = appearance.style?.macWidth ?? FeaturedArtwork.releaseDesktopWidth
            let layout = { (width: CGFloat) in
                MacRailLayout(width: width, preferredWidth: preferred, scale: scale, gap: 12, home: true)
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: spacing) {
                    ForEach(releases.prefix(8)) { release in
                        MacUpcomingCard(release: release, appearance: appearance)
                            .containerRelativeFrame(.horizontal) { width, _ in layout(width).cardWidth }
                            .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in
                                layout(width).pitch - spacing
                            }
                    }
                }.scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .fixedSize(horizontal: false, vertical: true)
        } else if library.upcoming.isLoading {
            ProgressView("Loading…")
        } else if library.upcoming.failedSourceCount > 0 {
            MacUpcomingFailure(model: library.upcoming)
        } else {
            Text("No upcoming releases").foregroundStyle(.secondary)
        }
    }
}

struct MacHomeIssueView: View {
    let library: MacLibrary
    let issue: HomeSectionIssue
    var editor = false

    var body: some View {
        let home = library.home
        let dismissed = home.visibility.dismissedEmptyHomeRows.contains(issue.id)
        if editor || issue.reason != .empty || !dismissed {
            VStack(alignment: .leading, spacing: 6) {
                if !editor {
                    (home.visibility.homeRowName(for: issue.id).map { Text(verbatim: $0) } ?? issue.choice.macTitle)
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                }
                HStack {
                    Text(issue.summary).help(Text(issue.explanation))
                    Button("Retry") { library.revision = UUID() }
                        .disabled(library.shelves.loading || library.shelves.loadingServerRows || library.feeds.refreshing)
                    if issue.reason == .empty {
                        Button {
                            home.setEmptyHomeRowDismissed(!dismissed, id: issue.id)
                        } label: {
                            if dismissed { Text("Show empty message") } else { Text("Dismiss") }
                        }
                    }
                }
                if editor { Text(issue.explanation).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("home-issue-\(issue.id.presentationID)")
        }
    }
}
#endif
