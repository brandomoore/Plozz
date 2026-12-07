#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import FeatureHomeCore
import MetadataKit
import SwiftUI

/// Programmatic navigation to an item's detail page.
///
/// iOS pushes detail with inline `NavigationLink { … }`, which works for tapping
/// a card but gives the app no way to navigate *itself* — so
/// `Environment.mediaItemNavigator` was never installed, and every navigation
/// action ("Go to Season", "Go to Movie") was silently filtered out of iOS
/// context menus. tvOS installs one from its path-based stack and offers them.
///
/// This adds a value-typed destination alongside the existing links: the menu
/// sets the item, the stack builds the page once. Applied per navigation stack,
/// so a push lands in the tab the user is actually in.
/// A person plus the server that listed them — see
/// ``EnvironmentValues/mediaPersonSourceNavigator``.
private struct PlozziOSPersonRoute: Identifiable, Hashable {
    let person: MediaPerson
    let sourceAccountID: String?
    var searchSources: SearchPersonSources?
    var searchAudience: PlozziOSSearchAudience?

    var id: String { "\(person.id)#\(sourceAccountID ?? "")" }
}

struct PlozziOSArtworkItemRoute: Hashable {
    let item: MediaItem
    let source: MediaArtworkZoomSource
}

private struct PlozziOSItemNavigationModifier: ViewModifier {
    let appModel: PlozziOSAppModel
    var registersScreenshotRouting = false
    var acceptsCatalogNavigation = false
    @State private var navigatedItem: MediaItem?
    @State private var navigatedArtwork: PlozziOSArtworkItemRoute?
    @State private var navigatedPerson: PlozziOSPersonRoute?
    @State private var navigatedLibrary: PlozziOSLibraryRoute?

    func body(content: Content) -> some View {
        content
            .onChange(of: appModel.publicMetaDBService.catalogNavigation?.id, initial: true) { _, _ in
                consumeCatalogNavigation()
            }
            .onChange(of: acceptsCatalogNavigation) { _, _ in consumeCatalogNavigation() }
            .navigationDestination(item: $navigatedItem) { item in
                PlozziOSItemPage(appModel: appModel, item: item)
                    .modifier(ScreenshotArrivalBeacon(appModel: appModel, enabled: registersScreenshotRouting))
            }
            .navigationDestination(item: $navigatedArtwork) { route in
                PlozziOSItemPage(appModel: appModel, item: route.item)
                    .mediaArtworkZoomDestination(route.source)
            }
            .navigationDestination(item: $navigatedPerson) { route in
                if let audience = route.searchAudience, !appModel.isActiveProfileAuthorized || audience != .init(appModel) {
                    Color.clear.onAppear { navigatedPerson = nil }
                } else {
                    PlozziOSPersonPage(appModel: appModel, route: route)
                        .modifier(ScreenshotArrivalBeacon(appModel: appModel, enabled: registersScreenshotRouting))
                }
            }
            // The programmatic twin of the value-typed `plozziOSLibraryDestination`
            // push, so the screenshot router can open a library grid without a
            // `NavigationLink`. Both build `PlozziOSLibraryDestinationView`, so the
            // page is the same one a tap opens.
            .navigationDestination(item: $navigatedLibrary) { route in
                PlozziOSLibraryDestinationView(appModel: appModel, route: route)
                    .modifier(ScreenshotArrivalBeacon(appModel: appModel, enabled: registersScreenshotRouting))
            }
            // Applied *after* the destinations so the environment encloses them
            // and pushed pages inherit the router. The other order leaves the
            // destination outside the environment, so navigation actions are
            // dropped from every menu on a pushed page.
            .mediaItemNavigator { navigatedItem = $0 }
            .mediaItemArtworkNavigator { item, source in
                navigatedArtwork = .init(item: item, source: source)
            }
            // Account-less: for surfaces that have a person but no idea which
            // server listed them. Their credits come from the keyless ladder and
            // whatever the other servers can match by name.
            .mediaPersonNavigator { navigatedPerson = .init(person: $0, sourceAccountID: nil) }
            .mediaPersonSourceNavigator { person, accountID in
                navigatedPerson = .init(person: person, sourceAccountID: accountID)
            }
            .environment(\.openSearchPerson, { hit in
                navigatedPerson = .init(person: hit.person, sourceAccountID: hit.accountID,
                                        searchSources: hit.sources, searchAudience: .init(appModel))
            })
            .modifier(ScreenshotRoutingRegistration(
                appModel: appModel,
                enabled: registersScreenshotRouting,
                setItem: { navigatedItem = $0 },
                setPerson: { navigatedPerson = .init(person: $0, sourceAccountID: $1) },
                setLibrary: { navigatedLibrary = $0 },
                reset: {
                    navigatedItem = nil
                    navigatedArtwork = nil
                    navigatedPerson = nil
                    navigatedLibrary = nil
                }
            ))
    }

    private func consumeCatalogNavigation() {
        guard acceptsCatalogNavigation, appModel.isActiveProfileAuthorized,
              !appModel.isSettingsPresented,
              let item = appModel.publicMetaDBService.consumeCatalogNavigation() else { return }
        navigatedItem = item
    }
}

/// Reports a pushed page's appearance to the director so the out-of-stack router
/// can ack a navigation only once the page is really on screen — see the note on
/// `pageArrivals`. Compiled to nothing outside DEBUG and reporting only from the
/// stack that the router drives, so a shipped build never counts and the search
/// stack's own pushes don't wake the rig.
private struct ScreenshotArrivalBeacon: ViewModifier {
    let appModel: PlozziOSAppModel
    let enabled: Bool

    func body(content: Content) -> some View {
        #if DEBUG
        content.onAppear {
            guard enabled else { return }
            appModel.screenshotDirector.notePageArrival()
        }
        #else
        content
        #endif
    }
}

/// Hands this stack's navigation setters to the screenshot director so the
/// out-of-stack router can drive it — see the note on the director's routing
/// seams. Compiled to nothing outside DEBUG and applied only by the Home stack,
/// so the search stack never fights it for the same seams and a shipped build
/// never wires them at all.
private struct ScreenshotRoutingRegistration: ViewModifier {
    let appModel: PlozziOSAppModel
    let enabled: Bool
    let setItem: (MediaItem) -> Void
    let setPerson: (MediaPerson, String?) -> Void
    let setLibrary: (PlozziOSLibraryRoute) -> Void
    let reset: () -> Void

    func body(content: Content) -> some View {
        #if DEBUG
        content.onAppear {
            guard enabled else { return }
            let director = appModel.screenshotDirector
            director.navigateToItem = setItem
            director.navigateToPerson = setPerson
            director.navigateToLibrary = setLibrary
            director.resetNavigation = reset
        }
        #else
        content
        #endif
    }
}

/// A title's detail page, resolved to the best server that holds it.
struct PlozziOSItemPage: View {
    let appModel: PlozziOSAppModel
    let item: MediaItem

    var body: some View {
        let accounts = appModel.accountsProviders.resolvedActiveAccounts
        let scope = LibraryMatchScope(
            accountIDs: Set(accounts.map(\.account.id)), disabledKeys: appModel.settings.homeVisibility.visibility.disabledKeys
        )
        let index = scope.scopedIndex(appModel.identityIndex.identitySourcesProvider)
        let target = PlaybackSourceSelection.bestDetailItem(
            item,
            accounts: accounts,
            identitySources: index
        )
        let provider = appModel.provider(for: target)
        if provider != nil || DetailOpenEnvironment.isDiscovery(
            target, identitySources: index
        ) {
            PlozziOSItemDetailView(
                appModel: appModel,
                provider: provider,
                item: target,
                seerService: appModel.seerService,
                // An episode arriving through the menu is "Episode Info", which
                // wants the episode itself. "Go to Season" hands over a season,
                // so the two are distinguishable by kind.
                presentsEpisodeAsSubject: target.kind == .episode
            )
        } else {
            ContentUnavailableView(
                "Server unavailable",
                systemImage: "exclamationmark.triangle",
                description: Text("This title's server is no longer connected.")
            )
        }
    }
}

/// A person's page, which owns the push to a title of its own.
///
/// The destination lives HERE rather than back at the stack root, and that is
/// the whole reason a poster on this page does something when tapped. Both
/// destinations were declared on the root's content, so a person page pushed
/// from one of them could not drive the other: setting the item from inside the
/// person destination asked the root to present a second page it was already
/// presenting from, and nothing happened at all. A pushed page that pushes
/// further has to carry its own destination.
private struct PlozziOSPersonPage: View {
    let appModel: PlozziOSAppModel
    let route: PlozziOSPersonRoute
    @State private var navigatedItem: MediaItem?
    @State private var navigatedArtwork: PlozziOSArtworkItemRoute?

    var body: some View {
        let person = route.person
        let accounts = appModel.accountsProviders.resolvedActiveAccounts
        let scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)),
                                      disabledKeys: appModel.settings.homeVisibility.visibility.disabledKeys)
        let allowsExternalCredits = !appModel.isOfflineMode && !appModel.profiles.activeProfile.isKids
        PersonDetailView(
                person: person,
                viewModel: PersonDetailViewModel(
                    person: person,
                    // Never send one server's person ID to another.
                    owningSource: accounts.first { $0.account.id == route.sourceAccountID }.map { .init($0, scope: scope) },
                    // Every OTHER signed-in server, asked by name, since
                    // person ids do not cross servers.
                    otherSources: accounts
                        .filter { $0.account.id != route.sourceAccountID }
                        .map { .init($0, scope: scope) },
                    searchSources: route.searchSources,
                    // Keyless, so it works for every user out of the box, and
                    // only reached when no server stored a biography.
                    biographyProviders: allowsExternalCredits ? [WikipediaPersonBiographyProvider()] : [],
                    // The same ladder the in-player Cast card uses — without
                    // it this page can only answer with what the viewer
                    // already owns, which is not what "known for" means.
                    creditsProviders: allowsExternalCredits ? PlayerCastCredits.providers : [],
                    artworkResolver: allowsExternalCredits ? PlayerCastCredits.artworkResolver : nil,
                    // So a credit the viewer owns isn't marked absent — see the
                    // tvOS person page and `PersonDetailViewModel`.
                    librarySources: scope.scopedIndex { [identityIndex = appModel.identityIndex] item in
                        identityIndex.identitySnapshot.sourceRefs(for: item)
                    }
                ),
            onSelectItem: { navigatedItem = $0 }
        )
        .artworkNavigation { navigatedArtwork = .init(item: $0, source: $1) }
        .navigationDestination(item: $navigatedArtwork) { route in
            PlozziOSItemPage(appModel: appModel, item: route.item)
                .mediaArtworkZoomDestination(route.source)
        }
        .navigationDestination(item: $navigatedItem) { item in
            PlozziOSItemPage(appModel: appModel, item: item)
        }
    }
}

extension View {
    /// Lets menu actions push an item's detail page within this navigation stack.
    ///
    /// `registersScreenshotRouting` hands this stack's programmatic navigation to
    /// the screenshot director; only the Home stack passes `true`, so the search
    /// stack does not overwrite the seams the capture run drives.
    func plozziOSItemNavigation(
        appModel: PlozziOSAppModel,
        registersScreenshotRouting: Bool = false,
        acceptsCatalogNavigation: Bool = false
    ) -> some View {
        modifier(PlozziOSItemNavigationModifier(
            appModel: appModel,
            registersScreenshotRouting: registersScreenshotRouting,
            acceptsCatalogNavigation: acceptsCatalogNavigation
        ))
    }
}
#endif
