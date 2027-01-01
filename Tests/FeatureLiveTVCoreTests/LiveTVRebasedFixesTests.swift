import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVRebasedFixesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeChannel(
        _ id: String,
        number: Int = 1,
        name: String,
        category: String = "News",
        source: LiveTVSource = .iptv,
        configuredSourceID: String? = "src-1",
        guideID: String? = nil,
        country: String? = nil,
        groups: [String]? = nil
    ) -> LiveTVChannel {
        LiveTVChannel(
            id: id, number: number, name: name, category: category, symbol: "tv", accent: 0,
            source: source, tagline: "",
            streamURL: URL(string: "https://example.test/\(id).m3u8"),
            guideID: guideID, configuredSourceID: configuredSourceID, country: country,
            groups: groups ?? [category]
        )
    }

    // MARK: P1-2 & P1-3: Incremental window merge, revisions, per-channel hooks & genre reshuffle guard

    func testMergeProgramsWindowPreservesLineupRevisionChipCacheAndFiresPerChannelCallbacks() throws {
        let channels = [
            makeChannel("c1", number: 1, name: "CA EN: CBC News HD", category: "CA| NEWS"),
            makeChannel("c2", number: 2, name: "CA EN: CTV Drama HD", category: "CA| ENTERTAINMENT"),
            makeChannel("c3", number: 3, name: "US EN: ESPN HD", category: "US| SPORTS"),
        ]
        let model = LiveTVModel(now: now, channels: channels)
        let canadaFilter = try XCTUnwrap(model.createFavoriteFilter(tagIDs: ["canada"]))
        XCTAssertTrue(model.selectFavoriteFilter(canadaFilter.id))
        _ = model.filterTagSections(selectedTagIDs: [])
        let countPassesBefore = model.filterCountPassesOnMainActor
        let lineupBefore = model.lineupRevision
        let listingsBefore = model.listingsRevision
        let guideRevBefore = model.guideChannelsRevision

        var channelCallbackIDs: [Set<String>] = []
        var aliasCallbackIDs: [Set<String>] = []
        model.onProgramChannelsChanged = { channelCallbackIDs.append($0) }
        model.onProgramsChanged = { aliasCallbackIDs.append($0) }

        let p1 = LiveTVProgram(
            id: "p1", channelID: "c2", title: "Late Film", subtitle: "",
            start: now, end: now.addingTimeInterval(3_600),
            details: LiveTVProgramDetails(categories: ["Movie"])
        )
        let changed = try model.mergeProgramsWindow(
            [p1], replacing: ["c2"], from: now, to: now.addingTimeInterval(3_600)
        )
        XCTAssertEqual(changed, ["c2"])
        XCTAssertEqual(model.lineupRevision, lineupBefore, "scroll batches must not bump lineupRevision")
        XCTAssertGreaterThan(model.listingsRevision, listingsBefore)
        XCTAssertEqual(channelCallbackIDs, [["c2"]])
        XCTAssertEqual(aliasCallbackIDs, [["c2"]])
        XCTAssertEqual(
            model.guideChannelsRevision, guideRevBefore,
            "non-genre Smart Guide must not refresh visible rows when a channel gains a genre vote"
        )

        // A second non-genre-changing scroll batch keeps chip counts cached without main-actor recount.
        _ = model.filterTagSections(selectedTagIDs: [])
        let passesAfterGenre = model.filterCountPassesOnMainActor
        let p2 = LiveTVProgram(
            id: "p2", channelID: "c1", title: "Evening Report", subtitle: "",
            start: now, end: now.addingTimeInterval(3_600),
            details: LiveTVProgramDetails(categories: ["News"])
        )
        _ = try model.mergeProgramsWindow(
            [p2], replacing: ["c1"], from: now, to: now.addingTimeInterval(3_600)
        )
        _ = model.filterTagSections(selectedTagIDs: [])
        XCTAssertEqual(
            model.filterCountPassesOnMainActor, passesAfterGenre,
            "programme batch that does not change tag membership must not invalidate chip counts"
        )
        XCTAssertGreaterThanOrEqual(passesAfterGenre, countPassesBefore)

        // Selecting a .genre Smart Guide DOES refresh visible rows when a channel gains that genre.
        let comedyFilter = try XCTUnwrap(model.createFavoriteFilter(tagIDs: ["comedy"]))
        XCTAssertTrue(model.selectFavoriteFilter(comedyFilter.id))
        XCTAssertTrue(model.visibleChannels.isEmpty)
        let p3 = LiveTVProgram(
            id: "p3", channelID: "c2", title: "Sitcom Hour", subtitle: "",
            start: now.addingTimeInterval(3_600), end: now.addingTimeInterval(7_200),
            details: LiveTVProgramDetails(categories: ["Comedy"])
        )
        _ = try model.mergeProgramsWindow(
            [p3], replacing: ["c2"], from: now.addingTimeInterval(3_600), to: now.addingTimeInterval(7_200)
        )
        XCTAssertEqual(model.visibleChannels.map(\.id), ["c2"])
    }

    // MARK: P1-1 & P2-6: Prepared catalog without filter indexes, background index kickoff, includesLibraryChannels

    func testPrepareCatalogWithoutFilterIndexesInstallsCleanlyAndStartsBackgroundTagIndex() async throws {
        let channels = [
            makeChannel("c1", number: 1, name: "CA EN: CBC News HD", category: "CA| NEWS"),
            makeChannel("lib1", number: 2, name: "Plozz Classics", category: "Movies", source: .plozz, configuredSourceID: "lib"),
        ]
        let model = LiveTVModel(now: now, channels: [])
        XCTAssertFalse(model.includesLibraryChannels)

        await model.prepareCatalog(channels: channels, includeFilterIndexes: false)
        try model.replaceChannels(channels)

        XCTAssertEqual(model.preparedInstallCount, 1)
        XCTAssertTrue(model.includesLibraryChannels)

        let deadline = ContinuousClock.now + .seconds(3)
        while model.favoriteFilters.chipCountSnapshot() == nil, ContinuousClock.now < deadline {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(model.favoriteFilters.chipCountSnapshot())
    }

    // MARK: P1-4 & P1-5: Directory warmUp and untrusted-guide PreparedFallbackIndex parity

    func testPreparedFallbackIndexMatchesNonPreparedUntrustedGuideMatching() {
        IPTVOrgStationDirectory.warmUp()
        let guideChannels: [String: [String]] = [
            "WABC.us@HD": ["ABC 7 New York"],
            "BBC1.uk": ["BBC One"],
            "CNN.us": ["CNN"],
        ]
        let channels = [
            makeChannel("1", number: 1, name: "WABC 7 New York", guideID: "WABC.us@WABC", country: "US"),
            makeChannel("2", number: 2, name: "BBC One", guideID: "BBC1.uk", country: "GB"),
            makeChannel("3", number: 3, name: "CNN", guideID: "cnn.us", country: "US"),
        ]
        let matcher = LiveTVGuideMatcher()
        let direct = matcher.match(channels: channels, guideChannels: guideChannels, trustsGuideIDs: false)
        let fallback = LiveTVGuideMatcher.PreparedFallbackIndex(guideChannels: guideChannels)
        let prepared = matcher.match(
            channels: channels, guideChannels: guideChannels, trustsGuideIDs: false,
            spellings: fallback.spellings, fallback: fallback
        )
        XCTAssertEqual(direct, prepared)
    }

    // MARK: P1-6 & P1-7: Smart Guide search scope and combined-channel search, hiding, playback, scan & recents

    func testProgrammeSearchChannelIDsRespectsActiveSmartGuideAndSearchesMyChannelsOverride() throws {
        let channels = [
            makeChannel("ca1", number: 1, name: "CA EN: CBC News HD", category: "CA| NEWS"),
            makeChannel("us1", number: 2, name: "US EN: CNN HD", category: "US| NEWS"),
        ]
        let model = LiveTVModel(now: now, channels: channels)
        let canada = try XCTUnwrap(model.createFavoriteFilter(tagIDs: ["canada"]))
        XCTAssertTrue(model.selectFavoriteFilter(canada.id))
        XCTAssertEqual(model.programmeSearchChannelIDs, ["ca1"])

        model.searchesMyChannels = true
        XCTAssertEqual(model.programmeSearchChannelIDs, ["ca1", "us1"])
    }

    func testCombinedChannelSearchHidingPlaybackScanAndRecentlyWatched() async throws {
        let primary = makeChannel(
            "provA-cbc", number: 1, name: "CA EN: CBC News HD", category: "CA| NEWS",
            source: .iptv, configuredSourceID: "provA", guideID: "CBCNews.ca", country: "CA"
        )
        let donor = makeChannel(
            "provB-cbc", number: 2, name: "CA EN: CBC News HD", category: "CA| NEWS",
            source: .iptv, configuredSourceID: "provB", guideID: "CBCNews.ca", country: "CA"
        )
        let model = LiveTVModel(now: now, channels: [])
        model.deduplicateChannels = true
        model.providerPriority = ["provA", "provB"]
        try model.replaceChannels([primary, donor])

        XCTAssertEqual(model.channels.count, 1)
        let listedID = try XCTUnwrap(model.channels.first?.id)
        let otherID = listedID == primary.id ? donor.id : primary.id

        // P1-7: scanFilterOptions and matchingChannelIDs expand through all backing channels.
        let newsFilter = try XCTUnwrap(model.createFavoriteFilter(tagIDs: ["canada", "news"]))
        XCTAssertEqual(model.matchingChannelIDs(tagIDs: newsFilter.tagIDs), [primary.id, donor.id])
        XCTAssertEqual(model.scanFilterOptions().first?.channelIDs, [primary.id, donor.id])

        // P1-7: Recently Watched live tag maps non-primary backing channel IDs through listedChannelID.
        let recentPrefs = LiveTVPreferences(recentChannelIDs: [otherID])
        let recentModel = LiveTVModel(now: now, channels: [], preferencesStore: MixedHidePreferencesStore(value: recentPrefs))
        recentModel.deduplicateChannels = true
        recentModel.providerPriority = ["provA", "provB"]
        try recentModel.replaceChannels([primary, donor])
        let recentsFilter = try XCTUnwrap(recentModel.createFavoriteFilter(tagIDs: [LiveTVFilterTagCatalog.recentlyWatchedID]))
        XCTAssertTrue(recentModel.selectFavoriteFilter(recentsFilter.id))
        XCTAssertEqual(recentModel.visibleChannels.map(\.id), [listedID])

        // P1-6: searchPrograms expands across donor feeds, maps channelID back to listedID, and deduplicates airings.
        let jfPrimary = makeChannel(
            "jf-cbc", number: 1, name: "CBC News", category: "News",
            source: .jellyfin, configuredSourceID: "jf", guideID: "CBCNews.ca", country: "CA"
        )
        let plexDonor = makeChannel(
            "plex-cbc", number: 2, name: "CBC News", category: "News",
            source: .plex, configuredSourceID: "plex", guideID: "CBCNews.ca", country: "CA"
        )
        let searchModel = LiveTVModel(now: now, channels: [])
        searchModel.deduplicateChannels = true
        searchModel.providerPriority = ["jf", "plex"]
        try searchModel.replaceChannels([jfPrimary, plexDonor])
        XCTAssertEqual(searchModel.channels.count, 1)
        let searchListedID = try XCTUnwrap(searchModel.channels.first?.id)
        let searchOtherID = searchListedID == jfPrimary.id ? plexDonor.id : jfPrimary.id
        let donorProgram = LiveTVProgram(
            id: "prog-donor", channelID: searchOtherID, title: "National Broadcast", subtitle: "",
            start: now, end: now.addingTimeInterval(3_600)
        )
        let primaryDuplicate = LiveTVProgram(
            id: "prog-primary", channelID: searchListedID, title: "National Broadcast", subtitle: "",
            start: now, end: now.addingTimeInterval(3_600)
        )
        let donorOnly = LiveTVProgram(
            id: "prog-donor-only", channelID: searchOtherID, title: "Late Special", subtitle: "",
            start: now.addingTimeInterval(3_600), end: now.addingTimeInterval(7_200)
        )
        try searchModel.replacePrograms([donorProgram, primaryDuplicate, donorOnly])
        let imports = LiveTVImportModel()
        let range = DateInterval(start: now.addingTimeInterval(-60), duration: 3 * 3_600)
        let foundBroadcast = try await imports.searchPrograms(query: "National Broadcast", range: range, catalog: searchModel)
        XCTAssertEqual(foundBroadcast.count, 1, "duplicate airings across combined backing channels must deduplicate")
        XCTAssertEqual(foundBroadcast.first?.channelID, searchListedID)

        let foundLate = try await imports.searchPrograms(query: "Late Special", range: range, catalog: searchModel)
        XCTAssertEqual(foundLate.count, 1, "donor-only listing must still be searchable")
        XCTAssertEqual(foundLate.first?.channelID, searchListedID)

        // P1-7: Mixed manual hide on one copy + scan hide on the other hides the combined channel,
        // and playbackChannels excludes manually hidden copies.
        let prefs = LiveTVPreferences(hiddenChannels: [.init(id: listedID, name: "CBC News")])
        let store = MixedHidePreferencesStore(value: prefs)
        let mixedModel = LiveTVModel(now: now, channels: [], preferencesStore: store)
        mixedModel.deduplicateChannels = true
        mixedModel.providerPriority = ["provA", "provB"]
        try mixedModel.replaceChannels([primary, donor])
        XCTAssertFalse(mixedModel.effectiveHiddenChannelIDs.contains(listedID), "one unhidden healthy copy keeps channel visible")
        XCTAssertEqual(mixedModel.playbackChannels(for: listedID).map(\.id), [otherID])

        mixedModel.setScanHiddenChannelIDs([otherID])
        XCTAssertTrue(
            mixedModel.effectiveHiddenChannelIDs.contains(listedID),
            "hiding copy A manually and copy B via scan must hide the combined channel"
        )
    }

    // MARK: P2-3: Store namespace purge

    func testStorePurgeRemovesOnlyTargetNamespace() throws {
        let suite = "LiveTVStorePurgeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let filterA = LiveTVFavoriteFilterStore(defaults: defaults, namespace: "alice")
        let filterB = LiveTVFavoriteFilterStore(defaults: defaults, namespace: "bob")
        _ = try filterA.load(seeding: LiveTVFavoriteFilter(id: "seed-1", tagIDs: ["canada"]))
        try filterA.saveDefaultTagIDs(["canada"])
        filterA.saveSelectedFilterID("seed-1")
        try filterB.save([LiveTVFavoriteFilter(id: "b1", tagIDs: ["sports"])])

        let lineupA = LiveTVLineupStore(defaults: defaults, namespace: "alice")
        let lineupB = LiveTVLineupStore(defaults: defaults, namespace: "bob")
        try lineupA.save(lineup: LiveTVLineup(placeIDs: ["CA"]))
        try lineupA.save(inventory: LiveTVLineupInventory(total: 10, codeCounts: ["CA": 10], groups: [], adultCount: 0))
        try lineupB.save(lineup: LiveTVLineup(placeIDs: ["US"]))

        let viewA = LiveTVViewSettingsStore(defaults: defaults, namespace: "alice")
        let viewB = LiveTVViewSettingsStore(defaults: defaults, namespace: "bob")
        viewA.save(LiveTVViewSettings(sortByName: true, deduplicateChannels: false))
        viewB.save(LiveTVViewSettings(sortByName: true))

        LiveTVFavoriteFilterStore.purge(namespace: "alice", defaults: defaults)
        LiveTVLineupStore.purge(namespace: "alice", defaults: defaults)
        LiveTVViewSettingsStore.purge(namespace: "alice", defaults: defaults)

        XCTAssertEqual(try filterA.load(), [])
        XCTAssertEqual(try filterA.loadDefaultTagIDs(), [])
        XCTAssertNil(filterA.loadSelectedFilterID())
        XCTAssertEqual(try filterB.load().map(\.id), ["b1"])

        XCTAssertNil(try lineupA.load())
        XCTAssertEqual(try lineupB.load()?.lineup.placeIDs, ["US"])

        XCTAssertFalse(viewA.load().sortByName)
        XCTAssertTrue(viewA.load().deduplicateChannels)
        XCTAssertTrue(viewB.load().sortByName)
    }
}

private final class MixedHidePreferencesStore: LiveTVPreferencesStoring, @unchecked Sendable {
    var value: LiveTVPreferences
    init(value: LiveTVPreferences) { self.value = value }
    func load() throws -> LiveTVPreferences { value }
    func save(_ preferences: LiveTVPreferences) throws { value = preferences }
}
