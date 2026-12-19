#if os(iOS)
import CoreModels
import CoreUI
import FeatureHomeCore
import SwiftUI

struct PlozziOSAllLibrariesDestinationView: View {
    @Environment(\.locale) private var locale
    @Environment(\.plozziOSIsOverflowDestination) private var isOverflowDestination
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.hasVisibleSettingsNavigationEntry) private var hasVisibleSettingsNavigationEntry
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let appModel: PlozziOSAppModel
    let onShowSettings: () -> Void

    private var title: String { // l10n:content - locale-scoped resource for the shared grid's String API
        if let name = appModel.settings.navigation.libraryLayout.customNames[NavigationLibraryLayout.allLibrariesKey] {
            return name
        }
        var resource = AllLibrariesBrowse.title
        resource.locale = locale
        return String(localized: resource) // l10n:content - recomputed from the observed locale, never cached
    }

    var body: some View {
        Group {
            if let provider = resolveAllLibrariesBrowse(
                libraries: appModel.visibleNavigationLibraries,
                in: appModel.accountsProviders.homeAccounts,
                identitySources: appModel.identityIndex.identitySourcesProvider,
                identityRevision: appModel.identityIndex.identityRevisionProvider
            ) {
                PlozziOSLibraryGridView(
                    viewModel: LibraryBrowseViewModel(
                        provider: provider,
                        containerID: AllLibrariesBrowse.containerID,
                        containerKind: .unknown,
                        sortKeySuffix: AllLibrariesBrowse.sortKeySuffix,
                        sourceAccountID: nil,
                        settingsNamespace: appModel.profiles.activeNamespace,
                        presentation: appModel.settings.libraryPresentation,
                        pendingWatchMutations: { [weak appModel] in await appModel?.pendingWatchMutations() ?? [] }
                    ),
                    title: title,
                    provider: provider,
                    settings: appModel.settings,
                    scanStatus: appModel.shareScanStatus,
                    isCombinedLibrary: true,
                    onShowSettings: onShowSettings
                )
            } else {
                ScrollView {
                    if !isOverflowDestination {
                        PlozziOSPageHeader(Text(verbatim: title)) {
                            if !usesVerticalToolbar && !hasVisibleSettingsNavigationEntry {
                                PlozziOSSettingsAvatarButton(action: onShowSettings)
                            }
                        }
                    }
                    ContentUnavailableView {
                        Label {
                            Text(AllLibrariesBrowse.emptyTitle)
                        } icon: {
                            Image(systemName: "square.stack.3d.up.slash")
                        }
                    } description: {
                        Text(AllLibrariesBrowse.emptyMessage)
                    }
                }
                .navigationTitle(Text(verbatim: isOverflowDestination ? title : ""))
                .toolbarTitleDisplayMode(.inline)
                .toolbar(horizontalSizeClass == .compact && !usesVerticalToolbar && !isOverflowDestination ? .hidden : .visible,
                         for: .navigationBar)
                .toolbar {
                    if usesVerticalToolbar || (isOverflowDestination && !hasVisibleSettingsNavigationEntry) {
                        PlozziOSSettingsToolbarItem(horizontalPlacement: .primaryAction, action: onShowSettings)
                    }
                }
            }
        }
    }
}
#endif
