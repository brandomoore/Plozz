@testable import AppRuntime
@testable import TrackerRuntime
import CoreModels
import CoreSecureStore
import FeatureAuthCore
import FeatureHomeCore
import FeatureWatchlistCore
import Foundation
import ProviderJellyfin
@testable import ProviderPlex
import XCTest
@testable import TestSupportPerformance

@MainActor
final class UniversalWatchlistMembershipTests: XCTestCase {
    func testPerformanceWatchlistArtworkRehydration() async throws {
        try PerformanceProbe.requireEnabled()
        let hosts = try await [
            UniversalWatchlistHostDouble(providerKind: .plex),
            UniversalWatchlistHostDouble(providerKind: .jellyfin)
        ]
        let fixtures = try hosts.map { host in
            let provider = try XCTUnwrap(host.accountsProviders.provider(
                forAccountID: UniversalWatchlistHostDouble.accountID
            ))
            func savedImage(_ id: String) throws -> URL {
                SyncURLSanitizer.sanitize(try XCTUnwrap(
                    provider.imageURL(itemID: id, kind: .primary, maxWidth: 500)
                ))
            }
            let people = try (0..<768).map { index in
                MediaPerson(id: "person-\(index)", name: "Person \(index)",
                            imageURL: try savedImage("person-\(index)"))
            }
            return try (0..<180).map { index in
                MediaItem(
                    id: "title-\(index)", title: "Title \(index)", kind: .movie,
                    people: (0..<64).map { people[(index * 17 + $0) % people.count] },
                    posterURL: try savedImage("title-\(index)"),
                    locallyValidatedPlayableSource: true
                ).taggingSource(UniversalWatchlistHostDouble.accountID)
            }
        }
        try await PerformanceProbe.measure(self, scenario: "watchlist-artwork-rehydration") {
            var items = 0
            var credits = 0
            for (host, fixture) in zip(hosts, fixtures) {
                let result = host.rehydratedPersistedArtwork(fixture)
                XCTAssertEqual(result.count, 180)
                for item in result {
                    XCTAssertEqual(item.people.count, 64)
                    XCTAssertTrue(item.posterURL?.absoluteString.contains("CURRENT-TOKEN") == true)
                    XCTAssertTrue(item.people.allSatisfy {
                        $0.imageURL?.absoluteString.contains("CURRENT-TOKEN") == true
                    })
                    items += 1
                    credits += item.people.count
                }
            }
            return ["items": items, "credits": credits, "providers": hosts.count]
        }
    }

    private var promotedSeries: MediaItem {
        MediaItem(
            id: "plex-1234",
            title: "Family Guy",
            kind: .series,
            sourceAccountID: UniversalWatchlistHostDouble.accountID
        )
    }

    func testPresentationReadinessRejectsPreviousProfileScope() async throws {
        let host = try await UniversalWatchlistHostDouble()
        host.universalWatchlistNativeViewLoaded = true
        host.universalWatchlistProfileID =
            "\(host.profiles.activeProfileID)#0#accounts"

        XCTAssertTrue(host.isUniversalWatchlistPresentationReady)

        host.universalWatchlistProfileID = "another-profile#0#accounts"
        XCTAssertFalse(host.isUniversalWatchlistPresentationReady)
    }

    func testNavigationWaitsForCurrentProfileHydrationAndTracksTheLastItem() async throws {
        let host = try await UniversalWatchlistHostDouble()
        XCTAssertNil(host.navigationWatchlistAvailability)
        host.universalWatchlistNativeViewLoaded = true
        host.universalWatchlistProfileID = "\(host.profiles.activeProfileID)#0#accounts"
        XCTAssertEqual(host.navigationWatchlistAvailability?.hasItems, false)
        XCTAssertEqual(host.navigationWatchlistAvailability?.hasTitles, false)

        let added = await host.performUniversalWatchlist(adding: true, item: promotedSeries)
        XCTAssertTrue(added)
        XCTAssertEqual(host.navigationWatchlistAvailability?.hasItems, true)
        XCTAssertEqual(host.navigationWatchlistAvailability?.hasTitles, true)
        let removed = await host.performUniversalWatchlist(adding: false, item: promotedSeries)
        XCTAssertTrue(removed)
        XCTAssertEqual(host.navigationWatchlistAvailability?.hasItems, false)
        XCTAssertEqual(host.navigationWatchlistAvailability?.hasTitles, false)

        host.universalWatchlistProfileID = "another-profile#0#accounts"
        XCTAssertNil(host.navigationWatchlistAvailability)
    }

    func testNavigationKeepsNativeWatchlistOnFailureButHonorsSuccessfulEmptyRefresh() async throws {
        let host = try await UniversalWatchlistHostDouble()
        let destination = WatchlistDestinationID(rawValue: "navigation-native")!
        host.universalWatchlistNativeViewLoaded = true
        host.universalWatchlistProfileID = "\(host.profiles.activeProfileID)#0#accounts"
        host.universalWatchlistDestinationIDs = [destination]
        host.universalWatchlistNativeView.applySuccess(
            destinationID: destination,
            entries: [NativeWatchlistEntry(aliasID: MediaAliasID(), kind: .movie, index: 0)!]
        )
        host.announceUniversalWatchlistDidChange()
        XCTAssertEqual(host.navigationWatchlistAvailability?.hasItems, true)
        XCTAssertEqual(host.navigationWatchlistAvailability?.hasTitles, false, "A bare alias cannot supply an Upcoming title.")

        host.universalWatchlistNativeView.applyFailure(destinationID: destination)
        host.announceUniversalWatchlistDidChange()
        XCTAssertEqual(host.navigationWatchlistAvailability?.hasItems, true)

        host.universalWatchlistNativeView.applySuccess(destinationID: destination, entries: [])
        host.announceUniversalWatchlistDidChange()
        XCTAssertEqual(host.navigationWatchlistAvailability?.hasItems, false)
    }

    func testEmptyNativeViewLoadStillNotifiesHomeThatCacheIsReady() async throws {
        let host = try await UniversalWatchlistHostDouble()
        let notification = expectation(
            forNotification: .universalWatchlistCacheDidLoad,
            object: nil
        )

        host.loadUniversalWatchlistNativeView(
            profileID: host.profiles.activeProfileID,
            scope: "empty-cache"
        )

        await fulfillment(of: [notification], timeout: 1)
        XCTAssertTrue(host.universalWatchlistNativeViewLoaded)
        XCTAssertTrue(host.universalWatchlistNativeView.bucketsByDestinationID.isEmpty)
    }

    func testScopeChangedDuringReadPurgesPreviousAccountCache() async throws {
        let host = try await UniversalWatchlistHostDouble()
        let destination = ScopeChangingRuntimeWatchlistDestination()
        var view = NativeWatchlistView()
        view.applySuccess(
            destinationID: destination.id,
            entries: [
                NativeWatchlistEntry(
                    aliasID: MediaAliasID(),
                    kind: .movie,
                    index: 0
                )!
            ],
            identityScope: "account-a"
        )
        let store = try DurableWatchlistMutationStore(
            store: InMemoryWatchlistMutationStateStore()
        )
        host.universalWatchlistNativeView = view
        host.universalWatchlistDestinationIDs = [destination.id]
        host.universalWatchlistReconciler = WatchlistReconciler(
            registry: WatchlistDestinationRegistry([destination]),
            mutationStore: store
        )

        await host.refreshNativeWatchlistView()

        XCTAssertNil(
            host.universalWatchlistNativeView.bucket(for: destination.id)
        )
    }

    func testFirstAddOfPromotedSeriesReadsBackAsWatchlisted() async throws {
        let host = try await UniversalWatchlistHostDouble()
        let item = promotedSeries

        XCTAssertFalse(host.universalWatchlistMembership(item))
        let evidence = try XCTUnwrap(host.universalWatchlistEvidence(for: item))
        XCTAssertTrue(evidence.strong.isEmpty)
        XCTAssertNil(evidence.weak)
        XCTAssertTrue(evidence.locallyValidatedBindings.isEmpty)

        let added = await host.performUniversalWatchlist(adding: true, item: item)
        XCTAssertTrue(added)
        XCTAssertTrue(host.universalWatchlistMembership(item))
    }

    func testAddingLibrarySeriesPreservesItsDetailRouteBeforeNativeRefreshOrIndexWarmup() async throws {
        let host = try await UniversalWatchlistHostDouble()
        var searched = MediaItem(
            id: "library-show-35",
            title: "New Girl",
            kind: .series,
            sourceAccountID: UniversalWatchlistHostDouble.accountID
        )
        searched.productionYear = 2011
        searched.providerIDs = ["imdb": "tt1826940"]
        searched.overview = "The server's curated description"
        searched.posterURL = URL(string: "http://plex.local:32400/library/metadata/35/thumb")!
        searched.backdropURL = URL(string: "http://plex.local:32400/library/metadata/35/art")!
        searched.heroBackdropURL = searched.backdropURL

        XCTAssertTrue(host.identityIndex.identitySourcesProvider(searched).isEmpty)
        XCTAssertTrue(host.universalWatchlistNativeView.bucketsByDestinationID.isEmpty)
        let added = await host.performUniversalWatchlist(adding: true, item: searched)
        XCTAssertTrue(added)

        let row = try XCTUnwrap(host.resolvedUniversalWatchlistItems(candidates: []).first)
        XCTAssertEqual(row.id, searched.id)
        XCTAssertEqual(row.sourceAccountID, searched.sourceAccountID)
        XCTAssertEqual(row.overview, searched.overview)
        XCTAssertEqual(row.backdropURL, searched.backdropURL)
        XCTAssertFalse(TitleClassifier.isDiscoveryRouting(row, identitySources: []))

        let rediscovered = try XCTUnwrap(
            host.resolvedUniversalWatchlistItems(candidates: [searched]).first
        )
        XCTAssertEqual(rediscovered.id, searched.id)
        XCTAssertFalse(TitleClassifier.isDiscoveryRouting(rediscovered, identitySources: []))

        var discover = searched
        discover.id = "discover-show"
        discover.locallyValidatedPlayableSource = false
        discover.availability = .unknown
        discover.backdropURL = URL(string: "https://metadata.example/other-art.jpg")!
        let refreshed = try XCTUnwrap(
            host.resolvedUniversalWatchlistItems(candidates: [discover]).first
        )
        XCTAssertEqual(refreshed.id, searched.id)
        XCTAssertEqual(refreshed.backdropURL, searched.backdropURL)

        let provider = try XCTUnwrap(host.accountsProviders.resolvedActiveAccounts.first?.provider)
        let environment = DetailOpenEnvironment(
            resolveProvider: { _ in provider },
            resolveOptionalProvider: { _ in provider },
            identitySources: { _ in [] },
            crossServerSourceResolver: nil
        )
        let detail = try environment.makeViewModel(for: refreshed, libraryOrigin: nil)
        XCTAssertFalse(detail.isDiscoveryItem)
        XCTAssertEqual(detail.currentSourceForDisplay?.itemID, searched.id)
        XCTAssertEqual(detail.currentSourceForDisplay?.accountID, searched.sourceAccountID)
    }

    func testPromotedSeriesWithoutExternalIDsKeepsPlexAndMediaBrowserLibraryRoutes() async throws {
        for kind in [ProviderKind.plex, .jellyfin, .emby] {
            let host = try await UniversalWatchlistHostDouble(providerKind: kind)
            let added = await host.performUniversalWatchlist(adding: true, item: promotedSeries)
            XCTAssertTrue(added)
            let row = try XCTUnwrap(host.resolvedUniversalWatchlistItems(candidates: []).first)
            XCTAssertEqual(row.id, promotedSeries.id, "\(kind)")
            XCTAssertEqual(row.sourceAccountID, promotedSeries.sourceAccountID, "\(kind)")
            XCTAssertFalse(TitleClassifier.isDiscoveryRouting(row, identitySources: []), "\(kind)")
        }
    }

    func testDiscoveryAddDoesNotTurnAliasSourceHintsIntoOwnership() async throws {
        let host = try await UniversalWatchlistHostDouble()
        var discover = promotedSeries
        discover.locallyValidatedPlayableSource = false
        discover.availability = .unknown
        let added = await host.performUniversalWatchlist(adding: true, item: discover)
        XCTAssertTrue(added)
        let row = try XCTUnwrap(host.resolvedUniversalWatchlistItems(candidates: []).first)
        XCTAssertTrue(TitleClassifier.isDiscoveryRouting(row, identitySources: []))
        XCTAssertFalse(row.locallyValidatedPlayableSource)
        XCTAssertNil(row.sourceAccountID)
    }

    func testLocalPresentationIsDiscardedWhenCredentialsChange() async throws {
        let host = try await UniversalWatchlistHostDouble()
        let added = await host.performUniversalWatchlist(adding: true, item: promotedSeries)
        XCTAssertTrue(added)
        let revision = CredentialRevision()
        host.accountsProviders.credentialRevision = { _ in revision }

        let row = try XCTUnwrap(host.resolvedUniversalWatchlistItems(candidates: []).first)
        XCTAssertTrue(TitleClassifier.isDiscoveryRouting(row, identitySources: []))
        XCTAssertNil(row.sourceAccountID)
    }

    func testLocalPresentationIsDiscardedWhenPlexHomeIdentityChanges() async throws {
        let host = try await UniversalWatchlistHostDouble()
        let added = await host.performUniversalWatchlist(adding: true, item: promotedSeries)
        XCTAssertTrue(added)
        host.plexWatchlistIdentityGeneration += 1

        let row = try XCTUnwrap(host.resolvedUniversalWatchlistItems(candidates: []).first)
        XCTAssertTrue(TitleClassifier.isDiscoveryRouting(row, identitySources: []))
        XCTAssertNil(row.sourceAccountID)
    }

    func testLocalPresentationCannotUseAnInactiveAccount() async throws {
        let host = try await UniversalWatchlistHostDouble()
        let added = await host.performUniversalWatchlist(adding: true, item: promotedSeries)
        XCTAssertTrue(added)
        host.profiles.setActiveAccountIDs([], for: host.profiles.activeProfileID)
        host.accountsProviders.reloadAccounts()
        XCTAssertTrue(host.accountsProviders.resolvedActiveAccounts.isEmpty)

        let row = try XCTUnwrap(host.resolvedUniversalWatchlistItems(candidates: []).first)
        XCTAssertTrue(TitleClassifier.isDiscoveryRouting(row, identitySources: []))
        XCTAssertNil(row.sourceAccountID)

        let readded = await host.performUniversalWatchlist(adding: true, item: promotedSeries)
        XCTAssertTrue(readded)
        let readdedRow = try XCTUnwrap(host.resolvedUniversalWatchlistItems(candidates: []).first)
        XCTAssertTrue(TitleClassifier.isDiscoveryRouting(readdedRow, identitySources: []))
    }

    func testPromotedSeriesReadAndWriteResolveTheSameAlias() async throws {
        let host = try await UniversalWatchlistHostDouble()
        let item = promotedSeries

        _ = await host.performUniversalWatchlist(adding: true, item: item)

        let read = host.universalWatchlistAliasID(for: item)
        let write = host.universalWatchlistPreferredAliasID(for: item)
        XCTAssertNotNil(read)
        XCTAssertEqual(read, write)
        XCTAssertTrue(
            host.universalWatchlist.activeSnapshot.activeAliasIDs.contains(
                try XCTUnwrap(read)
            )
        )
    }

    func testPromotedSeriesRemovesAfterBeingAdded() async throws {
        let host = try await UniversalWatchlistHostDouble()
        let item = promotedSeries

        _ = await host.performUniversalWatchlist(adding: true, item: item)
        XCTAssertTrue(host.universalWatchlistMembership(item))

        let removed = await host.performUniversalWatchlist(adding: false, item: item)

        XCTAssertTrue(removed)
        XCTAssertFalse(host.universalWatchlistMembership(item))
    }

    func testConfirmedExternalRemovalBecomesGlobalRemoval() async throws {
        try await checkExternalRemoval(preserveInitialAdd: false)
    }

    func testProtectedAddAndEmptyRefreshRetainLocalAndPeerMembership() async throws {
        try await checkExternalRemoval(preserveInitialAdd: true)
    }

    private func checkExternalRemoval(preserveInitialAdd: Bool) async throws {
        let host = try await UniversalWatchlistHostDouble()
        let profileID = host.profiles.activeProfileID
        let imdb = WatchlistExternalID(namespace: .imdb, value: "tt32")!
        let evidence = MediaAliasEvidence(
            kind: .movie,
            strong: [
                MediaAliasStrongEvidence(
                    kind: .movie,
                    namespace: .imdb,
                    value: imdb.value
                )!
            ],
            presentation: MediaAliasPresentation(title: "Issue 32")
        )!
        let aliasID = try await host.mediaAliasLedger.resolveOrCreate(
            profileID: profileID,
            evidence: evidence
        )
        try host.universalWatchlist.add(
            profileID: profileID,
            aliasID: aliasID,
            kind: .movie,
            presentation: evidence.presentation
        )
        let target = WatchlistMutationTarget(
            aliasID: aliasID,
            kind: .movie,
            externalIDs: [imdb]
        )!
        let source = RuntimeWatchlistDestination(
            rawID: "source",
            preserveAdd: preserveInitialAdd,
            entries: []
        )
        let peer = RuntimeWatchlistDestination(
            rawID: "peer",
            entries: [
                WatchlistDestinationEntry(
                    kind: .movie,
                    externalIDs: [imdb],
                    binding: WatchlistDestinationBinding(
                        destinationID: WatchlistDestinationID(rawValue: "peer")!,
                        opaqueValue: imdb.value
                    )!,
                    presentation: evidence.presentation
                )!
            ]
        )
        let mutationStore = try DurableWatchlistMutationStore(
            store: InMemoryWatchlistMutationStateStore()
        )
        let destinations: [any WatchlistDestination] = [source, peer]
        let reconciler = WatchlistReconciler(
            registry: WatchlistDestinationRegistry(destinations),
            mutationStore: mutationStore,
            onWriteSucceeded: { _, id in
                if preserveInitialAdd, id == source.id {
                    XCTFail("Preserving an entry must not publish a planning write")
                }
            }
        )
        for destination in destinations {
            let key = WatchlistMutationKey(
                profileID: profileID,
                aliasID: aliasID,
                destinationID: destination.id
            )
            try await reconciler.enqueue(
                profileID: profileID,
                desiredState: .present,
                target: target,
                destinationID: destination.id
            )
            if !preserveInitialAdd || destination.id != source.id {
                try await mutationStore.markSucceeded(key, now: Date().addingTimeInterval(-60))
            }
        }
        host.universalWatchlistMutationStore = mutationStore
        host.universalWatchlistReconciler = reconciler
        host.universalWatchlistDestinationIDs = Set(destinations.map(\.id))
        host.universalWatchlistProfileID = "\(profileID)#test"

        if preserveInitialAdd {
            let drained = await reconciler.drain(profileID: profileID)
            XCTAssertEqual(drained, 1)
            await host.refreshNativeWatchlistView()
            XCTAssertEqual(host.universalWatchlist.activeSnapshot.intentsByAliasID[aliasID]?.desiredState, .present)
            XCTAssertTrue(host.universalWatchlistUnion.activeAliasIDs.contains(aliasID))
            let peerWrites = await peer.appliedStates()
            XCTAssertTrue(peerWrites.isEmpty)
            try await reconciler.identityEvidenceChanged(profileID: profileID, desiredState: .present, target: target)
            let replayed = await reconciler.drain(profileID: profileID)
            XCTAssertEqual(replayed, 0)

            await source.setEntries([WatchlistDestinationEntry(
                kind: .movie, externalIDs: [imdb],
                binding: WatchlistDestinationBinding(destinationID: source.id, opaqueValue: imdb.value)!,
                presentation: evidence.presentation
            )!])
            await host.refreshNativeWatchlistView()
            await source.setEntries([])
        }

        await host.refreshNativeWatchlistView()

        XCTAssertEqual(
            host.universalWatchlist.activeSnapshot.intentsByAliasID[aliasID]?
                .desiredState,
            .absent
        )
        let sourceWrites = await source.appliedStates()
        let peerWrites = await peer.appliedStates()
        XCTAssertEqual(sourceWrites, [])
        XCTAssertEqual(peerWrites, [.absent])
        XCTAssertEqual(host.cloudPublishCount, 1)
        XCTAssertFalse(
            host.universalWatchlistUnion.activeAliasIDs.contains(aliasID)
        )

        await source.setEntries([
            WatchlistDestinationEntry(
                kind: .movie,
                externalIDs: [imdb],
                binding: WatchlistDestinationBinding(
                    destinationID: source.id,
                    opaqueValue: imdb.value
                )!,
                presentation: evidence.presentation
            )!
        ])
        await host.refreshNativeWatchlistView()

        let reAddedIntent = host.universalWatchlist.activeSnapshot
            .intentsByAliasID[aliasID]
        XCTAssertEqual(reAddedIntent?.desiredState, .absent)
        XCTAssertFalse(reAddedIntent?.metadata.suppressesNativePresence ?? true)
        XCTAssertTrue(host.universalWatchlistUnion.activeAliasIDs.contains(aliasID))
        let sourceWritesAfterReAdd = await source.appliedStates()
        let peerWritesAfterReAdd = await peer.appliedStates()
        XCTAssertEqual(sourceWritesAfterReAdd, [])
        XCTAssertEqual(peerWritesAfterReAdd, [.absent, .present])
        XCTAssertEqual(host.cloudPublishCount, 2)

        await source.setEntries([])
        await host.refreshNativeWatchlistView()

        let removedAgainIntent = host.universalWatchlist.activeSnapshot
            .intentsByAliasID[aliasID]
        XCTAssertTrue(
            removedAgainIntent?.metadata.suppressesNativePresence ?? false
        )
        let peerWritesAfterSecondRemoval = await peer.appliedStates()
        XCTAssertEqual(
            peerWritesAfterSecondRemoval,
            [.absent, .present, .absent]
        )
        XCTAssertEqual(host.cloudPublishCount, 3)
    }

    func testConfirmationFromAnotherDestinationIdentityCannotRemove() async throws {
        let target = WatchlistMutationTarget(
            aliasID: MediaAliasID(),
            kind: .movie,
            externalIDs: [
                WatchlistExternalID(namespace: .imdb, value: "tt-scope")!
            ]
        )!
        let store = try DurableWatchlistMutationStore(
            store: InMemoryWatchlistMutationStateStore()
        )
        let priorDestination = RuntimeWatchlistDestination(
            rawID: "shared",
            reconciliationScope: "user-a",
            entries: []
        )
        let priorReconciler = WatchlistReconciler(
            registry: WatchlistDestinationRegistry([priorDestination]),
            mutationStore: store
        )
        try await priorReconciler.enqueue(
            profileID: "p",
            desiredState: .present,
            target: target,
            destinationID: priorDestination.id
        )
        try await store.markSucceeded(
            WatchlistMutationKey(
                profileID: "p",
                aliasID: target.aliasID,
                destinationID: priorDestination.id
            )
        )
        let currentDestination = RuntimeWatchlistDestination(
            rawID: "shared",
            reconciliationScope: "user-b",
            entries: []
        )
        let currentReconciler = WatchlistReconciler(
            registry: WatchlistDestinationRegistry([currentDestination]),
            mutationStore: store
        )

        let observations = try await currentReconciler.observeNativeBatch(
            profileID: "p",
            destinationID: currentDestination.id,
            candidates: [
                WatchlistNativeReconciliationCandidate(
                    aliasID: target.aliasID,
                    isPresent: false,
                    localDesiredState: .present,
                    target: target
                )
            ]
        )

        XCTAssertEqual(observations[target.aliasID], .reassertPresent)
    }

    func testRehydratesEveryPersistedOwnedArtworkField() async throws {
        let host = try await UniversalWatchlistHostDouble()
        let oldClient = PlexClient(
            baseURL: UniversalWatchlistHostDouble.baseURL,
            deviceProfile: PlexDeviceProfile(clientIdentifier: "old"),
            token: "OLD-TOKEN"
        )
        func saved(_ path: String, width: Int?) throws -> URL {
            SyncURLSanitizer.sanitize(
                try XCTUnwrap(
                    oldClient.imageURL(path: path, maxWidth: width)
                )
            )
        }
        let network = try NetworkArtworkReference(
            accountID: "share",
            credentialRevision: CredentialRevision(),
            catalogArtworkID: "network-art",
            representation: RemoteFileRepresentation(
                size: 100,
                identity: RemoteFileIdentity(
                    kind: .modificationTime,
                    modifiedAt: Date(timeIntervalSince1970: 10)
                ),
                consistency: .changeDetecting
            ),
            sourceRevision: "network-revision"
        )
        let remoteSelection = try saved(
            "/library/metadata/4407/art/selection",
            width: 3840
        )
        let item = MediaItem(
            id: "4407",
            title: "Arcane",
            kind: .episode,
            posterURL: try saved(
                "/library/metadata/4407/thumb/poster",
                width: 500
            ),
            seriesPosterURL: try saved(
                "/library/metadata/series/thumb/series",
                width: 500
            ),
            backdropURL: try saved(
                "/library/metadata/4407/art/backdrop",
                width: 1280
            ),
            heroBackdropURL: try saved(
                "/library/metadata/4407/art/hero",
                width: 3840
            ),
            fallbackArtworkURL: try saved(
                "/library/metadata/series/art/fallback",
                width: 1280
            ),
            logoURL: try saved(
                "/library/metadata/series/clearLogo/logo",
                width: nil
            ),
            artworkSelections: [
                ArtworkSelection(
                    placement: .homeHero,
                    references: [
                        .remote(remoteSelection),
                        .networkFile(network)
                    ]
                )
            ],
            locallyValidatedPlayableSource: true,
            sourceAccountID: UniversalWatchlistHostDouble.accountID
        )

        let provider = try XCTUnwrap(
            host.accountsProviders.provider(
                forAccountID: UniversalWatchlistHostDouble.accountID
            )
        )
        XCTAssertEqual(provider.session.accessToken, "CURRENT-TOKEN")
        XCTAssertNotNil(
            MediaProviderURLIdentity.relativeResourcePath(
                of: try XCTUnwrap(item.posterURL),
                under: UniversalWatchlistHostDouble.baseURL
            )
        )
        XCTAssertNotNil(
            provider.reauthenticatedImageURL(
                try XCTUnwrap(item.posterURL),
                maxWidth: 500
            )
        )

        let result = try XCTUnwrap(
            host.rehydratedPersistedArtwork([item]).first
        )
        let urls = [
            result.posterURL,
            result.seriesPosterURL,
            result.backdropURL,
            result.heroBackdropURL,
            result.fallbackArtworkURL,
            result.logoURL
        ]
        for url in urls {
            let url = try XCTUnwrap(url)
            XCTAssertTrue(url.absoluteString.contains("CURRENT-TOKEN"))
            XCTAssertEqual(
                result.artworkSourceAccountID(for: url),
                UniversalWatchlistHostDouble.accountID
            )
        }
        guard case .remote(let signedSelection) =
                result.artworkSelections[0].references[0] else {
            return XCTFail("Expected remote artwork selection")
        }
        XCTAssertTrue(
            signedSelection.absoluteString.contains("CURRENT-TOKEN")
        )
        XCTAssertEqual(
            result.artworkSourceAccountID(for: signedSelection),
            UniversalWatchlistHostDouble.accountID
        )
        XCTAssertEqual(
            result.artworkSelections[0].references[1],
            .networkFile(network)
        )
    }

    func testOwnedDiscoverArtworkIsSignedWithoutBecomingLocal() async throws {
        let host = try await UniversalWatchlistHostDouble()
        host.plexDiscoverTokens.setToken(
            "DISCOVER-TOKEN",
            for: UniversalWatchlistHostDouble.accountID
        )
        let discover = URL(
            string:
                "https://discover.provider.plex.tv"
                + "/library/metadata/arcane/thumb/1"
        )!
        let item = MediaItem(
            id: "4407",
            title: "Arcane",
            kind: .series,
            posterURL: discover,
            locallyValidatedPlayableSource: true,
            sourceAccountID: UniversalWatchlistHostDouble.accountID
        )

        let result = try XCTUnwrap(
            host.rehydratedPersistedArtwork([item]).first
        )
        let poster = try XCTUnwrap(result.posterURL)
        XCTAssertEqual(poster.host, discover.host)
        XCTAssertEqual(poster.path, discover.path)
        XCTAssertFalse(poster.path.contains("/photo/:/transcode"))
        XCTAssertTrue(poster.absoluteString.contains("DISCOVER-TOKEN"))
    }

    func testUnownedDiscoverArtworkIsReauthenticated() async throws {
        let host = try await UniversalWatchlistHostDouble()
        host.plexDiscoverTokens.setToken(
            "DISCOVER-TOKEN",
            for: UniversalWatchlistHostDouble.accountID
        )
        let item = MediaItem(
            id: "discover-id",
            title: "Discover title",
            kind: .series,
            posterURL: URL(
                string:
                    "https://discover.provider.plex.tv"
                    + "/library/metadata/discover-id/thumb/1"
            ),
            locallyValidatedPlayableSource: false,
            sourceAccountID: UniversalWatchlistHostDouble.accountID
        )

        let result = try XCTUnwrap(
            host.rehydratedPersistedArtwork([item]).first
        )
        XCTAssertTrue(
            try XCTUnwrap(result.posterURL)
                .absoluteString.contains("DISCOVER-TOKEN")
        )
    }

    func testDiscoverSignerSurvivesPlaybackRetargetToAnotherProvider() async throws {
        let host = try await UniversalWatchlistHostDouble()
        host.plexDiscoverTokens.setToken(
            "DISCOVER-TOKEN",
            for: UniversalWatchlistHostDouble.accountID
        )
        let discoverItem = MediaItem(
            id: "discover-id",
            title: "Discover title",
            kind: .movie,
            posterURL: URL(
                string:
                    "https://discover.provider.plex.tv"
                    + "/library/metadata/discover-id/thumb/1"
            ),
            locallyValidatedPlayableSource: false
        ).taggingSource(UniversalWatchlistHostDouble.accountID)
        let retargeted = discoverItem.selectingSource(
            MediaSourceRef(
                accountID: "jellyfin-account",
                itemID: "local-id",
                kind: .movie,
                providerKind: .jellyfin
            )
        )

        XCTAssertEqual(retargeted.sourceAccountID, "jellyfin-account")
        XCTAssertEqual(
            retargeted.artworkSourceAccountID,
            UniversalWatchlistHostDouble.accountID
        )
        let result = try XCTUnwrap(
            host.rehydratedPersistedArtwork([retargeted]).first
        )
        XCTAssertTrue(
            try XCTUnwrap(result.posterURL)
                .absoluteString.contains("DISCOVER-TOKEN")
        )
    }

    func testLocalArtworkSignerSurvivesPlaybackRetarget() async throws {
        let host = try await UniversalWatchlistHostDouble()
        let oldClient = PlexClient(
            baseURL: UniversalWatchlistHostDouble.baseURL,
            deviceProfile: PlexDeviceProfile(clientIdentifier: "old"),
            token: "OLD-TOKEN"
        )
        let persisted = SyncURLSanitizer.sanitize(
            try XCTUnwrap(
                oldClient.imageURL(
                    path: "/library/metadata/4407/thumb/1",
                    maxWidth: 500
                )
            )
        )
        let plexItem = MediaItem(
            id: "4407",
            title: "Arcane",
            kind: .series,
            posterURL: persisted
        ).taggingSource(UniversalWatchlistHostDouble.accountID)
        let retargeted = plexItem.selectingSource(
            MediaSourceRef(
                accountID: "jellyfin-account",
                itemID: "local-id",
                kind: .series,
                providerKind: .jellyfin
            )
        )

        let result = try XCTUnwrap(
            host.rehydratedPersistedArtwork([retargeted]).first
        )
        XCTAssertTrue(
            try XCTUnwrap(result.posterURL)
                .absoluteString.contains("CURRENT-TOKEN")
        )
    }

    func testMissingOwnedArtworkIsRebuiltBeforeFirstPaint() async throws {
        let host = try await UniversalWatchlistHostDouble()
        let item = MediaItem(
            id: "4407",
            title: "Arcane",
            kind: .series,
            locallyValidatedPlayableSource: true,
            sourceAccountID: UniversalWatchlistHostDouble.accountID
        )

        let result = try XCTUnwrap(
            host.rehydratedPersistedArtwork([item]).first
        )
        let poster = try XCTUnwrap(result.posterURL)
        let backdrop = try XCTUnwrap(result.backdropURL)

        XCTAssertTrue(poster.absoluteString.contains("CURRENT-TOKEN"))
        XCTAssertTrue(backdrop.absoluteString.contains("CURRENT-TOKEN"))
        XCTAssertEqual(
            result.artworkSourceAccountID(for: poster),
            UniversalWatchlistHostDouble.accountID
        )
        XCTAssertEqual(
            result.artworkSourceAccountID(for: backdrop),
            UniversalWatchlistHostDouble.accountID
        )
    }

    func testMissingEpisodeArtworkIsNotInvented() async throws {
        let host = try await UniversalWatchlistHostDouble()
        let item = MediaItem(
            id: "episode-id",
            title: "Episode",
            kind: .episode,
            locallyValidatedPlayableSource: true,
            sourceAccountID: UniversalWatchlistHostDouble.accountID
        )

        let result = try XCTUnwrap(
            host.rehydratedPersistedArtwork([item]).first
        )

        XCTAssertNil(result.posterURL)
        XCTAssertNil(result.seriesPosterURL)
        XCTAssertNil(result.backdropURL)
        XCTAssertNil(result.heroBackdropURL)
    }
}

@MainActor
final class UniversalWatchlistConnectionTests: XCTestCase {
    func testConnectionChangeDefersReadsAndMutationsAcrossScopeAndAdmissionGates() async throws {
        for condition in [
            "hydrating", "scoping", "profile", "identity", "accounts",
            "locked", "setup", "identity-choice"
        ] {
            let (host, destination, store) = try await makeReadyHost()
            let originalProfile = host.profiles.activeProfile
            defer { host.profiles.update(originalProfile) }
            let cached = host.universalWatchlistNativeView
            let ledger = host.mediaAliasLedger.activeSnapshot
            switch condition {
            case "hydrating":
                host.universalWatchlistNativeViewLoaded = false
            case "scoping":
                host.trackersAreScopedToActiveProfile = false
            case "profile":
                host.universalWatchlistProfileID = UniversalWatchlistScope.live(
                    profileID: "previous-profile", identityGeneration: 0, accountsKey: "acct"
                )
            case "identity":
                host.plexWatchlistIdentityGeneration += 1
            case "accounts":
                host.universalWatchlistProfileID = UniversalWatchlistScope.live(
                    profileID: host.profiles.activeProfileID,
                    identityGeneration: 0, accountsKey: "acct,removed-account"
                )
            case "locked":
                host.activeProfileAwaitsUnlock = true
            case "setup":
                var profile = originalProfile
                profile.needsSetup = true
                host.profiles.update(profile)
            case "identity-choice":
                var profile = originalProfile
                profile.accountsAwaitingIdentity = [UniversalWatchlistHostDouble.accountID]
                host.profiles.update(profile)
            default:
                XCTFail("Unknown condition")
            }

            await host.trackerWatchlistConnectionChanged(destination: destination)

            let reads = await destination.fetchCount()
            let writes = await destination.appliedStates()
            let mutations = await store.allMutations()
            XCTAssertEqual(reads, 0, condition)
            XCTAssertTrue(writes.isEmpty, condition)
            XCTAssertEqual(mutations.first?.phase, .waitingForAuthentication, condition)
            XCTAssertEqual(host.universalWatchlistNativeView, cached, condition)
            XCTAssertEqual(host.mediaAliasLedger.activeSnapshot, ledger, condition)
            XCTAssertTrue(host.universalWatchlistShouldResumeAuthentication, condition)
        }
    }

    func testRevisitPicksUpAnExternallyAddedMovieWithoutLocalIntent() async throws {
        let (host, destination, _) = try await makeReadyHost()
        await host.refreshWatchlistOnRevisit()
        let title = "Added outside Plozz"
        let imdb = WatchlistExternalID(namespace: .imdb, value: "tt1234567")!
        await destination.setEntries([WatchlistDestinationEntry(
            kind: .movie, externalIDs: [imdb],
            binding: WatchlistDestinationBinding(destinationID: destination.id, opaqueValue: imdb.value)!,
            presentation: MediaAliasPresentation(title: title)
        )!])
        host.activeProfileAwaitsUnlock = true
        await host.refreshWatchlistOnRevisit()
        let readsWhileLocked = await destination.fetchCount()
        XCTAssertEqual(readsWhileLocked, 1)
        XCTAssertTrue(host.resolvedUniversalWatchlistItems(candidates: []).isEmpty)

        host.activeProfileAwaitsUnlock = false
        await host.refreshWatchlistOnRevisit()
        XCTAssertEqual(host.resolvedUniversalWatchlistItems(candidates: []).map(\.title), [title])
        XCTAssertTrue(host.universalWatchlist.activeSnapshot.intentsByAliasID.isEmpty)
    }

    func testReadyConnectionChangeResumesMutationsAndRefreshesNativeCache() async throws {
        let (host, destination, store) = try await makeReadyHost()

        await host.trackerWatchlistConnectionChanged(destination: destination)

        let reads = await destination.fetchCount()
        let writes = await destination.appliedStates()
        let mutations = await store.allMutations()
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(writes, [.absent])
        XCTAssertTrue(mutations.isEmpty)
        XCTAssertEqual(host.universalWatchlistNativeView.bucket(for: destination.id)?.entries, [])
        XCTAssertFalse(host.universalWatchlistShouldResumeAuthentication)
    }

    func testListThatAlwaysRejectedSignInMergesOnceItWorks() async throws {
        let host = try await UniversalWatchlistHostDouble()
        let profileID = host.profiles.activeProfileID
        @Sendable func entry(_ imdb: String, on id: WatchlistDestinationID) -> WatchlistDestinationEntry {
            WatchlistDestinationEntry(
                kind: .movie, externalIDs: [WatchlistExternalID(namespace: .imdb, value: imdb)!],
                binding: WatchlistDestinationBinding(destinationID: id, opaqueValue: imdb)!,
                presentation: MediaAliasPresentation(title: imdb)
            )!
        }
        let plex = RuntimeWatchlistDestination(rawID: "plex.shared", entries: [])
        let tracker = RuntimeWatchlistDestination(rawID: "tracker", entries: [])
        await plex.setEntries([entry("tt0000001", on: plex.id), entry("tt0000002", on: plex.id)])
        await tracker.setEntries([entry("tt0000003", on: tracker.id)])
        for list in [plex, tracker] {
            await list.storeWrites { [id = list.id] in entry($0, on: id) }
        }
        await plex.setRejectsSignIn(true)
        let store = try DurableWatchlistMutationStore(store: InMemoryWatchlistMutationStateStore())
        let reconciler = WatchlistReconciler(
            registry: WatchlistDestinationRegistry([plex, tracker]), mutationStore: store
        )
        host.universalWatchlistReconciler = reconciler
        host.universalWatchlistMutationStore = store
        host.universalWatchlistDestinationIDs = [plex.id, tracker.id]
        host.universalWatchlistNativeViewLoaded = true
        host.universalWatchlistProfileID = UniversalWatchlistScope.live(
            profileID: profileID,
            identityGeneration: host.plexWatchlistIdentityGeneration,
            accountsKey: host.nativeWatchlistAccounts.map(\.account.id).sorted().joined(separator: ",")
        )
        func alias(_ imdb: String) async throws -> MediaAliasID {
            try await host.mediaAliasLedger.resolveOrCreate(
                profileID: profileID, evidence: XCTUnwrap(entry(imdb, on: plex.id).mediaAliasEvidence)
            )
        }
        let removed = try await alias("tt0000002")
        let saved = try await alias("tt0000003")
        let queuedSave = try await alias("tt0000004")
        for id in [saved, queuedSave] {
            try host.universalWatchlist.add(
                profileID: profileID, aliasID: id, kind: .movie,
                presentation: MediaAliasPresentation(title: "Saved")
            )
        }
        try host.universalWatchlist.remove(profileID: profileID, aliasID: removed, kind: .movie)
        for (id, state) in [(removed, WatchlistDesiredState.absent), (queuedSave, .present)] {
            let record = try XCTUnwrap(host.mediaAliasLedger.activeSnapshot.record(for: id))
            try await reconciler.enqueue(
                profileID: profileID, desiredState: state,
                target: XCTUnwrap(WatchlistMutationTarget(aliasID: id, aliasRecord: record)),
                destinationID: plex.id
            )
        }

        await host.refreshNativeWatchlistView()

        let rejectedWrites = await plex.appliedChanges()
        XCTAssertTrue(rejectedWrites.isEmpty)
        XCTAssertEqual(host.universalWatchlistUnion.activeAliasIDs, [saved, queuedSave])

        await plex.setRejectsSignIn(false)
        await host.resumeUniversalWatchlistAuthentication()
        await host.refreshNativeWatchlistView()

        let plexOnly = try await alias("tt0000001")
        XCTAssertEqual(host.universalWatchlistUnion.activeAliasIDs, [plexOnly, saved, queuedSave])
        let plexChanges = await plex.appliedChanges()
        XCTAssertEqual(plexChanges["tt0000002"], .absent)
        XCTAssertEqual(plexChanges["tt0000003"], .present)
        XCTAssertEqual(plexChanges["tt0000004"], .present)
        XCTAssertNil(plexChanges["tt0000001"])
        let trackerChanges = await tracker.appliedChanges()
        XCTAssertNil(trackerChanges["tt0000001"], "a Plex-only title must not be copied to another list")
        XCTAssertFalse(trackerChanges.values.contains(.absent))
    }

    func testLockedDisconnectRetractsOldIdentityWithoutReadingDestinations() async throws {
        let (host, destination, store) = try await makeReadyHost()
        host.activeProfileAwaitsUnlock = true
        host.universalWatchlistNativeView.applySuccess(
            destinationID: destination.id,
            entries: [NativeWatchlistEntry(aliasID: MediaAliasID(), kind: .movie, index: 0)!],
            identityScope: "disconnected-account"
        )

        await host.trackerWatchlistConnectionChanged(destination: destination)

        let reads = await destination.fetchCount()
        let writes = await destination.appliedStates()
        let mutations = await store.allMutations()
        XCTAssertNil(host.universalWatchlistNativeView.bucket(for: destination.id))
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(writes.isEmpty)
        XCTAssertEqual(mutations.first?.phase, .waitingForAuthentication)
    }

    func testAuthenticationResumeWaitsForUnlock() async throws {
        let (host, destination, store) = try await makeReadyHost()
        host.activeProfileAwaitsUnlock = true
        await host.resumeUniversalWatchlistAuthentication()
        let blockedMutations = await store.allMutations()
        XCTAssertEqual(blockedMutations.first?.phase, .waitingForAuthentication)
        XCTAssertTrue(host.universalWatchlistShouldResumeAuthentication)

        host.activeProfileAwaitsUnlock = false
        await host.resumeUniversalWatchlistAuthentication()
        let writes = await destination.appliedStates()
        let mutations = await store.allMutations()
        XCTAssertEqual(writes, [.absent])
        XCTAssertTrue(mutations.isEmpty)
        XCTAssertFalse(host.universalWatchlistShouldResumeAuthentication)
    }

    private func makeReadyHost() async throws -> (
        UniversalWatchlistHostDouble, RuntimeWatchlistDestination, DurableWatchlistMutationStore
    ) {
        let host = try await UniversalWatchlistHostDouble()
        let destination = RuntimeWatchlistDestination(rawID: "connection", entries: [])
        let store = try DurableWatchlistMutationStore(store: InMemoryWatchlistMutationStateStore())
        let reconciler = WatchlistReconciler(
            registry: WatchlistDestinationRegistry([destination]), mutationStore: store
        )
        let target = WatchlistMutationTarget(
            aliasID: MediaAliasID(), kind: .movie,
            externalIDs: [WatchlistExternalID(namespace: .imdb, value: "tt-connection")!]
        )!
        try await reconciler.enqueue(
            profileID: host.profiles.activeProfileID, desiredState: .absent,
            target: target, destinationID: destination.id
        )
        try await store.markFailed(
            WatchlistMutationKey(
                profileID: host.profiles.activeProfileID,
                aliasID: target.aliasID, destinationID: destination.id
            ),
            classification: .authentication, retryAt: nil
        )
        host.universalWatchlistReconciler = reconciler
        host.universalWatchlistMutationStore = store
        host.universalWatchlistDestinationIDs = [destination.id]
        host.universalWatchlistNativeViewLoaded = true
        host.universalWatchlistProfileID = UniversalWatchlistScope.live(
            profileID: host.profiles.activeProfileID,
            identityGeneration: host.plexWatchlistIdentityGeneration,
            accountsKey: host.nativeWatchlistAccounts.map(\.account.id).sorted().joined(separator: ",")
        )
        host.universalWatchlistNativeView.applySuccess(
            destinationID: destination.id,
            entries: [NativeWatchlistEntry(aliasID: MediaAliasID(), kind: .movie, index: 0)!],
            identityScope: destination.cacheIdentityScope
        )
        return (host, destination, store)
    }
}

@MainActor
final class UniversalWatchlistHostDouble: UniversalWatchlistHost {
    let runtimeFeatureFlags = RuntimeFeatureFlags(enabled: [.universalWatchlist])
    private let profileSuite = "UniversalWatchlistHostDouble.\(UUID().uuidString)"
    let profiles: ProfilesModel
    let universalWatchlist = WatchlistModel()
    let mediaAliasLedger: MediaAliasLedgerModel
    let identityIndex = IdentityIndexModel(
        activeAccounts: { [] },
        namespace: { nil },
        onPublish: {}
    )
    let accountsProviders: AccountsProvidersModel

    let trackerWatchlistDestinations: [any WatchlistDestination] = []
    let universalWatchlistStorageDirectory: URL? = nil
    var universalWatchlistReconciler: WatchlistReconciler?
    var universalWatchlistMutationStore: DurableWatchlistMutationStore?
    var universalWatchlistNativeView = NativeWatchlistView()
    let universalWatchlistAnimeBridge = AnimeIDBridgeStore(directoryURL: nil)
    var universalWatchlistNativeViewStore: (any NativeWatchlistViewStoring)?
    var universalWatchlistNativeViewLoaded = false
    var universalWatchlistDestinationIDs: Set<WatchlistDestinationID> = []
    var universalWatchlistRefreshGeneration: UInt64 = 0
    var nativeWatchlistRefreshInFlight: WatchlistReconciler?
    var universalWatchlistProfileID: String?
    var plexWatchlistIdentityGeneration = 0
    var universalWatchlistRetryScheduler: WatchlistRetryScheduler?
    var universalWatchlistShouldResumeAuthentication = false
    var universalWatchlistIdentityUpdateTask: Task<Void, Never>?
    let plexDiscoverTokens = PlexDiscoverTokenBox()
    var activeProfileAwaitsUnlock = false
    var trackersAreScopedToActiveProfile = true

    private(set) var cloudPublishCount = 0

    static let accountID = "acct"
    static let baseURL = URL(string: "http://plex.local:32400")!

    init(providerKind: ProviderKind = .plex, plexAccountToken: String? = nil) async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: profileSuite))
        profiles = ProfilesModel(store: ProfileStore(defaults: defaults), defaultActiveAccountIDs: [Self.accountID])
        mediaAliasLedger = await MediaAliasLedgerModel()
        let store = AccountStore(secureStore: InMemorySecureStore())
        try store.add(
            Account(
                id: Self.accountID,
                server: MediaServer(
                    id: "universal-watchlist-\(UUID().uuidString)",
                    name: providerKind.rawValue,
                    baseURL: Self.baseURL,
                    provider: providerKind
                ),
                userID: "u",
                userName: "Viewer",
                deviceID: store.deviceID()
            ),
            token: "CURRENT-TOKEN"
        )
        if let plexAccountToken, let account = store.loadAccounts().first {
            var login = account.session(token: "CURRENT-TOKEN")
            login.plexAccountToken = plexAccountToken
            try store.replaceAuthenticatedSession(login, expected: account)
        }
        store.setActiveAccountIDs([Self.accountID])
        let registry = ProviderRegistry()
        registry.register(.plex) { context in
            PlexProvider(
                session: context.session,
                accountID: context.accountID,
                credentialRevision: context.credentialRevision
            )
        }
        for kind in [ProviderKind.jellyfin, .emby] {
            registry.register(kind) { context in
                JellyfinProvider(
                    session: context.session,
                    accountID: context.accountID,
                    credentialRevision: context.credentialRevision
                )
            }
        }
        accountsProviders = AccountsProvidersModel(
            accountStore: store,
            registry: registry,
            profilesModel: profiles
        )
        accountsProviders.tokenResolver = { store.token(for: $0) }
        accountsProviders.reloadAccounts()
        try universalWatchlist.activate(profileID: profiles.activeProfileID)
        try await mediaAliasLedger.activate(profileID: profiles.activeProfileID)
    }

    func scheduleCloudPublish() { cloudPublishCount += 1 }
    func ensureTrackersScopedToActiveProfile() async {}

    deinit {
        UserDefaults(suiteName: profileSuite)?.removePersistentDomain(forName: profileSuite)
    }
}

private actor RuntimeWatchlistDestination: WatchlistReconciliationScopedApplying {
    nonisolated let id: WatchlistDestinationID
    nonisolated let reconciliationScope: String
    nonisolated let capabilities = WatchlistDestinationCapabilities(
        readable: true,
        writable: true,
        removable: true,
        bindingRequirement: .globalExternalIdentity,
        globalIdentityNamespaces: [.imdb]
    )
    private var entries: [WatchlistDestinationEntry]
    private var applied: [WatchlistDesiredState] = []
    private var changes: [String: WatchlistDesiredState] = [:]
    private var rejectsSignIn = false
    private var storedEntry: (@Sendable (String) -> WatchlistDestinationEntry)?
    private var reads = 0
    private let preserveAdd: Bool

    init(
        rawID: String,
        reconciliationScope: String? = nil,
        preserveAdd: Bool = false,
        entries: [WatchlistDestinationEntry]
    ) {
        id = WatchlistDestinationID(rawValue: rawID)!
        self.reconciliationScope = reconciliationScope ?? rawID
        self.entries = entries
        self.preserveAdd = preserveAdd
    }

    func fetchEntries() async throws -> [WatchlistDestinationEntry] {
        reads += 1
        if rejectsSignIn { throw WatchlistDestinationError.authenticationRequired }
        return entries
    }

    func fetchCount() -> Int { reads }
    func setRejectsSignIn(_ rejects: Bool) { rejectsSignIn = rejects }
    func storeWrites(as entry: @escaping @Sendable (String) -> WatchlistDestinationEntry) { storedEntry = entry }
    func appliedChanges() -> [String: WatchlistDesiredState] { changes }

    func setEntries(_ entries: [WatchlistDestinationEntry]) {
        self.entries = entries
    }

    func resolve(
        _ target: WatchlistMutationTarget
    ) async throws -> WatchlistDestinationBinding? {
        guard let value = target.externalIDs.first?.value else { return nil }
        return WatchlistDestinationBinding(
            destinationID: id,
            opaqueValue: value
        )
    }

    func apply(
        _ desiredState: WatchlistDesiredState,
        to binding: WatchlistDestinationBinding
    ) async throws {
        if rejectsSignIn { throw WatchlistDestinationError.authenticationRequired }
        applied.append(desiredState)
        changes[binding.opaqueValue] = desiredState
        guard let storedEntry else { return }
        entries.removeAll { $0.binding == binding }
        if desiredState == .present { entries.append(storedEntry(binding.opaqueValue)) }
    }

    func appliedStates() -> [WatchlistDesiredState] {
        applied
    }

    func apply(
        _ desiredState: WatchlistDesiredState, to binding: WatchlistDestinationBinding,
        expectedReconciliationScope: String
    ) async throws {
        _ = try await applyReportingMembership(desiredState, to: binding, expectedReconciliationScope: expectedReconciliationScope)
    }

    func applyReportingMembership(
        _ desiredState: WatchlistDesiredState, to binding: WatchlistDestinationBinding,
        expectedReconciliationScope: String
    ) async throws -> WatchlistApplyOutcome {
        guard reconciliationScope == expectedReconciliationScope else { throw WatchlistDestinationError.authenticationRequired }
        if preserveAdd, desiredState == .present { return .preservedNonMember }
        try await apply(desiredState, to: binding)
        return .confirmed
    }
}

private final class ScopeChangingRuntimeWatchlistDestination:
    WatchlistDestination, @unchecked Sendable {
    let id = WatchlistDestinationID(rawValue: "scope-changing")!
    let capabilities = WatchlistDestinationCapabilities(
        readable: true,
        writable: false,
        removable: false,
        bindingRequirement: .globalExternalIdentity,
        globalIdentityNamespaces: [.imdb]
    )
    private let lock = NSLock()
    private var scope = "account-a"

    var reconciliationScope: String {
        lock.lock()
        defer { lock.unlock() }
        return scope
    }

    func fetchEntries() async throws -> [WatchlistDestinationEntry] {
        lock.lock()
        scope = "account-b"
        lock.unlock()
        return []
    }

    func resolve(
        _ target: WatchlistMutationTarget
    ) async throws -> WatchlistDestinationBinding? {
        nil
    }

    func apply(
        _ desiredState: WatchlistDesiredState,
        to binding: WatchlistDestinationBinding
    ) async throws {}
}
