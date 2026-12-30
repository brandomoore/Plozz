import CoreModels
import XCTest
@testable import FeatureWatchlistCore

@MainActor
final class WatchlistUnionTests: XCTestCase {
    private let plex = WatchlistDestinationID(rawValue: "plex")!
    private let jellyfin = WatchlistDestinationID(rawValue: "jellyfin")!

    func testIndexValidatedDiscoverCardAdoptsOwnedArtworkWithoutChangingUnifiedRouting() throws {
        let alias = MediaAliasID()
        let owned = MediaSourceRef(accountID: "library", itemID: "42", kind: .movie, providerKind: .plex)
        let other = MediaSourceRef(accountID: "second", itemID: "42", kind: .movie, providerKind: .jellyfin)
        let poster = try XCTUnwrap(URL(string: "https://library.example/poster"))
        let backdrop = try XCTUnwrap(URL(string: "https://library.example/backdrop"))
        let external = try XCTUnwrap(URL(string: "https://discover.provider.plex.tv/library/metadata/global/thumb"))
        let discovery = MediaItem(
            id: "global", title: "Film", kind: .movie, posterURL: external, backdropURL: external,
            heroBackdropURL: external, providerIDs: ["PlexGuid": "plex://movie/global"],
            artworkSelections: [.init(placement: .homeHero, references: [.remote(external)])],
            locallyValidatedPlayableSource: false
        ).taggingSource("library")
        let merged = try XCTUnwrap(MediaItemMerger.merge([discovery], identitySources: { _ in [owned, other] }).first)
        XCTAssertTrue(merged.locallyValidatedPlayableSource)
        XCTAssertEqual(merged.id, discovery.id)
        var native = NativeWatchlistView()
        native.applySuccess(destinationID: plex, entries: [try XCTUnwrap(NativeWatchlistEntry(
            aliasID: alias, kind: .movie, presentation: .init(title: "Film", artworkURL: external.absoluteString),
            index: 0, ownedSource: owned,
            ownedPresentation: .init(title: "Film", artworkURL: poster.absoluteString, backdropURL: backdrop.absoluteString)
        ))])
        let union = WatchlistUnion(snapshot: .empty, nativeView: native, aliasSnapshot: .empty, enabledDestinationIDs: [plex])
        let settings = ArtworkSettings(preference: .online, overrides: [.home: .library, .watchlist: .library, .homeRows: .library])
        var cached = merged.selectingSource(owned)
        cached.watchlistAliasID = alias
        cached.metadataProvenance[.title] = .init(source: .server)
        for candidate in [merged, try JSONDecoder().decode(MediaItem.self, from: JSONEncoder().encode(cached))] {
            let result = try XCTUnwrap(WatchlistPresentationResolver.resolve(
                union: union, aliasSnapshot: .empty, currentItemsByAliasID: [alias: candidate]
            ).first?.item)
            XCTAssertEqual(result.id, candidate.id)
            XCTAssertEqual(result.sources, candidate.sources)
            XCTAssertEqual(result.selectedSourceAccountID, candidate.selectedSourceAccountID)
            XCTAssertEqual(result.watchlistAliasID, alias)
            for area in [ArtworkArea.watchlist, .homeRows] {
                XCTAssertEqual(settings.artworkReferences(for: result, placement: .poster, in: area).first, .remote(poster))
            }
            XCTAssertEqual(settings.artworkReferences(for: result, placement: .homeHero, in: .home).first, .remote(backdrop))
            XCTAssertEqual(result.artworkSourceAccountID(for: poster), owned.accountID)
        }
        let second = cached.selectingSource(other, explicit: true)
        let retained = try XCTUnwrap(WatchlistPresentationResolver.resolve(
            union: union, aliasSnapshot: .empty, currentItemsByAliasID: [alias: second]
        ).first?.item)
        XCTAssertEqual(retained.posterURL, second.posterURL)

        let curated = try XCTUnwrap(URL(string: "https://library.example/newer-poster"))
        let live = MediaItem(id: owned.itemID, title: "Film", kind: .movie, posterURL: curated,
                             providerIDs: discovery.providerIDs, sourceAccountID: owned.accountID)
        let record = try XCTUnwrap(MediaAliasRecord(
            id: alias, kind: .movie,
            strongEvidence: [try XCTUnwrap(.init(kind: .movie, namespace: .plexGuid, value: "plex://movie/global"))]
        ))
        let aliases = MediaAliasSnapshot(records: [record])
        for items in [[merged, live], [live, merged]] {
            let indexed = WatchlistPresentationResolver.indexCurrentItems(items, in: aliases)
            let first = try XCTUnwrap(WatchlistPresentationResolver.resolve(
                union: union, aliasSnapshot: aliases, currentItemsByAliasID: indexed
            ).first?.item)
            XCTAssertEqual(first.id, items.last?.id)
            XCTAssertEqual(first.sources, items.last?.sources)
            XCTAssertEqual(first.posterURL, curated)
            let warm = try JSONDecoder().decode(MediaItem.self, from: JSONEncoder().encode(first))
            let repeated = try XCTUnwrap(WatchlistPresentationResolver.resolve(
                union: union, aliasSnapshot: aliases, currentItemsByAliasID: [alias: warm]
            ).first?.item)
            XCTAssertEqual(repeated.posterURL, curated)
        }
    }

    func testRefreshedNativeFavoriteReplacesPreviouslyPublishedLibraryArtwork() throws {
        let alias = MediaAliasID()
        let source = MediaSourceRef(accountID: "local", itemID: "42", kind: .movie, providerKind: .jellyfin)
        func publish(tag: String, candidates: [MediaAliasID: MediaItem]) throws -> MediaItem {
            var native = NativeWatchlistView()
            native.applySuccess(destinationID: jellyfin, entries: [try XCTUnwrap(NativeWatchlistEntry(
                aliasID: alias, kind: .movie, index: 0, ownedSource: source,
                ownedPresentation: .init(title: "Movie", artworkURL: "https://server.example/poster?tag=\(tag)",
                                         backdropURL: "https://server.example/wide?tag=\(tag)")
            ))])
            let union = WatchlistUnion(snapshot: .empty, nativeView: native, aliasSnapshot: .empty,
                                       enabledDestinationIDs: [jellyfin])
            return try XCTUnwrap(WatchlistPresentationResolver.resolve(
                union: union, aliasSnapshot: .empty, currentItemsByAliasID: candidates
            ).first?.item)
        }
        let first = try publish(tag: "old", candidates: [:])
        let warm = try JSONDecoder().decode(MediaItem.self, from: JSONEncoder().encode(first))
        let updated = try publish(tag: "new", candidates: [alias: warm])
        XCTAssertEqual(updated.posterURL?.query, "tag=new")
        XCTAssertEqual(updated.heroBackdropURL?.query, "tag=new")
        XCTAssertEqual(updated.stablePresentationID, first.stablePresentationID)
    }

    func testDatesSurviveNativeCacheAndOwnedRetargeting() throws {
        let alias = MediaAliasID()
        let added = Date(timeIntervalSince1970: 1_800_000_000)
        let released = Date(timeIntervalSince1970: 1_700_000_000)
        let entry = try XCTUnwrap(NativeWatchlistEntry(
            aliasID: alias, kind: .movie,
            presentation: .init(title: "Movie", releaseDate: released), index: 0,
            ownedSource: .init(accountID: "server", itemID: "owned", kind: .movie, providerKind: .plex),
            ownedPresentation: .init(title: "Owned Movie"),
            addedAt: added
        ))
        var native = NativeWatchlistView()
        native.applySuccess(destinationID: plex, entries: [entry])
        native = try JSONDecoder().decode(NativeWatchlistView.self, from: JSONEncoder().encode(native))
        let union = WatchlistUnion(snapshot: .empty, nativeView: native, aliasSnapshot: .empty, enabledDestinationIDs: [plex])
        for candidates in [[:], [alias: MediaItem(id: "discover", title: "Movie", kind: .movie, locallyValidatedPlayableSource: false)]] {
            let resolved = try XCTUnwrap(WatchlistPresentationResolver.resolve(
                union: union, aliasSnapshot: .empty, currentItemsByAliasID: candidates
            ).first?.item)
            XCTAssertEqual(resolved.id, "owned")
            XCTAssertEqual(resolved.watchlistAliasID, alias)
            XCTAssertEqual(resolved.watchlistAddedAt, added)
            XCTAssertEqual(resolved.releaseDate, released)
        }
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        legacy.removeValue(forKey: "addedAt")
        XCTAssertNil(try JSONDecoder().decode(
            NativeWatchlistEntry.self, from: JSONSerialization.data(withJSONObject: legacy)
        ).addedAt)
    }

    func testOnlyEnabledSourcesContributeDatesAndDuplicateAddsKeepEarliestDate() throws {
        let alias = MediaAliasID()
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_800_000_000)
        var native = NativeWatchlistView()
        native.applySuccess(destinationID: plex, entries: [try XCTUnwrap(.init(aliasID: alias, kind: .movie, index: 0, addedAt: older))])
        native.applySuccess(destinationID: jellyfin, entries: [try XCTUnwrap(.init(aliasID: alias, kind: .movie, index: 0, addedAt: newer))])
        let both = WatchlistUnion(snapshot: .empty, nativeView: native, aliasSnapshot: .empty, enabledDestinationIDs: [plex, jellyfin])
        XCTAssertEqual(both.orderedEntries.count, 1)
        XCTAssertEqual(both.orderedEntries.first?.addedAt, older)
        let one = WatchlistUnion(snapshot: .empty, nativeView: native, aliasSnapshot: .empty, enabledDestinationIDs: [jellyfin])
        XCTAssertEqual(one.orderedEntries.first?.addedAt, newer)
    }

    func testLocalAddsKeepActionDateButLegacyImportsDoNotInventIt() throws {
        let model = WatchlistModel()
        let local = MediaAliasID()
        let legacy = MediaAliasID()
        let added = Date(timeIntervalSince1970: 1_800_000_000)
        try model.activate(profileID: "dates")
        try model.add(profileID: "dates", aliasID: local, kind: .movie, at: added)
        try model.add(profileID: "dates", aliasID: legacy, kind: .series, origin: .legacyHomeSeed, at: added)
        let union = model.union(profileID: "dates", nativeView: .empty, aliasSnapshot: .empty, enabledDestinationIDs: [])
        XCTAssertEqual(union.orderedEntries.first { $0.aliasID == local }?.addedAt, added)
        XCTAssertNil(union.orderedEntries.first { $0.aliasID == legacy }?.addedAt)
    }

    func testDuplicateNativeSourceSuppliesMissingReleaseDateWithoutReplacingPresentation() throws {
        let alias = MediaAliasID()
        let released = Date(timeIntervalSince1970: 1_700_000_000)
        var native = NativeWatchlistView()
        native.applySuccess(destinationID: jellyfin, entries: [try XCTUnwrap(.init(
            aliasID: alias, kind: .movie, presentation: .init(title: "Preferred"), index: 0
        ))])
        native.applySuccess(destinationID: plex, entries: [try XCTUnwrap(.init(
            aliasID: alias, kind: .movie, presentation: .init(title: "Fallback", releaseDate: released), index: 0
        ))])
        let both = WatchlistUnion(snapshot: .empty, nativeView: native, aliasSnapshot: .empty, enabledDestinationIDs: [plex, jellyfin])
        XCTAssertEqual(both.orderedEntries.first?.presentation?.title, "Preferred")
        XCTAssertEqual(both.orderedEntries.first?.presentation?.releaseDate, released)
        let one = WatchlistUnion(snapshot: .empty, nativeView: native, aliasSnapshot: .empty, enabledDestinationIDs: [jellyfin])
        XCTAssertNil(one.orderedEntries.first?.presentation?.releaseDate)
    }

    func testAliasReleaseDateReachesPlaceholderAndOwnedDateTakesPrecedence() throws {
        let aliasDate = Date(timeIntervalSince1970: 1_700_000_000)
        let ownedDate = Date(timeIntervalSince1970: 1_700_100_000)
        let record = try XCTUnwrap(MediaAliasRecord(kind: .movie, presentation: .init(
            title: "Movie", year: 2023, releaseDate: aliasDate
        )))
        let aliases = MediaAliasSnapshot(records: [record])
        for owned in [false, true] {
            var native = NativeWatchlistView()
            native.applySuccess(destinationID: plex, entries: [try XCTUnwrap(.init(
                aliasID: record.id, kind: .movie, presentation: .init(title: "Movie", year: 2023), index: 0,
                ownedSource: owned ? .init(accountID: "server", itemID: "owned", kind: .movie, providerKind: .plex) : nil,
                ownedPresentation: owned ? .init(title: "Owned", releaseDate: ownedDate) : nil
            ))])
            let union = WatchlistUnion(snapshot: .empty, nativeView: native, aliasSnapshot: aliases, enabledDestinationIDs: [plex])
            let item = try XCTUnwrap(WatchlistPresentationResolver.resolve(
                union: union, aliasSnapshot: aliases, currentItemsByAliasID: [:]
            ).first?.item)
            XCTAssertEqual(item.releaseDate, owned ? ownedDate : aliasDate)
            XCTAssertEqual(item.title, owned ? "Owned" : "Movie")
            XCTAssertEqual(item.watchlistAliasID, record.id)
        }
    }

    func testTrackerAttributionSurvivesNativePersistenceAndRetractsOnDisconnect() throws {
        let tracker = try XCTUnwrap(WatchlistDestinationID(rawValue: "wetrakr"))
        let alias = MediaAliasID()
        let url = try XCTUnwrap(URL(string: "https://wetrakr.com/movies/42"))
        let entry = try XCTUnwrap(NativeWatchlistEntry(
            aliasID: alias, kind: .movie,
            presentation: .init(title: "Movie"), index: 0,
            attribution: .init(source: .wetrakr, sourceURL: url)
        ))
        var native = NativeWatchlistView()
        native.applySuccess(destinationID: tracker, entries: [entry], identityScope: "first")
        native = try JSONDecoder().decode(NativeWatchlistView.self, from: JSONEncoder().encode(native))
        let model = WatchlistModel()
        try model.activate(profileID: "p")
        let union = model.union(profileID: "p", nativeView: native, aliasSnapshot: .empty, enabledDestinationIDs: [tracker])
        let resolved = WatchlistPresentationResolver.resolve(
            union: union, aliasSnapshot: .empty, currentItemsByAliasID: [:]
        )
        XCTAssertEqual(resolved.first?.item.metadataProvenance.wetrakrWatchlistURL, url)
        native.discardCachedEntries(for: tracker, unlessIdentityScopeMatches: "disconnected")
        XCTAssertTrue(model.union(
            profileID: "p", nativeView: native, aliasSnapshot: .empty, enabledDestinationIDs: [tracker]
        ).orderedEntries.isEmpty)
    }

    private func view(
        _ buckets: [(WatchlistDestinationID, [MediaAliasID])]
    ) -> NativeWatchlistView {
        var value = NativeWatchlistView()
        for (destinationID, aliases) in buckets {
            value.applySuccess(
                destinationID: destinationID,
                entries: aliases.enumerated().compactMap { offset, aliasID in
                    NativeWatchlistEntry(
                        aliasID: aliasID,
                        kind: .movie,
                        index: offset
                    )
                }
            )
        }
        return value
    }

    func testNativeEntryAppearsWithoutWritingAnIntent() throws {
        let model = WatchlistModel()
        let alias = MediaAliasID()
        try model.activate(profileID: "p")

        let union = model.union(
            profileID: "p",
            nativeView: view([(plex, [alias])]),
            aliasSnapshot: .empty,
            enabledDestinationIDs: [plex]
        )

        XCTAssertTrue(union.contains(aliasID: alias))
        XCTAssertTrue(model.activeSnapshot.orderedEntries.isEmpty)
        XCTAssertNil(model.activeSnapshot.intent(for: alias))
    }

    func testDisablingADestinationRemovesItsTitlesAndLeavesTheLedgerAlone() throws {
        let model = WatchlistModel()
        let owned = MediaAliasID()
        let fromServer = MediaAliasID()
        try model.activate(profileID: "p")
        try model.add(profileID: "p", aliasID: owned, kind: .movie)
        let nativeView = view([(plex, [fromServer])])

        let enabled = model.union(
            profileID: "p",
            nativeView: nativeView,
            aliasSnapshot: .empty,
            enabledDestinationIDs: [plex]
        )
        let disabled = model.union(
            profileID: "p",
            nativeView: nativeView,
            aliasSnapshot: .empty,
            enabledDestinationIDs: []
        )

        XCTAssertEqual(enabled.orderedEntries.count, 2)
        XCTAssertEqual(disabled.orderedEntries.map(\.aliasID), [owned])
        XCTAssertEqual(model.activeSnapshot.orderedEntries.count, 1)
    }

    func testFailedReadKeepsTitlesWhileSuccessfulEmptyReadClearsThem() throws {
        let model = WatchlistModel()
        let alias = MediaAliasID()
        try model.activate(profileID: "p")
        var nativeView = view([(plex, [alias])])

        nativeView.applyFailure(destinationID: plex)
        let offline = model.union(
            profileID: "p",
            nativeView: nativeView,
            aliasSnapshot: .empty,
            enabledDestinationIDs: [plex]
        )
        XCTAssertTrue(offline.contains(aliasID: alias))
        XCTAssertTrue(offline.hasStaleDestinations)

        nativeView.applySuccess(destinationID: plex, entries: [])
        let cleared = model.union(
            profileID: "p",
            nativeView: nativeView,
            aliasSnapshot: .empty,
            enabledDestinationIDs: [plex]
        )
        XCTAssertFalse(cleared.contains(aliasID: alias))
        XCTAssertFalse(cleared.hasStaleDestinations)
    }

    func testEntriesReadAsAnotherIdentityAreDropped() {
        var stored = NativeWatchlistView(identityScope: "p#1")
        stored.applySuccess(
            destinationID: plex,
            entries: [
                NativeWatchlistEntry(
                    aliasID: MediaAliasID(),
                    kind: .movie,
                    index: 0
                )!
            ]
        )

        let sameIdentity = stored.scoped(to: "p#1")
        let switchedIdentity = stored.scoped(to: "p#2")

        XCTAssertEqual(sameIdentity.bucket(for: plex)?.entries.count, 1)
        XCTAssertNil(switchedIdentity.bucket(for: plex))
        XCTAssertEqual(switchedIdentity.identityScope, "p#2")
    }

    func testFailureBeforeAnySuccessfulReadRecordsNothing() {
        var nativeView = NativeWatchlistView()
        nativeView.applyFailure(destinationID: plex)
        XCTAssertNil(nativeView.bucket(for: plex))
    }

    func testFailureUnderAnotherAccountDropsCachedDestinationEntries() {
        let alias = MediaAliasID()
        var nativeView = NativeWatchlistView()
        nativeView.applySuccess(
            destinationID: plex,
            entries: [
                NativeWatchlistEntry(
                    aliasID: alias,
                    kind: .movie,
                    index: 0
                )!
            ],
            identityScope: "account-a"
        )

        nativeView.applyFailure(
            destinationID: plex,
            identityScope: "account-b"
        )

        XCTAssertNil(nativeView.bucket(for: plex))
    }

    func testRejectedOldScopeReadDiscardsOnlyItsStaleBucket() {
        let oldAlias = MediaAliasID()
        let peerAlias = MediaAliasID()
        var nativeView = NativeWatchlistView()
        nativeView.applySuccess(
            destinationID: plex,
            entries: [
                NativeWatchlistEntry(
                    aliasID: oldAlias,
                    kind: .movie,
                    index: 0
                )!
            ],
            identityScope: "account-a"
        )
        nativeView.applySuccess(
            destinationID: jellyfin,
            entries: [
                NativeWatchlistEntry(
                    aliasID: peerAlias,
                    kind: .movie,
                    index: 0
                )!
            ],
            identityScope: "peer"
        )

        nativeView.discardCachedEntries(
            for: plex,
            unlessIdentityScopeMatches: "account-b"
        )

        XCTAssertNil(nativeView.bucket(for: plex))
        XCTAssertEqual(
            nativeView.bucket(for: jellyfin)?.entries.map(\.aliasID),
            [peerAlias]
        )
    }

    func testAggregateScopeChangePreservesBucketsForUnchangedAccounts() {
        let plexAlias = MediaAliasID()
        let trackerAlias = MediaAliasID()
        let tracker = WatchlistDestinationID(rawValue: "trakt")!
        var nativeView = NativeWatchlistView(identityScope: "old-aggregate")
        nativeView.applySuccess(
            destinationID: plex,
            entries: [
                NativeWatchlistEntry(
                    aliasID: plexAlias,
                    kind: .movie,
                    index: 0
                )!
            ],
            identityScope: "plex-user-a"
        )
        nativeView.applySuccess(
            destinationID: tracker,
            entries: [
                NativeWatchlistEntry(
                    aliasID: trackerAlias,
                    kind: .movie,
                    index: 0
                )!
            ],
            identityScope: "trakt-user"
        )

        let switched = nativeView.scoped(
            to: "new-aggregate",
            destinationIdentityScopes: [
                plex.rawValue: "plex-user-b",
                tracker.rawValue: "trakt-user",
            ]
        )

        XCTAssertNil(switched.bucket(for: plex))
        XCTAssertEqual(
            switched.bucket(for: tracker)?.entries.map(\.aliasID),
            [trackerAlias]
        )
        XCTAssertEqual(
            switched.bucket(for: tracker)?.identityScope,
            "trakt-user"
        )
    }

    func testValidatedLegacyBucketIsStampedBeforeAnOfflineRefresh() {
        let alias = MediaAliasID()
        var nativeView = NativeWatchlistView(identityScope: "aggregate")
        nativeView.applySuccess(
            destinationID: plex,
            entries: [
                NativeWatchlistEntry(
                    aliasID: alias,
                    kind: .movie,
                    index: 0
                )!
            ]
        )

        var migrated = nativeView.scoped(
            to: "aggregate",
            destinationIdentityScopes: [plex.rawValue: "plex-user"],
            legacyValidatedDestinationIDs: [plex.rawValue]
        )
        migrated.applyFailure(
            destinationID: plex,
            identityScope: "plex-user"
        )

        XCTAssertEqual(migrated.bucket(for: plex)?.entries.map(\.aliasID), [alias])
        XCTAssertEqual(migrated.bucket(for: plex)?.identityScope, "plex-user")
        XCTAssertTrue(migrated.bucket(for: plex)?.isStale ?? false)
    }

    func testUnverifiedLegacyTrackerBucketIsDropped() {
        let tracker = WatchlistDestinationID(rawValue: "trakt")!
        var nativeView = NativeWatchlistView(identityScope: "aggregate")
        nativeView.applySuccess(
            destinationID: tracker,
            entries: [
                NativeWatchlistEntry(
                    aliasID: MediaAliasID(),
                    kind: .movie,
                    index: 0
                )!
            ]
        )

        let migrated = nativeView.scoped(
            to: "aggregate",
            destinationIdentityScopes: [tracker.rawValue: "trakt-user"]
        )

        XCTAssertNil(migrated.bucket(for: tracker))
    }

    func testSameTitleOnTwoServersAppearsOnce() throws {
        let model = WatchlistModel()
        let alias = MediaAliasID()
        try model.activate(profileID: "p")

        let union = model.union(
            profileID: "p",
            nativeView: view([(plex, [alias]), (jellyfin, [alias])]),
            aliasSnapshot: .empty,
            enabledDestinationIDs: [plex, jellyfin]
        )

        XCTAssertEqual(union.orderedEntries.map(\.aliasID), [alias])
    }

    func testSameTitleWithConflictingIDsStaysSeparateOnOneServer() throws {
        for kind in [MediaItemKind.movie, .series] {
            let first = try XCTUnwrap(MediaAliasRecord(
                kind: kind,
                strongEvidence: [try XCTUnwrap(.init(kind: kind, namespace: .imdb, value: "tt111"))]
            ))
            let second = try XCTUnwrap(MediaAliasRecord(
                kind: kind,
                strongEvidence: [try XCTUnwrap(.init(kind: kind, namespace: .imdb, value: "tt222"))]
            ))
            let presentation = MediaAliasPresentation(title: "Same Title", year: 2020)
            let source = MediaSourceRef(
                accountID: "server", itemID: "second-film", kind: kind, providerKind: .plex
            )
            var native = NativeWatchlistView()
            native.applySuccess(destinationID: plex, entries: [
                try XCTUnwrap(NativeWatchlistEntry(
                    aliasID: first.id, kind: kind, presentation: presentation, index: 0
                )),
                try XCTUnwrap(NativeWatchlistEntry(
                    aliasID: second.id, kind: kind, presentation: presentation,
                    index: 1, ownedSource: source
                ))
            ])
            let aliases = MediaAliasSnapshot(records: [first, second])
            let union = WatchlistUnion(
                snapshot: .empty, nativeView: native, aliasSnapshot: aliases,
                enabledDestinationIDs: [plex]
            )

            XCTAssertEqual(union.orderedEntries.map(\.aliasID), [first.id, second.id])
            XCTAssertNil(union.orderedEntries.first?.ownedSource)
            XCTAssertEqual(union.orderedEntries.last?.ownedSource, source)
            let rows = WatchlistPresentationResolver.resolve(
                union: union, aliasSnapshot: aliases, currentItemsByAliasID: [:]
            )
            XCTAssertEqual(rows.count, 2)
            XCTAssertEqual(rows.first?.item.locallyValidatedPlayableSource, false)
            XCTAssertEqual(rows.last?.item.id, source.itemID)
        }
    }

    func testSameTitleWithoutCanonicalEvidenceDoesNotBorrowOwnership() throws {
        let first = MediaAliasID()
        let second = MediaAliasID()
        let presentation = MediaAliasPresentation(title: "Same Title", year: 2020)
        var native = NativeWatchlistView()
        native.applySuccess(destinationID: plex, entries: [
            try XCTUnwrap(NativeWatchlistEntry(
                aliasID: first, kind: .movie, presentation: presentation, index: 0
            )),
            try XCTUnwrap(NativeWatchlistEntry(
                aliasID: second, kind: .movie, presentation: presentation, index: 1,
                ownedSource: MediaSourceRef(accountID: "server", itemID: "owned", kind: .movie)
            ))
        ])

        let union = WatchlistUnion(
            snapshot: .empty, nativeView: native, aliasSnapshot: .empty,
            enabledDestinationIDs: [plex]
        )
        XCTAssertEqual(union.orderedEntries.map(\.aliasID), [first, second])
        XCTAssertNil(union.orderedEntries.first?.ownedSource)
    }

    func testCanonicalOwnershipKeepsFirstSlotAndUsesMatchingOwnedPresentation() throws {
        let canonical = try XCTUnwrap(MediaAliasRecord(kind: .movie))
        let old = try XCTUnwrap(MediaAliasRecord(kind: .movie, redirectTarget: canonical.id))
        let neighbor = MediaAliasID()
        let source = MediaSourceRef(accountID: "server", itemID: "owned", kind: .movie)
        let ownedPresentation = MediaAliasPresentation(
            title: "Library Title", artworkURL: "https://library.example/poster.jpg"
        )
        var native = NativeWatchlistView()
        native.applySuccess(destinationID: plex, entries: [
            try XCTUnwrap(NativeWatchlistEntry(
                aliasID: old.id, kind: .movie,
                presentation: .init(title: "Discover Title"), index: 0
            )),
            try XCTUnwrap(NativeWatchlistEntry(aliasID: neighbor, kind: .movie, index: 1)),
            try XCTUnwrap(NativeWatchlistEntry(
                aliasID: canonical.id, kind: .movie, index: 2,
                ownedSource: source, ownedPresentation: ownedPresentation
            ))
        ])
        let aliases = MediaAliasSnapshot(records: [old, canonical])
        let union = WatchlistUnion(
            snapshot: .empty, nativeView: native, aliasSnapshot: aliases,
            enabledDestinationIDs: [plex]
        )

        XCTAssertEqual(union.orderedEntries.map(\.aliasID), [canonical.id, neighbor])
        XCTAssertEqual(union.orderedEntries.first?.ownedSource, source)
        XCTAssertEqual(union.orderedEntries.first?.presentation, ownedPresentation)
        XCTAssertEqual(union.orderedEntries.first?.artworkSourceAccountID, source.accountID)

        let removal = try XCTUnwrap(WatchlistIntent(
            aliasID: old.id, kind: .movie, desiredState: .absent, rank: 0, origin: .local
        ))
        let removed = WatchlistUnion(
            snapshot: WatchlistSnapshot(intents: [removal], aliasSnapshot: aliases),
            nativeView: native, aliasSnapshot: aliases, enabledDestinationIDs: [plex]
        )
        XCTAssertEqual(removed.orderedEntries.map(\.aliasID), [neighbor])
    }

    func testOwnedCopySelectionUsesDestinationOrderNotDictionaryOrder() throws {
        let alias = MediaAliasID()
        let first = try XCTUnwrap(WatchlistDestinationID(rawValue: "plex.a"))
        let second = try XCTUnwrap(WatchlistDestinationID(rawValue: "plex.z"))
        let intent = try XCTUnwrap(WatchlistIntent(
            aliasID: alias, kind: .movie, desiredState: .present, rank: 0, origin: .local
        ))
        for destinations in [[first, second], [second, first]] {
            var native = NativeWatchlistView()
            for destination in destinations {
                native.applySuccess(destinationID: destination, entries: [
                    try XCTUnwrap(NativeWatchlistEntry(
                        aliasID: alias, kind: .movie, index: 0,
                        ownedSource: MediaSourceRef(
                            accountID: destination.rawValue, itemID: "owned", kind: .movie
                        ),
                        ownedPresentation: .init(title: destination.rawValue)
                    ))
                ])
            }
            let union = WatchlistUnion(
                snapshot: WatchlistSnapshot(intents: [intent]), nativeView: native,
                aliasSnapshot: .empty, enabledDestinationIDs: [first, second]
            )
            XCTAssertEqual(union.orderedEntries.first?.ownedSource?.accountID, first.rawValue)
            XCTAssertEqual(union.orderedEntries.first?.presentation?.title, first.rawValue)
        }
    }

    func testExplicitAddAlsoHeldByAServerStaysExplicitAndKeepsItsPlace() throws {
        let model = WatchlistModel()
        let owned = MediaAliasID()
        let other = MediaAliasID()
        try model.activate(profileID: "p")
        try model.add(profileID: "p", aliasID: owned, kind: .movie)

        let union = model.union(
            profileID: "p",
            nativeView: view([(plex, [other, owned])]),
            aliasSnapshot: .empty,
            enabledDestinationIDs: [plex]
        )

        XCTAssertEqual(union.orderedEntries.map(\.aliasID), [owned, other])
        XCTAssertEqual(union.orderedEntries.map(\.isExplicit), [true, false])
    }

    func testOwnershipEnrichmentDoesNotReorderAServersList() {
        let first = MediaAliasID()
        let second = MediaAliasID()
        let ownedSource = MediaSourceRef(
            accountID: "account",
            itemID: "owned",
            kind: .movie,
            providerKind: .plex
        )
        var nativeView = NativeWatchlistView()
        nativeView.applySuccess(
            destinationID: plex,
            entries: [
                NativeWatchlistEntry(
                    aliasID: first,
                    kind: .movie,
                    index: 0
                )!,
                NativeWatchlistEntry(
                    aliasID: second,
                    kind: .movie,
                    index: 1,
                    ownedSource: ownedSource
                )!
            ]
        )

        let union = WatchlistUnion(
            snapshot: .empty,
            nativeView: nativeView,
            aliasSnapshot: .empty,
            enabledDestinationIDs: [plex]
        )

        XCTAssertEqual(union.orderedEntries.map(\.aliasID), [first, second])
        XCTAssertNil(union.orderedEntries.first?.ownedSource)
        XCTAssertEqual(union.orderedEntries.last?.ownedSource, ownedSource)
    }

    func testRevisionChangesWhenMembershipChangesAtTheSameCount() {
        let first = MediaAliasID()
        let replacement = MediaAliasID()
        let before = WatchlistUnion(
            snapshot: .empty,
            nativeView: view([(plex, [first])]),
            aliasSnapshot: .empty,
            enabledDestinationIDs: [plex]
        )
        let after = WatchlistUnion(
            snapshot: .empty,
            nativeView: view([(plex, [replacement])]),
            aliasSnapshot: .empty,
            enabledDestinationIDs: [plex]
        )

        XCTAssertNotEqual(before.revision, after.revision)
    }
}

@MainActor
final class WatchlistPresentationRetargetTests: XCTestCase {
    func testDiscoveryCandidateIsUpgradedToTheOwnedLibraryCopy() throws {
        let aliasID = MediaAliasID()
        let union = WatchlistUnion(
            snapshot: WatchlistSnapshot(intents: [
                WatchlistIntent(
                    aliasID: aliasID,
                    kind: .movie,
                    desiredState: .present,
                    rank: 0,
                    origin: .local,
                    presentation: MediaAliasPresentation(
                        title: "The Unhealer",
                        year: 2020
                    )
                )!
            ]),
            nativeView: .empty,
            aliasSnapshot: .empty,
            enabledDestinationIDs: []
        )
        var discovery = MediaItem(
            id: "discover-1",
            title: "The Unhealer",
            kind: .movie,
            providerIDs: ["Imdb": "tt9204204"],
            availability: .unknown,
            locallyValidatedPlayableSource: false
        )
        discovery.sourceAccountID = "plex-account"
        let owned = MediaSourceRef(
            accountID: "plex-account",
            itemID: "library-rating-key",
            kind: .movie,
            providerKind: .plex
        )

        let resolved = WatchlistPresentationResolver.resolve(
            union: union,
            aliasSnapshot: .empty,
            currentItemsByAliasID: [aliasID: discovery],
            indexedSources: { _ in [owned] }
        )

        let item = try XCTUnwrap(resolved.first?.item)
        XCTAssertTrue(
            item.locallyValidatedPlayableSource,
            "A watchlisted film sitting in the library must not render as one to request"
        )
        XCTAssertNil(item.availability)
    }

    /// Plex watchlist entries can lack availability even though their Discover IDs are unknown
    /// to the local library server.
    func testUnresolvedCandidateIsMarkedAsDiscoveryNotLibrary() throws {
        let aliasID = MediaAliasID()
        let union = WatchlistUnion(
            snapshot: WatchlistSnapshot(intents: [
                WatchlistIntent(
                    aliasID: aliasID,
                    kind: .series,
                    desiredState: .present,
                    rank: 0,
                    origin: .local,
                    presentation: MediaAliasPresentation(title: "Your Honor", year: 2020)
                )!
            ]),
            nativeView: .empty,
            aliasSnapshot: .empty,
            enabledDestinationIDs: []
        )
        let discovery = MediaItem(
            id: "discover-series",
            title: "Your Honor",
            kind: .series,
            providerIDs: ["Imdb": "tt9174724"],
            locallyValidatedPlayableSource: false
        )

        let resolved = WatchlistPresentationResolver.resolve(
            union: union,
            aliasSnapshot: .empty,
            currentItemsByAliasID: [aliasID: discovery],
            indexedSources: { _ in [] }
        )

        let item = try XCTUnwrap(resolved.first?.item)
        XCTAssertFalse(item.locallyValidatedPlayableSource)
        XCTAssertEqual(
            item.availability,
            .unknown,
            "An entry with no owned copy must present as a discovery row, not as a library title with nothing to play"
        )
    }

    func testServerAnsweredCopyResolvesWithNoIndex() throws {
        let aliasID = MediaAliasID()
        let destination = WatchlistDestinationID(rawValue: "plex")!
        var nativeView = NativeWatchlistView()
        nativeView.applySuccess(
            destinationID: destination,
            entries: [
                NativeWatchlistEntry(
                    aliasID: aliasID,
                    kind: .series,
                    presentation: MediaAliasPresentation(
                        title: "Blood Sacrifice",
                        year: 2020,
                        artworkURL: "https://discover.example/your-honor.jpg"
                    ),
                    index: 0,
                    ownedSource: MediaSourceRef(
                        accountID: "plex-account",
                        itemID: "library-rating-key",
                        kind: .series,
                        providerKind: .plex
                    ),
                    ownedPresentation: MediaAliasPresentation(
                        title: "Blutopfer",
                        year: 2020,
                        artworkURL: "https://library.example/your-honor.jpg"
                    )
                )!
            ]
        )
        let union = WatchlistUnion(
            snapshot: .empty,
            nativeView: nativeView,
            aliasSnapshot: .empty,
            enabledDestinationIDs: [destination]
        )

        let discovery = MediaItem(
            id: "discover-series",
            title: "Blood Sacrifice",
            kind: .series,
            posterURL: URL(
                string: "https://discover.example/your-honor.jpg"
            ),
            locallyValidatedPlayableSource: false
        )

        let resolved = WatchlistPresentationResolver.resolve(
            union: union,
            aliasSnapshot: .empty,
            currentItemsByAliasID: [aliasID: discovery],
            indexedSources: { _ in [] }
        )

        let item = try XCTUnwrap(resolved.first?.item)
        XCTAssertEqual(item.title, "Blutopfer")
        XCTAssertEqual(item.metadataProvenance[.title]?.source, .server)
        XCTAssertEqual(item.watchlistAliasID, aliasID)
        XCTAssertEqual(
            item.id,
            "library-rating-key",
            "The entry must point at the owned copy, not the Discover row"
        )
        XCTAssertTrue(item.locallyValidatedPlayableSource)
        XCTAssertNil(item.availability)
        XCTAssertEqual(
            item.posterURL?.absoluteString,
            "https://library.example/your-honor.jpg",
            "The badge and owned artwork must upgrade in the same publication"
        )
        XCTAssertEqual(item.artworkSourceAccountID, "plex-account")
    }

    func testServerAnsweredCopyResolvesWithoutALiveCandidate() throws {
        let aliasID = MediaAliasID()
        let destination = WatchlistDestinationID(rawValue: "plex")!
        var nativeView = NativeWatchlistView()
        nativeView.applySuccess(
            destinationID: destination,
            entries: [
                NativeWatchlistEntry(
                    aliasID: aliasID,
                    kind: .movie,
                    presentation: MediaAliasPresentation(
                        title: "Coco",
                        year: 2017,
                        artworkURL: "https://discover.example/coco.jpg"
                    ),
                    index: 0,
                    ownedSource: MediaSourceRef(
                        accountID: "plex-account",
                        itemID: "owned-42",
                        kind: .movie,
                        providerKind: .plex
                    ),
                    ownedPresentation: MediaAliasPresentation(
                        title: "Coco",
                        year: 2017,
                        artworkURL: "https://library.example/coco.jpg",
                        backdropURL: "https://library.example/coco-backdrop.jpg"
                    )
                )!
            ]
        )
        let union = WatchlistUnion(
            snapshot: .empty,
            nativeView: nativeView,
            aliasSnapshot: .empty,
            enabledDestinationIDs: [destination]
        )

        let resolved = WatchlistPresentationResolver.resolve(
            union: union,
            aliasSnapshot: .empty,
            currentItemsByAliasID: [:],
            indexedSources: { _ in [] }
        )

        let item = try XCTUnwrap(resolved.first?.item)
        XCTAssertEqual(item.id, "owned-42")
        XCTAssertTrue(item.locallyValidatedPlayableSource)
        XCTAssertEqual(
            item.posterURL?.absoluteString,
            "https://library.example/coco.jpg"
        )
        XCTAssertEqual(
            item.heroBackdropURL?.absoluteString,
            "https://library.example/coco-backdrop.jpg"
        )
        XCTAssertEqual(item.artworkSourceAccountID, "plex-account")
    }

    func testCachedPlaybackMatchUpgradesTitleButCurrentLibraryCopyWins() throws {
        let alias = MediaAliasID()
        let plex = try XCTUnwrap(WatchlistDestinationID(rawValue: "plex"))
        let source = MediaSourceRef(accountID: "library", itemID: "42", kind: .series, providerKind: .plex)
        func resolve(_ item: MediaItem, ownedTitle: String?) throws -> MediaItem {
            var native = NativeWatchlistView()
            native.applySuccess(destinationID: plex, entries: [try XCTUnwrap(NativeWatchlistEntry(
                aliasID: alias, kind: .series, presentation: .init(title: "Discover title"), index: 0,
                ownedSource: source, ownedPresentation: ownedTitle.map { .init(title: $0) }
            ))])
            let union = WatchlistUnion(snapshot: .empty, nativeView: native, aliasSnapshot: .empty,
                                       enabledDestinationIDs: [plex])
            return try XCTUnwrap(WatchlistPresentationResolver.resolve(
                union: union, aliasSnapshot: .empty, currentItemsByAliasID: [alias: item]
            ).first?.item)
        }
        let discover = MediaItem(id: "discover", title: "Discover title", kind: .series,
                                 locallyValidatedPlayableSource: false)
        let first = try resolve(discover, ownedTitle: nil)
        let cached = try JSONDecoder().decode(MediaItem.self, from: JSONEncoder().encode(first))
        XCTAssertTrue(cached.locallyValidatedPlayableSource)
        XCTAssertEqual(cached.title, discover.title)
        let updated = try resolve(cached, ownedTitle: "Library title")
        XCTAssertEqual(updated.title, "Library title")
        XCTAssertEqual(updated.id, source.itemID)
        XCTAssertEqual(updated.metadataProvenance[.title]?.source, .server)

        let native = MediaItem(id: source.itemID, title: "Curated title", kind: .series, sourceAccountID: source.accountID)
        let current = try resolve(native, ownedTitle: "Older match")
        XCTAssertEqual(current.title, native.title)
        XCTAssertEqual(try resolve(current, ownedTitle: "Older match").title, native.title)
    }

    func testCandidateWithoutAStrongIDIsLeftAlone() throws {
        let aliasID = MediaAliasID()
        let union = WatchlistUnion(
            snapshot: WatchlistSnapshot(intents: [
                WatchlistIntent(
                    aliasID: aliasID,
                    kind: .movie,
                    desiredState: .present,
                    rank: 0,
                    origin: .local,
                    presentation: MediaAliasPresentation(title: "Ambiguous", year: 2020)
                )!
            ]),
            nativeView: .empty,
            aliasSnapshot: .empty,
            enabledDestinationIDs: []
        )
        let discovery = MediaItem(
            id: "discover-2",
            title: "Ambiguous",
            kind: .movie,
            availability: .unknown,
            locallyValidatedPlayableSource: false
        )

        let resolved = WatchlistPresentationResolver.resolve(
            union: union,
            aliasSnapshot: .empty,
            currentItemsByAliasID: [aliasID: discovery],
            indexedSources: { _ in
                [
                    MediaSourceRef(
                        accountID: "a",
                        itemID: "wrong-film",
                        kind: .movie,
                        providerKind: .plex
                    )
                ]
            }
        )

        let item = try XCTUnwrap(resolved.first?.item)
        XCTAssertFalse(item.locallyValidatedPlayableSource)
        XCTAssertEqual(item.availability, .unknown)
    }

    /// A v1 native watchlist file can contain an owned source without an `ownedPresentation`
    /// field.
    func testOwnedSourceWithoutOwnedPresentationStillDecodes() throws {
        let entry = try XCTUnwrap(NativeWatchlistEntry(
            aliasID: MediaAliasID(),
            kind: .movie,
            presentation: MediaAliasPresentation(
                title: "Discover title",
                year: 2024,
                artworkURL: "https://discover.example/poster.jpg"
            ),
            index: 0,
            ownedSource: MediaSourceRef(
                accountID: "plex",
                itemID: "42",
                kind: .movie,
                providerKind: .plex
            )
        ))

        let decoded = try JSONDecoder().decode(
            NativeWatchlistEntry.self,
            from: JSONEncoder().encode(entry)
        )

        XCTAssertEqual(decoded.ownedSource?.itemID, "42")
        XCTAssertNil(decoded.ownedPresentation)
        XCTAssertEqual(
            decoded.presentation?.artworkURL,
            "https://discover.example/poster.jpg"
        )
        var nativeView = NativeWatchlistView()
        let destination = WatchlistDestinationID(rawValue: "plex.plex")!
        nativeView.applySuccess(
            destinationID: destination,
            entries: [decoded]
        )
        let union = WatchlistUnion(
            snapshot: .empty,
            nativeView: nativeView,
            aliasSnapshot: .empty,
            enabledDestinationIDs: [destination]
        )
        XCTAssertEqual(
            union.orderedEntries.first?.artworkSourceAccountID,
            "plex"
        )
    }

    func testExplicitFallbackPresentationIsNotClaimedByOwnedSource() throws {
        let aliasID = MediaAliasID()
        let destination = WatchlistDestinationID(
            rawValue: "plex.owned-account"
        )!
        let intent = WatchlistIntent(
            aliasID: aliasID,
            kind: .movie,
            desiredState: .present,
            rank: 0,
            origin: .local,
            presentation: MediaAliasPresentation(
                title: "Fallback",
                year: 2024,
                artworkURL:
                    "https://discover.provider.plex.tv"
                    + "/library/metadata/fallback/thumb/1"
            )
        )!
        var nativeView = NativeWatchlistView()
        nativeView.applySuccess(
            destinationID: destination,
            entries: [
                NativeWatchlistEntry(
                    aliasID: aliasID,
                    kind: .movie,
                    presentation: MediaAliasPresentation(
                        title: "Fallback",
                        year: 2024
                    ),
                    index: 0,
                    ownedSource: MediaSourceRef(
                        accountID: "owned-account",
                        itemID: "library-id",
                        kind: .movie,
                        providerKind: .plex
                    )
                )!
            ]
        )
        let union = WatchlistUnion(
            snapshot: WatchlistSnapshot(intents: [intent]),
            nativeView: nativeView,
            aliasSnapshot: .empty,
            enabledDestinationIDs: [destination]
        )
        let resolved = WatchlistPresentationResolver.resolve(
            union: union,
            aliasSnapshot: .empty,
            currentItemsByAliasID: [:]
        )
        let item = try XCTUnwrap(resolved.first?.item)
        let poster = try XCTUnwrap(item.posterURL)

        XCTAssertNil(item.artworkSourceAccountID(for: poster))
        let discovery = MediaItem(id: "discover", title: "Live title", kind: .movie,
                                  locallyValidatedPlayableSource: false)
        let live = WatchlistPresentationResolver.resolve(
            union: union, aliasSnapshot: .empty, currentItemsByAliasID: [aliasID: discovery]
        )
        XCTAssertEqual(live.first?.item.title, "Live title")
    }

    func testNativeStoreRewritesNestedPlexCredentialOnLoad() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = WatchlistDestinationID(rawValue: "plex")!
        var view = NativeWatchlistView(identityScope: "scope")
        view.applySuccess(
            destinationID: destination,
            entries: [
                NativeWatchlistEntry(
                    aliasID: MediaAliasID(),
                    kind: .series,
                    presentation: MediaAliasPresentation(
                        title: "Arcane",
                        year: 2021
                    ),
                    index: 0,
                    ownedSource: MediaSourceRef(
                        accountID: "plex",
                        itemID: "4407",
                        kind: .series,
                        providerKind: .plex
                    ),
                    ownedPresentation: MediaAliasPresentation(
                        title: "Arcane",
                        year: 2021,
                        artworkURL: "https://plex.example/clean"
                    )
                )!
            ]
        )
        let store = try AtomicNativeWatchlistViewStore(
            directoryURL: directory,
            profileID: "profile"
        )
        try store.save(view)

        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: Data(contentsOf: store.fileURL)
            ) as? [String: Any]
        )
        var buckets = try XCTUnwrap(
            object["bucketsByDestinationID"] as? [String: Any]
        )
        var bucket = try XCTUnwrap(
            buckets[destination.rawValue] as? [String: Any]
        )
        var entries = try XCTUnwrap(bucket["entries"] as? [[String: Any]])
        var entry = entries[0]
        var owned = try XCTUnwrap(
            entry["ownedPresentation"] as? [String: Any]
        )
        owned["artworkURL"] =
            "https://plex.example/photo/:/transcode"
            + "?url=/library/metadata/4407/thumb"
            + "?X-Plex-Token=NESTED-SECRET"
            + "&X-Plex-Token=OUTER-SECRET"
        entry["ownedPresentation"] = owned
        entries[0] = entry
        bucket["entries"] = entries
        buckets[destination.rawValue] = bucket
        object["bucketsByDestinationID"] = buckets
        try JSONSerialization.data(
            withJSONObject: object,
            options: [.sortedKeys]
        ).write(to: store.fileURL, options: [.atomic])

        _ = try store.load()
        let rewritten = String(
            decoding: try Data(contentsOf: store.fileURL),
            as: UTF8.self
        )
        XCTAssertFalse(rewritten.contains("NESTED-SECRET"))
        XCTAssertFalse(rewritten.contains("OUTER-SECRET"))
        XCTAssertFalse(
            rewritten.lowercased().contains("x-plex-token")
        )
    }
}

@MainActor
final class WatchlistNativeRetirementTests: XCTestCase {
    func testSyncCapturesExplicitIntentOnly() throws {
        let model = WatchlistModel()
        let owned = MediaAliasID()
        let fromServer = MediaAliasID()
        let destination = WatchlistDestinationID(rawValue: "plex")!
        try model.activate(profileID: "p")
        try model.add(profileID: "p", aliasID: owned, kind: .movie)

        var nativeView = NativeWatchlistView()
        nativeView.applySuccess(
            destinationID: destination,
            entries: [
                NativeWatchlistEntry(aliasID: fromServer, kind: .movie, index: 0)!
            ]
        )
        XCTAssertTrue(model.union(
            profileID: "p",
            nativeView: nativeView,
            aliasSnapshot: .empty,
            enabledDestinationIDs: [destination]
        ).contains(aliasID: fromServer))

        let records = try model.captureSyncRecords(profileID: "p")

        XCTAssertEqual(records.count, 1)
        XCTAssertNotNil(records[WatchlistMediaStateRecordKey(
            profileID: "p",
            aliasID: owned
        ).recordName])
        XCTAssertNil(records[WatchlistMediaStateRecordKey(
            profileID: "p",
            aliasID: fromServer
        ).recordName])
    }

    /// A `legacyHomeSeed` comes from a cached Home row and may be the only surviving copy of a
    /// watchlist entry.
    func testRetirementDropsImportedIntentsAndKeepsTheRest() throws {
        let store = InMemoryWatchlistIntentStore(
            WatchlistIntentStoreState(intents: [
                intent(origin: .local, rank: 0),
                intent(origin: .legacyHomeSeed, rank: 1),
                intent(origin: .cloud, rank: 2),
                intent(origin: .nativeImport, rank: 3),
                intent(origin: .nativeImport, rank: 4)
            ])
        )
        let model = WatchlistModel(storeFactory: { _ in store })
        try model.activate(profileID: "p")

        let retired = try model.retireNativeImports(profileID: "p")

        XCTAssertEqual(retired, 2)
        XCTAssertEqual(
            Set(model.activeSnapshot.intentsByAliasID.values.map(\.origin)),
            [.local, .legacyHomeSeed, .cloud]
        )
        XCTAssertEqual(try model.retireNativeImports(profileID: "p"), 0)
    }

    func testUnknownRemovalStillSuppresses() {
        XCTAssertTrue(
            WatchlistIntentMetadata().suppressesNativePresence
        )
        XCTAssertTrue(
            WatchlistIntentMetadata(
                lastExplicitRemovalAt: Date(timeIntervalSince1970: 100),
                removalSupersededAt: Date(timeIntervalSince1970: 50)
            ).suppressesNativePresence
        )
        XCTAssertFalse(
            WatchlistIntentMetadata(
                lastExplicitRemovalAt: Date(timeIntervalSince1970: 100),
                removalSupersededAt: Date(timeIntervalSince1970: 150)
            ).suppressesNativePresence
        )
    }

    func testSupersessionSurvivesSyncRoundTrip() throws {
        let value = WatchlistIntent(
            aliasID: MediaAliasID(),
            kind: .movie,
            desiredState: .absent,
            rank: 0,
            origin: .local,
            metadata: WatchlistIntentMetadata(
                lastExplicitRemovalAt: Date(timeIntervalSince1970: 100),
                removalSupersededAt: Date(timeIntervalSince1970: 150)
            )
        )!
        let encoded = try XCTUnwrap(
            CanonicalJSON.encode(WatchlistIntentSyncDTO(intent: value))
        )
        let decoded = try XCTUnwrap(
            CanonicalJSON.decode(WatchlistIntentSyncDTO.self, from: encoded)
        ).makeIntent()

        XCTAssertEqual(
            decoded?.metadata.removalSupersededAt,
            Date(timeIntervalSince1970: 150)
        )
        XCTAssertFalse(decoded?.metadata.suppressesNativePresence ?? true)
    }

    private func intent(
        origin: WatchlistIntentOrigin,
        rank: UInt64
    ) -> WatchlistIntent {
        WatchlistIntent(
            aliasID: MediaAliasID(),
            kind: .movie,
            desiredState: .present,
            rank: rank,
            origin: origin
        )!
    }
}
