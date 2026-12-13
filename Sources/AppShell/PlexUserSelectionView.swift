#if canImport(SwiftUI)
import SwiftUI
import AppRuntime
import CoreModels
import CoreUI

/// Shared Plex Home import/identity page. The selected user authenticates in the
/// next library step; other imported users are never authenticated here.
struct PlexUserSelectionView: View {
    let selection: PlexHomeUsersModel.PendingPlexUserSelection
    var onSetupBack: (() -> Void)? = nil
    let onImportAll: ([String: String]) -> PlexHomeProfileImportResult
    let onSelect: (PlexHomeUser, Bool, [String: String]) -> Bool

    var body: some View {
        PlexHomeOnboardingView(
            serverName: selection.serverName, users: selection.users, existingUserIDs: selection.existingUserIDs,
            profileChoices: selection.profileChoices, onSetupBack: onSetupBack, onImportAll: onImportAll, onSelect: onSelect
        )
            .id(selection.id)
    }
}
#endif
