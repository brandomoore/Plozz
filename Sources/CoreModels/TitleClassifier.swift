import Foundation

public struct TitleClassification: Hashable, Sendable {
    public let identity: TitleIdentity
    public let hasPlayableLibraryTarget: Bool
    public let isDiscoveryRouting: Bool
    public let isNotOwnedForBadge: Bool
    public let isUpcomingUnaired: Bool
    /// A nil status denotes an ordinary library item. Substituting unknown makes it a request
    /// candidate.
    public let availability: MediaAvailabilityStatus?

    public init(
        identity: TitleIdentity,
        hasPlayableLibraryTarget: Bool,
        isDiscoveryRouting: Bool,
        isNotOwnedForBadge: Bool,
        isUpcomingUnaired: Bool,
        availability: MediaAvailabilityStatus?
    ) {
        self.identity = identity
        self.hasPlayableLibraryTarget = hasPlayableLibraryTarget
        self.isDiscoveryRouting = isDiscoveryRouting
        self.isNotOwnedForBadge = isNotOwnedForBadge
        self.isUpcomingUnaired = isUpcomingUnaired
        self.availability = availability
    }

    public var ownershipPresentation: MediaOwnershipPresentation {
        MediaOwnershipPresentation(hasValidatedPlayableSource: hasPlayableLibraryTarget)
    }

    public func cta(downloadProgress: Double?, seerConnected: Bool) -> HeroCTA {
        MediaItem.heroCTA(
            availability: availability,
            downloadProgress: downloadProgress,
            hasValidatedPlayableSource: hasPlayableLibraryTarget,
            seerConnected: seerConnected
        )
    }
}

public enum TitleClassifier {
    public static func classify(
        _ item: MediaItem,
        identitySources: [MediaSourceRef] = [],
        resolver: TitleIdentityResolver = .empty
    ) -> TitleClassification {
        TitleClassification(
            identity: resolver.identity(for: item),
            hasPlayableLibraryTarget: item.hasPlayableLibraryTarget(
                additionalSources: identitySources
            ),
            isDiscoveryRouting: isDiscoveryRouting(item, identitySources: identitySources),
            isNotOwnedForBadge: isNotOwnedForBadge(item),
            isUpcomingUnaired: item.isUpcomingUnaired,
            availability: item.availability
        )
    }

    /// Seerr status can lag a library import. A validated playable copy outranks a pending or
    /// processing request even while the index warms.
    public static func isDiscoveryRouting(
        _ item: MediaItem,
        identitySources: [MediaSourceRef]
    ) -> Bool {
        !item.hasPlayableLibraryTarget(additionalSources: identitySources)
    }

    public static func isNotOwnedForBadge(_ item: MediaItem) -> Bool {
        item.isNotInLibraryDiscovery || !item.hasPlayableLibraryTarget()
    }
}
