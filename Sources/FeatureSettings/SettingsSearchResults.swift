import CoreModels
import CoreUI
import MDBListService
import OpenSubtitlesService
import SwiftUI

struct SettingsSearchScope: Equatable, Sendable {
    let locale: Locale
    let platform: SettingsSearchEntry.Platform
    let isKids: Bool
    let wetrakrConfigured: Bool
    let hasMDBList: Bool
    let supportsCinemaPreviews: Bool
    var canChooseRequestServer = false
    let featureFlags: RuntimeFeatureFlags

    var entries: [SettingsSearchEntry] {
        SettingsSearchCatalog.entries(on: platform, isKids: isKids, featureFlags: featureFlags)
            .filter { $0.page != .wetrakr || wetrakrConfigured }
            .filter { $0.page != .mdbList || hasMDBList }
            .filter { $0.id != "cinema-previews" || supportsCinemaPreviews }
            .filter { $0.id != "request-destination" || canChooseRequestServer }
            .filter { $0.id != "subtitle-opensubtitles" || OpenSubtitlesClient.configured != nil }
    }
}

actor SettingsSearchWorker {
    private var cached: (scope: SettingsSearchScope, index: SettingsSearchIndex)?

    func results(for query: String, in scope: SettingsSearchScope) throws -> [SettingsSearchEntry] {
        try Task.checkCancellation()
        let index: SettingsSearchIndex
        if let cached, cached.scope == scope {
            index = cached.index
        } else {
            index = SettingsSearchIndex(entries: scope.entries, locale: scope.locale)
            cached = (scope, index)
        }
        try Task.checkCancellation()
        return index.results(for: query)
    }
}

public struct SettingsSearchResults: View {
    let query: String
    let platform: SettingsSearchEntry.Platform
    let isKids: Bool
    let wetrakrConfigured: Bool
    let supportsCinemaPreviews: Bool
    let canChooseRequestServer: Bool
    let featureFlags: RuntimeFeatureFlags
    let onSelect: (SettingsSearchEntry, UUID?) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.mdbListService) private var mdbList
    @State private var worker = SettingsSearchWorker()
    @State private var matches: (request: Request, entries: [SettingsSearchEntry])?

    private struct Request: Equatable {
        let scope: SettingsSearchScope
        let query: String
    }

    public init(
        query: String, platform: SettingsSearchEntry.Platform, isKids: Bool = false,
        wetrakrConfigured: Bool = false, supportsCinemaPreviews: Bool = false,
        canChooseRequestServer: Bool = false,
        featureFlags: RuntimeFeatureFlags = .buildDefault,
        onSelect: @escaping (SettingsSearchEntry, UUID?) -> Void
    ) {
        self.query = query
        self.platform = platform
        self.isKids = isKids
        self.wetrakrConfigured = wetrakrConfigured
        self.supportsCinemaPreviews = supportsCinemaPreviews
        self.canChooseRequestServer = canChooseRequestServer
        self.featureFlags = featureFlags
        self.onSelect = onSelect
    }
    private var isEmptyQuery: Bool { query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public var body: some View {
        let scope = SettingsSearchScope(
            locale: locale, platform: platform, isKids: isKids, wetrakrConfigured: wetrakrConfigured,
            hasMDBList: mdbList != nil, supportsCinemaPreviews: supportsCinemaPreviews,
            canChooseRequestServer: canChooseRequestServer, featureFlags: featureFlags
        )
        let request = Request(scope: scope, query: query)
        Group {
            if isEmptyQuery {
                let available = scope.entries
                let suggestions = ["subtitle-size", "theme", "autoplay-next-episode", "resume-rewind", "display-size"]
                content(suggestions.compactMap { id in available.first { $0.id == id } })
            } else if let matches, matches.request == request {
                content(matches.entries)
            } else {
                ProgressView()
            }
        }
        .task(id: request) {
            guard !isEmptyQuery, matches?.request != request else { return }
            do {
                let entries = try await worker.results(for: query, in: scope)
                try Task.checkCancellation()
                matches = (request, entries)
            } catch is CancellationError { return }
            catch { assertionFailure("Unexpected Settings search error: \(error)") }
        }
    }

    @ViewBuilder private func content(_ results: [SettingsSearchEntry]) -> some View {
        if results.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            #if os(tvOS)
            VStack(alignment: .leading, spacing: 16) {
                if isEmptyQuery {
                    Text("Suggestions").font(.headline).foregroundStyle(.secondary)
                }
                ForEach(results) { entry in
                    SettingsPageActionLink { source in
                        onSelect(entry, source)
                    } label: {
                        resultLabel(entry)
                    }
                    .buttonStyle(SettingsFormButtonStyle())
                    .accessibilityIdentifier("settings-search-result-\(entry.id)")
                }
            }
            .padding(SettingsFormMetrics.groupInset)
            .labelStyle(SettingsIconLabelStyle())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings-search-results")
            #else
            List {
                if isEmptyQuery {
                    Text("Suggestions").font(.headline).foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                ForEach(results) { entry in
                    Button { onSelect(entry, nil) } label: {
                        resultLabel(entry)
                    }
                    .buttonStyle(.plain)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("settings-search-result-\(entry.id)")
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(.vertical, 0, for: .scrollContent)
            .accessibilityIdentifier("settings-search-results")
            #endif
        }
    }

    private func resultLabel(_ entry: SettingsSearchEntry) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                title(entry.title).font(.body)
                Text(verbatim: entry.destinationPath(on: platform).map {
                    $0.resolved(locale: locale)
                }.joined(separator: " › "))
                #if os(tvOS)
                .font(.caption)
                #else
                .font(.subheadline)
                #endif
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
        } icon: {
            Image(systemName: entry.page.symbol)
        }
        .contentShape(Rectangle())
    }

    private func title(_ label: SettingsSearchLabel) -> Text {
        switch label {
        case .localized(let resource): Text(resource)
        case .verbatim(let value): Text(verbatim: value)
        }
    }
}

#if os(tvOS)
struct SettingsSearchTelevisionView<Content: View>: View {
    var isKids = false
    var wetrakrConfigured: Bool
    var supportsCinemaPreviews = false
    var canChooseRequestServer = false
    @ViewBuilder var content: () -> Content
    @Environment(SettingsNavigationModel.self) private var navigation
    @Environment(\.settingsPageContext) private var page
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            rootScroll
                .onChange(of: navigation.sidebarFocusRequest, initial: true) { _, _ in
                    guard navigation.restoringSidebar, !navigation.isCategoryOpen else { return }
                    proxy.scrollTo(navigation.section, anchor: navigation.section == .playback ? nil : .center)
                }
        }
    }

    private var rootScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                searchCard

                if navigation.isSearching {
                    searchResults.transition(.opacity)
                } else {
                    content()
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, SettingsFormMetrics.pageInset)
            .padding(.top, SettingsFormMetrics.pageTopInset)
            .padding(.bottom, SettingsFormMetrics.pageBottomInset)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: navigation.isSearching)
        }
        .scrollClipDisabled()
        .scrollsTopNavigation(onReturnToTop: {
            navigation.select(navigation.isSearching ? .search : .playback)
        })
        .onExitCommand(perform: navigation.isSearching && page?.isCurrent == true ? { navigation.endSearch() } : nil)
    }

    private var searchResults: some View {
        SettingsSearchResults(
            query: navigation.searchQuery, platform: .television, isKids: isKids, wetrakrConfigured: wetrakrConfigured,
            supportsCinemaPreviews: supportsCinemaPreviews, canChooseRequestServer: canChooseRequestServer
        ) { entry, source in
            navigation.pages.push(.searchResult(entry.id), sourceID: source)
        }
        .background {
            NativeFocusRegionObserver(isEnabled: page?.isCurrent == true) {
                navigation.focusInDetail = false
                navigation.restoringSidebar = false
                navigation.enteringDetail = false
            }
        }
    }

    private var searchCard: some View {
        @Bindable var navigation = navigation
        return HStack(spacing: PlozzTheme.Spacing.medium) {
            Image(systemName: "magnifyingglass")
                .accessibilityHidden(true)
            TextField("Search settings", text: $navigation.searchQuery, onEditingChanged: { editing in
                if editing { navigation.beginSearch() }
            })
            .autocorrectionDisabled()
            .submitLabel(.search)
            .settingsCategoryFocus(.search)
        }
        .padding(SettingsFormMetrics.groupInset)
        .settingsGroupSurface(cornerRadius: PlozzTheme.Metrics.mediumCardCornerRadius)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-search-card")
    }
}
#endif
