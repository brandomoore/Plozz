import XCTest
@testable import CoreModels

final class MediaLibraryFlavorTests: XCTestCase {

    private func library(
        title: String,
        kind: MediaItemKind = .series,
        isMusic: Bool = false,
        synthesized: MediaLibrary.SynthesizedName? = nil
    ) -> MediaLibrary {
        MediaLibrary(
            id: "1",
            title: title,
            kind: kind,
            synthesizedName: synthesized,
            isMusic: isMusic
        )
    }

    func testSynthesizedNameWins() {
        XCTAssertEqual(library(title: "whatever", synthesized: .movies).flavor, .movies)
        XCTAssertEqual(library(title: "whatever", synthesized: .tvShows).flavor, .tvShows)
        XCTAssertEqual(library(title: "whatever", synthesized: .anime).flavor, .anime)
    }

    func testGenericSynthesizedNameFallsThroughToTheOtherSignals() {
        XCTAssertEqual(
            library(title: "Library", kind: .movie, synthesized: .generic).flavor,
            .movies
        )
    }

    func testBrowseFilesSynthesizedNameAlwaysUsesMixedFlavor() {
        XCTAssertEqual(
            library(
                title: "Browse Files — Anime Movies",
                kind: .folder,
                synthesized: .browseFiles
            ).flavor,
            .mixed
        )
    }

    func testMusicBeatsKind() {
        XCTAssertEqual(library(title: "Tunes", kind: .movie, isMusic: true).flavor, .music)
    }

    func testKindDecidesWhenNothingElseDoes() {
        XCTAssertEqual(library(title: "Films", kind: .movie).flavor, .movies)
        XCTAssertEqual(library(title: "Shows", kind: .series).flavor, .tvShows)
        XCTAssertEqual(library(title: "Clips", kind: .video).flavor, .photos)
        XCTAssertEqual(library(title: "Stuff", kind: .folder).flavor, .mixed)
    }

    func testAnimeIsMatchedByNameAsAWholeToken() {
        XCTAssertEqual(library(title: "Anime").flavor, .anime)
        XCTAssertEqual(library(title: "anime movies", kind: .movie).flavor, .anime)
        XCTAssertEqual(library(title: "Kids — Anime").flavor, .anime)
        XCTAssertEqual(library(title: "アニメ").flavor, .anime)
    }

    func testAnimeNameMatchDoesNotFireOnSubstrings() {
        XCTAssertEqual(library(title: "Animejo").flavor, .tvShows)
        XCTAssertEqual(library(title: "Animation", kind: .movie).flavor, .movies)
        XCTAssertEqual(library(title: "Animals").flavor, .tvShows)
    }

    func testEveryFlavorHasASymbol() {
        for flavor in MediaLibraryFlavor.allCases {
            XCTAssertFalse(flavor.symbolName.isEmpty)
        }
    }
}
