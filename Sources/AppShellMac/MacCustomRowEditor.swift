#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

@MainActor
struct MacCustomRowDraft {
    let library: MacLibrary
    let original: CollectionSection?
    var section: CollectionSection
    var categories = UpcomingHomeCategory.all
    var upcomingStyle: CollectionSection.CardStyle?

    var createsUpcomingRow: Bool { section.createsUpcomingRow(isNew: original == nil) }
    var upcomingAppearance: HomeRowAppearance { .init(style: upcomingStyle, titleLogo: section.titleLogo) }

    init(library: MacLibrary, section: CollectionSection?) {
        self.library = library
        original = section
        self.section = section ?? CollectionSection(sources: [])
    }

    private var normalized: CollectionSection {
        var row = section
        row.name = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return row
    }

    var canSave: Bool {
        guard library.active, normalized != original, !createsUpcomingRow || !categories.isEmpty else { return false }
        let accounts = library.customRowAccounts
        return section.canSaveSources { library.supportsCustomRowSource($0, accounts: accounts) }
    }

    func save() throws {
        guard library.active else { throw AppError.unauthorized }
        guard library.home.visibility.collectionSections.first(where: { $0.id == section.id }) == original else {
            throw AppError.conflict
        }
        guard canSave else { throw AppError.notFound }
        if createsUpcomingRow {
            try library.home.addUpcomingRow(name: normalized.name, categories: categories,
                                            appearance: upcomingAppearance, catalog: library.homeCatalog)
        } else {
            try library.home.saveCollectionSection(normalized, catalog: library.homeCatalog)
        }
    }
}

struct MacCustomRowEditor: View {
    let serverRows: [HomeServerRowDefinition]
    @State private var edit: MacCustomRowDraft
    @State private var choosingSources = false
    @State private var previewSource: HomeContentSource.ID?
    @State private var saveError: LocalizedStringResource?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette
    @Environment(MacSession.self) private var session

    init(library: MacLibrary, section: CollectionSection?, serverRows: [HomeServerRowDefinition] = []) {
        self.serverRows = serverRows
        _edit = State(initialValue: MacCustomRowDraft(library: library, section: section))
    }

    private var library: MacLibrary { edit.library }

    private var isCurrent: Bool {
        session.canManageProfiles && session.library === library && session.viewer?.profileID == library.profileID
            && session.unlockRequest == nil && library.active
    }

    var body: some View {
        VStack(spacing: 16) {
            (edit.original == nil ? Text("Create row") : Text("Edit row"))
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if isCurrent {
                editor
            }
            HStack {
                if let saveError {
                    Label { Text(saveError) } icon: { Image(systemName: "exclamationmark.circle") }
                        .foregroundStyle(palette.errorText)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!isCurrent || !edit.canSave)
                    .accessibilityIdentifier("collection-section-save")
            }
        }
        .buttonBorderShape(.roundedRectangle(radius: 8))
        .tint(palette.accent)
        .padding(20)
        .frame(width: 680, height: 420)
        .background { MacPageBackground(settings: true) }
        .onChange(of: isCurrent, initial: true) { _, current in if !current { dismiss() } }
        .onChange(of: edit.section) { saveError = nil }
        .onChange(of: edit.section.sources) {
            previewSource = nil
            if edit.section.sources.count < 2 { edit.section.rotatesDaily = false }
        }
        .sheet(isPresented: $choosingSources) {
            MacCustomRowSources(library: library, sources: $edit.section.sources, serverRows: serverRows)
                .environment(session)
        }
    }

    private var editor: some View {
        HStack(spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    MacCustomRowFields(edit: $edit)
                    Divider()
                    MacSelectedRowSources(library: library, sources: $edit.section.sources) {
                        choosingSources = true
                    }
                    if edit.section.sources.count > 1 {
                        Picker("Display", selection: $edit.section.rotatesDaily) {
                            Text("Combined").tag(false)
                            Text("Rotate daily").tag(true)
                        }
                        .accessibilityIdentifier("collection-section-display")
                        .onChange(of: edit.section.rotatesDaily) { previewSource = nil }
                        let eligible = library.customRowSources(for: edit.section)
                        if edit.section.rotatesDaily, eligible.count > 1,
                           let index = eligible.firstIndex(where: { $0.id == previewSection.sources.first?.id }) {
                            Button("Preview next source") { previewSource = eligible[(index + 1) % eligible.count].id }
                                .accessibilityIdentifier("collection-section-next-source")
                        }
                    }
                    if library.home.visibility.dismissedEmptyHomeRows.contains(edit.section.rowID) {
                        Button("Show empty message") {
                            library.home.setEmptyHomeRowDismissed(false, id: edit.section.rowID)
                        }
                    }
                }
                .padding(6)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            Group {
                if edit.createsUpcomingRow {
                    MacUpcomingPreview(library: library, categories: edit.categories, appearance: edit.upcomingAppearance)
                } else {
                    let preview = previewSection
                    MacCustomRowPreview(library: library, section: preview, paused: choosingSources)
                        .id(MacCustomRowRequest(library: library, section: preview))
                }
            }
            .frame(width: 214)
            .macMediaPreferences(session.viewer)
        }
    }

    private var previewSection: CollectionSection {
        var section = library.presentedRow(edit.section)
        if section.rotatesDaily, let previewSource,
           let source = library.customRowSources(for: edit.section).first(where: { $0.id == previewSource }) {
            section.sources = [source]
        }
        return section
    }

    private func save() {
        guard isCurrent else { return }
        do {
            try edit.save()
            dismiss()
        } catch AppError.notFound {
            saveError = "Choose an available source."
        } catch AppError.conflict {
            saveError = "This row changed. Reopen it to edit."
        } catch {
            saveError = "Couldn't update this row. Try again."
        }
    }
}

private struct MacCustomRowFields: View {
    @Binding var edit: MacCustomRowDraft

    var body: some View {
        let draft = edit.section
        Grid(alignment: .leading, verticalSpacing: 12) {
            GridRow {
                Text("Name")
                let prompt = draft.localizedContentTitle.map(Text.init) ?? Text(verbatim: draft.contentTitle)
                TextField("Name", text: $edit.section.name, prompt: draft.sources.isEmpty ? Text("Optional") : prompt)
                    .labelsHidden().textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("collection-section-name")
            }
            GridRow {
                Text("Layout")
                if edit.createsUpcomingRow {
                    MacHomeLayoutPicker(style: $edit.upcomingStyle)
                } else {
                    Picker("Layout", selection: $edit.section.cardStyle) {
                        ForEach(CollectionSection.CardStyle.allCases, id: \.self) { style in
                            Text(style.title).tag(style)
                        }
                    }.labelsHidden().pickerStyle(.segmented)
                }
            }
            if (edit.createsUpcomingRow ? edit.upcomingStyle : draft.cardStyle) == .landscape {
                GridRow {
                    Text("Logo")
                    Toggle("Logo", isOn: Binding(get: { draft.titleLogo == .on },
                                                 set: { edit.section.titleLogo = $0 ? .on : .off }))
                        .labelsHidden().toggleStyle(MacSettingsSwitchStyle())
                }
            }
            if !edit.createsUpcomingRow { MacCustomRowQueryFields(query: $edit.section.query) }
        }
        if edit.createsUpcomingRow { MacUpcomingCategories(included: $edit.categories) }
    }
}

private struct MacCustomRowQueryFields: View {
    @Binding var query: HomeContentQuery

    var body: some View {
        GridRow {
            Text("Sort By")
            Picker("Sort By", selection: Binding(
                get: { query.sort?.field },
                set: { query.sort = $0.map { .init(field: $0, direction: $0.defaultDirection) } }
            )) {
                Text("Source order").tag(Optional<SortField>.none)
                ForEach(HomeContentQuery.sortFields, id: \.self) { Text($0.displayName).tag(Optional($0)) }
            }.labelsHidden()
        }
        if let sort = query.sort {
            GridRow {
                Text("Order")
                Picker("Order", selection: Binding(
                    get: { sort.direction }, set: { query.sort?.direction = $0 }
                )) {
                    ForEach(SortDirection.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.labelsHidden()
            }
        }
        GridRow {
            Text("Media")
            Picker("Media", selection: $query.media) {
                ForEach(WatchlistMediaFilter.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.labelsHidden()
        }
        GridRow {
            Text("Watch status")
            Picker("Watch status", selection: $query.filters.filter) {
                Text("All").tag(LibraryFilter.all)
                Text("Unwatched").tag(LibraryFilter.unwatched)
                Text("In Progress").tag(LibraryFilter.inProgress)
            }.labelsHidden()
        }
        if query.activeFilterCount > 0 {
            Button("Clear Filters") {
                query.media = .all
                query.filters = .all
            }
        }
    }
}

private struct MacSelectedRowSources: View {
    let library: MacLibrary
    @Binding var sources: [HomeContentSource]
    let choose: () -> Void

    var body: some View {
        let accounts = library.customRowAccounts
        HStack {
            Text("Sources").font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            Button("Choose Sources…", action: choose)
                .accessibilityIdentifier("collection-section-source")
        }
        if library.allowsMDBListDiscovery, sources.contains(where: \.isMDBList) {
            Picker("Show", selection: Binding(
                get: { sources.contains(where: \.includesUnavailableTitles) },
                set: { value in
                    for index in sources.indices where sources[index].isMDBList {
                        sources[index].includesUnavailableTitles = value
                    }
                }
            )) {
                Text("All titles").tag(true)
                Text("In my libraries").tag(false)
            }
        }
        ForEach(sources) { source in
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    source.macSourceTitle.lineLimit(2).help(source.macSourceTitle)
                    if let subtitle = source.macSourceSubtitle(in: library, accounts: accounts) {
                        subtitle.font(.caption).foregroundStyle(.secondary).lineLimit(2).help(subtitle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Move Up", systemImage: "chevron.up") {
                    sources = OrderedVisibilityList.moved(source, by: -1, in: sources)
                }
                .disabled(source.id == sources.first?.id)
                .help("Move Up").accessibilityHint(source.macSourceTitle)
                Button("Move Down", systemImage: "chevron.down") {
                    sources = OrderedVisibilityList.moved(source, by: 1, in: sources)
                }
                .disabled(source.id == sources.last?.id)
                .help("Move Down").accessibilityHint(source.macSourceTitle)
                Button("Remove", systemImage: "minus") { sources.removeAll { $0.id == source.id } }
                    .help("Remove").accessibilityHint(source.macSourceTitle)
            }
            .labelStyle(.iconOnly)
        }
    }
}

private struct MacCustomRowPreview: View {
    let library: MacLibrary
    let section: CollectionSection
    let paused: Bool
    @State private var preview: LoadState<(items: [MediaItem], partial: Bool)> = .idle
    @State private var retry = 0
    @Environment(MacSession.self) private var session

    var body: some View {
        VStack(spacing: 10) {
            if section.sources.isEmpty {
                Text("Choose sources to preview this row.").foregroundStyle(.secondary)
            } else if library.active {
                let title = section.localizedTitle.map(Text.init) ?? Text(verbatim: section.title)
                title.font(.headline).lineLimit(2).help(title)
                switch preview {
                case .idle, .loading:
                    ProgressView("Loading…")
                case .empty:
                    Text("No titles in this row.").foregroundStyle(.secondary)
                case .failed(let error):
                    Text(error.userMessage)
                    Button("Retry") { retry += 1 }
                case .loaded(let page):
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(page.items, id: \.stablePresentationID) { item in
                                card(item).frame(width: 214)
                            }
                        }.scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.viewAligned)
                    .scrollBounceBehavior(.basedOnSize)
                    .fixedSize(horizontal: false, vertical: true)
                    if page.partial {
                        Text("Some sources couldn’t load.").font(.caption)
                        Button("Retry") { retry += 1 }
                    }
                }
            }
        }
        .multilineTextAlignment(.center)
        .accessibilityIdentifier("collection-section-preview")
        .task(id: paused ? nil : retry) {
            guard !paused, library.active, !section.sources.isEmpty else { return }
            preview = .loading
            do {
                let page = try await library.customRowPage(for: section, limit: 6)
                guard !Task.isCancelled, library.active else { return }
                preview = page.items.isEmpty && !page.partial ? .empty : .loaded(page)
            } catch is CancellationError {
                guard !Task.isCancelled, library.active else { return }
                preview = .failed(.cancelled)
            } catch {
                guard !Task.isCancelled, library.active else { return }
                preview = .failed((error as? AppError) ?? .invalidResponse)
            }
        }
    }

    private func card(_ item: MediaItem) -> some View {
        let style = section.cardStyle
        let title = Text(verbatim: session.spoilers.title(for: item))
        let labels = style != .featured && library.cards.captions.showsLabels(
            in: .home, hasArtworkTitle: style == .landscape && section.titleLogo == .on
        )
        return VStack(spacing: 6) {
            MacCardFace(item: item, style: style, titleLogo: section.titleLogo, showsCaption: labels)
                .frame(width: style == .poster ? 120 : style == .featured ? 160 : 214)
            if labels { title.lineLimit(1).font(.headline) }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(title).help(title)
    }
}
#endif
