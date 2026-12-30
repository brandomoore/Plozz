#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

struct CustomizeHomeDetailView: View {
    let discoveredLibraries: LoadState<[AggregatedLibrary]>
    let homeVisibility: HomeLibraryVisibilityModel
    let accounts: [ResolvedAccount]
    let spoilerSettings: SpoilerSettings

    init(
        discoveredLibraries: LoadState<[AggregatedLibrary]>,
        homeVisibility: HomeLibraryVisibilityModel,
        seerConfigured _: Bool,
        accounts: [ResolvedAccount] = [], spoilerSettings: SpoilerSettings = .default
    ) {
        self.discoveredLibraries = discoveredLibraries
        self.homeVisibility = homeVisibility
        self.accounts = accounts
        self.spoilerSettings = spoilerSettings
    }

    var body: some View {
        HomeRowsSettingsView(
            libraries: discoveredLibraries.value ?? [], accounts: accounts, visibility: homeVisibility,
            spoilerSettings: spoilerSettings
        )
        .id(ObjectIdentifier(homeVisibility))
    }
}
#endif
