#if canImport(SwiftUI)
import XCTest
import CoreModels
@testable import FeatureHome

final class HomeLibraryTileTests: XCTestCase {
    private func aggregated(
        account: String,
        accountName: String,
        server: String,
        libraryID: String,
        title: String
    ) -> AggregatedLibrary {
        AggregatedLibrary(
            accountID: account,
            accountName: accountName,
            serverName: server,
            providerKind: .plex,
            library: MediaLibrary(id: libraryID, title: title, kind: .movie).taggingSource(account)
        )
    }

    func testSubtitleShowsServerWhenServersDiffer() {
        let a = aggregated(account: "a", accountName: "Bob", server: "Plex A", libraryID: "1", title: "Movies")
        let b = aggregated(account: "b", accountName: "Alice", server: "Jelly B", libraryID: "2", title: "Movies")
        let all = [a, b]
        XCTAssertEqual(HomeView.librarySubtitle(for: a, in: all), "Plex A")
        XCTAssertEqual(HomeView.librarySubtitle(for: b, in: all), "Jelly B")
    }

    func testSubtitleAddsAccountWhenServerNameIsAmbiguous() {
        let a = aggregated(account: "a", accountName: "Bob", server: "Home Server", libraryID: "1", title: "Movies")
        let b = aggregated(account: "b", accountName: "Alice", server: "Home Server", libraryID: "2", title: "Movies")
        let all = [a, b]
        XCTAssertEqual(HomeView.librarySubtitle(for: a, in: all), "Home Server · Bob")
        XCTAssertEqual(HomeView.librarySubtitle(for: b, in: all), "Home Server · Alice")
    }

    func testSubtitleFallsBackToAccountWhenServerNameMissing() {
        let a = aggregated(account: "a", accountName: "Bob", server: "", libraryID: "1", title: "Movies")
        XCTAssertEqual(HomeView.librarySubtitle(for: a, in: [a]), "Bob")
    }
}
#endif
