#if os(macOS)
import CoreModels
import CoreNetworking
import FeatureLiveTVCore
import SharedRendering
import SwiftUI

struct MacLiveTV: View {
    let owner: MacLibrary
    let catalog: MacLiveCatalog
    let pageSize: Int
    var choose: ((HomeLiveTVRoute) -> Void)?
    private typealias Filter = LiveTVModel.ChannelList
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
        let visible = ids.dropFirst(page * pageSize).prefix(pageSize).compactMap { id -> LiveTVChannel? in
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
    let channel: LiveTVChannel
    let route: HomeLiveTVRoute
    let model: LiveTVModel
    let usesColumns: Bool
    let watch: () -> Void
    @Environment(MacSession.self) private var session
    @State private var logoEditor: ChannelLogoEditor?

    struct Station: View {
        let channel: LiveTVChannel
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
        let programs: [LiveTVProgram]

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
        let channel: LiveTVChannel
        @Environment(MacSession.self) private var session
        @State private var resolved: (request: LiveTVChannelLogo, url: URL?)?
        let programs: [LiveTVProgram]
        let usesColumns: Bool
        let watch: () -> Void
        @Environment(\.themePalette) private var palette
        @State private var hovered = false

        var body: some View {
            let layout = usesColumns ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(alignment: .leading))
            Button(action: watch) {
                HStack(spacing: 16) {
                    let request = LiveTVChannelLogo(channel)
                    MacArtwork(url: resolved?.request == request ? resolved?.url : channel.preferredLogoURL, maxPixels: 160) { image in
                        if let image { image.resizable().scaledToFit() }
                        else {
                            let initials = channel.name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)
                            Text(verbatim: String(initials).uppercased()).font(.title2.bold())
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                    .padding(6).frame(width: 64, height: 46)
                    .background(palette.fill, in: .rect(cornerRadius: 6)).accessibilityHidden(true)
                    .task(id: request, priority: .utility) {
                        guard channel.source == .iptv || channel.customLogoURL != nil,
                              let library = session.library, library.active else { return }
                        let url = await request.resolve { url in
                            guard session.library === library, library.active else { return false }
                            do {
                                _ = try await library.artwork.image(url: url, maxPixels: 160, library: library)
                                return true
                            } catch {
                                if !Task.isCancelled { PlozzLog.networking.error("Channel logo unavailable.") }
                                return false
                            }
                        }
                        guard !Task.isCancelled, session.library === library, library.active else { return }
                        resolved = (request, url)
                    }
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
        .channelLogoEditor($logoEditor)
    }

    private var editableChannel: LiveTVChannel? {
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
        if channel.source != .plozz {
            Button("Logo", systemImage: "photo") {
                guard let current = editableChannel else { return }
                logoEditor = ChannelLogoEditor(original: current.customLogoURL) { url in
                    guard editableChannel == current else { return }
                    model.setChannelLogo(url, for: current)
                }
            }
        }
        Divider()
        Button("Hide channel", systemImage: "eye.slash") {
            if let editableChannel { model.hideChannel(editableChannel) }
        }
    }
}
#endif
