import Foundation

/// A versioned, device-local introduction that should be shown once.
///
/// The introduction is app-wide rather than profile-scoped. Feature-specific
/// onboarding can still edit the active profile's settings, but switching to
/// another existing profile must not replay the same announcement.
public struct FeatureIntroduction: Hashable, Identifiable, Sendable {
    public let id: String
    public let version: Int

    public init(id: String, version: Int) {
        precondition(!id.isEmpty)
        precondition(version > 0)
        self.id = id
        self.version = version
    }

    public static let navigationStyles = FeatureIntroduction(
        id: "navigation-styles",
        version: 1
    )

    public static let homeLayout = FeatureIntroduction(
        id: "home-layout",
        version: 1
    )
}

public protocol FeatureIntroductionStoring: Sendable {
    func needsPresentation(_ introduction: FeatureIntroduction) -> Bool
    func markCompleted(_ introduction: FeatureIntroduction)
}

/// Stores the latest completed version for each feature introduction.
///
/// Raising a feature's version presents it once again without inventing another
/// key or disturbing any unrelated introduction.
public final class FeatureIntroductionStore: FeatureIntroductionStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let keyPrefix: String

    public init(
        defaults: UserDefaults = .standard,
        keyPrefix: String = "com.plozz.featureIntroduction"
    ) {
        self.defaults = defaults
        self.keyPrefix = keyPrefix
    }

    public func needsPresentation(_ introduction: FeatureIntroduction) -> Bool {
        defaults.integer(forKey: key(for: introduction)) < introduction.version
    }

    public func markCompleted(_ introduction: FeatureIntroduction) {
        let key = key(for: introduction)
        defaults.set(
            max(defaults.integer(forKey: key), introduction.version),
            forKey: key
        )
    }

    private func key(for introduction: FeatureIntroduction) -> String {
        "\(keyPrefix).\(introduction.id)"
    }
}

public protocol ProfileAppearanceSetupStoring: Sendable {
    func isPending(profileID: String) -> Bool
    func markPending(profileID: String)
    func markCompleted(profileID: String)
}

/// Ordered milestones in added-profile setup. A device records only its own
/// progress; source membership, sign-ins and preferences keep their existing owners.
public enum ProfileSetupCheckpoint: String, CaseIterable, Sendable {
    case details, source, libraries, seerr, theme, navigation, lockOffer
}

public final class ProfileSetupCheckpointStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func firstUnfinished(for id: String) -> ProfileSetupCheckpoint? {
        defaults.string(forKey: key(id)).flatMap(ProfileSetupCheckpoint.init(rawValue:))
    }

    @MainActor public func recordReached(_ step: ProfileSetupCheckpoint, for id: String) {
        if let saved = firstUnfinished(for: id),
           ProfileSetupCheckpoint.allCases.prefix(while: { $0 != saved }).contains(step) { return }
        defaults.set(step.rawValue, forKey: key(id))
    }

    @MainActor public func clear(for id: String) {
        defaults.removeObject(forKey: key(id))
        clearStagedPlexAccounts(for: id)
    }

    /// References to this profile's authenticated Plex sources awaiting its Home
    /// identity choice on this device. These are not source memberships.
    public func stagedPlexAccounts(for id: String) -> [String: String] {
        defaults.dictionary(forKey: stagedPlexKey(id)) as? [String: String] ?? [:]
    }

    @MainActor public func stagePlexAccounts(_ revisions: [String: String], for id: String) {
        if revisions.isEmpty { clearStagedPlexAccounts(for: id) }
        else { defaults.set(revisions, forKey: stagedPlexKey(id)) }
    }

    @MainActor public func clearStagedPlexAccounts(for id: String) {
        defaults.removeObject(forKey: stagedPlexKey(id))
    }

    private func key(_ id: String) -> String { "com.plozz.profileSetupStep.\(id)" }
    private func stagedPlexKey(_ id: String) -> String { "com.plozz.profileSetupPlexAccounts.\(id)" }
}

/// Durable resume marker for a new profile's Theme + Navigation flow.
///
/// This is separate from the app-wide feature introduction: old inactive
/// profiles must not be prompted on switch, while a newly-created profile must
/// resume its own unfinished setup after relaunch.
public final class ProfileAppearanceSetupStore: ProfileAppearanceSetupStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let keyPrefix: String

    public init(
        defaults: UserDefaults = .standard,
        keyPrefix: String = "com.plozz.profileAppearanceSetup"
    ) {
        self.defaults = defaults
        self.keyPrefix = keyPrefix
    }

    public func isPending(profileID: String) -> Bool {
        defaults.bool(forKey: key(profileID))
    }

    public func markPending(profileID: String) {
        defaults.set(true, forKey: key(profileID))
    }

    public func markCompleted(profileID: String) {
        defaults.removeObject(forKey: key(profileID))
    }

    private func key(_ profileID: String) -> String {
        "\(keyPrefix).\(profileID)"
    }
}
