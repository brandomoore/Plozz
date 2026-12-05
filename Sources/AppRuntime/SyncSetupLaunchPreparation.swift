import CoreModels
import CoreNetworking
import CoreSecureStore
import Foundation

public enum SyncSetupLaunchPreparation {
    /// Hand the shell the model we actually verified. A later Keychain read can
    /// recover without repairing a model built from an unavailable household.
    @MainActor
    public static func prepareProfiles(
        flag: SyncSetupFeatureFlag = SyncSetupFeatureFlag(),
        profiles: ProfileStore = ProfileStore(secureStore: KeychainStore(service: "com.plozz.app.household"))
    ) -> ProfilesModel? {
        guard prepare(flag: flag, profiles: profiles) else { return nil }
        do {
            let model = try ProfilesModel(preparingForLaunch: profiles)
            let roster = try model.confirmedSourceRoster()
            guard Set(roster) == Set(model.profiles),
                  roster.contains(where: { $0.id == model.activeProfileID }) else {
                throw ProfilesModel.AccountSelectionError.unavailable
            }
            return model
        } catch {
            PlozzLog.auth.error("Could not load household profiles; waiting for retry before starting the app")
            return nil
        }
    }

    /// False blocks app-model construction until a retry can classify the installation.
    public static func prepare(
        flag: SyncSetupFeatureFlag = SyncSetupFeatureFlag(),
        profiles: ProfileStore = ProfileStore(secureStore: KeychainStore(service: "com.plozz.app.household"))
    ) -> Bool {
        guard flag.needsLaunchPreparation else { return true }
        do {
            flag.prepareForLaunch(hasExistingInstallation: try profiles.hasPersistedProfiles())
            return true
        } catch {
            PlozzLog.sync.error("Could not classify iCloud onboarding; waiting for retry before starting the app")
            return false
        }
    }
}
