import XCTest
@testable import CoreModels

final class LibraryRetargetTests: XCTestCase {
    private let plexGuid = "plex://movie/5d776b9ad0b3f4001f3a2b1d"

    /// Plex Discover can omit the external Guid array, leaving the global Plex GUID as the only
    /// identifier.
    private func watchlistRow(
        kind: MediaItemKind = .movie,
        providerIDs: [String: String]? = nil
    ) -> MediaItem {
        MediaItem(
            id: "5d776b9ad0b3f4001f3a2b1d",
            title: "Perfect Blue",
            kind: kind,
            providerIDs: providerIDs ?? ["PlexGuid": plexGuid],
            availability: .unknown,
            locallyValidatedPlayableSource: false
        )
    }

    private func ownedCopy(kind: MediaItemKind? = .movie) -> MediaSourceRef {
        MediaSourceRef(accountID: "plex-account", itemID: "51234", libraryID: "1", kind: kind)
    }

    // MARK: - The regression itself

    func testPlexGuidOnlyRowRetargetsOntoTheOwnedCopy() throws {
        let resolved = watchlistRow().retargetedToOwnedLibraryCopy(
            indexedSources: { _ in [self.ownedCopy()] }
        )
        let item = try XCTUnwrap(resolved, "a PlexGuid-only row must be able to bind to an owned copy")
        XCTAssertTrue(item.locallyValidatedPlayableSource)
        XCTAssertNil(item.availability)
        XCTAssertEqual(item.sources.first?.itemID, "51234")
    }

    func testRetargetedRowReportsAPlayableLibraryTarget() {
        XCTAssertFalse(
            watchlistRow().hasPlayableLibraryTarget(),
            "precondition: unbound, it has nothing to play"
        )
        let resolved = watchlistRow().retargetedToOwnedLibraryCopy(
            indexedSources: { _ in [self.ownedCopy()] }
        )
        XCTAssertEqual(resolved?.hasPlayableLibraryTarget(), true)
    }

    // MARK: - The guards that must NOT relax

    func testRowWithNoStrongIDRefusesToRetarget() {
        let weak = watchlistRow(providerIDs: [:])
        XCTAssertNil(weak.retargetedToOwnedLibraryCopy(indexedSources: { _ in [self.ownedCopy()] }))
    }

    func testBlankPlexGuidIsNotAStrongIdentity() {
        let blank = watchlistRow(providerIDs: ["PlexGuid": "   "])
        XCTAssertNil(blank.retargetedToOwnedLibraryCopy(indexedSources: { _ in [self.ownedCopy()] }))
    }

    func testKindMismatchedSourceIsRejected() {
        let resolved = watchlistRow().retargetedToOwnedLibraryCopy(
            indexedSources: { _ in [self.ownedCopy(kind: .series)] }
        )
        XCTAssertNil(resolved)
    }

    func testUntypedSourceIsAccepted() {
        let resolved = watchlistRow().retargetedToOwnedLibraryCopy(
            indexedSources: { _ in [self.ownedCopy(kind: nil)] }
        )
        XCTAssertNotNil(resolved)
    }

    func testOrdinaryLibraryItemIsNeverRetargeted() {
        let owned = MediaItem(
            id: "51234",
            title: "Perfect Blue",
            kind: .movie,
            providerIDs: ["PlexGuid": plexGuid]
        )
        XCTAssertNil(owned.retargetedToOwnedLibraryCopy(indexedSources: { _ in [self.ownedCopy()] }))
    }

    func testEmptyIndexLeavesTheRowAlone() {
        XCTAssertNil(watchlistRow().retargetedToOwnedLibraryCopy(indexedSources: { _ in [] }))
    }

    // MARK: - The predicate itself

    func testStrongRetargetIdentityAcceptsPlexGuidAndRealExternalIDs() {
        XCTAssertTrue(MediaItemIdentity.hasStrongRetargetIdentity(watchlistRow()))
        XCTAssertTrue(
            MediaItemIdentity.hasStrongRetargetIdentity(
                watchlistRow(providerIDs: ["Imdb": "tt0156887"])
            )
        )
        XCTAssertFalse(MediaItemIdentity.hasStrongRetargetIdentity(watchlistRow(providerIDs: [:])))
    }

    func testPredicateAgreesWithWhatTheIndexActuallyKeysBy() {
        let row = watchlistRow()
        let identities = MediaItemIdentity.identities(for: row)
        let hasExternalKey = identities.contains {
            if case .external = $0 { return true }
            return false
        }
        XCTAssertTrue(hasExternalKey, "the index keys this row by its guid…")
        XCTAssertTrue(
            MediaItemIdentity.hasStrongRetargetIdentity(row),
            "…so the retarget gate must trust the same id"
        )
    }
}
