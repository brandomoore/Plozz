import CoreModels
import Foundation
import XCTest
@testable import AppRuntime

@MainActor
final class WatchlistArtworkBatchTests: XCTestCase {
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
            for item in result {
                for key in item.artworkSourceAccountIDsByURL.keys {
                    XCTAssertFalse(SyncURLSanitizer.containsCredential(try XCTUnwrap(URL(string: key))))
                }
            }

            first.people = []
            XCTAssertTrue(host.rehydratedPersistedArtwork([first])[0].people.isEmpty)
        }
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
