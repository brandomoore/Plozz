#if canImport(SwiftUI)
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI

#if os(iOS)
@MainActor
package final class HomeRowAddOrigins {
    private let markers = NSMapTable<NSString, HomeRowAddOrigin>.strongToWeakObjects()

    package init() {}

    package subscript(id: HomeRowID?) -> HomeRowAddOrigin? {
        get { markers.object(forKey: (id?.presentationID ?? "preview") as NSString) }
        set { markers.setObject(newValue, forKey: (id?.presentationID ?? "preview") as NSString) }
    }
}

package final class HomeRowAddOrigin: UIView {
    package fileprivate(set) var section: CollectionSection?
    package fileprivate(set) var items: [MediaItem] = []
    package fileprivate(set) var scope: UUID?
    package fileprivate(set) var lift: (() -> Void)?
}

extension EnvironmentValues {
    @Entry package var homeRowAddOrigins: HomeRowAddOrigins?
}

private struct HomeRowAddMarker: UIViewRepresentable {
    let id: HomeRowID?
    let section: CollectionSection?
    let items: [MediaItem]
    let origins: HomeRowAddOrigins
    let lift: () -> Void

    func makeUIView(context: Context) -> HomeRowAddOrigin {
        let view = HomeRowAddOrigin()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: HomeRowAddOrigin, context: Context) {
        view.section = section
        view.items = items
        view.scope = context.environment.homeContentSnapshot?.recommendationScope?.id
        view.lift = lift
        origins[id] = view
    }
}

private struct HomeRowAddSource: ViewModifier {
    let id: HomeRowID?
    let section: CollectionSection?
    let items: [MediaItem]
    @Environment(\.homeRowAddOrigins) private var origins
    @State private var lifted = false

    func body(content: Content) -> some View {
        content.opacity(lifted ? 0 : 1).background {
            if let origins {
                HomeRowAddMarker(id: id, section: section, items: items, origins: origins) { lifted = true }
            }
        }
    }
}
#endif

extension View {
    @ViewBuilder func homeRowAddSource(
        _ id: HomeRowID? = nil, section: CollectionSection? = nil, items: [MediaItem] = []
    ) -> some View {
        #if os(iOS)
        modifier(HomeRowAddSource(id: id, section: section, items: items))
        #else
        self
        #endif
    }
}

extension HomeSectionCatalog {
    func rowsToAdd(in settings: HomeLibraryVisibility) -> [HomeRowChoice] {
        let disabled = Set(sections(in: settings).disabled)
        return editableChoices(in: settings).filter { disabled.contains($0.id) }
    }
}

struct HomeRowFanLabel: View {
    let visibility: HomeLibraryVisibility
    @Environment(\.homeContentSnapshot) private var snapshot
    @Environment(\.plozzArtworkPolicy) private var policy
    @Environment(\.dynamicTypeSize) private var typeSize

    private var posters: [MediaItem] {
        guard let snapshot else { return [] }
        var items: [MediaItem] = []
        for kind in [HomeGlobalRow.recentlyAdded, .watchlist, .continueWatching] where visibility.isGlobalRowEnabled(kind) {
            let sample = snapshot.layoutSample(for: .global(kind), visibility: visibility)
            for item in sample?.items ?? [] where item.kind == .movie || item.kind == .series {
                guard !items.contains(where: { $0.id == item.id }) else { continue }
                items.append(item)
                if items.count == 3 { return items }
            }
        }
        return items
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: "plus").font(.headline).padding(8).background(.primary.opacity(0.12), in: Circle())
                Text("Custom row").font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            Spacer(minLength: 0)
            if !typeSize.isAccessibilitySize {
                let items = posters
                GeometryReader { proxy in
                    let width = min(proxy.size.width * 0.54, proxy.size.height * 0.6)
                    ZStack {
                        ForEach(-1...1, id: \.self) { index in
                            poster(items.indices.contains(index + 1) ? items[index + 1] : nil, index: index)
                                .frame(width: width, height: width * 1.5)
                                .clipShape(RoundedRectangle(cornerRadius: width * 0.09))
                                .shadow(radius: 5, y: 2)
                                .rotationEffect(.degrees(Double(index) * 14 - 3))
                                .offset(x: CGFloat(index) * width * 0.56, y: index == 0 ? 0 : width * 0.2)
                                .zIndex(index == 0 ? 1 : 0)
                        }
                    }
                    .position(x: proxy.size.width * 0.56, y: proxy.size.height * 0.68)
                }
                .frame(maxWidth: 250)
                .accessibilityHidden(true)
            }
        }
        #if os(tvOS)
        .frame(minHeight: 190)
        #else
        .frame(minHeight: 126)
        .settingsGroupSurface(cornerRadius: MobileSettingsMetrics.groupCornerRadius)
        #endif
        .clipShape(RoundedRectangle(cornerRadius: SettingsFormMetrics.groupCornerRadius))
        .contentShape(Rectangle())
    }

    @ViewBuilder private func poster(_ item: MediaItem?, index: Int) -> some View {
        let placeholder = LinearGradient(
            colors: [.secondary.opacity(0.8), .primary.opacity(0.16)], startPoint: .topLeading, endPoint: .bottomTrailing
        )
        .overlay { Image(systemName: index == 0 ? "film" : "play.rectangle").font(.title2) }
        if let item {
            let artwork = policy.forArea(.homeRows)
            FallbackAsyncImage(
                references: artwork.references(for: item, placement: .poster),
                variant: .posterPreview, artworkPolicy: artwork
            ) { placeholder }
        } else {
            placeholder
        }
    }
}

struct HomeExistingRowLabel: View {
    let choices: [HomeRowChoice]
    let accounts: [ResolvedAccount]
    let settings: HomeLibraryVisibility

    private var providers: [ProviderKind] {
        var seen = Set<ProviderKind>()
        return choices.compactMap { $0.homeEditorProvider(in: accounts) }.filter { seen.insert($0).inserted }
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Existing row").font(.headline)
                if let first = choices.first {
                    let title = first.homeEditorTitle(in: settings)
                    Group {
                        if choices.count == 1 {
                            title
                        } else {
                            let pair = title + Text(verbatim: ", ") + choices[1].homeEditorTitle(in: settings)
                            if choices.count == 2 {
                                pair
                            } else {
                                pair + Text(verbatim: " ") + Text("+ \(choices.count - 2) more")
                            }
                        }
                    }
                    .font(SettingsRowMetrics.descriptionFont).settingsRowSecondary().lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: -4) {
                ForEach(providers.prefix(3), id: \.self) { provider in
                    ProviderBrandMark(provider: provider, size: 32, showsBackground: true)
                }
            }
            .accessibilityHidden(true)
            Image(systemName: "chevron.forward").font(.footnote).settingsRowSecondary().accessibilityHidden(true)
        }
        .multilineTextAlignment(.leading)
    }
}

struct HomeRowSearchField: View {
    let prompt: LocalizedStringResource
    @Binding var query: String
    #if os(iOS)
    @FocusState private var isFocused: Bool
    #endif

    var body: some View {
        #if os(iOS)
        PlozziOSSearchField(Text(prompt), query: $query, isFocused: $isFocused, showsGlass: isFocused)
            .onSubmit { isFocused = false }
        #else
        SettingsSectionGroup {
            TextField(text: $query) { Text(prompt) }.autocorrectionDisabled()
        }
        #endif
    }
}

struct HomeExistingRowsView: View {
    let inventory: HomeSectionCatalogModel
    let visibility: HomeLibraryVisibilityModel
    let libraries: [AggregatedLibrary]
    let accounts: [ResolvedAccount]
    let onAdded: (HomeRowID) -> Void
    @Environment(\.homeContentSnapshot) private var snapshot
    @Environment(\.locale) private var locale
    @State private var failed = false
    @State private var search = ""
    @State private var revision = 0

    var body: some View {
        let catalog = inventory.currentCatalog(libraries: libraries, accounts: accounts, visibility: visibility)
        let settings = visibility.visibility
        let choices = catalog.rowsToAdd(in: settings).filter { choice in
            search.isEmpty || [
                settings.homeRowName(for: choice.id),
                choice.localizedTitle.map { SettingsSearchLabel.localized($0).resolved(locale: locale) },
                choice.title, choice.library?.library.title, choice.library?.serverName, choice.serverRow?.serverName
            ].compactMap { $0 }.contains { $0.localizedStandardContains(search) }
        }
        HomeEditorPage(title: Text("Existing row"), showsHeader: true) {
            HomeRowSearchField(prompt: "Search rows", query: $search)
            if !choices.isEmpty {
                SettingsSectionGroup {
                    ForEach(choices) { choice in
                        Button {
                            do {
                                try visibility.setHomeSectionVisible(true, id: choice.id, catalog: catalog)
                                onAdded(choice.id)
                            } catch {
                                failed = true
                                PlozzLog.app.error("Could not restore Home row")
                            }
                        } label: {
                            HomeSectionChoiceLabel(
                                choice: choice, accessory: "plus", accounts: accounts, visibility: settings
                            )
                        }
                        .settingsActionRow()
                        .homeRowAddSource(choice.id)
                        .accessibilityIdentifier("home-add-\(choice.id.presentationID)")
                    }
                }
            } else if !inventory.isLoading && !search.isEmpty {
                Text("No matching rows.").settingsHelperText()
            } else if !inventory.isLoading && inventory.libraryFailures.isEmpty && inventory.serverFailures.isEmpty {
                Text("All available rows are on Home.").settingsHelperText()
            }
            HomeCatalogStatus(inventory: inventory, accounts: accounts, libraries: libraries) { revision += 1 }
            if settings.mergesNextUpRows {
                Text("Next Up is included in Continue Watching.").settingsHelperText()
            }
            if failed { InlineErrorMessage(Text("Couldn't update this row. Try again.")) }
        }
        .task(id: HomeSectionCatalogModel.loadID(
            libraries: libraries, accounts: accounts, visibility: visibility, revision: revision
        )) {
            await inventory.load(
                libraries: libraries, accounts: accounts, visibility: visibility,
                recommendationScope: snapshot?.recommendationScope, refreshRecommendations: revision > 0
            )
        }
    }
}
#endif
