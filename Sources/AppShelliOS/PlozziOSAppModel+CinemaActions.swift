#if os(iOS)
import AppRuntime
import CoreModels
import FeaturePlayback

extension PlozziOSAppModel {
    var cinemaActions: CinemaPreviewSession.Actions {
        CinemaPreviewActionBar.factory(
            profileID: profiles.activeProfileID, profiles: profiles, accounts: accountsProviders,
            isAuthorized: { [weak self] in
                guard let self else { return false }
                return allowsHomeContentAccess && !isOfflineMode
            },
            identitySources: identityIndex.identitySourcesProvider,
            handler: mediaItemActionHandler, seer: seerService, status: transientStatusPresenter
        )
    }
}
#endif
