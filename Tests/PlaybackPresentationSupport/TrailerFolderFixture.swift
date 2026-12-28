import CoreModels
import CoreUI
@testable import FeatureSettings
import SwiftUI

struct TrailerFolderFixture: View {
    @State private var model = PlaybackSettingsModel(store: PlaybackSettingsStore(
        defaults: UserDefaults(suiteName: "TrailerFolder.\(UUID())")!
    ))
    #if os(tvOS)
    @State private var navigation = SettingsPageNavigation<String>()
    #endif
    private let support: CinemaPreviewSettingsSupport?

    init() {
        let sources = [ProviderKind.mediaShare, .jellyfin].map { kind in
            let provider = FolderProvider(kind: kind)
            return ResolvedAccount(account: Account(id: kind.rawValue, from: provider.session), provider: provider)
        }
        let libraries = sources.map { source in
            AggregatedLibrary(
                accountID: source.account.id, accountName: "Viewer", serverName: source.account.server.name,
                providerKind: source.provider.kind, library: FolderProvider.root
            )
        }
        support = CinemaPreviewSettingsSupport(
            isKids: false, accounts: sources.map(\.account), libraries: .loaded(libraries),
            disabledLibraryKeys: [], resolvedAccounts: sources
        )
    }

    var body: some View {
        Group {
            #if os(tvOS)
            SettingsPageStack(navigation: navigation, pageWidth: SettingsFormMetrics.pageWidth, onRootBack: nil) {
                CinemaPreviewSettingsPage(model: model)
            } destination: { _ in EmptyView() }
            .environment(\.settingsInWorkspace, true)
            #else
            NavigationStack { CinemaPreviewSettingsPage(model: model) }
            #endif
        }
        .environment(\.cinemaPreviewSupport, support)
        .environment(\.themePalette, .dark)
        .environment(\.colorScheme, .dark)
        .background { SettingsPageBackground() }
    }
}

private struct FolderProvider: MediaProvider {
    let kind: ProviderKind
    static let root = MediaLibrary(id: "root", title: "Media", kind: .folder)
    var session: UserSession {
        .init(server: .init(id: kind.rawValue, name: kind == .mediaShare ? "NAS" : "Jellyfin",
                            baseURL: URL(string: "https://fixture.invalid")!, provider: kind),
              userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "")
    }

    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        let titles: [String]
        switch containerID {
        case "root": titles = ["Movies", "Trailers", "TV Shows"]
        case "Trailers": titles = ["In Theaters", "Upcoming"]
        default: titles = []
        }
        let items = titles.map { MediaItem(id: $0, title: $0, kind: .folder) }
        return MediaPage(items: items, startIndex: 0, totalCount: items.count)
    }

    func libraries() async throws -> [MediaLibrary] { [Self.root] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}
