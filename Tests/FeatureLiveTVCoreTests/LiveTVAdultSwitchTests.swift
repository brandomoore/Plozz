import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// Adult channels are off for every profile until someone enters the Parental PIN for it.
@MainActor
final class LiveTVAdultSwitchTests: XCTestCase {
    private let pin = ParentalPIN.make(pin: "2468", iterations: 1)!
    private var profile = Profile(id: "grown-up", name: "Grown-up")
    private var defaults: UserDefaults!
    private let suite = "LiveTVAdultSwitchTests.\(UUID().uuidString)"

    override func setUp() async throws { defaults = try XCTUnwrap(UserDefaults(suiteName: suite)) }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    /// The household as it is now; a test changes it as Settings would.
    private final class Household {
        var access: LiveTVAdultAccess?
        init(_ access: LiveTVAdultAccess?) { self.access = access }
    }

    private func access(_ pin: ParentalPIN?) -> LiveTVAdultAccess { LiveTVAdultAccess(profile: profile, parentalPIN: pin) }

    private func state(_ household: Household) -> LiveTVLineupState {
        let state = LiveTVLineupState(store: LiveTVLineupStore(defaults: defaults, namespace: "grown-up"))
        state.adultAccess = { household.access }
        state.record(inventory: LiveTVLineupInventory(total: 5, codeCounts: ["CA": 3], groups: [], adultCount: 2), leftOut: [])
        return state
    }

    private func adultChip(_ state: LiveTVLineupState) -> LiveTVLineupChip? {
        state.sections().first { $0.kind == .adult }?.chips.first
    }

    private func turnedOn(_ household: Household) throws -> LiveTVLineupState {
        let state = state(household)
        XCTAssertTrue(state.turnOnAdult(parentalPIN: "2468"))
        XCTAssertTrue(state.apply())
        XCTAssertTrue(state.loadedLineup.includesAdult)
        return state
    }

    // MARK: Turning it on and off

    func testTurningOnTakesTheRightPINAndTurningOffTakesNone() throws {
        let household = Household(access(pin))
        let state = state(household)
        let off = try XCTUnwrap(adultChip(state))
        XCTAssertFalse(off.isOn, "off by default")
        state.toggle(off)
        XCTAssertFalse(state.isAdultOn, "selecting it is not enough")
        XCTAssertFalse(state.turnOnAdult(parentalPIN: "1357"))
        XCTAssertFalse(state.isAdultOn)
        XCTAssertTrue(state.turnOnAdult(parentalPIN: "2468"))
        XCTAssertEqual(state.draftCount, 5)
        XCTAssertFalse(state.loadedLineup.includesAdult, "nothing changes until Apply")
        XCTAssertTrue(state.apply())
        XCTAssertTrue(self.state(household).loadedLineup.includesAdult, "it is saved for this profile")

        state.toggle(try XCTUnwrap(adultChip(state)))
        XCTAssertTrue(state.apply())
        XCTAssertFalse(state.loadedLineup.includesAdult)
        XCTAssertNil(state.applied.adultApproval)
    }

    func testWithoutAPINItIsShownButCannotBeTurnedOn() throws {
        let state = state(Household(access(nil)))
        XCTAssertFalse(try XCTUnwrap(adultChip(state)).isOn)
        XCTAssertFalse(state.turnOnAdult(parentalPIN: "2468"))
        XCTAssertFalse(state.apply())
    }

    func testKidsProfilesNeitherSeeItNorLoadIt() throws {
        let household = Household(access(pin))
        let state = try turnedOn(household)
        profile.replaceKidsProfile(with: true)
        household.access = access(pin)
        XCTAssertNil(adultChip(state))
        XCTAssertFalse(state.loadedLineup.includesAdult)
        XCTAssertFalse(state.turnOnAdult(parentalPIN: "2468"))
        profile.replaceKidsProfile(with: false)
        household.access = access(pin)
        XCTAssertFalse(state.loadedLineup.includesAdult, "leaving Kids does not bring it back")
    }

    // MARK: When the approval no longer holds

    func testRemovingThePINTurnsItOffForGood() throws {
        let household = Household(access(pin))
        let state = try turnedOn(household)
        household.access = access(nil)
        XCTAssertFalse(state.loadedLineup.includesAdult, "off at once")
        state.removeLapsedAdult()
        XCTAssertFalse(state.applied.includesAdult)
        // The same digits again are a new PIN.
        household.access = access(ParentalPIN.make(pin: "2468", iterations: 1))
        XCTAssertFalse(self.state(household).loadedLineup.includesAdult)
        household.access = access(pin)
        XCTAssertFalse(self.state(household).loadedLineup.includesAdult, "the saved setting is off too")
    }

    func testASettingWithoutThisProfilesApprovalStaysOff() throws {
        let household = Household(access(pin))
        let store = LiveTVLineupStore(defaults: defaults, namespace: "grown-up")
        try store.save(lineup: LiveTVLineup(placeIDs: [], includesAdult: true, includesEveryPlace: true))
        XCTAssertFalse(state(household).loadedLineup.includesAdult)

        let approved = try turnedOn(household).applied
        profile = Profile(id: "someone-else", name: "Someone else")
        XCTAssertFalse(approved.allowing(access(pin)).includesAdult, "one profile's approval is not another's")
    }

    func testWhileAnotherProfileIsActiveNothingLoadsAndNothingIsWritten() throws {
        let household = Household(access(pin))
        let state = try turnedOn(household)
        household.access = nil
        XCTAssertFalse(state.loadedLineup.includesAdult)
        XCTAssertNil(adultChip(state))
        state.removeLapsedAdult()
        XCTAssertFalse(state.apply())
        household.access = access(pin)
        XCTAssertTrue(self.state(household).loadedLineup.includesAdult)
    }

    // MARK: What loads

    private let source = LiveTVPlaylistSource(
        id: "list", name: "List", playlistURL: URL(string: "https://example.test/list.m3u")!)

    private var rows: [LiveTVChannel] {
        [("one", "Harbour News", "CA| GENERAL"), ("two", "Lantern Nights", "XXX Adult")].map { id, name, group in
            LiveTVChannel(
                id: id, number: 0, name: name, category: group, symbol: "tv", accent: 0, source: .iptv, tagline: "",
                streamURL: URL(string: "https://example.test/\(id)"), groups: [group])
        }
    }

    private func names(_ model: LiveTVModel) -> [String] { model.channels.map(\.name).sorted() }

    func testAdultChannelsLoadOnlyWhileOnAndLeaveTheScreenWhenThePINGoes() async throws {
        let household = Household(access(pin))
        let lineup = state(household)
        let imports = LiveTVImportModel(
            configuration: .init(playlists: [source]), loader: AdultSwitchLoader(channels: rows))
        imports.lineupState = lineup
        let model = LiveTVModel(channels: [])
        await imports.reload(into: model)
        XCTAssertEqual(names(model), ["Harbour News"])
        XCTAssertTrue(lineup.leftOut.isEmpty, "Search does not name it")

        XCTAssertTrue(lineup.turnOnAdult(parentalPIN: "2468"))
        XCTAssertTrue(lineup.apply())
        await imports.reload(into: model)
        XCTAssertEqual(names(model), ["Harbour News", "Lantern Nights"])

        household.access = access(nil)
        imports.removeAdultChannelsUnlessAllowed(from: model)
        XCTAssertEqual(names(model), ["Harbour News"], "without waiting for a reload")
        await imports.reload(into: model)
        XCTAssertEqual(names(model), ["Harbour News"])
    }

    func testAnImportThatOutlivesTheApprovalDoesNotPublishAdultChannels() async throws {
        let household = Household(access(pin))
        let lineup = try turnedOn(household)
        let entered = expectation(description: "The list is being read")
        let loader = AdultSwitchLoader(channels: rows, entered: entered)
        let imports = LiveTVImportModel(configuration: .init(playlists: [source]), loader: loader)
        imports.lineupState = lineup
        let model = LiveTVModel(channels: [])
        let reload = Task { await imports.reload(into: model) }
        await fulfillment(of: [entered], timeout: 5)
        household.access = access(nil)
        await loader.resume()
        _ = await reload.value
        XCTAssertEqual(names(model), ["Harbour News"])
    }

    func testHomeAndSiriNeverNameAnAdultChannelEvenAfterAnEdit() async throws {
        let household = Household(access(pin))
        let lineup = try turnedOn(household)
        let configuration = LiveTVSourcesConfiguration(playlists: [source])
        let imports = LiveTVImportModel(configuration: configuration, loader: AdultSwitchLoader(channels: rows))
        imports.lineupState = lineup
        let model = LiveTVModel(channels: [])
        await imports.reload(into: model)
        let adult = try XCTUnwrap(model.channels.first { $0.name == "Lantern Nights" })
        let other = try XCTUnwrap(model.channels.first { $0.name == "Harbour News" })
        model.toggleFavorite(adult.id)
        XCTAssertTrue(model.setMetadataOverride(
            LiveTVChannelMetadataOverride(name: "Harbour Late", category: "General"), channelID: adult.id))

        let authorization = try LiveTVSourceApprovalStore(defaults: defaults, profileID: profile.id).authorization(
            context: .init(profile: profile, parentalPIN: pin, activeAccountIDs: []), configuration: configuration)
        let home = HomeLiveTVCatalogProjection.snapshot(
            model: model, imports: imports, profileID: profile.id, authorization: authorization,
            serverAuthorizationID: "current", serverProvider: { _ in nil })
        XCTAssertEqual(Set((home.recentChannels + home.channels).map(\.name)), ["Harbour News"])
        for name in ["Harbour Late", "Lantern Nights"] {
            XCTAssertTrue(HomeLiveTVCatalogProjection.spokenChannels(
                name: name, source: nil, model: model, imports: imports, profileID: profile.id, authorization: authorization,
                serverAuthorizationID: "current", serverProvider: { _ in nil }).isEmpty)
        }
        XCTAssertEqual(
            HomeLiveTVCatalogProjection.adultChannelIDs(among: [adult.id, other.id], model: model, imports: imports), [adult.id])
    }

    func testPlaylistStripsAdultChannelsWhenLineupStateIsNil() async throws {
        let imports = LiveTVImportModel(
            configuration: .init(playlists: [source]), loader: AdultSwitchLoader(channels: rows)
        )
        XCTAssertNil(imports.lineupState)
        let model = LiveTVModel(channels: [])
        await imports.reload(into: model)
        XCTAssertEqual(names(model), ["Harbour News"])
    }

    func testServerCatalogAndLastSeenStripAdultChannelsWhenLineupStateIsNil() async throws {
        let server = LiveTVServerSource(id: "srv", name: "IPTV", accountID: "acct")
        let serverChannels = [
            ServerLiveTVChannel(id: "c1", name: "Harbour News", groups: ["CA| GENERAL"]),
            ServerLiveTVChannel(id: "c2", name: "Lantern Nights", groups: ["XXX Adult"]),
            ServerLiveTVChannel(id: "c3", name: "XXX Midnight", groups: ["General"]),
        ]
        let provider = AdultServerProvider(channels: serverChannels)
        let lastSeenStore = AdultLastSeenStore()
        let adultEntryID = LiveTVServerCatalog.channelID(source: server, nativeID: "c2")
        let cleanEntryID = LiveTVServerCatalog.channelID(source: server, nativeID: "c1")
        await lastSeenStore.save(LiveTVLastSeenSnapshot(
            sources: [.init(
                sourceID: server.id, accountID: server.accountID, kind: .iptv,
                entries: [
                    .init(nativeID: "c1", channel: LiveTVChannel(
                        id: cleanEntryID, number: 1, name: "Harbour News", category: "CA| GENERAL",
                        symbol: "tv", accent: 0, source: .iptv, tagline: "",
                        configuredSourceID: server.id, groups: ["CA| GENERAL"])),
                    .init(nativeID: "c2", channel: LiveTVChannel(
                        id: adultEntryID, number: 2, name: "Lantern Nights", category: "XXX Adult",
                        symbol: "tv", accent: 1, source: .iptv, tagline: "",
                        configuredSourceID: server.id, groups: ["XXX Adult"])),
                ],
                viewerScopeID: "viewer"
            )],
            browse: .init(categories: [], categoryCounts: [:], totalCount: 2)
        ))

        let imports = LiveTVImportModel(
            configuration: .init(servers: [server]),
            serverProviderResolver: { account in
                LiveTVAuthorizedServerProvider(
                    accountID: account, authorizationID: "auth", kind: .iptv,
                    provider: provider, viewerScopeID: "viewer")
            },
            lastSeen: lastSeenStore
        )
        XCTAssertNil(imports.lineupState)
        let model = LiveTVModel(channels: [])
        await imports.restoreCachedServerCatalogs(into: model)
        XCTAssertEqual(names(model), ["Harbour News"])

        let freshModel = LiveTVModel(channels: [])
        let lastSeenImports = LiveTVImportModel(
            configuration: .init(servers: [server]),
            serverProviderResolver: { account in
                LiveTVAuthorizedServerProvider(
                    accountID: account, authorizationID: "auth", kind: .iptv,
                    provider: AdultServerProvider(channels: serverChannels, hasCached: false), viewerScopeID: "viewer")
            },
            lastSeen: lastSeenStore
        )
        await lastSeenImports.reload(into: freshModel, forceServerRefresh: false)
        XCTAssertEqual(names(freshModel), ["Harbour News"])
    }

    func testAdultNamedSavedEntriesAreHiddenFromUnavailableFavoritesAndHiddenEntriesWhenAdultIsOff() throws {
        let prefs = LiveTVPreferences(
            favoriteIDs: ["gone-adult", "gone-swim", "gone-news"],
            hiddenChannels: [
                .init(id: "hid-adult", name: "XXX Late Night"),
                .init(id: "hid-18", name: "18+ Cinema"),
                .init(id: "hid-swim", name: "Adult Swim"),
                .init(id: "hid-news", name: "CBC News"),
            ],
            favoriteOrder: ["gone-adult", "gone-swim", "gone-news"],
            favoriteChannels: [
                .init(id: "gone-adult", name: "XXX After Hours"),
                .init(id: "gone-swim", name: "Adult Swim"),
                .init(id: "gone-news", name: "CBC News"),
            ]
        )
        let store = AdultPreferencesStore(value: prefs)
        let model = LiveTVModel(channels: [], preferencesStore: store)
        XCTAssertEqual(model.unavailableFavorites.map(\.id), ["gone-swim", "gone-news"])
        XCTAssertEqual(Set(model.hiddenChannelEntries.map(\.id)), ["hid-swim", "hid-news"])

        model.allowsAdultChannels = true
        XCTAssertEqual(model.unavailableFavorites.map(\.id), ["gone-adult", "gone-swim", "gone-news"])
        XCTAssertEqual(Set(model.hiddenChannelEntries.map(\.id)), ["hid-adult", "hid-18", "hid-swim", "hid-news"])
    }
}

private final class AdultPreferencesStore: LiveTVPreferencesStoring, @unchecked Sendable {
    var value: LiveTVPreferences
    init(value: LiveTVPreferences) { self.value = value }
    func load() throws -> LiveTVPreferences { value }
    func save(_ preferences: LiveTVPreferences) throws { value = preferences }
}

private actor AdultLastSeenStore: LiveTVLastSeenStoring {
    private var snapshot: LiveTVLastSeenSnapshot?
    func load() async -> LiveTVLastSeenSnapshot? { snapshot }
    func save(_ snapshot: LiveTVLastSeenSnapshot?) async { self.snapshot = snapshot }
}

private actor AdultServerProvider: ServerLiveTVProviding {
    nonisolated let usesPerChannelLiveTVGuide = false
    private let channels: [ServerLiveTVChannel]
    private let hasCached: Bool

    init(channels: [ServerLiveTVChannel], hasCached: Bool = true) {
        self.channels = channels
        self.hasCached = hasCached
    }

    func liveTVAvailability() async throws -> ServerLiveTVAvailability {
        ServerLiveTVAvailability(status: .available, channelCount: channels.count, supportsGuide: false)
    }
    func liveTVChannels() async throws -> [ServerLiveTVChannel] { channels }
    func cachedLiveTVCatalog() async throws -> ServerLiveTVCatalogSnapshot? {
        hasCached ? ServerLiveTVCatalogSnapshot(channels: channels, supportsGuide: false) : nil
    }
    func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] { [] }
    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease {
        throw ServerLiveTVError.unsupportedPlaybackMode
    }
}

private actor AdultSwitchLoader: LiveTVSourceLoading {
    private let channels: [LiveTVChannel]
    private let entered: XCTestExpectation?
    private var waiting: CheckedContinuation<Void, Never>?

    init(channels: [LiveTVChannel], entered: XCTestExpectation? = nil) {
        self.channels = channels
        self.entered = entered
    }

    func resume() {
        waiting?.resume()
        waiting = nil
    }

    func loadPlaylist(from url: URL) async throws -> LiveTVPlaylistImport {
        if let entered {
            await withCheckedContinuation {
                waiting = $0
                entered.fulfill()
            }
        }
        return LiveTVPlaylistImport(channels: channels, entryCount: channels.count, skippedEntryCount: 0)
    }

    func loadGuide(from url: URL, channels: [LiveTVChannel], now: Date) async throws -> LiveTVGuideImport {
        throw CancellationError()
    }
}
