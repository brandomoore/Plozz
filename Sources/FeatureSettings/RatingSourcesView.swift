#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public struct RatingDiscovery: Sendable {
    struct Identity: Hashable {
        let scope: String
        let accounts: [String]
        let disabledLibraries: Set<String>
    }

    let identity: Identity
    let accounts: [ResolvedAccount]
    let online: Set<RatingSource>

    public init(scope: String, accounts: [ResolvedAccount], disabledLibraries: Set<String>,
                online: Set<RatingSource>) {
        identity = Identity(scope: scope, accounts: accounts.map(\.account.id), disabledLibraries: disabledLibraries)
        self.accounts = accounts
        self.online = online
    }
}

public extension EnvironmentValues {
    @Entry var ratingDiscovery: RatingDiscovery = .init(
        scope: "", accounts: [], disabledLibraries: [], online: []
    )
}

struct RatingSourcesLink: View {
    @Binding var settings: DetailPageSettings

    var body: some View {
        SettingsPageLink {
            RatingSourcesView(settings: $settings)
        } label: {
            SettingsDisclosureLabel { Text("Rating sources") }
        }
        .settingsActionRow()
    }
}

private extension RatingCategory {
    var title: LocalizedStringResource {
        switch self {
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .anime: "Anime"
        }
    }
}

public struct RatingSourcesView: View {
    @Binding private var settings: DetailPageSettings
    @Environment(\.ratingDiscovery) private var discovery
    @Environment(SettingsSearchRequest.self) private var search: SettingsSearchRequest?

    public init(settings: Binding<DetailPageSettings>) {
        _settings = settings
    }

    public var body: some View {
        RatingSourceChoices(settings: $settings, discovery: discovery,
                            category: search?.targetID == "rating-source-anilist" ? .anime : .movies)
            .id(discovery.identity)
    }
}

private struct RatingSourceChoices: View {
    @Binding var settings: DetailPageSettings
    let discovery: RatingDiscovery
    @State var category: RatingCategory
    @State private var sample = RatingAvailability()
    @State private var checking = true
    @State private var expandedOverride: Bool?
    @Environment(SettingsSearchRequest.self) private var search: SettingsSearchRequest?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction

    private var providers: [RatingProviderID] {
        sample.providers(for: category, settings: settings)
    }

    private func found(_ id: RatingProviderID) -> Bool {
        sample.found(id, category: category, online: discovery.online)
    }

    var body: some View {
        let available = providers.filter(found)
        let unseen = providers.filter { !found($0) }
        GroupedSettingsPage(title: "Rating sources", backIdentifier: "rating-sources-back") {
            #if os(tvOS)
            SettingsSegmentedPicker(options: RatingCategory.allCases, selection: $category, title: { $0.title })
                .settingsSearchAnchor("rating-source-enabled", fallbackFor: ["rating-source-provider"])
            #else
            Picker("Show for", selection: $category) {
                ForEach(RatingCategory.allCases, id: \.self) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .settingsSearchAnchor("rating-source-enabled", fallbackFor: ["rating-source-provider"])
            #endif
            if checking && !discovery.accounts.isEmpty {
                ProgressView("Checking ratings…")
            }
            if sample.incomplete {
                Text("Some ratings couldn’t be checked. Reopen this page to try again.").settingsHelperText()
            }
            if !available.isEmpty {
                SettingsSectionGroup("Available") {
                    preview(available, id: "rating-preview-available")
                    switches(available)
                }
            }
            if !unseen.isEmpty && (!checking || discovery.accounts.isEmpty) {
                let expanded = expandedOverride ?? unseen.contains { search?.targetID == "rating-source-\($0.key)" }
                #if os(tvOS)
                let shown = unseen.filter { settings.isEnabled($0, for: category) }
                #else
                let shown = unseen.filter { !expanded || settings.isEnabled($0, for: category) }
                #endif
                SettingsSectionGroup {
                    Button {
                        withAnimation(reduceMotion ? nil : expanded ? UnavailableRatingSourcesLabel.collapse
                                                                    : UnavailableRatingSourcesLabel.motion) {
                            expandedOverride = !expanded
                        }
                    } label: {
                        HStack(spacing: 12) {
                            UnavailableRatingSourcesLabel(ratings: RatingAvailability.preview(shown, names: sample.names),
                                                          assets: RatingSourceIcon.assets, expanded: expanded)
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.semibold)).settingsRowSecondary()
                                .rotationEffect(.degrees(expanded ? 0 : (direction == .rightToLeft ? 90 : -90)))
                                .accessibilityHidden(true)
                        }
                    }
                    .settingsActionRow()
                    .accessibilityIdentifier("rating-sources-unavailable")
                    .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
                    if expanded {
                        #if os(iOS)
                        preview(unseen, id: "rating-preview-other")
                            .revealsRatingScores()
                            .containerValue(\.settingsRowTransition, reduceMotion ? .identity : UnavailableRatingSourcesLabel.scores)
                        #endif
                        Group {
                            Text(RatingAvailability.unavailableExplanation).settingsHelperText()
                            switches(unseen)
                        }
                        .transition(UnavailableRatingSourcesLabel.reveal)
                    }
                }
                .ratingDisclosureMotion(assets: RatingSourceIcon.assets)
                .clipped()
            }
        }
        .task {
            guard let result = await RatingAvailability.sample(
                accounts: discovery.accounts, disabledLibraries: discovery.identity.disabledLibraries
            ), !Task.isCancelled else { return }
            sample = result
            checking = false
        }
    }

    private func preview(_ ids: [RatingProviderID], id: String) -> some View {
        RatingSelectionPreview(settings: settings, category: category, providers: ids, names: sample.names)
            .padding(.vertical, 8)
            .accessibilityIdentifier(id)
    }

    private func switches(_ ids: [RatingProviderID]) -> some View {
        ForEach(ids, id: \.self) { id in
            let count = sample.coverage[category]?[id]?.count ?? 0
            let total = sample.servers[category]?.count ?? 0
            Toggle(isOn: Binding(
                get: { settings.isEnabled(id, for: category) },
                set: { settings.setEnabled($0, provider: id, for: category) }
            )) {
                HStack {
                    RatingSourceName(source: id.source, name: sample.names[id])
                    Spacer()
                    if count > 0 && count < total && !discovery.online.contains(id.source) {
                        HStack {
                            Text("Servers")
                            Text("\(count) of \(total)")
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .settingsSearchAnchor("rating-source-\(id.key)")
        }
    }
}

public struct RatingSourceName: View {
    let source: RatingSource
    let name: String?

    public init(source: RatingSource, name: String? = nil) {
        self.source = source
        self.name = name
    }

    public var body: some View {
        switch source {
        case .community: Text("Community")
        case .critic: Text("Critics")
        case .provider: Text(verbatim: name ?? source.displayName)
        default: Text(verbatim: source.displayName)
        }
    }
}

private struct RatingSelectionPreview: View {
    let settings: DetailPageSettings
    let category: RatingCategory
    let providers: [RatingProviderID]
    let names: [RatingProviderID: String]

    var body: some View {
        let selected = providers.filter { settings.isEnabled($0, for: category) }
        if selected.isEmpty {
            Text("No ratings selected").settingsHelperText()
        } else {
            RatingsBadgeRow(ratings: RatingAvailability.preview(selected, names: names))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Preview")
        }
    }
}
#endif
