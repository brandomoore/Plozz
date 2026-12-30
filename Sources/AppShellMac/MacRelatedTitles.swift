#if os(macOS)
import CoreModels
import CoreNetworking
import MetadataKit
import SharedRendering
import SwiftUI

@MainActor @Observable
final class MacRelatedPreference {
    private let defaults: UserDefaults
    private let key: String
    var enabled: Bool {
        didSet { defaults.set(enabled, forKey: key) }
    }

    init(defaults: UserDefaults, namespace: String?) {
        self.defaults = defaults
        key = SettingsKey.scoped("com.plozz.mac.relatedTitles", namespace: namespace)
        enabled = defaults.bool(forKey: key)
    }
}

struct MacRelatedTitles: View {
    let owner: MacLibrary
    let item: MediaItem
    var resolver: RelatedTitlesResolver?
    var store: RelatedTitlesStore = .shared
    @Environment(MacSession.self) private var session
    @State private var loader: RelatedTitlesLoader?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Only send public catalog IDs. Do not use title or filename lookup on this surface.
    static func providers(for item: MediaItem, config: MetadataProviderConfig) -> [any RelatedTitlesProviding] {
        guard item.kind == .movie || item.kind == .series, !item.isPersonalVideo,
              item.allowsTitleBasedMetadataMatching, item.locallyValidatedPlayableSource,
              !item.opensExternalSource else { return [] }
        let query = MetadataQuery(item).seriesScoped
        var providers: [any RelatedTitlesProviding] = []
        if query.contentType == .anime, let id = query.animeIDs.anilist, id > 0 {
            providers.append(AniListRelatedProvider())
        }
        let tmdb = (query.isTV ? query.providerIDs.providerID(.seriesTmdb) : nil) ?? query.providerIDs.providerID(.tmdb)
        if config.tmdb != .disabled, let tmdb, let id = Int(tmdb), id > 0, String(id) == tmdb {
            providers.append(TMDbRelatedProvider(provider: TMDbMetadataProvider(access: config.tmdb)))
        }
        return providers
    }

    var body: some View {
        if let root = session.library, session.viewer?.related.enabled == true, session.unlockRequest == nil,
           root.source(owner.account.id) === owner, owner.authorized,
           item.sourceAccountID == owner.account.id,
           root.discoveryScope.allows(accountID: owner.account.id, libraryID: item.libraryID) {
            let scope = root.discoveryScope
            let matches = root.visibleSearchItems(loader?.entries.compactMap(\.libraryItem) ?? [])
            VStack(alignment: .leading, spacing: 0) {
                if !matches.isEmpty {
                    MacRail(title: "Related", items: matches, captionView: .related,
                            browse: matches.count > DesktopMediaRailLayout.browseThreshold
                                ? .page(.related(scope, matches)) : nil)
                } else if loader?.isLoading == true {
                    MacCardRail(title: Text("Related"), customTitle: nil,
                                loadingCard: .init(captionView: .related)) { _ in EmptyView() }
                }
            }
            .animation(reduceMotion || matches.isEmpty ? nil : MacDetail.revealAnimation, value: matches.isEmpty)
            .task(id: scope) { [session, root, owner] in
                if loader?.hasResolved == true { return }
                let sources = Self.providers(for: item, config: .resolved())
                guard !sources.isEmpty || resolver != nil else { return }
                let accounts = root.customRowAccounts
                let ids = Set(accounts.map(\.account.id))
                let current: @MainActor @Sendable () -> LibraryMatchScope? = { [weak session, weak root, weak owner] in
                    guard let session, let root, let owner, session.library === root, session.unlockRequest == nil,
                          session.profileID == root.profileID, session.viewer?.related.enabled == true,
                          root.source(owner.account.id) === owner, root.discoveryScope == scope,
                          ids.allSatisfy({ root.source($0)?.authorized == true }) else { return nil }
                    return LibraryMatchScope(accountIDs: ids, disabledKeys: root.home.visibility.disabledKeys)
                }
                guard current() != nil, let search = pooledLibrarySearch(in: accounts, libraryScope: current) else { return }
                let next = RelatedTitlesLoader(
                    resolver: resolver ?? RelatedTitlesResolver(providers: sources),
                    store: store,
                    search: { query, limit in
                        await search(query, limit).filter {
                            !$0.id.isEmpty && $0.locallyValidatedPlayableSource && !$0.opensExternalSource
                                && !$0.isUpcomingUnaired && !$0.isMetadataOnlyEpisode && !$0.isPersonalVideo
                        }
                    },
                    libraryScope: current
                )
                loader = next
                await next.load(for: item)
            }
            .onDisappear { loader?.cancel() }
        }
    }
}

struct MacRelatedGrid: View {
    let root: MacLibrary
    let scope: LibraryMatchScope
    let items: [MediaItem]
    @Environment(MacSession.self) private var session

    var body: some View {
        if session.library === root, session.profileID == root.profileID, session.unlockRequest == nil,
           session.viewer?.related.enabled == true, root.active, root.discoveryScope == scope {
            let visible = root.visibleSearchItems(items)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: MacPageLayout.spacing) {
                    MacPageHeader(Text("Related"), count: visible.count)
                    MacGrid(items: visible, library: root, captionView: .related)
                }.padding(.vertical, MacPageLayout.verticalInset)
            }
        } else {
            ContentUnavailableView("Row unavailable", systemImage: "rectangle.stack")
        }
    }
}

struct MacRelatedControl: View {
    @Bindable var preference: MacRelatedPreference

    var body: some View {
        let hasTMDB = MetadataProviderConfig.resolved().tmdb != .disabled
        Toggle(isOn: $preference.enabled) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Related titles")
                if hasTMDB {
                    Text("Look up public title IDs on TMDB and AniList to find matches in your libraries.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Look up public anime IDs on AniList to find matches in your libraries.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .macSetting("mac-related")
        DisclosureGroup("Recommendation sources") {
            ForEach(MetadataSourceAttribution.all.filter { $0.source == .anilist || (hasTMDB && $0.source == .tmdb) }) { source in
                HStack(spacing: 12) {
                    if source.source == .tmdb {
                        Image("TMDBPrimaryShortBlue", bundle: .main).resizable().scaledToFit().frame(width: 54)
                    }
                    Text(verbatim: source.notice).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
#endif
