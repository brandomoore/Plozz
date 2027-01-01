#if os(tvOS)
import CoreModels
import FeatureLiveTVCore
import SwiftUI

public extension ProfilesModel {
    func siriLiveTVProfileID(isAuthorized: Bool) -> String? {
        isAuthorized || !activeProfile.showsPINLock ? activeProfileID : nil
    }
}

struct LiveTVSiriNames: ViewModifier {
    let appState: AppState
    let isLaunching: Bool

    private struct Owner: Equatable {
        let isSignedIn: Bool
        let profileID: String?
    }

    private static func owner(_ appState: AppState) -> Owner {
        let isSignedIn = appState.canEnterApp
        return Owner(isSignedIn: isSignedIn, profileID: isSignedIn
            ? appState.profilesModel.siriLiveTVProfileID(isAuthorized: appState.isLiveTVProfileAuthorized) : nil)
    }

    func body(content: Content) -> some View {
        content.onChange(of: isLaunching ? nil : Self.owner(appState), initial: true) { old, owner in
            guard let owner else { return }
            let previous = old == owner || old == nil
                ? LiveTVSiriSnapshotStore.activeProfileID() : old?.profileID
            LiveTVSiriSnapshotStore.activeProfileID = { [weak appState] in
                appState.flatMap { Self.owner($0).profileID }
            }
            if !owner.isSignedIn { LiveTVSiriSnapshotStore.clear() }
            if previous != owner.profileID { LiveTVSiriSnapshotStore.didSave?() }
        }
    }
}
#endif
