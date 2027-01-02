import CoreModels
import Foundation
import Observation

@MainActor
package final class HouseholdSyncObservation {
    private let profiles: ProfilesModel
    private let accounts: AccountsProvidersModel
    private let publish: @MainActor () async -> Void
    private let preferences: PortablePreferences
    private var observation: UserDefaultsObservation?
    private var pending: Task<Void, Never>?
    private var publishRequested = false
    private var household: Household?

    package init(profiles: ProfilesModel, accounts: AccountsProvidersModel, publish: @escaping @MainActor () async -> Void) {
        self.profiles = profiles
        self.accounts = accounts
        self.publish = publish
        preferences = PortablePreferences(namespaces: Self.namespaces(profiles))
        observeHousehold()
        observation = UserDefaultsObservation(defaults: .standard) { [weak self] in
            self?.schedule(defaultsOnly: true)
        }
    }

    private struct Household: Equatable {
        let accounts: [Account]
        let profiles: [Profile]
        let root: String?
        let memberships: [[String]?]
        let unavailable: Set<String>
    }

    private func observeHousehold() {
        let current = withObservationTracking {
            Household(accounts: accounts.accounts, profiles: profiles.profiles, root: profiles.rootNamespaceOwnerID,
                      memberships: profiles.profiles.map { profiles.storedActiveAccountIDs(for: $0.id) },
                      unavailable: profiles.unconfirmedAccountSelectionProfileIDs)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeHousehold() }
        }
        let previous = household
        household = current
        if let previous, current != previous { schedule() }
    }

    private static func namespaces(_ profiles: ProfilesModel) -> [String?] {
        profiles.profilesForSync.map { $0.settingsNamespace(isDefault: profiles.isDefault($0)) }
    }

    package func schedule(defaultsOnly: Bool = false) {
        if !defaultsOnly { publishRequested = true }
        // Keep the first deadline so continuous defaults writes can't starve a real edit.
        guard pending == nil else { return }
        pending = Task { [weak self, preferences] in
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            guard let profiles = self?.profiles else { return }
            self?.pending = nil
            let requested = self?.publishRequested == true
            self?.publishRequested = false
            let changed = await preferences.changed(namespaces: Self.namespaces(profiles))
            guard let self else { return }
            if requested || changed { await publish() }
        }
    }
}

// Defaults notifications don't identify the changed key. Compare raw portable values off
// the UI thread, without encoding a household or reading credentials for unrelated writes.
private actor PortablePreferences {
    private var values: [String: NSObject]

    init(namespaces: [String?]) {
        values = Self.read(namespaces)
    }

    func changed(namespaces: [String?]) -> Bool {
        let next = Self.read(namespaces)
        guard next != values else { return false }
        values = next
        return true
    }

    private static func read(_ namespaces: [String?]) -> [String: NSObject] {
        var result: [String: NSObject] = [:]
        for namespace in namespaces {
            for base in ProfileSettingsTransfer.observedCloudKeys {
                let key = SettingsKey.scoped(base, namespace: namespace)
                result[key] = UserDefaults.standard.object(forKey: key) as? NSObject
            }
        }
        return result
    }
}
