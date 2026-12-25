#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI
import TrackerSettingsUI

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
    var detail = true

    var body: some View {
        SettingsPageLink {
            RatingSourcesView(settings: $settings, detail: detail)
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
    private let detail: Bool
    @Environment(\.ratingDiscovery) private var discovery
    @Environment(SettingsSearchRequest.self) private var search: SettingsSearchRequest?

    public init(settings: Binding<DetailPageSettings>, detail: Bool = true) {
        _settings = settings
        self.detail = detail
    }

    public var body: some View {
        RatingSourceChoices(settings: $settings, discovery: discovery, detail: detail,
                            category: search?.targetID == "rating-source-anilist" ? .anime : .movies)
            .id(discovery.identity)
    }
}

private struct RatingSourceChoices: View {
    @Binding var settings: DetailPageSettings
    let discovery: RatingDiscovery
    let detail: Bool
    @Environment(\.mdbListService) private var mdbList
    @State var category: RatingCategory
    @State private var serverSample = RatingAvailability()
    @State private var checking = true
    @State private var expandedOverride: Bool?
    @Environment(SettingsSearchRequest.self) private var search: SettingsSearchRequest?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let sample = detail ? serverSample.includingOnline(mdbList?.detailRatingProviders ?? [:]) : serverSample
        let providers = sample.providers(for: category, settings: settings)
        let available = providers.filter { sample.found($0, category: category, online: discovery.online) }
        let unseen = providers.filter { !sample.found($0, category: category, online: discovery.online) }
        GroupedSettingsPage(title: "Rating sources", backIdentifier: "rating-sources-back") {
            #if os(tvOS)
            SettingsSegmentedPicker(options: RatingCategory.allCases, selection: $category, title: { $0.title })
                .settingsSearchAnchor("rating-source-enabled", fallbackFor: ["rating-source-provider"])
            SettingsSectionGroup {
                SettingsStepper(options: HeaderRatingLimit.allCases, selection: $settings.headerRatingLimit,
                                compact: true, label: "Maximum ratings shown", textTitle: { $0.label })
                    .accessibilityIdentifier("maximum-ratings-shown")
                if detail {
                    SettingsPageLink {
                        RatingOrderView(settings: $settings, sample: sample)
                    } label: {
                        SettingsDisclosureLabel { Text("Rating order") }
                    }
                    .settingsActionRow()
                }
            }
            #else
            Picker("Show for", selection: $category) {
                ForEach(RatingCategory.allCases, id: \.self) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .settingsSearchAnchor("rating-source-enabled", fallbackFor: ["rating-source-provider"])
            SettingsSectionGroup {
                SettingsMenuRow(title: "Maximum ratings shown", value: settings.headerRatingLimit.label) {
                    HeaderRatingLimitPicker(selection: $settings.headerRatingLimit).labelsHidden()
                }
                .accessibilityIdentifier("maximum-ratings-shown")
                .settingsSearchAnchor("rating-limit")
            }
            #endif
            if checking && !discovery.accounts.isEmpty {
                ProgressView("Checking ratings…")
            }
            if sample.incomplete {
                Text("Some ratings couldn’t be checked. Reopen this page to try again.").settingsHelperText()
            }
            if !available.isEmpty {
                SettingsSectionGroup("Available") {
                    preview(available, sample: sample, id: "rating-preview-available")
                    switches(available, sample: sample)
                }
            }
            if !unseen.isEmpty && (!checking || discovery.accounts.isEmpty) {
                let expanded = expandedOverride ?? unseen.contains { search?.targetID == "rating-source-\($0.key)" }
                let shown = settings.ratingPreview(unseen, for: category, names: sample.names)
                SettingsSectionGroup {
                    Button {
                        withAnimation(reduceMotion ? nil : expanded ? UnavailableRatingSourcesLabel.collapse
                                                                    : UnavailableRatingSourcesLabel.motion) {
                            expandedOverride = !expanded
                        }
                    } label: {
                        HStack(spacing: 12) {
                            UnavailableRatingSourcesLabel(ratings: shown,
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
                        preview(unseen, sample: sample, id: "rating-preview-other")
                            .revealsRatingScores()
                            .containerValue(\.settingsRowTransition, reduceMotion ? .identity : UnavailableRatingSourcesLabel.scores)
                        #endif
                        Group {
                            Text(RatingAvailability.unavailableExplanation).settingsHelperText()
                            switches(unseen, sample: sample)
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
            serverSample = result
            checking = false
        }
    }

    private func preview(_ ids: [RatingProviderID], sample: RatingAvailability, id: String) -> some View {
        RatingSelectionPreview(settings: settings, category: category, providers: ids, names: sample.names)
            .padding(.vertical, 8)
            .accessibilityIdentifier(id)
    }

    private func switches(_ ids: [RatingProviderID], sample: RatingAvailability) -> some View {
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
                    if count > 0 && count < total && !discovery.online.contains(id.source) && !sample.onlineProviders.contains(id) {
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

#if os(tvOS)
private struct RatingOrderView: View {
    @Binding var settings: DetailPageSettings
    let sample: RatingAvailability
    @State private var lifting = false

    var body: some View {
        let ids = sample.providers(for: .anime, settings: settings)
        GroupedSettingsPage(title: "Rating order", backIdentifier: "rating-order-back") {
            LiftableReorderList(
                sections: .init(enabled: ids, disabled: []),
                disabledSectionTitle: "Hidden", disabledPlaceholder: "No hidden rows",
                isLifting: $lifting, allowsHiding: false,
                row: { id in .init(title: RatingSourceName(source: id.source, name: sample.names[id]).title) },
                onChange: { settings.setProviderOrder($0.enabled) }
            )
            Text("Servers that specify their own order keep it.").settingsHelperText()
        }
    }
}
#endif

public struct RatingSourceName: View {
    let source: RatingSource
    let name: String?

    public init(source: RatingSource, name: String? = nil) {
        self.source = source
        self.name = name
    }

    public var body: some View { title }

    var title: Text {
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
        let selected = settings.ratingPreview(providers, for: category, names: names)
        if selected.isEmpty {
            Text("No ratings selected").settingsHelperText()
        } else {
            RatingsBadgeRow(ratings: selected)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Preview")
        }
    }
}
#endif
