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
    var detail = false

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

    var body: some View {
        let sample = detail ? serverSample.includingOnline(mdbList?.detailRatingProviders ?? [:]) : serverSample
        let providers = sample.providers(for: category, settings: settings)
        let available = providers.filter { sample.found($0, category: category, online: discovery.online) }
        let unseen = providers.filter { !sample.found($0, category: category, online: discovery.online) }
        GroupedSettingsPage(title: "Rating sources", backIdentifier: "rating-sources-back") {
            #if os(tvOS)
            SettingsSegmentedPicker(options: RatingCategory.allCases, selection: $category, title: { $0.title })
                .settingsSearchAnchor("rating-source-enabled", fallbackFor: ["rating-source-provider"])
            if detail {
                SettingsSectionGroup {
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
            #endif
            if checking && !discovery.accounts.isEmpty {
                ProgressView("Checking ratings…")
            }
            if sample.incomplete {
                Text("Some ratings couldn’t be checked. Reopen this page to try again.").settingsHelperText()
            }
            if !available.isEmpty {
                SettingsSectionGroup("Available") {
                    rows(available, sample: sample, previewID: "rating-preview-available")
                }
            }
            if !unseen.isEmpty && (!checking || discovery.accounts.isEmpty) {
                let sampled = sample.servers[category] != nil
                SettingsSectionGroup(sampled ? "Not provided by your servers" : "Unavailable") {
                    rows(unseen, sample: sample, previewID: "rating-preview-other")
                } footer: {
                    if sampled {
                        Text("Based on a sample of recent titles. Selected ratings appear when available.")
                    } else {
                        Text("Selected ratings appear when available.")
                    }
                }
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

    @ViewBuilder
    private func rows(_ ids: [RatingProviderID], sample: RatingAvailability, previewID: String) -> some View {
        RatingSelectionPreview(settings: settings, category: category, providers: ids, names: sample.names)
            .padding(.vertical, 8)
            .accessibilityIdentifier(previewID)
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
