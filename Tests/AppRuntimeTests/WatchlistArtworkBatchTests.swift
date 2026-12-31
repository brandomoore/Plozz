import CoreModels
import FeatureWatchlistCore
import Foundation
import XCTest
@testable import AppRuntime

@MainActor
final class WatchlistArtworkBatchTests: XCTestCase {
    func testNativeFavoriteRefreshKeepsLandscapeThumbAndUnchangedHeroSelection() async throws {
        for kind in [ProviderKind.jellyfin, .emby] {
            let host = try await UniversalWatchlistHostDouble(providerKind: kind)
            let account = UniversalWatchlistHostDouble.accountID
            let provider = try XCTUnwrap(host.accountsProviders.provider(forAccountID: account))
            let alias = MediaAliasID()
            let destination = try XCTUnwrap(WatchlistDestinationID(rawValue: "mediabrowser.\(account)"))
            let source = MediaSourceRef(accountID: account, itemID: "42", kind: .movie, providerKind: kind)
            func image(_ role: ImageKind, width: Int, tag: String) throws -> URL {
                try XCTUnwrap(provider.imageURL(itemID: source.itemID, kind: role, maxWidth: width))
                    .appending(queryItems: [.init(name: "tag", value: tag)])
            }
            func publish(_ item: MediaItem, backdrop: URL) throws -> MediaItem {
                var native = NativeWatchlistView()
                native.applySuccess(destinationID: destination, entries: [try XCTUnwrap(NativeWatchlistEntry(
                    aliasID: alias, kind: item.kind, index: 0, ownedSource: source,
                    ownedPresentation: .init(title: item.title, backdropURL: backdrop.absoluteString)
                ))])
                let union = WatchlistUnion(snapshot: .empty, nativeView: native, aliasSnapshot: .empty,
                                           enabledDestinationIDs: [destination])
                let resolved = WatchlistPresentationResolver.resolve(
                    union: union, aliasSnapshot: .empty, currentItemsByAliasID: [alias: item]
                )
                return try XCTUnwrap(resolved.first?.item)
            }
            let row = try image(.backdrop, width: 1280, tag: "wide")
            let hero = try image(.backdrop, width: 3840, tag: "wide")
            let thumb = try image(.thumb, width: 3840, tag: "thumb")
            let live = MediaItem(
                id: source.itemID, title: "Movie", kind: .movie, backdropURL: row, heroBackdropURL: hero,
                artworkSelections: [
                    .init(placement: .landscapeCard, references: [.remote(thumb)]),
                    .init(placement: .homeHero, references: [.remote(hero), .remote(thumb)])
                ], sourceAccountID: account
            )
            let first = try publish(live, backdrop: row)
            XCTAssertEqual(first.heroBackdropURL, hero)
            XCTAssertEqual(first.artworkSelections, live.artworkSelections)
            let signed = try XCTUnwrap(host.rehydratedPersistedArtwork([first]).first)
            let signedRow = try XCTUnwrap(signed.backdropURL)
            XCTAssertNotEqual(signedRow, row)
            XCTAssertEqual(SyncURLSanitizer.sanitize(signedRow), row)
            XCTAssertEqual(signed.artworkMetadataSource(for: signedRow), .server)
            for current in [first, signed] {
                let same = try publish(current, backdrop: row)
                XCTAssertEqual(same.heroBackdropURL, current.heroBackdropURL)
                XCTAssertEqual(same.artworkSelections, current.artworkSelections)
                let revised = try image(.backdrop, width: 1280, tag: "changed")
                let updated = try publish(current, backdrop: revised)
                XCTAssertEqual(updated.backdropURL, revised)
                XCTAssertEqual(updated.artworkReferences(for: .homeHero).first, .remote(revised))
                XCTAssertEqual(updated.artworkReferences(for: .landscapeCard),
                               current.artworkReferences(for: .landscapeCard))
            }
        }
    }

    func testIndexOnlyWatchlistUsesActiveLibraryImagesAndRetainsTrackerFallbacks() async throws {
        for kind in [ProviderKind.plex, .jellyfin, .emby] {
            let host = try await UniversalWatchlistHostDouble(providerKind: kind)
            let poster = try XCTUnwrap(URL(string: "https://tracker.example/poster"))
            let wide = try XCTUnwrap(URL(string: "https://tracker.example/wide"))
            let external = MediaItem(
                id: "external", title: "Movie", kind: .movie, posterURL: poster, backdropURL: wide,
                providerIDs: ["Tmdb": "123"], availability: .unknown, locallyValidatedPlayableSource: false
            )
            let added = await host.performUniversalWatchlist(adding: true, item: external)
            XCTAssertTrue(added)
            let cold = try XCTUnwrap(host.resolvedUniversalWatchlistItems(candidates: []).first)
            XCTAssertFalse(cold.locallyValidatedPlayableSource)
            XCTAssertEqual(cold.posterURL, poster)
            let account = UniversalWatchlistHostDouble.accountID
            let provider = try XCTUnwrap(host.accountsProviders.provider(forAccountID: account))
            let snapshot = IdentityIndexSnapshot(byIdentity: [
                .external(source: "tmdb", value: "123"): [
                    .init(accountID: account, itemID: "42", providerKind: kind, kind: .movie),
                    .init(accountID: account, itemID: "43", providerKind: kind, kind: .series)
                ]
            ])
            host.identityIndex.identitySnapshotStore.update(snapshot)
            let local = try XCTUnwrap(provider.imageURL(itemID: "42", kind: .primary, maxWidth: 500))
            let hero = try XCTUnwrap(provider.imageURL(itemID: "42", kind: .backdrop, maxWidth: 3840))
            let owned = try XCTUnwrap(host.resolvedUniversalWatchlistItems(candidates: [cold]).first)
            XCTAssertEqual(owned.stablePresentationID, cold.stablePresentationID)
            XCTAssertEqual(owned.id, "42")
            XCTAssertEqual(owned.artworkReferences(for: .poster), [.remote(local), .remote(poster)])
            XCTAssertEqual(owned.artworkReferences(for: .homeHero, preferringLibrarySelection: true).first, .remote(hero))
            XCTAssertTrue(owned.artworkReferences(for: .homeHero).contains(.remote(wide)))
            XCTAssertEqual(owned.artworkSourceAccountID(for: local), account)
            XCTAssertNil(owned.artworkSourceAccountID(for: poster))
            let saved = try JSONDecoder().decode(MediaItem.self, from: JSONEncoder().encode(owned.sanitizingArtworkCredentials()))
            XCTAssertFalse(String(decoding: try JSONEncoder().encode(saved), as: UTF8.self).contains("CURRENT-TOKEN"))
            let warm = host.rehydratedPersistedArtwork(host.resolvedUniversalWatchlistItems(candidates: [saved]))
            let signed = try XCTUnwrap(provider.reauthenticatedImageURL(local, maxWidth: 500))
            XCTAssertEqual(warm.first?.artworkReferences(for: .poster), [.remote(signed), .remote(poster)])
            host.profiles.setActiveAccountIDs([], for: host.profiles.activeProfileID)
            host.accountsProviders.reloadAccounts()
            XCTAssertEqual(host.resolvedUniversalWatchlistItems(candidates: [cold]).first?.posterURL, poster)
        }
    }

    func testBatchMatchesIndependentRehydrationAcrossAccountsSizesAndProvenance() async throws {
        for kind in [ProviderKind.plex, .jellyfin, .emby] {
            let host = try await UniversalWatchlistHostDouble(providerKind: kind)
            var secondAccount = try XCTUnwrap(host.accountsProviders.accounts.first)
            secondAccount.id = "second"
            secondAccount.userID = "second-user"
            try host.accountsProviders.accountStore.add(secondAccount, token: "SECOND-TOKEN")
            host.profiles.setActiveAccountIDs(["acct", "second"], for: host.profiles.activeProfileID)
            host.accountsProviders.reloadAccounts()
            let provider = try XCTUnwrap(host.accountsProviders.provider(forAccountID: "acct"))
            let url = SyncURLSanitizer.sanitize(try XCTUnwrap(
                provider.imageURL(itemID: "shared", kind: .primary, maxWidth: 500)
            ))
            var first = MediaItem(
                id: "first", title: "First", kind: .movie,
                people: [MediaPerson(id: "person", name: "Person", imageURL: url)],
                posterURL: url, backdropURL: url, heroBackdropURL: url,
                artworkSelections: [.init(placement: .homeHero, references: [.remote(url)])],
                locallyValidatedPlayableSource: true, sourceAccountID: "acct"
            ).taggingArtworkSource("acct")
            var second = first
            second.id = "second"
            second.sourceAccountID = "second"
            second = second.taggingArtworkSource("second")
            var unowned = first
            unowned.locallyValidatedPlayableSource = false
            var ambiguous = first
            ambiguous.artworkSourceAccountIDsByURL = [:]
            let fixtures = [first, second, unowned, ambiguous, first, second]
            let expected = fixtures.flatMap { host.rehydratedPersistedArtwork([$0]) }

            let result = host.rehydratedPersistedArtwork(fixtures)

            XCTAssertEqual(result, expected, kind.rawValue)
            XCTAssertTrue(result[0].posterURL?.absoluteString.contains("CURRENT-TOKEN") == true)
            XCTAssertTrue(result[1].posterURL?.absoluteString.contains("SECOND-TOKEN") == true)
            XCTAssertNotEqual(result[0].posterURL, result[0].heroBackdropURL)
            for item in result.prefix(2) {
                let owner = try XCTUnwrap(item.sourceAccountID)
                let signer = try XCTUnwrap(host.accountsProviders.provider(forAccountID: owner))
                let original = try XCTUnwrap(signer.reauthenticatedImageURL(url, maxWidth: nil))
                XCTAssertEqual(item.artworkSelections.first?.references, [.remote(original)], kind.rawValue)
                XCTAssertEqual(item.artworkSourceAccountID(for: original), owner)
            }
            for item in result {
                for key in item.artworkSourceAccountIDsByURL.keys {
                    XCTAssertFalse(SyncURLSanitizer.containsCredential(try XCTUnwrap(URL(string: key))))
                }
            }

            first.people = []
            XCTAssertTrue(host.rehydratedPersistedArtwork([first])[0].people.isEmpty)
        }
    }

    func testSharedServerArtworkUsesTheAccountTokenExceptForAPendingHomeUser() async throws {
        let host = try await UniversalWatchlistHostDouble(plexAccountToken: "ACCOUNT-TOKEN")
        let url = URL(string: "https://discover.provider.plex.tv/library/metadata/title/thumb/1")!
        let item = MediaItem(id: "title", title: "Title", kind: .movie, posterURL: url, sourceAccountID: "acct")

        let signed = try XCTUnwrap(host.rehydratedPersistedArtwork([item]).first?.posterURL)
        XCTAssertTrue(signed.absoluteString.contains("ACCOUNT-TOKEN"))

        host.profiles.update(host.profiles.activeProfile.settingHomeUserBinding(
            .init(homeUserID: "child", name: "Child", requiresPIN: true), forPlexAccount: "acct"
        ))
        let pending = try XCTUnwrap(host.rehydratedPersistedArtwork([item]).first?.posterURL)
        XCTAssertFalse(pending.absoluteString.contains("TOKEN"))
    }

    func testLaterBatchUsesChangedDiscoverCredentialsAndPreservesDuplicateCredits() async throws {
        let host = try await UniversalWatchlistHostDouble()
        let url = URL(string: "https://discover.provider.plex.tv/library/metadata/person/thumb/1")!
        let item = MediaItem(
            id: "title", title: "Title", kind: .movie,
            people: [
                .init(id: "one", name: "One", imageURL: url),
                .init(id: "two", name: "Two", imageURL: url)
            ],
            posterURL: url, sourceAccountID: "acct"
        ).taggingArtworkSource("acct")
        host.plexDiscoverTokens.setToken("FIRST-DISCOVER", for: "acct")
        let first = host.rehydratedPersistedArtwork([item, item])
        host.plexDiscoverTokens.setToken("SECOND-DISCOVER", for: "acct")

        let second = host.rehydratedPersistedArtwork([item, item])

        XCTAssertTrue(first[0].posterURL?.absoluteString.contains("FIRST-DISCOVER") == true)
        XCTAssertTrue(second[0].posterURL?.absoluteString.contains("SECOND-DISCOVER") == true)
        XCTAssertEqual(second[0].people.map(\.id), ["one", "two"])
        XCTAssertEqual(second[0].people[0].imageURL, second[0].people[1].imageURL)
        XCTAssertEqual(second[0].artworkSourceAccountID(for: try XCTUnwrap(second[0].posterURL)), "acct")
    }
}
