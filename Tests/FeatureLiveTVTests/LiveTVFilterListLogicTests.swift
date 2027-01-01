import FeatureLiveTVCore
import XCTest
@testable import FeatureLiveTV

/// Remote-map rows L1, L2, L3, L4, L6, O1, M1, M2: what the filter list holds and in which order, what holding a row offers, where
/// move mode can go and where focus lands afterwards.
final class LiveTVFilterListLogicTests: XCTestCase {
    private func filters(_ count: Int, size: Int = 120) -> [LiveTVFilterListFilter] {
        (0..<count).map { LiveTVFilterListFilter(id: "f\($0)", name: "Filter \($0)", channelCount: size) }
    }

    private func entries(
        filters: [LiveTVFilterListFilter], selected: String? = nil, category: Bool = false, manages: Bool = true,
        myChannels: Int = 9_612, merged: Int = 12_480, query: String = ""
    ) -> [LiveTVGlassQuickMenuEntry] {
        LiveTVFilterList.entries(
            allowsManaging: manages, myChannelsCount: myChannels, mergedTotal: merged, showsTotal: true,
            filters: filters, selectedFilterID: selected, categoryIsSelected: category, query: query)
    }

    /// The search field first; Search itself is beside the heading now, not a row.
    func testTheListIsTheSearchFieldMyChannelsTheFiltersThenNewFavouriteFilter() {
        let list = entries(filters: filters(3))
        XCTAssertEqual(list.map(\.id), ["findSmartGuide", "all", "filter:f0", "filter:f1", "filter:f2", "newFilter"])
        XCTAssertEqual(list.map(\.kind), [
            .searchField, .myChannels, .favoriteFilter, .favoriteFilter, .favoriteFilter, .newFilter])
        XCTAssertEqual(list.first?.title, "Find a Smart Guide")
        XCTAssertFalse(list.contains { $0.kind == .setUpMyChannels }, "Set Up My Channels is in Settings > Live TV and My Channels' hold options, not a row")
        XCTAssertFalse(list.contains { $0.kind == .search }, "no Search row")
        XCTAssertEqual(list.first { $0.kind == .newFilter }?.glyph, .plus)
        XCTAssertFalse(list.contains { $0.kind == .tool || $0.kind == .facet }, "no tools row, no Edit Smart Guides row")
    }

    /// Settings → Live TV → Filter channels by → Provider Groups: the provider's groups replace the Smart Guides and New
    /// Smart Guide. Picking a group applies it as the category, which ticks it.
    func testProviderGroupsReplaceTheFavouriteFilters() {
        let groups = [LiveTVFilterListGroup(name: "CA| NEWS", channelCount: 42), .init(name: "US| SPORTS", channelCount: 9_612)]
        let list = LiveTVFilterList.entries(
            allowsManaging: true, myChannelsCount: 9_612, mergedTotal: 12_480, showsTotal: true,
            filters: filters(2), selectedFilterID: nil, categoryIsSelected: true,
            providerGroups: groups, selectedCategory: "US| SPORTS")
        XCTAssertEqual(list.map(\.id), ["findSmartGuide", "all", "group:CA| NEWS", "group:US| SPORTS"])
        XCTAssertEqual(list.first?.title, "Find a Group")
        XCTAssertEqual(list.map(\.count), [nil, "9.6k", "42", "9.6k"])
        XCTAssertEqual(list.filter(\.isSelected).map(\.id), ["group:US| SPORTS"])
        XCTAssertEqual(LiveTVFilterListRow(entryID: "group:US| SPORTS"), .providerGroup("US| SPORTS"))
        XCTAssertEqual(LiveTVFilterOptions.options(for: .providerGroup("US| SPORTS"), allowsManaging: true), [], "nothing to hold")
        XCTAssertEqual(LiveTVFilterList.returnFocusID(afterOpening: .providerGroup("CA| NEWS")), "group:CA| NEWS")
    }

    func testWithoutFiltersTheListIsTheFieldMyChannelsAndNewFavouriteFilter() {
        XCTAssertEqual(entries(filters: []).map(\.id), ["findSmartGuide", "all", "newFilter"])
    }

    /// The field narrows My Channels and the Smart Guides to the names holding its words (any case or accent); the field,
    /// New Smart Guide stays.
    func testTheSearchFieldNarrowsTheRowsToMatchingNames() {
        let list = entries(filters: [
            .init(id: "ca", name: "Canada", channelCount: 587), .init(id: "hx", name: "Canada · Halifax", channelCount: 22),
            .init(id: "mt", name: "Montréal", channelCount: 26), .init(id: "sp", name: "Sports", channelCount: 214)], query: "CA")
        XCTAssertEqual(list.map(\.id), ["findSmartGuide", "filter:ca", "filter:hx", "newFilter"])
        XCTAssertEqual(entries(filters: [.init(id: "mt", name: "Montréal", channelCount: 26)], query: "montreal").map(\.id),
                       ["findSmartGuide", "filter:mt", "newFilter"])
        XCTAssertEqual(entries(filters: filters(2), query: "zzz").map(\.id), ["findSmartGuide", "newFilter"])
    }

    func testAKidsProfileHasOneListAndCannotMakeFilters() {
        let list = entries(filters: filters(2), manages: false)
        XCTAssertEqual(list.map(\.id), ["all"])
        XCTAssertTrue(list[0].isSelected)
    }

    func testOneToFiftyFiltersAreAllRows() {
        for count in [1, 12, 50] {
            // The Find a Smart Guide field, My Channels, the filters, New Smart Guide.
            XCTAssertEqual(entries(filters: filters(count)).count, count + 3, "\(count) filters")
        }
    }

    /// Owner: counts are always the short form, in the list as in the heading.
    func testCountsAreAlwaysTheShortForm() {
        let list = entries(filters: [
            .init(id: "a", name: "A", channelCount: 9_612), .init(id: "b", name: "B", channelCount: 12_480),
            .init(id: "c", name: "C", channelCount: 950), .init(id: "d", name: "D", channelCount: 120_000)])
        XCTAssertEqual(list.map(\.count), [nil, "9.6k", "9.6k", "12.4k", "950", "120k", nil])
        XCTAssertEqual(list[1].focusedTotal, "12.4k", "My Channels names the merged total only while it is focused")
        XCTAssertFalse(list.contains { $0.count?.contains("9612") == true || $0.count?.contains("12480") == true })
    }

    func testOnlyTheAppliedFilterIsTicked() {
        XCTAssertEqual(entries(filters: filters(3)).filter(\.isSelected).map(\.id), ["all"], "My Channels by default")
        XCTAssertEqual(entries(filters: filters(3), selected: "f1").filter(\.isSelected).map(\.id), ["filter:f1"])
        XCTAssertTrue(entries(filters: filters(3), category: true).filter(\.isSelected).isEmpty, "a provider group ticks no row")
    }

    func testListOpensOnTheCurrentFilter() {
        let list = entries(filters: filters(5), selected: "f3")
        XCTAssertEqual(LiveTVGlassQuickMenuLayout(entries: list, headingWidth: 0).initialFocusID, "filter:f3", "G9, L1")
        XCTAssertEqual(LiveTVGlassQuickMenuLayout(entries: entries(filters: filters(5)), headingWidth: 0).initialFocusID, "all")
    }

    func testEntryIdentifiersRoundTripToRows() {
        for row in [LiveTVFilterListRow.myChannels, .filter("abc"), .newFilter, .setUpMyChannels, .search] {
            XCTAssertEqual(LiveTVFilterListRow(entryID: row.entryID), row)
        }
        XCTAssertNil(LiveTVFilterListRow(entryID: "filter:"))
        XCTAssertNil(LiveTVFilterListRow(entryID: "manage"))
    }

    // MARK: Options

    func testFilterRowsOfferEditMoveDelete() {
        XCTAssertEqual(LiveTVFilterOptions.options(for: .filter("f"), allowsManaging: true), [.edit, .move, .delete], "O1")
        XCTAssertEqual(LiveTVFilterOption.delete.entry.isDestructive, true)
        XCTAssertEqual(LiveTVFilterOption.edit.entry.icon, "pencil")
    }

    func testMyChannelsOffersOnlySetUpAndOnlyWhereChannelsAreManaged() {
        XCTAssertEqual(LiveTVFilterOptions.options(for: .myChannels, allowsManaging: true), [.setUp])
        XCTAssertEqual(LiveTVFilterOptions.options(for: .myChannels, allowsManaging: false), [])
    }

    func testNewFilterAndSearchHaveNoOptionsSoHoldDoesNothing() {
        XCTAssertEqual(LiveTVFilterOptions.options(for: .newFilter, allowsManaging: true), [])
        XCTAssertEqual(LiveTVFilterOptions.options(for: .search, allowsManaging: true), [])
    }

    // MARK: Move

    func testMoveSwapsWithTheNeighbourAndNeverGoesAboveMyChannels() {
        let order = ["a", "b", "c"]
        XCTAssertFalse(LiveTVFilterMove.canMove(.up, filterID: "a", order: order), "M1 the first filter stays under My Channels")
        XCTAssertTrue(LiveTVFilterMove.canMove(.down, filterID: "a", order: order))
        XCTAssertTrue(LiveTVFilterMove.canMove(.up, filterID: "c", order: order))
        XCTAssertFalse(LiveTVFilterMove.canMove(.down, filterID: "c", order: order), "the last cannot go below the end")
        XCTAssertFalse(LiveTVFilterMove.canMove(.up, filterID: "zzz", order: order))
        XCTAssertEqual(LiveTVFilterMove.order(after: .down, filterID: "a", in: order), ["b", "a", "c"])
        XCTAssertEqual(LiveTVFilterMove.order(after: .up, filterID: "c", in: order), ["a", "c", "b"])
        XCTAssertEqual(LiveTVFilterMove.order(after: .up, filterID: "a", in: order), order)
        XCTAssertEqual(LiveTVFilterMove.order(after: .down, filterID: "c", in: order), order)
    }

    func testASingleFilterCannotMove() {
        XCTAssertFalse(LiveTVFilterMove.canMove(.up, filterID: "a", order: ["a"]))
        XCTAssertFalse(LiveTVFilterMove.canMove(.down, filterID: "a", order: ["a"]))
    }

    // MARK: Focus after delete

    func testFocusAfterDeletingGoesToTheFilterNowInItsPlaceElseMyChannels() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(LiveTVFilterList.focusEntryID(afterDeleting: "a", filterIDs: ids), "filter:b")
        XCTAssertEqual(LiveTVFilterList.focusEntryID(afterDeleting: "b", filterIDs: ids), "filter:c")
        XCTAssertEqual(LiveTVFilterList.focusEntryID(afterDeleting: "c", filterIDs: ids), "filter:b", "the last: the one before")
        XCTAssertEqual(LiveTVFilterList.focusEntryID(afterDeleting: "a", filterIDs: ["a"]), "all")
        XCTAssertEqual(LiveTVFilterList.focusEntryID(afterDeleting: "gone", filterIDs: ids), "all")
    }

    /// iOS Edit Smart Guides: a drag becomes neighbour swaps the model applies one at a time, ending in the dragged order.
    func testDragBecomesNeighbourSwapsThatReachTheDraggedOrder() {
        let order = ["a", "b", "c", "d"]
        func apply(_ steps: [LiveTVFilterMove.Step]) -> [String] {
            steps.reduce(order) { LiveTVFilterMove.order(after: $1.direction, filterID: $1.filterID, in: $0) }
        }
        // "d" dropped before "b" (offset 1): a d b c.
        XCTAssertEqual(apply(LiveTVFilterMove.steps(from: [3], to: 1, order: order)), ["a", "d", "b", "c"])
        // "a" dropped at the end (offset 4): b c d a.
        XCTAssertEqual(apply(LiveTVFilterMove.steps(from: [0], to: 4, order: order)), ["b", "c", "d", "a"])
        // Dropped where it was: nothing to do.
        XCTAssertEqual(LiveTVFilterMove.steps(from: [2], to: 2, order: order), [])
        XCTAssertEqual(LiveTVFilterMove.steps(from: [2], to: 3, order: order), [])
        // Two rows together keep their order.
        XCTAssertEqual(apply(LiveTVFilterMove.steps(from: [2, 3], to: 0, order: order)), ["c", "d", "a", "b"])
        // A stale offset is ignored.
        XCTAssertEqual(LiveTVFilterMove.steps(from: [9], to: 0, order: order), [])
    }
}
