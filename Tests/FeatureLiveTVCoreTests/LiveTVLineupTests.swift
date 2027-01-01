import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVLineupTests: XCTestCase {
    private func channel(
        _ id: String, _ name: String, group: String?, country: String? = nil
    ) -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: Int(id.filter(\.isNumber)) ?? 0, name: name, category: group ?? "Live", symbol: "tv", accent: 0,
            source: .iptv, tagline: "", country: country, groups: group.map { [$0] })
    }

    /// An event still to come: one that has ended is dropped as a placeholder.
    private static let liveEvent: String = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "DE: Live Event (\(formatter.string(from: Date(timeIntervalSinceNow: 2 * 86_400))))"
    }()

    private var rows: [LiveTVChannel] {
        [
            channel("1", "CA EN: CTV HD", group: "CA| CANADA"),
            channel("2", "CA FR: ICI Radio-Canada", group: "CA| CANADA"),
            channel("3", "US: ESPN", group: "US| SPORTS"),
            channel("4", "UK: BBC One", group: "UK| GENERAL"),
            channel("5", "DE: Das Erste", group: "DE| GERMANY"),
            channel("6", "FR: TF1", group: "FR| FRANCE"),
            channel("7", "Ultra HD Nature", group: "Ultra HD · 24/7"),
            channel("8", "Sport On Air 1", group: "Sport On Air"),
            channel("9", "Mystery", group: nil),
            channel("10", "Late Night", group: "US| XXX Adult"),
            channel("11", Self.liveEvent, group: "DE| PPV EVENTS"),
            channel("12", "ES: Antena 3", group: "ES| SPAIN", country: "ES"),
            channel("13", "Nothing", group: "Elsewhere"),
            channel("14", "Also", group: "Elsewhere")
        ]
    }

    func testStandardLineupIsEveryCountryWithoutAdult() {
        XCTAssertTrue(LiveTVLineup.standard.includesEveryPlace)
        XCTAssertTrue(LiveTVLineup.standard.placeIDs.isEmpty)
        XCTAssertTrue(LiveTVLineup.standard.keepsFavouritesAndRecents)
        XCTAssertTrue(LiveTVLineup.standard.keepsLiveEvents)
        XCTAssertTrue(LiveTVLineup.standard.searchesLeftOut)
        XCTAssertFalse(LiveTVLineup.standard.includesAdult)
        XCTAssertTrue(LiveTVLineup.standard.removedGroupIDs.isEmpty)
    }

    func testStandardLineupLoadsEveryRowButAdult() {
        let result = LiveTVLineupFilter.apply(.standard, to: rows)
        XCTAssertEqual(result.kept.map(\.id), rows.map(\.id).filter { $0 != "10" })
        XCTAssertTrue(result.leftOut.isEmpty, "Search does not name an adult channel")
        XCTAssertEqual(result.inventory.keptCount(by: .standard), 13)
        let regional = LiveTVLineupInventory(total: 5, codeCounts: ["DE": 2], groups: [], adultCount: 0, regionCounts: ["region.asia": 3])
        XCTAssertEqual(regional.keptCount(by: .standard), 5, "rows placed only in a region count too")
    }

    func testPickingACountryNarrowsAllCountriesAndRemovingTheLastBringsThemBack() throws {
        let state = LiveTVLineupState(store: nil)
        state.record(inventory: LiveTVLineupFilter.apply(state.applied, to: rows).inventory, leftOut: [])
        func everyPlace() throws -> LiveTVLineupChip {
            try XCTUnwrap(state.sections().first { $0.kind == .countries }?.chips.first { $0.kind == .everyPlace })
        }
        XCTAssertTrue(try everyPlace().isOn)
        XCTAssertEqual(try everyPlace().count, state.inventory.codeCounts.values.reduce(0, +))
        state.togglePlace("DE")
        XCTAssertFalse(try everyPlace().isOn)
        XCTAssertTrue(state.draft.keeps(code: "DE"))
        XCTAssertFalse(state.draft.keeps(code: "CA"))
        state.togglePlace("DE")
        XCTAssertEqual(state.draft, .standard)
        XCTAssertFalse(state.hasChanges)
        state.togglePlace("CA")
        state.toggle(try everyPlace())
        XCTAssertEqual(state.draft, .standard)
        XCTAssertNil(state.sections(query: "germ").first?.chips.first { $0.kind == .everyPlace }, "a search lists countries only")
    }

    /// Lineups saved before "All countries" have no such field, and keep exactly the places they name (even none).
    func testALineupSavedWithoutTheAllCountriesFieldIsReadAsSaved() throws {
        for places in [["CA", "US", "GB"], []] {
            let saved: [String: Any] = [
                "placeIDs": places, "removedGroupIDs": ["Elsewhere"], "includesAdult": false,
                "keepsFavouritesAndRecents": true, "keepsLiveEvents": false, "searchesLeftOut": true
            ]
            let lineup = try JSONDecoder().decode(LiveTVLineup.self, from: JSONSerialization.data(withJSONObject: saved))
            XCTAssertEqual(lineup, LiveTVLineup(placeIDs: Set(places), removedGroupIDs: ["Elsewhere"], keepsLiveEvents: false))
            XCTAssertFalse(lineup.keeps(code: "DE"))
        }
        let standard = try JSONDecoder().decode(LiveTVLineup.self, from: JSONEncoder().encode(LiveTVLineup.standard))
        XCTAssertEqual(standard, .standard)
    }

    func testFilterKeepsLineupCountriesGroupsWithoutACountryAndEvents() {
        let result = LiveTVLineupFilter.apply(.canadaUSAndUK, to: rows)
        XCTAssertEqual(result.kept.map(\.id), ["1", "2", "3", "4", "7", "8", "9", "11", "13", "14"])
        XCTAssertEqual(result.leftOut.map(\.id), ["5", "6", "12"], "the adult row is left out, and Search does not name it")
    }

    func testInventoryCountsEveryRowOfTheListIncludingLeftOutCountries() {
        let inventory = LiveTVLineupFilter.apply(.canadaUSAndUK, to: rows).inventory
        XCTAssertEqual(inventory.total, 14)
        XCTAssertEqual(inventory.codeCounts["CA"], 2)
        XCTAssertEqual(inventory.codeCounts["DE"], 2)
        XCTAssertEqual(inventory.codeCounts["GB"], 1)
        XCTAssertEqual(inventory.adultCount, 1)
        XCTAssertEqual(inventory.groups.first { $0.id == "Elsewhere" }?.count, 2)
        XCTAssertEqual(inventory.groups.first { $0.id == "" }?.title, "Everything Else")
        XCTAssertEqual(inventory.keptCount(by: .canadaUSAndUK), 2 + 1 + 1 + 5, "CA 2, US 1, GB 1, groups: 7, 8, Mystery, 2 Elsewhere")
    }

    func testRemovedGroupAndLiveEventSwitch() {
        var lineup = LiveTVLineup.canadaUSAndUK
        lineup.removedGroupIDs = ["Elsewhere"]
        lineup.keepsLiveEvents = false
        let kept = LiveTVLineupFilter.apply(lineup, to: rows).kept.map(\.id)
        XCTAssertFalse(kept.contains("13"))
        XCTAssertFalse(kept.contains("11"))
        XCTAssertTrue(kept.contains("9"))
    }

    func testAGroupsCountryWinsOverANamePrefixThatIsAnotherCountryCode() {
        // "TV" is Tuvalu's ISO code, but "US| TV" is a US group.
        let rows = [channel("1", "TV: Weather Now", group: "US| TV"), channel("2", "CA EN: CTV", group: nil)]
        let result = LiveTVLineupFilter.apply(.canadaUSAndUK, to: rows)
        XCTAssertEqual(result.kept.map(\.id), ["1", "2"])
        XCTAssertEqual(result.inventory.codeCounts, ["US": 1, "CA": 1])
    }

    func testRegionAndCountryChipsAddCountries() {
        let lineup = LiveTVLineup(placeIDs: ["DE", "region.latin-america"])
        XCTAssertTrue(lineup.keeps(code: "DE"))
        XCTAssertTrue(lineup.keeps(code: "MX"))
        XCTAssertFalse(lineup.keeps(code: "CA"))
    }

    func testFavouritesStayWhateverTheirCountry() {
        let keep: Set<String> = ["scoped-6"]
        let result = LiveTVLineupFilter.apply(.canadaUSAndUK, to: rows, keepIDs: keep) { "scoped-" + $0.id }
        XCTAssertTrue(result.kept.contains { $0.id == "6" })
        XCTAssertFalse(result.kept.contains { $0.id == "5" })
        var off = LiveTVLineup.canadaUSAndUK
        off.keepsFavouritesAndRecents = false
        XCTAssertFalse(LiveTVLineupFilter.apply(off, to: rows, keepIDs: keep) { "scoped-" + $0.id }.kept.contains { $0.id == "6" })
    }

    func testAdultIsNeverLoadedUnlessIncluded() {
        let keep: Set<String> = ["10"]
        XCTAssertFalse(LiveTVLineupFilter.apply(.canadaUSAndUK, to: rows, keepIDs: keep).kept.contains { $0.id == "10" })
        var lineup = LiveTVLineup.canadaUSAndUK
        lineup.includesAdult = true
        XCTAssertTrue(LiveTVLineupFilter.apply(lineup, to: rows).kept.contains { $0.id == "10" })
    }

    func testSearchFindsALeftOutChannelByNameOnly() {
        let state = LiveTVLineupState.canadaUSAndUK()
        let result = LiveTVLineupFilter.apply(state.applied, to: rows)
        state.record(inventory: result.inventory, leftOut: result.leftOut)
        XCTAssertEqual(state.leftOutChannels(matching: "tf1").map(\.id), ["6"])
        XCTAssertTrue(state.leftOutChannels(matching: "t").isEmpty, "a single letter is not a search")
        state.toggleKeep(.searchLeftOut)
        XCTAssertTrue(state.apply())
        XCTAssertTrue(state.leftOutChannels(matching: "tf1").isEmpty)
    }

    // MARK: Sheet semantics

    private func state(store: (any LiveTVLineupStoring)? = nil) -> LiveTVLineupState {
        let state = LiveTVLineupState.canadaUSAndUK(store: store)
        state.record(inventory: LiveTVLineupFilter.apply(state.applied, to: rows).inventory, leftOut: [])
        return state
    }

    func testNothingChangesUntilApplyAndBackDiscards() {
        let state = state()
        XCTAssertFalse(state.hasChanges)
        state.togglePlace("DE")
        XCTAssertTrue(state.hasChanges)
        XCTAssertEqual(state.applied, .canadaUSAndUK)
        XCTAssertEqual(state.draftCount, state.inventory.keptCount(by: .canadaUSAndUK) + 2)
        state.discard()
        XCTAssertFalse(state.hasChanges)
        state.togglePlace("DE")
        XCTAssertTrue(state.apply())
        XCTAssertTrue(state.applied.placeIDs.contains("DE"))
        XCTAssertFalse(state.apply(), "nothing left to apply")
    }

    func testSectionsAreSortedByCountSearchableAndHideGroupsWhileSearching() {
        let state = state()
        let sections = state.sections()
        XCTAssertEqual(sections.map(\.kind), [.countries, .withoutCountry, .adult].filter { kind in sections.contains { $0.kind == kind } })
        XCTAssertEqual(sections[0].chips.first?.kind, .everyPlace, "All countries leads")
        XCTAssertEqual(sections[0].chips.first?.count, sections[0].chips.dropFirst().reduce(0) { $0 + $1.count })
        XCTAssertEqual(sections[0].chips.dropFirst().first?.count, 2)
        XCTAssertEqual(sections[0].chips.filter(\.isOn).map(\.id).sorted(), ["CA", "GB", "US"])
        XCTAssertTrue(sections.first { $0.kind == .withoutCountry }?.chips.allSatisfy(\.isOn) == true)
        let found = state.sections(query: "germ")
        XCTAssertEqual(found.map(\.kind), [.countries])
        XCTAssertEqual(found[0].chips.map(\.id), ["DE"])
        XCTAssertTrue(state.sections(query: "zzzz").isEmpty)
    }

    func testLineupIsPerProfile() throws {
        let defaults = UserDefaults(suiteName: "LiveTVLineupTests.\(UUID().uuidString)")!
        let first = LiveTVLineupState(store: LiveTVLineupStore(defaults: defaults, namespace: "alice"))
        first.togglePlace("DE")
        XCTAssertTrue(first.apply())
        let again = LiveTVLineupState(store: LiveTVLineupStore(defaults: defaults, namespace: "alice"))
        XCTAssertTrue(again.applied.placeIDs.contains("DE"))
        let other = LiveTVLineupState(store: LiveTVLineupStore(defaults: defaults, namespace: "bob"))
        XCTAssertEqual(other.applied, .standard)
    }

    /// Settings opens My Channels before anything was applied: it still counts from the list the guide last loaded, instead of
    /// "0 of 0 channels" and no countries.
    func testANeverAppliedLineupStillCountsFromTheGuidesInventory() throws {
        let defaults = UserDefaults(suiteName: "LiveTVLineupTests.\(UUID().uuidString)")!
        let inventory = LiveTVLineupInventory(total: 41_363, codeCounts: ["CA": 900, "GB": 1_895], groups: [], adultCount: 1)
        let guide = LiveTVLineupState(store: LiveTVLineupStore(defaults: defaults, namespace: "alice"))
        guide.record(inventory: inventory, leftOut: [])
        XCTAssertNil(defaults.object(forKey: "com.plozz.liveTV.lineup.alice"), "nothing applied yet")

        let settings = LiveTVLineupState(store: LiveTVLineupStore(defaults: defaults, namespace: "alice"))
        XCTAssertFalse(settings.storeFailed)
        XCTAssertEqual(settings.applied, .standard)
        XCTAssertEqual(settings.inventory, inventory)
        XCTAssertEqual(settings.totalCount, 41_363)

        // The next launch has no import result yet, and may stay offline.
        settings.record(inventory: .empty, leftOut: [])
        let relaunched = LiveTVLineupState(store: LiveTVLineupStore(defaults: defaults, namespace: "alice"))
        XCTAssertEqual(relaunched.inventory, inventory)

        let empty = LiveTVLineupState(store: LiveTVLineupStore(defaults: defaults, namespace: "bob"))
        XCTAssertEqual(empty.inventory, .empty)
    }

    func testUnreadableStoredLineupKeepsStandardAndIsNotOverwritten() {
        let defaults = UserDefaults(suiteName: "LiveTVLineupTests.\(UUID().uuidString)")!
        defaults.set("not data", forKey: "com.plozz.liveTV.lineup")
        let state = LiveTVLineupState(store: LiveTVLineupStore(defaults: defaults))
        XCTAssertTrue(state.storeFailed)
        XCTAssertEqual(state.applied, .standard)
        state.togglePlace("DE")
        XCTAssertFalse(state.apply())
        XCTAssertEqual(defaults.string(forKey: "com.plozz.liveTV.lineup"), "not data")
    }

    func testFavouriteFilterWithAMissingCountryNamesIt() {
        let state = state()
        XCTAssertNil(state.missingCountryNotice(forTagIDs: [LiveTVFilterTagCatalog.tagID("Canada")]))
        XCTAssertEqual(
            state.missingCountryNotice(forTagIDs: [LiveTVFilterTagCatalog.tagID("Germany")]),
            "Germany isn’t in My Channels — add it with Set Up My Channels")
    }

    // MARK: The import cuts before the guide, storage and tags

    func testImportNeverHandsLeftOutRowsToTheGuideOrTheCatalogue() async throws {
        let url = URL(string: "https://example.test/lineup.m3u")!
        let source = LiveTVPlaylistSource(id: "lineup", name: "lineup", playlistURL: url, guideURLs: [URL(string: "https://example.test/g.xml")!])
        let loader = SpyLoader(channels: rows)
        let imports = LiveTVImportModel(configuration: .init(playlists: [source]), loader: loader)
        let lineup = LiveTVLineupState.canadaUSAndUK()
        imports.lineupState = lineup
        let model = LiveTVModel(channels: [])
        await imports.reload(into: model)
        let submitted = Set(await loader.submitted.flatMap { $0 })
        XCTAssertEqual(submitted.count, 10, "ten of fourteen rows reach the guide")
        XCTAssertFalse(submitted.contains("DE: Das Erste"))
        XCTAssertTrue(submitted.contains(Self.liveEvent), "events stay")
        XCTAssertEqual(model.channels.count, 10, "every kept row loads")
        XCTAssertEqual(lineup.inventory.total, 14)
        XCTAssertEqual(lineup.leftOut.count, 3, "all but the adult row")
        XCTAssertFalse(model.channels.contains { $0.name.contains("Das Erste") })
    }

    func testParallelApplyWithServerDigestKeepIDsMatchesSequential() {
        let source = LiveTVServerSource(id: "srv-1", name: "Server", accountID: "acct-1", isEnabled: true)
        let prefix = source.id + "\u{1F}" + source.accountID + "\u{1F}"
        var channels: [ServerLiveTVChannel] = []
        channels.reserveCapacity(4_500)
        for index in 0..<4_500 {
            let group = index.isMultiple(of: 3) ? "DE| News" : (index.isMultiple(of: 2) ? "UK| Sport" : "US| Movies")
            let name = index.isMultiple(of: 3) ? "DE: Sender \(index)" : (index.isMultiple(of: 2) ? "UK: Channel \(index)" : "US: Network \(index)")
            channels.append(ServerLiveTVChannel(
                id: "nat-\(index)", name: name, number: "\(index + 1)", groups: [group]
            ))
        }
        // Keep two dropped DE channels via raw server-channel-<64-hex> IDs.
        let keepIDs: Set<String> = [
            LiveTVServerCatalog.channelID(source: source, nativeID: "nat-3"),
            LiveTVServerCatalog.channelID(source: source, nativeID: "nat-99")
        ]
        let lineup = LiveTVLineup(placeIDs: ["US", "GB"])
        let parallel = LiveTVLineupFilter.apply(
            lineup, to: channels, keepIDs: keepIDs,
            scopedID: { LiveTVServerCatalog.channelID(source: source, nativeID: $0.id) },
            serverKeepPrefix: prefix
        )
        // Passing serverKeepPrefix: nil forces the sequential reference path.
        let sequential = LiveTVLineupFilter.apply(
            lineup, to: channels, keepIDs: keepIDs,
            scopedID: { LiveTVServerCatalog.channelID(source: source, nativeID: $0.id) },
            serverKeepPrefix: nil
        )
        XCTAssertEqual(parallel.kept.map(\.id), sequential.kept.map(\.id))
        XCTAssertEqual(parallel.leftOut, sequential.leftOut)
        XCTAssertEqual(parallel.inventory, sequential.inventory)
        XCTAssertEqual(parallel.summary, sequential.summary)
        XCTAssertTrue(parallel.kept.contains { $0.id == "nat-3" })
        XCTAssertTrue(parallel.kept.contains { $0.id == "nat-99" })
        XCTAssertEqual(parallel.summary.keptAlways, 2)
    }

    func testExplicitIsAdultFlagClassifiesAsAdultAndExcludesChannelWhenAdultOff() throws {
        let adultServerChannel = ServerLiveTVChannel(
            id: "555", name: "Playboy TV", number: "10", isAdult: true, groups: ["Entertainment"]
        )
        let normalServerChannel = ServerLiveTVChannel(
            id: "556", name: "Discovery", number: "11", isAdult: false, groups: ["Entertainment"]
        )

        var classifier = LiveTVLineupClassifier()
        XCTAssertEqual(classifier.placement(of: adultServerChannel), .adult)
        XCTAssertEqual(classifier.placement(of: normalServerChannel), .group("Entertainment"))

        let offLineup = LiveTVLineup(placeIDs: [], includesAdult: false, includesEveryPlace: true)
        let filteredOff = LiveTVLineupFilter.apply(offLineup, to: [adultServerChannel, normalServerChannel])
        XCTAssertEqual(filteredOff.kept.map(\.id), ["556"])
        XCTAssertEqual(filteredOff.inventory.adultCount, 1)
        XCTAssertTrue(filteredOff.leftOut.isEmpty)

        let onLineup = LiveTVLineup(placeIDs: [], includesAdult: true, includesEveryPlace: true)
        let filteredOn = LiveTVLineupFilter.apply(onLineup, to: [adultServerChannel, normalServerChannel])
        XCTAssertEqual(filteredOn.kept.map(\.id), ["555", "556"])

        let source = LiveTVServerSource(id: "srv-iptv", name: "IPTV", accountID: "acct-1", isEnabled: true)
        let context = LiveTVAuthorizedServerProvider(
            accountID: "acct-1", authorizationID: "auth-1", kind: .iptv, provider: AdultStubServerProvider()
        )
        let catalog = try LiveTVServerCatalog(source: source, context: context, channels: [adultServerChannel, normalServerChannel])
        let mappedAdult = try XCTUnwrap(catalog.channels.first { $0.name == "Playboy TV" })
        let mappedNormal = try XCTUnwrap(catalog.channels.first { $0.name == "Discovery" })
        XCTAssertTrue(mappedAdult.isAdult)
        XCTAssertFalse(mappedNormal.isAdult)
        XCTAssertEqual(classifier.placement(of: mappedAdult), .adult)
        XCTAssertEqual(catalog.withoutAdult().channels.map(\.name), ["Discovery"])

        let encoded = try JSONEncoder().encode(mappedAdult)
        let decoded = try JSONDecoder().decode(LiveTVChannel.self, from: encoded)
        XCTAssertTrue(decoded.isAdult)

        let legacyData = try XCTUnwrap(String(data: encoded, encoding: .utf8)?
            .replacingOccurrences(of: ",\"isAdult\":true", with: "")
            .replacingOccurrences(of: "\"isAdult\":true,", with: "")
            .data(using: .utf8))
        let legacyDecoded = try JSONDecoder().decode(LiveTVChannel.self, from: legacyData)
        XCTAssertFalse(legacyDecoded.isAdult)

        let lastSeenEntry = LiveTVLastSeenSnapshot.Entry(nativeID: "555", channel: mappedAdult)
        XCTAssertEqual(classifier.placement(of: lastSeenEntry), .adult)
        XCTAssertTrue(LiveTVLineupFilter.withoutAdult([lastSeenEntry]).isEmpty)
    }
}

private struct AdultStubServerProvider: ServerLiveTVProviding {
    func liveTVAvailability() async throws -> ServerLiveTVAvailability {
        .init(status: .available, channelCount: 0, supportsGuide: false)
    }
    func liveTVChannels() async throws -> [ServerLiveTVChannel] { [] }
    func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] { [] }
    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease { throw ServerLiveTVError.invalidChannel }
}

private actor SpyLoader: LiveTVSourceLoading {
    let channels: [LiveTVChannel]
    private(set) var submitted: [[String]] = []

    init(channels: [LiveTVChannel]) { self.channels = channels }

    func loadPlaylist(from url: URL) async throws -> LiveTVPlaylistImport {
        LiveTVPlaylistImport(channels: channels, entryCount: channels.count, skippedEntryCount: 0)
    }

    func loadGuide(from url: URL, channels: [LiveTVChannel], now: Date) async throws -> LiveTVGuideImport {
        submitted.append(channels.map(\.name))
        return try LiveTVXMLTVParser().parseXML(data: Data("<tv></tv>".utf8), channels: channels, now: now)
    }
}
