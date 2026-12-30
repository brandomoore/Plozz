#if os(iOS)
import SwiftUI
import CoreModels
import CoreUI
import FeatureHomeCore

/// A link that builds the grid model inline can recreate it on source updates and lose scroll
/// position. Keep provider references out of route identity.
struct PlozziOSLibraryRoute: Hashable, Identifiable {
    var title: String   // l10n:content — library name from the server
    var containerID: String
    var containerKind: MediaItemKind
    var accountID: String?
    var synthesizedName: MediaLibrary.SynthesizedName?
    var collectionSourceTitle: String?
    var browseScope: LibraryBrowseScope

    var id: String { "\(accountID ?? "")#\(browseScope.rawValue)#\(containerID)" }

    init(library: MediaLibrary, accountID: String?) {
        self.title = library.title
        self.containerID = library.id
        self.containerKind = library.kind
        self.accountID = accountID
        self.synthesizedName = library.synthesizedName
        self.collectionSourceTitle = library.collectionSourceTitle
        self.browseScope = .library
    }

    init(collection: CollectionBrowseRoute) {
        title = collection.title
        containerID = collection.collectionID
        containerKind = collection.kind
        accountID = collection.accountID
        synthesizedName = nil
        collectionSourceTitle = nil
        browseScope = collection.kind == .playlist ? .playlistMembers : .collectionMembers
    }
}

struct PlozziOSLibraryDestinationView: View {
    @Environment(\.locale) private var locale
    let appModel: PlozziOSAppModel
    let route: PlozziOSLibraryRoute
    var onShowSettings: (() -> Void)?

    private var provider: (any MediaProvider)? {
        if let accountID = route.accountID {
            return appModel.accountsProviders.provider(forAccountID: accountID)
        }
        return appModel.accountsProviders.primaryProvider
    }

    private var title: String { // l10n:content - provider name or locale-scoped resource bridged to the grid's String API
        if let accountID = route.accountID,
           let name = appModel.settings.navigation.libraryLayout.customNames["\(accountID):\(route.containerID)"] {
            return name
        }
        let library = MediaLibrary(
            id: route.containerID,
            title: route.title,
            kind: route.containerKind,
            synthesizedName: route.synthesizedName,
            collectionSourceTitle: route.collectionSourceTitle
        )
        guard var resource = library.localizedTitle else { return route.title }
        resource.locale = locale
        return String(localized: resource) // l10n:content - recomputed from the observed locale, never cached
    }

    var body: some View {
        if let provider {
            PlozziOSLibraryGridView(
                viewModel: LibraryBrowseViewModel(
                    provider: provider,
                    containerID: route.containerID,
                    containerKind: route.containerKind,
                    sourceAccountID: route.accountID,
                    browseScope: route.browseScope,
                    settingsNamespace: appModel.profiles.activeNamespace,
                    presentation: appModel.settings.libraryPresentation,
                    pendingWatchMutations: { [weak appModel] in await appModel?.pendingWatchMutations() ?? [] }
                ),
                title: title,
                provider: provider,
                settings: appModel.settings,
                scanStatus: appModel.shareScanStatus,
                libraryKey: route.browseScope == .library ? route.accountID.map { "\($0):\(route.containerID)" } : nil,
                onShowSettings: onShowSettings
            )
        } else {
            ContentUnavailableView(
                "Server unavailable",
                systemImage: "exclamationmark.triangle",
                description: Text("This library's server is no longer connected.")
            )
            .toolbar {
                if let onShowSettings {
                    PlozziOSSettingsToolbarItem(action: onShowSettings)
                }
            }
        }
    }
}

extension View {
    func plozziOSLibraryDestination(appModel: PlozziOSAppModel) -> some View {
        navigationDestination(for: PlozziOSLibraryRoute.self) { route in
            PlozziOSLibraryDestinationView(appModel: appModel, route: route)
        }
        .navigationDestination(for: MediaArtworkZoomRoute<PlozziOSLibraryRoute>.self) { route in
            PlozziOSLibraryDestinationView(appModel: appModel, route: route.value)
                .mediaArtworkZoomDestination(route.source)
        }
    }
}
#endif
