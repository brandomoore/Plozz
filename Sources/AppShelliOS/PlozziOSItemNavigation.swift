#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import FeatureHomeCore
import MetadataKit
import SwiftUI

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
            .navigationDestination(item: $navigatedLibrary) { route in
                PlozziOSLibraryDestinationView(appModel: appModel, route: route)
                    .modifier(ScreenshotArrivalBeacon(appModel: appModel, enabled: registersScreenshotRouting))
            }
            .mediaItemNavigator { navigatedItem = $0 }
            .mediaItemArtworkNavigator { item, source in
                navigatedArtwork = .init(item: item, source: source)
            }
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
                    owningSource: accounts.first { $0.account.id == route.sourceAccountID }.map { .init($0, scope: scope) },
                    otherSources: accounts
                        .filter { $0.account.id != route.sourceAccountID }
                        .map { .init($0, scope: scope) },
                    searchSources: route.searchSources,
                    biographyProviders: allowsExternalCredits ? [WikipediaPersonBiographyProvider()] : [],
                    creditsProviders: allowsExternalCredits ? PlayerCastCredits.providers : [],
                    artworkResolver: allowsExternalCredits ? PlayerCastCredits.artworkResolver : nil,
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
