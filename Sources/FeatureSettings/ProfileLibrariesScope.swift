#if canImport(SwiftUI)
import CoreModels
import CoreUI
import FeatureProfiles
import SwiftUI

public struct ProfileLibrariesScope {
    public enum Presentation {
        case settings
        case profileSetup
    }

    public var presentation: Presentation
    public var accounts: [Account]
    public var activeProfile: Profile
    public var discoveredLibraries: LoadState<[AggregatedLibrary]>
    public var refreshingLibraryAccountIDs: Set<String>
    public var unreachableLibraryAccountIDs: Set<String>
    public var libraryFailures: [String: AppError]
    public var discoveryRevision: Int?
    public var reloadLibraries: () async -> Void
    public var homeVisibility: HomeLibraryVisibilityModel
    public var isAccountIncludedInActiveProfile: (String) -> Bool
    public var onSetAccountIncluded: (String, Bool) -> Void
    public var onAddAccount: () -> Void
    public var onAddUser: (MediaServer) -> Void
    public var plexHomeUsersFetcher: (String) async -> [PlexHomeUser]
    public var onSelectPlexHomeUser: (String, PlexHomeUser?) -> Void
    public var onRescanShare: ((String) -> Void)?
    public var connectedIPTVMode: ((String) throws -> IPTVCredential.Mode)?

    public init(
        presentation: Presentation = .settings,
        accounts: [Account],
        activeProfile: Profile,
        discoveredLibraries: LoadState<[AggregatedLibrary]>,
        refreshingLibraryAccountIDs: Set<String>,
        unreachableLibraryAccountIDs: Set<String>,
        libraryFailures: [String: AppError] = [:],
        discoveryRevision: Int? = nil,
        reloadLibraries: @escaping () async -> Void,
        homeVisibility: HomeLibraryVisibilityModel,
        isAccountIncludedInActiveProfile: @escaping (String) -> Bool,
        onSetAccountIncluded: @escaping (String, Bool) -> Void,
        onAddAccount: @escaping () -> Void,
        onAddUser: @escaping (MediaServer) -> Void = { _ in },
        plexHomeUsersFetcher: @escaping (String) async -> [PlexHomeUser],
        onSelectPlexHomeUser: @escaping (String, PlexHomeUser?) -> Void,
        onRescanShare: ((String) -> Void)? = nil,
        connectedIPTVMode: ((String) throws -> IPTVCredential.Mode)? = nil
    ) {
        self.presentation = presentation
        self.accounts = accounts
        self.activeProfile = activeProfile
        self.discoveredLibraries = discoveredLibraries
        self.refreshingLibraryAccountIDs = refreshingLibraryAccountIDs
        self.unreachableLibraryAccountIDs = unreachableLibraryAccountIDs
        self.libraryFailures = libraryFailures
        self.discoveryRevision = discoveryRevision
        self.reloadLibraries = reloadLibraries
        self.homeVisibility = homeVisibility
        self.isAccountIncludedInActiveProfile = isAccountIncludedInActiveProfile
        self.onSetAccountIncluded = onSetAccountIncluded
        self.onAddAccount = onAddAccount
        self.onAddUser = onAddUser
        self.plexHomeUsersFetcher = plexHomeUsersFetcher
        self.onSelectPlexHomeUser = onSelectPlexHomeUser
        self.onRescanShare = onRescanShare
        self.connectedIPTVMode = connectedIPTVMode
    }
}

public struct ProfileLibrariesSummary: View {
    public let profile: Profile

    public init(profile: Profile) { self.profile = profile }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text(
                    "Saved for",
                    comment: "Short label before a profile's avatar and name, identifying whose library preferences are saved."
                ).plozzForeground(.secondary)
                ProfileChip(profile: profile)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) {
                Text(
                    "Saved for",
                    comment: "Short label before a profile's avatar and name, identifying whose library preferences are saved."
                ).plozzForeground(.secondary)
                ProfileChip(profile: profile)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("libraries-profile-summary")
    }
}

extension SettingsContext {
    var librariesScope: ProfileLibrariesScope {
        ProfileLibrariesScope(
            accounts: accounts,
            activeProfile: activeProfile,
            discoveredLibraries: discoveredLibraries,
            refreshingLibraryAccountIDs: refreshingLibraryAccountIDs,
            unreachableLibraryAccountIDs: unreachableLibraryAccountIDs,
            libraryFailures: libraryFailures,
            reloadLibraries: reloadLibraries,
            homeVisibility: homeVisibility,
            isAccountIncludedInActiveProfile: isAccountIncludedInActiveProfile,
            onSetAccountIncluded: onSetAccountIncluded,
            onAddAccount: onAddAccount,
            onAddUser: onAddUser,
            plexHomeUsersFetcher: plexHomeUsersFetcher,
            onSelectPlexHomeUser: onSelectPlexHomeUser, onRescanShare: onRescanShare
        )
    }
}
#endif
