import CoreModels
import Foundation

public struct PlexWatchlistDestination:
    WatchlistLibraryResolving, WatchlistReconciliationScopedApplying {
    public let id: WatchlistDestinationID
    public var reconciliationScope: String {
        guard requiresHomeUserToken else { return baseReconciliationScope }
        let credential = discoverToken().map {
            WatchlistReconciliationIdentity.credential($0)
        } ?? "pending"
        return baseReconciliationScope + "#" + credential
    }
    public var cacheIdentityScope: String { baseReconciliationScope }
    public let capabilities = WatchlistDestinationCapabilities(
        readable: true,
        writable: true,
        removable: true,
        bindingRequirement: .globalExternalIdentity,
        globalIdentityNamespaces: [.imdb, .tmdb, .tvdb, .plex]
    )
    public var routing: WatchlistDestinationRouting {
        WatchlistDestinationRouting(
            globalIdentityNamespaces: [.imdb, .tmdb, .tvdb, .plex],
            validatedBindingScopes: [
                WatchlistProviderBindingScope(
                    providerKind: .plex,
                    accountDescriptorID: provider.accountID
                )
            ]
        )
    }

    private let provider: PlexProvider
    private let baseReconciliationScope: String
    private let discoverToken: @Sendable () -> String?
    private let requiresHomeUserToken: Bool
    private let operationGate = ConcurrencyLimiter(limit: 1)

    public init?(
        provider: PlexProvider,
        requiresHomeUserToken: Bool = false,
        reconciliationScope: String? = nil,
        discoverToken: @escaping @Sendable () -> String? = { nil }
    ) {
        guard let id = WatchlistDestinationID(
            rawValue: "plex.\(provider.accountID)"
        ) else { return nil }
        self.id = id
        baseReconciliationScope = reconciliationScope ?? id.rawValue
        self.provider = provider
        self.requiresHomeUserToken = requiresHomeUserToken
        self.discoverToken = discoverToken
    }

    /// While the Home user’s token is pending, falling back to the provider client would read
    /// and write the account owner’s watchlist.
    private var discoverClient: PlexClient? {
        let token = discoverToken()
        if requiresHomeUserToken, token == nil { return nil }
        return provider.client.withDiscoverToken(token)
    }

    public func fetchEntries() async throws -> [WatchlistDestinationEntry] {
        try await operationGate.run { [self] in
            try await fetchEntriesUnserialized()
        }
    }

    private func fetchEntriesUnserialized() async throws
        -> [WatchlistDestinationEntry] {
        guard let discoverClient else {
            // Reconciliation treats missing titles as removals, so a failed or partial
            // read must not return a successful list.
            throw WatchlistDestinationError.transient
        }
        let items = try await provider.watchlist(using: discoverClient)
        var entries: [WatchlistDestinationEntry] = []
        entries.reserveCapacity(items.count)
        for item in items {
            guard let guid = item.providerIDs["PlexGuid"],
                  let metadataID = PlexClient.watchlistMetadataID(fromGuid: guid),
                  let binding = WatchlistDestinationBinding(
                    destinationID: id,
                    opaqueValue: metadataID
                  ),
                  let providerBinding = MediaAliasProviderBindingKey(
                    providerKind: .plex,
                    accountDescriptorID: provider.accountID,
                    providerItemID: metadataID
                  ) else {
                throw WatchlistDestinationError.transient
            }
            guard let entry = WatchlistDestinationEntry(
                kind: item.kind,
                externalIDs: Self.externalIDs(item, plexGuid: guid),
                binding: binding,
                corroboratedProviderBinding: providerBinding,
                presentation: MediaAliasPresentation(
                    title: item.title,
                    year: item.productionYear,
                    releaseDate: item.releaseDate,
                    artworkURL: item.posterURL?.absoluteString,
                    backdropURL: item.backdropURL?.absoluteString
                ),
                presentationAccountID: provider.accountID,
                addedAt: item.watchlistAddedAt
            ) else {
                throw WatchlistDestinationError.transient
            }
            entries.append(entry)
        }
        return entries
    }

    public func resolveLibraryCopy(
        for entry: WatchlistDestinationEntry
    ) async -> WatchlistLibraryCopy? {
        var guids = entry.externalIDs
            .filter { $0.namespace == .plex }
            .map(\.value)
        guids.append(contentsOf: entry.externalIDs
            .filter { $0.namespace != .plex && $0.namespace != .trakt }
            .map { value -> String in
                value.value.contains("://")
                    ? value.value
                    : "\(value.namespace.rawValue)://\(value.value)"
            })
        guard let item = await provider.libraryItem(matchingAnyOf: guids) else {
            return nil
        }
        return WatchlistLibraryCopy(
            source: MediaSourceRef(
                accountID: provider.accountID,
                itemID: item.id,
                kind: item.kind,
                providerKind: .plex
            ),
            presentation: MediaAliasPresentation(
                title: item.title,
                year: item.productionYear,
                releaseDate: item.releaseDate,
                artworkURL: item.posterURL?.absoluteString,
                backdropURL:
                    (item.heroBackdropURL ?? item.backdropURL)?.absoluteString
            )
        )
    }

    public func resolve(
        _ target: WatchlistMutationTarget
    ) async throws -> WatchlistDestinationBinding? {
        let externalMetadataID = target.externalIDs.first(where: {
            $0.namespace == .plex
        }).flatMap {
            PlexClient.watchlistMetadataID(fromGuid: $0.value)
                ?? PlexClient.discoverMetadataID(from: $0.value)
        }
        let validatedMetadataID = target.validatedBindings.first(where: {
            $0.providerKind == .plex
                && $0.accountDescriptorID == provider.accountID
        })?.providerItemID
        guard let metadataID = externalMetadataID ?? validatedMetadataID else {
            return nil
        }
        return WatchlistDestinationBinding(
            destinationID: id,
            opaqueValue: metadataID
        )
    }

    public func apply(
        _ desiredState: WatchlistDesiredState,
        to binding: WatchlistDestinationBinding
    ) async throws {
        try await apply(
            desiredState,
            to: binding,
            expectedReconciliationScope: reconciliationScope
        )
    }

    public func apply(
        _ desiredState: WatchlistDesiredState,
        to binding: WatchlistDestinationBinding,
        expectedReconciliationScope: String
    ) async throws {
        try await operationGate.run { [self] in
            try await applyUnserialized(
                desiredState,
                to: binding,
                expectedReconciliationScope: expectedReconciliationScope
            )
        }
    }

    private func applyUnserialized(
        _ desiredState: WatchlistDesiredState,
        to binding: WatchlistDestinationBinding,
        expectedReconciliationScope: String
    ) async throws {
        guard binding.destinationID == id else {
            throw WatchlistDestinationError.permanent
        }
        guard reconciliationScope == expectedReconciliationScope else {
            throw WatchlistDestinationError.authenticationRequired
        }
        guard let discoverClient else {
            throw WatchlistDestinationError.transient
        }
        guard reconciliationScope == expectedReconciliationScope else {
            throw WatchlistDestinationError.authenticationRequired
        }
        try await discoverClient.setWatchlisted(
            desiredState == .present,
            metadataID: binding.opaqueValue
        )
    }

    private static func externalIDs(
        _ item: MediaItem,
        plexGuid: String
    ) -> [WatchlistExternalID] {
        var result: [WatchlistExternalID] = [
            WatchlistExternalID(namespace: .plex, value: plexGuid)!
        ]
        for (namespace, watchlistNamespace) in [
            (ProviderIDNamespace.imdb, WatchlistExternalID.Namespace.imdb),
            (.tmdb, .tmdb),
            (.tvdb, .tvdb)
        ] {
            if let value = item.providerID(namespace),
               let id = WatchlistExternalID(
                namespace: watchlistNamespace,
                value: value
               ) {
                result.append(id)
            }
        }
        return result
    }
}
