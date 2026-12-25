#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

extension RatingSource {
    var macSettingsLabel: SettingsSearchLabel {
        switch self {
        case .community: .localized("Community")
        case .critic: .localized("Critics")
        case .provider: .localized("Server ratings")
        default: .verbatim(displayName)
        }
    }
}

struct MacHeaderControls: View {
    @Binding var logo: HeroLogoSize
    @Binding var text: HeroTextSize
    @Binding var ratings: DetailPageSettings
    var homeRatings: Bool?
    @Environment(\.macSettingsOpen) private var open
    private var prefix: String { homeRatings == nil ? "detail" : "hero" }

    var body: some View {
        sizeControl("Logo size", scale: logo.scale, position: Binding(
            get: { Double(logo.position) }, set: { logo = HeroLogoSize.allSizes[Int($0.rounded())] }
        ), count: HeroLogoSize.allSizes.count).macSetting("\(prefix)-logo-size")
        sizeControl("Text size", scale: text.scale, position: Binding(
            get: { Double(text.position) }, set: { text = HeroTextSize.allSizes[Int($0.rounded())] }
        ), count: HeroTextSize.allSizes.count).macSetting("\(prefix)-text-size")
        if homeRatings == nil {
            Toggle("Show ratings", isOn: $ratings.showsHeaderRatings).macSetting("detail-ratings")
        }
        if homeRatings ?? ratings.showsHeaderRatings {
            Button { open?(.ratingsAndSpoilers) } label: {
                HStack {
                    Text("Rating sources")
                    Spacer()
                    Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 24).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .macSetting("\(prefix)-rating-count")
        }
        if homeRatings != false {
            Toggle("Show Common Sense age", isOn: $ratings.showsHeaderFamilyGuidance)
                .macSetting("\(prefix)-age")
        }
    }

    private func sizeControl(_ label: LocalizedStringResource, scale: Double, position: Binding<Double>,
                             count: Int) -> some View {
        LabeledContent {
            Slider(value: position, in: 0...Double(count - 1), step: 1) { Text(label) }
                .labelsHidden().frame(maxWidth: 220)
                .accessibilityValue(Text(scale, format: .percent))
            Text(scale, format: .percent).monospacedDigit().frame(width: 54, alignment: .trailing)
        } label: {
            Text(label)
        }
    }
}

/// The shared rating-source list on Ratings & spoilers; Home and details both read it.
struct MacRatingSourceList: View {
    @Binding var settings: DetailPageSettings
    let library: MacLibrary?
    @Environment(\.macSettingsTarget) private var target

    private struct SampleScope: Hashable {
        let activation: String?
        let hidden: Set<String>?
        let offline: Bool
    }

    var body: some View {
        MacRatingSources(settings: $settings, prefix: "detail", library: library,
                         category: target?.hasSuffix("-anilist") == true ? .anime : .movies)
            .id(SampleScope(activation: library?.contextID, hidden: library?.home.visibility.disabledKeys,
                            offline: OfflineMode.shared.isEnabled))
    }
}

private struct MacRatingSources: View {
    @Binding var settings: DetailPageSettings
    let prefix: String
    let library: MacLibrary?
    @State var category: RatingCategory
    @State private var serverSample = RatingAvailability()
    @State private var checked = false
    @Environment(MacSession.self) private var session: MacSession?
    @Environment(\.macSettingsTarget) private var target
    @State private var expandedOverride: Bool?
    @State private var online: Set<RatingSource> = []

    private struct Lookup: Equatable {
        let providers: MetadataProviderSettings?
        let revision: Int?
    }

    private var canSample: Bool {
        library?.authorized == true && !OfflineMode.shared.isEnabled
    }

    var body: some View {
        let mdbList = prefix == "detail" && session?.offlineMode == false ? library?.activeMDBList : nil
        let sample = serverSample.includingOnline(mdbList?.detailRatingProviders ?? [:])
        let ids = sample.providers(for: category, settings: settings)
        let available = ids.filter { sample.found($0, category: category, online: online) }
        let unseen = ids.filter { !sample.found($0, category: category, online: online) }
        let settled = checked || !canSample
        HeaderRatingLimitPicker(selection: $settings.headerRatingLimit)
            .toggleStyle(.automatic)
            .macSetting("rating-limit")
        Picker("Show for", selection: $category) {
            Text("Movies").tag(RatingCategory.movies)
            Text("TV Shows").tag(RatingCategory.shows)
            Text("Anime").tag(RatingCategory.anime)
        }
        .pickerStyle(.segmented)
        .task(id: Lookup(providers: session?.metadata.providers.settings, revision: session?.metadata.credentialRevision)) {
            online = session?.activeProfile?.isKids == false ? session?.metadata.availableRatingSources() ?? [] : []
            guard let library, canSample else { return }
            let accounts = library.customRowAccounts
            let scope = library.discoveryScope
            defer { checked = true }
            guard let result = await RatingAvailability.sample(accounts: accounts, disabledLibraries: library.home.visibility.disabledKeys),
                  !Task.isCancelled, library.active, library.discoveryScope == scope,
                  accounts.allSatisfy({ library.source($0.account.id)?.authorized == true }) else { return }
            serverSample = result
        }
        if !settled { ProgressView("Checking ratings…") }
        if sample.incomplete { Text("Some ratings couldn’t be checked. Reopen this page to try again.") }
        if !settled, target?.hasPrefix("\(prefix)-rating-source-") == true {
            preview(ids, sample: sample)
            switches(ids, sample: sample)
        } else if !available.isEmpty {
            Text("Available")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            preview(available, sample: sample)
            switches(available, sample: sample)
        }
        if settled && !unseen.isEmpty {
            let expanded = expandedOverride ?? unseen.contains { target == "\(prefix)-rating-source-\($0.key)" }
            let shown = settings.ratingPreview(unseen, for: category, names: sample.names)
            DisclosureGroup(isExpanded: Binding(get: { expanded }, set: { expandedOverride = $0 })) {
                Group {
                    Text(RatingAvailability.unavailableExplanation)
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    switches(unseen, sample: sample)
                }
                .transition(UnavailableRatingSourcesLabel.reveal)
            } label: {
                UnavailableRatingSourcesLabel(ratings: shown,
                                              assets: .main, expanded: expanded)
                    .ratingDisclosureMotion(assets: .main)
            }
            .disclosureGroupStyle(MacSettingsDisclosureStyle(animation: UnavailableRatingSourcesLabel.motion,
                                                             collapse: UnavailableRatingSourcesLabel.collapse))
        }
    }

    @ViewBuilder
    private func preview(_ ids: [RatingProviderID], sample: RatingAvailability) -> some View {
        let selected = settings.ratingPreview(ids, for: category, names: sample.names)
        if selected.isEmpty {
            Text("No ratings selected").foregroundStyle(.secondary)
        } else {
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(selected) {
                        MacHeroScore(score: $0, scale: 1)
                    }
                }
            }.scrollBounceBehavior(.basedOnSize).accessibilityLabel("Preview")
        }
    }

    private func switches(_ ids: [RatingProviderID], sample: RatingAvailability) -> some View {
        ForEach(ids, id: \.self) { id in
            let count = sample.coverage[category]?[id]?.count ?? 0
            let total = sample.servers[category]?.count ?? 0
            HStack {
                if prefix == "detail", let index = ids.firstIndex(of: id) {
                    Button("Move Up", systemImage: "chevron.up") { move(ids, index, -1, sample) }
                        .labelStyle(.iconOnly).help("Move Up").disabled(index == 0)
                    Button("Move Down", systemImage: "chevron.down") { move(ids, index, 1, sample) }
                        .labelStyle(.iconOnly).help("Move Down").disabled(index == ids.count - 1)
                }
                Toggle(isOn: Binding(get: { settings.isEnabled(id, for: category) },
                                     set: { settings.setEnabled($0, provider: id, for: category) })) {
                    HStack {
                        if let name = sample.names[id], id.source == .provider { Text(verbatim: name) }
                        else {
                            switch id.source.macSettingsLabel {
                            case .localized(let title): Text(title)
                            case .verbatim(let title): Text(verbatim: title)
                            }
                        }
                        Spacer()
                        if count > 0 && count < total && !online.contains(id.source) && !sample.onlineProviders.contains(id) {
                            Text("\(count) of \(total)").foregroundStyle(.secondary)
                        }
                    }
                }
                .macSetting("\(prefix)-rating-source-\(id.key)")
            }
        }
    }

    private func move(_ ids: [RatingProviderID], _ index: Int, _ step: Int, _ sample: RatingAvailability) {
        var order = sample.providers(for: .anime, settings: settings)
        guard let from = order.firstIndex(of: ids[index]), let to = order.firstIndex(of: ids[index + step]) else { return }
        order.swapAt(from, to)
        settings.setProviderOrder(order)
    }
}
#endif
