import XCTest
@testable import CoreModels

/// The local ordering used to k-way-merge pages from many servers into one sorted
/// grid. What matters here is that it is a **total order** (so the merge is
/// stable), that unknown values sink rather than float, and that it is honest
/// about the fields it cannot reproduce.
final class MediaItemSortOrderTests: XCTestCase {
    func testPrecomputedNamesPreserveEverySortAndTieBreak() {
        let items: [MediaItem] = (0..<120).map { index in
            MediaItem(
                id: "\(index % 60)", title: ["The Amélie 2", "Amelie 10", " An Alien ", "Zodiac"][index % 4],
                kind: .movie, productionYear: index.isMultiple(of: 3) ? nil : 1990 + index % 20,
                releaseDate: index.isMultiple(of: 5) ? nil : Date(timeIntervalSince1970: Double(index % 10)),
                runtime: index.isMultiple(of: 7) ? nil : Double(index % 8) * 600,
                sourceAccountID: "\(index / 60)"
            )
        }
        for field in SortField.allCases {
            for direction in [SortDirection.ascending, .descending] {
                let sort = CoreModels.SortDescriptor(field: field, direction: direction)
                XCTAssertEqual(
                    MediaItemSortOrder.sorted(items, by: sort),
                    items.sorted { MediaItemSortOrder.isOrderedBefore($0, $1, sort: sort) },
                    "\(field) \(direction)"
                )
            }
        }
    }

    func testSavedQueryCancellationInterruptsFilteringAndSorting() {
        let items = (0..<2_000).map { item("Title \($0)") }
        for query in [
            HomeContentQuery(sort: .init(field: .name, direction: .descending)),
            HomeContentQuery(media: .movies, filters: .init(filter: .unwatched))
        ] {
            var checks = 0
            XCTAssertThrowsError(try query.applying(to: items, checkCancellation: {
                checks += 1
                if checks == 3 { throw CancellationError() }
            })) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertEqual(checks, 3)
        }
    }

    func testShelfGroupsByShowOnlyForExplicitNameSort() {
        func episode(_ id: String, _ parent: String?, _ key: String) -> MediaItem {
            MediaItem(id: id, title: id, kind: .episode, parentTitle: parent, librarySortValues: .init(sortName: key))
        }
        let items = [episode("ten", "The ’Burbs", "10"), episode("orphan", nil, "delta"),
                     episode("two", "The ’Burbs", "2"), item("Bravo")]
        let sort = CoreModels.SortDescriptor(field: .name, direction: .ascending)
        XCTAssertEqual(HomeContentQuery(sort: sort).applying(to: items).map(\.id), ["Bravo", "two", "ten", "orphan"])
        XCTAssertEqual(MediaItemSortOrder.sorted(items, by: sort).map(\.id), ["two", "ten", "Bravo", "orphan"])
        XCTAssertEqual(HomeContentQuery().applying(to: items), items)
    }

    private func item(
        _ title: String,
        year: Int? = nil,
        runtime: TimeInterval? = nil
    ) -> MediaItem {
        MediaItem(id: title, title: title, kind: .movie, productionYear: year, runtime: runtime)
    }

    private func sorted(_ items: [MediaItem], _ sort: CoreModels.SortDescriptor) -> [String] {
        items
            .sorted { MediaItemSortOrder.isOrderedBefore($0, $1, sort: sort) }
            .map(\.title)
    }

    func testOnlyLocallyReproducibleFieldsAreClaimed() {
        XCTAssertTrue(MediaItemSortOrder.supportsLocalOrdering(.name))
        XCTAssertTrue(MediaItemSortOrder.supportsLocalOrdering(.releaseDate))
        XCTAssertTrue(MediaItemSortOrder.supportsLocalOrdering(.runtime))
        XCTAssertTrue(MediaItemSortOrder.supportsLocalOrdering(.dateAdded))
        XCTAssertTrue(MediaItemSortOrder.supportsLocalOrdering(.communityRating))
        XCTAssertFalse(MediaItemSortOrder.supportsLocalOrdering(.random))
    }

    func testNameSortIgnoresCaseDiacriticsAndLeadingArticles() {
        let items = [item("The Matrix"), item("Amélie"), item("avatar"), item("Zodiac")]
        XCTAssertEqual(
            sorted(items, CoreModels.SortDescriptor(field: .name, direction: .ascending)),
            ["Amélie", "avatar", "The Matrix", "Zodiac"]
        )
    }

    func testNameSortIsNumericallyAware() {
        let items = [item("Rocky 10"), item("Rocky 2"), item("Rocky")]
        XCTAssertEqual(
            sorted(items, CoreModels.SortDescriptor(field: .name, direction: .ascending)),
            ["Rocky", "Rocky 2", "Rocky 10"]
        )
    }

    func testLeadingApostrophesSortUnderTheFollowingLetterInBothDirections() {
        for title in ["The 'Burbs", "The ’Burbs", "‘Burbs"] {
            let burbs = item(title)
            let items = [item("Delta"), burbs, item("Bravo")]
            XCTAssertEqual(sorted(items, .init(field: .name, direction: .ascending)), ["Bravo", title, "Delta"])
            XCTAssertEqual(sorted(items, .init(field: .name, direction: .descending)), ["Delta", title, "Bravo"])
            XCTAssertEqual(MediaItemSortOrder.alphabetBucket(for: burbs), "B")
        }
        XCTAssertEqual(MediaItemSortOrder.sortName(item("O'Brien")), "o'brien")
        XCTAssertEqual(MediaItemSortOrder.sortName(item("’")), "’")
        var overridden = item("The ’Burbs")
        overridden.librarySortValues = .init(sortName: "'Custom")
        XCTAssertEqual(MediaItemSortOrder.sortName(overridden), "'custom")
    }

    func testDescendingNameSortReverses() {
        let items = [item("Alien"), item("Zodiac")]
        XCTAssertEqual(
            sorted(items, CoreModels.SortDescriptor(field: .name, direction: .descending)),
            ["Zodiac", "Alien"]
        )
    }

    func testReleaseDateSortFallsBackToNameOnATie() {
        let items = [item("Zodiac", year: 2007), item("Alien", year: 2007), item("Dune", year: 2021)]
        XCTAssertEqual(
            sorted(items, CoreModels.SortDescriptor(field: .releaseDate, direction: .ascending)),
            ["Alien", "Zodiac", "Dune"]
        )
    }

    func testUnknownValuesSinkInBothDirections() {
        let items = [item("NoYear"), item("Old", year: 1980), item("New", year: 2020)]
        XCTAssertEqual(
            sorted(items, CoreModels.SortDescriptor(field: .releaseDate, direction: .ascending)).last,
            "NoYear"
        )
        XCTAssertEqual(
            sorted(items, CoreModels.SortDescriptor(field: .releaseDate, direction: .descending)).last,
            "NoYear"
        )
    }

    func testRuntimeSort() {
        let items = [
            item("Long", runtime: 10_000),
            item("Short", runtime: 60),
            item("Unknown")
        ]
        XCTAssertEqual(
            sorted(items, CoreModels.SortDescriptor(field: .runtime, direction: .ascending)),
            ["Short", "Long", "Unknown"]
        )
    }

    func testOrderIsTotalSoEqualTitlesNeverReportBothDirections() {
        let a = item("Dune", year: 2021)
        let b = item("Dune", year: 2021)
        let sort = CoreModels.SortDescriptor(field: .name, direction: .ascending)
        XCTAssertFalse(MediaItemSortOrder.isOrderedBefore(a, b, sort: sort))
        XCTAssertFalse(MediaItemSortOrder.isOrderedBefore(b, a, sort: sort))
    }
}
