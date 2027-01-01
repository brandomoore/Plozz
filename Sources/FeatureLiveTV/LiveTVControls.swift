#if os(tvOS)
import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

struct LiveTVBrowseToolbar: View {
    @Bindable var model: LiveTVModel
    @Binding var active: Bool
    let focusRequest: Int
    let compact: Bool
    var isSearching = false
    let search: () -> Void
    let filters: () -> Void
    var multiviews: (() -> Void)?
    @FocusState private var focused: Control?
    @Environment(\.themePalette) private var palette

    private enum Control: Hashable { case search, filters }

    var body: some View {
        HStack(spacing: LiveTVLayout.gap) {
            HStack(spacing: LiveTVLayout.smallGap) {
                Button(action: search) {
                    Label(isSearching ? "Back to guide" : "Search", systemImage: isSearching ? "chevron.backward" : "magnifyingglass")
                        .labelStyle(LiveTVToolbarLabelStyle(compact: compact))
                        .padding(.horizontal, compact ? 12 : Self.labelPadding)
                        .frame(minWidth: Self.controlHeight, minHeight: Self.controlHeight)
                }
                .focused($focused, equals: .search)
                .buttonStyle(LiveTVButtonStyle(padded: false, surface: .control))
                .accessibilityValue(model.query)
                .accessibilityIdentifier("live-tv-search")
                Button(action: filters) { categoryLabel }
                    .focused($focused, equals: .filters)
                    .buttonStyle(LiveTVButtonStyle(selected: hasActiveFilters, padded: false, surface: .control))
                    .accessibilityIdentifier("live-tv-category")
            }
            .padding(Self.controlInset)
            .background { LiveTVControlSurface() }
            if let multiviews {
                Button("Multiviews", systemImage: "rectangle.split.2x2", action: multiviews)
                    .buttonStyle(LiveTVButtonStyle(surface: .control))
                    .accessibilityIdentifier("live-tv-multiview-favorites")
            }
            if !compact {
                Spacer(minLength: 0)
                Text(model.now, format: .dateTime.hour().minute())
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
            }
        }
        .font(.subheadline.weight(.medium))
        .lineLimit(1)
        .buttonStyle(LiveTVButtonStyle(padded: false, surface: .control))
        .focusEffectDisabled()
        .focusSection()
        .onChange(of: focused) { _, target in
            if target != nil { active = true }
        }
        .onChange(of: focusRequest) { _, _ in focused = .search }
    }

    private var categoryLabel: some View {
        HStack(spacing: 8) {
            if let category = model.category { Text(category) }
            else { Text("Categories") }
            Image(systemName: "chevron.down").font(.caption2)
        }
        .padding(.horizontal, compact ? 12 : Self.labelPadding)
        .frame(minHeight: Self.controlHeight)
        .frame(maxWidth: compact ? .infinity : 280)
    }

    static let controlHeight = LiveTVLayout.controlHeight
    private static let labelPadding: CGFloat = 20
    private static let controlInset = LiveTVLayout.controlInset

    private var hasActiveFilters: Bool {
        model.category != nil || model.guideOnly || model.source != nil
            || model.language != nil || model.country != nil || model.favoritesOnly
    }
}

struct LiveTVBrowseSourceMenu: View {
    let configuration: LiveTVSourcesConfiguration
    let selectedSourceID: String?
    let includesLibraryChannels: Bool
    let selectSource: (String?) -> Void
    let addSource: () -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass

    var singleSourceID: String? {
        guard !includesLibraryChannels else { return nil }
        let ids = configuration.playlists.filter(\.isEnabled).map(\.id)
            + configuration.servers.filter(\.isEnabled).map(\.id)
        return ids.count == 1 ? ids.first : nil
    }

    private var displayedSourceID: String? { singleSourceID ?? selectedSourceID }

    var body: some View {
        Menu {
            Picker("Source", selection: Binding(get: { displayedSourceID }, set: selectSource)) {
                if singleSourceID == nil {
                    Text("All").tag(String?.none)
                }
                ForEach(configuration.playlists.filter(\.isEnabled)) { source in
                    Text(verbatim: source.name).tag(Optional(source.id))
                }
                ForEach(configuration.servers.filter(\.isEnabled)) { source in
                    Text(verbatim: source.name).tag(Optional(source.id))
                }
            }
            .pickerStyle(.inline)
            Divider()
            Button(action: addSource) {
                Label {
                    Text(SettingsCopy.addSource)
                } icon: {
                    Image(systemName: "plus")
                }
            }
            .accessibilityIdentifier("live-tv-add-source")
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                sourceLabel
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .menuStyle(.button)
        .menuOrder(.fixed)
        .accessibilityLabel("Source")
        .accessibilityValue(sourceLabel)
        .accessibilityIdentifier("live-tv-source")
    }

    private var sourceLabel: Text {
        if let source = configuration.playlists.first(where: { $0.id == displayedSourceID && $0.isEnabled }) {
            Text(verbatim: source.name)
        } else if let source = configuration.servers.first(where: { $0.id == displayedSourceID && $0.isEnabled }) {
            Text(verbatim: source.name)
        } else {
            Text("All")
        }
    }
}


private struct LiveTVToolbarLabelStyle: LabelStyle {
    let compact: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon
            if !compact { configuration.title }
        }
    }
}

struct LiveTVSheetPresentation<SheetContent: View>: ViewModifier {
    @Binding var selection: LiveTVSheet?
    let onDismiss: () -> Void
    @ViewBuilder let sheetContent: (LiveTVSheet) -> SheetContent

    func body(content: Content) -> some View {
        content
            .plozzFullScreenCover(item: binding(forManagement: true), onDismiss: onDismiss, content: sheetContent)
            .plozzSheet(item: binding(forManagement: false), onDismiss: onDismiss, content: sheetContent)
    }

    private func binding(forManagement management: Bool) -> Binding<LiveTVSheet?> {
        Binding(
            get: {
                guard let selection, selection.usesManagementPage == management else { return nil }
                return selection
            },
            set: { value in
                guard value != nil || selection?.usesManagementPage == management else { return }
                selection = value
            }
        )
    }
}

extension LiveTVSheet {
    var usesManagementPage: Bool {
        switch self {
        case .sources, .addSource, .addPlaylist, .serverSetup, .organization: true
        default: false
        }
    }
}

struct LiveTVSheetContent: View {
    @Bindable var model: LiveTVModel
    let imports: LiveTVImportModel
    let destination: LiveTVSheet
    let reload: () -> Void
    let showGuide: () -> Void
    @Binding var guideOffset: TimeInterval
    let goToNow: () -> Void
    let guideStart: Date
    let tune: (String) -> Void
    var replay: ((LiveTVProgram) -> Void)? = nil
    let openMultiview: (LiveTVMultiviewFavorite) -> Void
    var isPortrait = false
    var channelActionTitle: LocalizedStringResource?
    var sourceManagement: ((LiveTVSheet) -> AnyView)? = nil
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    var canMutate: () -> Bool = { true }
    var remind: ((LiveTVProgram) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette

    var body: some View {
        if case .multiviewFavorites = destination {
            LiveTVMultiviewFavoritesView(model: model, open: openMultiview, isPortrait: isPortrait)
        } else {
            navigationContent
        }
    }

    private var navigationContent: some View {
        NavigationStack {
            Group {
                switch destination {
                case .organization:
                    LiveTVChannelOrganizationView(model: model, imports: imports, canMutate: canMutate)
                case .diagnostics(let report):
                    PlaybackDiagnosticDetailsView(report: report)
                case .multiviewFavorites:
                    LiveTVMultiviewFavoritesView(model: model, open: openMultiview, isPortrait: isPortrait)
                case .renameChannel(let id):
                    LiveTVChannelSettingsPage(model: model, channelID: id, isAvailable: canMutate)
                case .changeLogo(let channel):
                    LiveTVChangeLogoView(model: model, channel: channel)
                case .smartGuides, .smartGuideEditor, .myChannelsLineup, .channelInfo, .reminderSetup:
                    EmptyView()
                case .filters:
                    LiveTVFilterForm(model: model, imports: imports, canMutate: canMutate)
                        .navigationTitle("Categories")
                case .guideTime:
                    LiveTVGuideTimeForm(guideOffset: $guideOffset, goToNow: goToNow, guideStart: guideStart)
                        .navigationTitle("Guide time")
                case .sources, .addSource, .addPlaylist, .serverSetup:
                    if let sourceManagement {
                        sourceManagement(destination)
                    } else {
                        LiveTVSourcesForm(model: model, imports: imports, reload: reload) {
                            showGuide()
                            dismiss()
                        }
                        .navigationTitle("Live TV sources")
                    }
                case .program(let program):
                    if let channel = model.channel(id: program.channelID),
                       imports.isProgramSearchResultAvailable(program, catalog: model) {
                        LiveTVProgramDetailsView(
                            program: program, channelName: channel.name, now: model.now,
                            guideSourceName: imports.guideSources.first {
                                $0.id == imports.selectedSourceByChannel[program.channelID]
                            }?.source.name,
                            isFavorite: model.favoriteIDs.contains(program.channelID),
                            toggleFavorite: { model.toggleFavoriteWithFeedback(program.channelID) },
                            watchTitle: channelActionTitle ?? "Watch channel",
                            openLibraryItem: channel.source == .plozz ? openLibraryItem : nil,
                            replay: channel.canReplay(program, at: model.now) ? replay.map { replay in
                                {
                                    guard imports.isProgramSearchResultAvailable(program, catalog: model) else { return }
                                    replay(program)
                                    dismiss()
                                }
                            } : nil,
                            isReminded: model.reminders.contains(channelID: program.channelID, programID: program.id),
                            remind: remind.map { remind in { remind(program) } }
                        ) {
                            guard imports.isProgramSearchResultAvailable(program, catalog: model) else { return }
                            tune(program.channelID)
                            dismiss()
                        }
                    } else {
                        ContentUnavailableView(
                            "Program details unavailable", systemImage: "calendar.badge.exclamationmark",
                            description: Text("This listing is no longer available in the guide.")
                        )
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .background { AppBackground(palette: palette) }
        }
    }
}

private struct LiveTVGuideTimeForm: View {
    @Binding var guideOffset: TimeInterval
    let goToNow: () -> Void
    let guideStart: Date
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        LiveTVSettingsPage(title: "Guide time") {
            SettingsSectionGroup {
                Text(guideStart, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                Button("Earlier", systemImage: "chevron.backward") {
                    guideOffset = max(-86_400, guideOffset - 7_200)
                    dismiss()
                }
                .buttonStyle(SettingsFormButtonStyle())
                .disabled(guideOffset <= -86_400)
                Button("Now", systemImage: "clock") {
                    goToNow()
                    dismiss()
                }
                .buttonStyle(SettingsFormButtonStyle())
                Button("Later", systemImage: "chevron.forward") {
                    guideOffset = min(604_800, guideOffset + 7_200)
                    dismiss()
                }
                .buttonStyle(SettingsFormButtonStyle())
                .disabled(guideOffset >= 604_800)
            }
        }
    }
}

private struct LiveTVFilterForm: View {
    @Bindable var model: LiveTVModel
    let imports: LiveTVImportModel
    let canMutate: () -> Bool

    var body: some View {
        LiveTVSettingsPage(title: "Categories") {
            SettingsSectionGroup {
                NavigationLink {
                    LiveTVChannelOrganizationView(model: model, imports: imports, canMutate: canMutate)
                } label: {
                    Label("Manage IPTV channels", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(SettingsFormButtonStyle())
            }
            SettingsSectionGroup("Browse filters") {
                LiveTVSelectionLink(
                    title: "Category", selection: $model.category,
                    options: [nil] + model.categories.map(Optional.some)
                ) { category in
                    if let category { Text(category) }
                    else { Text("All categories") }
                }
                LiveTVSelectionLink(
                    title: "Language", selection: $model.language,
                    options: [nil] + model.languages.map(Optional.some)
                ) { language in
                    if let language { Text(language) }
                    else { Text("All languages") }
                }
                LiveTVSelectionLink(
                    title: "Country", selection: $model.country,
                    options: [nil] + model.countries.map(Optional.some)
                ) { country in
                    if let country { Text(country) }
                    else { Text("All countries") }
                }
                Toggle("Favorites only", isOn: $model.favoritesOnly)
                Toggle("Channels with a guide", isOn: $model.guideOnly)
                LiveTVSelectionLink(title: "Sort", selection: $model.sort, options: LiveTVSort.allCases) {
                    if $0 == .channelNumber { Text("Channel number") }
                    else { Text("Name") }
                }
            }
            SettingsSectionGroup {
                Button("Reset filters") { model.resetFilters() }
                    .buttonStyle(SettingsFormButtonStyle())
                Text("\(model.visibleChannels.count) matching channels")
            }
        }
        .toggleStyle(SettingsSwitchToggleStyle(flushLeading: false))
    }
}

struct LiveTVSelectionLink<Option: Hashable, OptionLabel: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Option
    let options: [Option]
    @ViewBuilder let optionLabel: (Option) -> OptionLabel

    var body: some View {
        NavigationLink {
            LiveTVSelectionList(title: title, selection: $selection, options: options, optionLabel: optionLabel)
                .navigationTitle(title)
        } label: {
            SettingsRowLabel(icon: nil, title: Text(title), trailing: {
                optionLabel(selection).settingsRowSecondary()
            })
        }
        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
    }
}

struct LiveTVSelectionList<Option: Hashable, OptionLabel: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Option
    let options: [Option]
    @ViewBuilder let optionLabel: (Option) -> OptionLabel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            SettingsSectionGroup {
                ForEach(options, id: \.self) { option in
                    Button {
                        selection = option
                        dismiss()
                    } label: {
                        HStack {
                            optionLabel(option)
                            Spacer()
                            if option == selection { SettingsSelectionIndicator() }
                        }
                    }
                    .buttonStyle(SettingsFormButtonStyle())
                    .accessibilityAddTraits(option == selection ? .isSelected : [])
                }
            }
        }
        .navigationTitle(title)
    }
}

private struct LiveTVSourcesForm: View {
    @Bindable var model: LiveTVModel
    let imports: LiveTVImportModel
    let reload: () -> Void
    let showGuide: () -> Void
    @State private var selectionFailed = false

    var body: some View {
        Form {
            Section {
                ForEach(imports.playlistSources) { status in
                    Text(status.source.name).font(.headline)
                    LiveTVSourceAddress(url: status.source.playlistURL).font(.caption)
                }
                if imports.playlistSources.isEmpty, let url = imports.playlistURL {
                    Text("IPTV playlist").font(.headline)
                    LiveTVSourceAddress(url: url).font(.caption)
                }
                Text("\(imports.entryCount) playlist entries")
                Text("\(imports.skippedEntryCount) unsupported or duplicate entries skipped")
            } header: {
                Text("Channels")
            } footer: {
                Text("Stream variants can share a station name. Availability varies by channel and region.")
            }
            Section {
                Text("\(imports.matchedChannelCount) channel matches")
                Text("\(model.guideChannelCount) channels with listings · \(imports.programCount) programs")
                if let start = imports.coverageStart, let end = imports.coverageEnd {
                    Text(start..<end, format: .interval.day().month().hour().minute())
                }
                if let date = imports.lastGuideRefresh {
                    Text("Last refreshed: \(date, format: .dateTime.month().day().hour().minute())")
                }
                Button("Show channels with guide listings", systemImage: "calendar", action: showGuide)
                    .disabled(model.guideChannelCount == 0)
            } header: {
                Text("Program guide")
            } footer: {
                Text("Each channel uses one guide. Exact channel IDs take priority; equally strong matches prefer available listings, then the source order below. Unknown channels remain watchable.")
            }
            ForEach(imports.guideSources) { status in
                Section {
                    Toggle(isOn: Binding(
                        get: { imports.enabledSourceIDs.contains(status.id) },
                        set: { enabled in
                            do {
                                try imports.setSourceEnabled(status.id, enabled: enabled, into: model)
                                reload()
                            } catch {
                                selectionFailed = true
                            }
                        }
                    )) {
                        Text(status.source.name).font(.headline)
                    }
                    .accessibilityIdentifier("live-tv-guide-source-\(status.id)")
                    LiveTVSourceAddress(url: status.source.url).font(.caption)
                    LiveTVGuideSourceStatusView(
                        status: status, enabled: imports.enabledSourceIDs.contains(status.id)
                    )
                }
            }
            Section {
                LiveTVImportStatus(imports: imports, listedChannels: model.guideChannelCount)
                if imports.playlistPhase == .failed {
                    if let failure = imports.playlistFailure { Text(failure.userDescription) }
                    Text("The playlist could not be loaded. Check your connection and retry. Any previously loaded channels remain available.")
                }
                if imports.guidePhase == .failed {
                    if let failure = imports.guideFailure { Text(failure.userDescription) }
                    Text("The guide could not be loaded or parsed. Retry later; this does not prevent watching channels.")
                }
                Button("Reload sources", systemImage: "arrow.clockwise", action: reload)
                    .disabled(imports.isLoading)
            }
            #if DEBUG
            Section {
                Toggle("5,000 rows for scrolling", isOn: $model.isLargeCatalog)
            } header: {
                Text("Browse testing")
            } footer: {
                Text("Repeats the imported channels into labeled copies; it does not add stations. Favorites and recently watched channels are saved separately for each profile.")
            }
            Section {
                Text("Channel history is separate from movie and episode progress. Jellyfin, Emby, and Plex can play channels from a configured Live TV server.")
            }
            #endif
        }
        .alert("Guide selection could not be applied", isPresented: $selectionFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Reload the sources and try again. Your channels remain available.")
        }
    }
}

struct LiveTVSourceAddress: View {
    let url: URL

    var body: some View {
        if let host = url.host {
            Text(host).privacySensitive()
        } else {
            Text("Source address unavailable")
        }
    }
}

struct LiveTVGuideSourceStatusView: View {
    let status: LiveTVGuideSourceStatus
    let enabled: Bool

    var body: some View {
        if !enabled {
            Text("Disabled")
        } else {
            switch status.phase {
            case .idle:
                Text("Waiting to load")
            case .loading:
                Label("Loading guide", systemImage: "arrow.down.circle")
            case .loaded:
                Text("\(status.matchedChannelCount) channel matches · \(status.programCount) programs")
            case .failed:
                if let failure = status.failure { Text(failure.userDescription) }
                if status.lastRefresh != nil { Text("Keeping previously loaded listings") }
            }
            if let date = status.lastRefresh {
                Text("Last refreshed: \(date, format: .dateTime.month().day().hour().minute())")
                    .font(.caption)
            }
        }
    }
}
#endif
