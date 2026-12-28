#if DEBUG
import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LibraryChannelAutomaticTests: XCTestCase {
    private let now = Date()
    private let reference = LibraryChannelLibrary(accountID: "account", libraryID: "library")

    private func movie(_ id: String, runtime: Double? = 100) -> MediaItem {
        var item = MediaItem(id: id, title: id, kind: .movie, runtime: runtime)
        item.libraryID = "library"
        return item
    }

    private func service(
        items: [MediaItem], store: LibraryDefinitionMemory = LibraryDefinitionMemory(),
        cache: (any LibraryChannelSnapshotStoring)? = nil,
        allowed: @escaping @MainActor @Sendable (UUID) -> Bool = { _ in true }
    ) async throws -> (LibraryChannelService, LibraryCatalogFixture, any LibraryChannelSnapshotStoring) {
        let provider = LibraryCatalogFixture(items: items)
        let cache = cache ?? LibraryChannelSnapshotStore(databaseURL: nil)
        let service = LibraryChannelService(
            profileID: "profile", store: store, snapshotStore: cache, isSourceAllowed: allowed
        )
        service.setContexts([LibraryChannelProviderContext(
            accountID: "account", authorizationID: "authorized", provider: provider, allowedLibraryIDs: ["library"]
        )])
        try await service.load()
        return (service, provider, cache)
    }

    private func currentItems(_ key: String, service: LibraryChannelService) throws -> [LibraryChannelItem] {
        let state = try service.portableState()
        let definition = try XCTUnwrap(state.definitions.first { $0.automaticKey == key })
        let snapshotID = try XCTUnwrap(definition.revisions.last?.snapshotID)
        return try XCTUnwrap(state.snapshots.first { $0.id == snapshotID }).items
    }

    func testGeneratedGuideCarriesCategoryMoodIntoPlayback() async throws {
        let items = (0..<5).map { index in
            var item = movie("m\(index)")
            item.genres = index < 4 ? ["Documentary"] : ["Comedy"]
            return item
        }
        let (service, _, _) = try await service(items: items)
        _ = try await service.refreshAutomaticChannels(at: now)
        let definition = try XCTUnwrap(service.definitions.first { $0.automaticKey == "v1/genre/documentary" })
        let channel = try XCTUnwrap(service.channels.first { $0.id == definition.catalogID })
        XCTAssertEqual(channel.plozzChannelMood, .calm)
        XCTAssertEqual(channel.playerItem(program: nil).plozzChannelMood, .calm)
        let movies = try XCTUnwrap(service.definitions.first { $0.automaticKey == "v1/movies" })
        XCTAssertEqual(service.channels.first { $0.id == movies.catalogID }?.plozzChannelMood, .cinematic)
    }

    func testCatchallsCoverAllEligibleConcreteContentWithOnePaginationPass() async throws {
        var items = (0..<501).map { movie("m\($0)") }
        for index in 0..<251 {
            var item = movie("e\(index)")
            item.kind = .episode
            item.seriesID = "series"
            items.append(item)
        }
        var series = movie("series", runtime: nil)
        series.kind = .series
        items += [series, movie("invalid", runtime: nil), movie("zero", runtime: 0), movie("nan", runtime: .nan)]
        let (service, provider, _) = try await service(items: items)
        PerformanceDiagnostics.shared.start()
        defer { PerformanceDiagnostics.shared.stop() }
        let summary = try await service.refreshAutomaticChannels(at: now)
        XCTAssertEqual(summary.channelCount, 2)
        XCTAssertEqual(summary.eligibleItemCount, 752)
        XCTAssertEqual(summary.skippedItemCount, 3)
        XCTAssertEqual(Set(try currentItems("v1/movies", service: service).map(\.itemID)),
                       Set((0..<501).map { "m\($0)" }))
        XCTAssertEqual(Set(try currentItems("v1/tv", service: service).map(\.itemID)),
                       Set((0..<251).map { "e\($0)" }))
        let queries = await provider.queries
        XCTAssertEqual(queries.filter { $0.kind == .movie }.map(\.page.startIndex), [0, 250, 500])
        XCTAssertEqual(queries.filter { $0.kind == .episode }.map(\.page.startIndex), [0, 250])
        XCTAssertEqual(queries.filter { $0.kind == .series }.count, 1)
        let details = await provider.details
        XCTAssertEqual(details, 0)
        XCTAssertTrue(try service.portableState().snapshots.flatMap(\.items).allSatisfy { $0.kind != .series })
        let snapshot = try XCTUnwrap(PerformanceDiagnostics.shared.snapshot())
        let diagnostic = try XCTUnwrap((snapshot.recent + snapshot.slow).first { $0.operation == .automaticChannels })
        XCTAssertEqual(diagnostic.operation, .automaticChannels)
        XCTAssertEqual(diagnostic.outcome, .succeeded)
        XCTAssertEqual(diagnostic.metrics.accounts, 1)
        XCTAssertEqual(diagnostic.metrics.items, items.count)
        XCTAssertEqual(diagnostic.metrics.rows, summary.channelCount)
        XCTAssertTrue(PerformanceDiagnostics.shared.snapshot()?.active.isEmpty == true)
    }

    func testReadAheadConsumesOrderedPagesAndResumesAtActualShortPageBoundary() async throws {
        let items = (0..<755).map { movie("m\($0)") }
        let provider = LibraryCatalogFixture(items: items, paging: (250, 6))
        await provider.replaceLibraries([MediaLibrary(id: "library", title: "Library", kind: .movie)])
        await provider.transformPages { page in
            var result = page
            if page.startIndex == 250 { result.items = Array(page.items.prefix(175)) }
            return result
        }
        let catalog = try await LibraryChannelAutomaticCatalog.fetch(contexts: [
            LibraryChannelProviderContext(
                accountID: "account", authorizationID: "auth", provider: provider, allowedLibraryIDs: ["library"])
        ], checkAuthorization: {})
        XCTAssertEqual(catalog.entries.map(\.item.itemID), items.map(\.id))
        XCTAssertEqual(catalog.queriedItemCount, items.count)
        let offsets = await provider.pages.map(\.startIndex)
        XCTAssertEqual(offsets.filter { $0 != 500 && $0 != 750 }, [0, 250, 425, 675])
        XCTAssertEqual(Set(offsets).count, offsets.count)
    }

    func testReadAheadRejectsChangedTotalOnBufferedPage() async throws {
        let provider = LibraryCatalogFixture(
            items: (0..<501).map { movie("m\($0)") }, paging: (250, 6))
        await provider.transformPages { page in
            var result = page
            if page.startIndex == 500 { result.totalCount += 1 }
            return result
        }
        do {
            _ = try await LibraryChannelAutomaticCatalog.fetch(contexts: [
                LibraryChannelProviderContext(
                    accountID: "account", authorizationID: "auth", provider: provider, allowedLibraryIDs: ["library"])
            ], checkAuthorization: {})
            XCTFail("A speculative page must pass the same total checks as a serial page")
        } catch {
            XCTAssertEqual(error as? LibraryChannelError, .catalogChanged)
        }
    }

    func testLibrariesShareOneReadWindowAndInheritOnlyTheirOwnSeries() async throws {
        let libraries = ["a", "b", "c"].map { MediaLibrary(id: $0, title: $0, kind: .series) }
        var items: [MediaItem] = []
        for library in libraries {
            items.append(MediaItem(id: "show", title: library.title, kind: .series,
                                   genres: [library.id], libraryID: library.id))
            for index in 0..<5 {
                items.append(MediaItem(id: "e\(index)", title: "Episode", kind: .episode,
                                       seriesID: "show", runtime: 60, libraryID: library.id))
            }
        }
        let provider = LibraryCatalogFixture(items: items, paging: (2, 4))
        await provider.replaceLibraries(libraries.reversed())
        let gate = LibraryAutomaticGate()
        let window = expectation(description: "Both libraries can start before the first series arrives")
        window.expectedFulfillmentCount = 4
        await provider.onPage { id, kind, page in
            if id != "c", page.startIndex == 0 { window.fulfill() }
            if id == "a", kind == .series { await gate.pause() }
        }
        let context = LibraryChannelProviderContext(
            accountID: "account", authorizationID: "auth", provider: provider, allowedLibraryIDs: Set(libraries.map(\.id)))
        let task = Task { try await LibraryChannelAutomaticCatalog.fetch(contexts: [context], checkAuthorization: {}) }
        await fulfillment(of: [window], timeout: 3)
        let initial = await provider.queries
        XCTAssertEqual(initial.count, 4)
        XCTAssertEqual(Set(initial.map(\.libraryID)), ["a", "b"])
        await gate.resume()
        let catalog = try await task.value
        XCTAssertEqual(catalog.entries.map(\.item.itemID), items.filter { $0.kind == .episode }.map(\.id))
        XCTAssertEqual(catalog.entries.map(\.item.seriesTitle), libraries.flatMap { Array(repeating: $0.title, count: 5) })
        XCTAssertTrue(catalog.entries.allSatisfy { $0.genres == [$0.item.library.libraryID] })
        let queries = await provider.queries
        XCTAssertEqual(queries.count, 12)
    }

    func testCappedFirstPageResumesSeriallyAcrossEmptyAndNonemptyQueries() async throws {
        let items = (0..<8).map { movie("m\($0)") }
        let provider = LibraryCatalogFixture(items: items, paging: (4, 3))
        await provider.transformPages { page in
            var result = page
            result.items = Array(page.items.prefix(2))
            return result
        }
        let context = LibraryChannelProviderContext(
            accountID: "account", authorizationID: "auth", provider: provider, allowedLibraryIDs: ["library"])
        let catalog = try await LibraryChannelAutomaticCatalog.fetch(contexts: [context], checkAuthorization: {})
        XCTAssertEqual(catalog.entries.map(\.item.itemID), items.map(\.id))
        let pages = await provider.queries.filter { $0.kind == .movie }
        XCTAssertEqual(pages.map(\.page.startIndex), [0, 2, 4, 6])
    }

    func testIndependentServersOverlapButAliasesAndAccountsOnOneOriginQueue() async throws {
        let (service, first, _) = try await service(items: [movie("first")])
        var alias = first.session
        alias.server.baseURL = try XCTUnwrap(URL(string: "https://alias.invalid"))
        let sameServer = LibraryCatalogFixture(items: [movie("alias")], session: alias)
        var peer = first.session
        peer.server.id = "peer"
        peer.server.baseURL = try XCTUnwrap(URL(string: "https://SERVER.invalid:443/subpath"))
        let sameOrigin = LibraryCatalogFixture(items: [movie("same-origin")], session: peer)
        peer.server.id = "other"
        peer.server.baseURL = try XCTUnwrap(URL(string: "https://other.invalid"))
        let other = LibraryCatalogFixture(items: [movie("other")], session: peer)
        let gate = LibraryAutomaticGate()
        let started = expectation(description: "Independent servers admitted")
        started.expectedFulfillmentCount = 2
        await first.beforeNextPage { started.fulfill(); await gate.pause() }
        await other.beforeNextPage { started.fulfill() }
        let providers = [first, sameServer, sameOrigin, other]
        service.setContexts(providers.enumerated().map { index, provider in
            .init(accountID: "account\(index)", authorizationID: "auth", provider: provider, allowedLibraryIDs: ["library"])
        }.reversed())
        let task = Task { try await service.refreshAutomaticChannels(at: now) }
        await fulfillment(of: [started], timeout: 3)
        let aliasPages = await sameServer.pages
        let peerPages = await sameOrigin.pages
        XCTAssertTrue(aliasPages.isEmpty)
        XCTAssertTrue(peerPages.isEmpty)
        await gate.resume()
        let summary = try await task.value
        XCTAssertEqual(summary.eligibleItemCount, 4)
        XCTAssertEqual(service.libraryChoices.map(\.reference.accountID), ["account0", "account1", "account2", "account3"])
    }

    func testServerCollectionDirectoryDoesNotInvalidateScannedLibraries() async throws {
        let (service, provider, _) = try await service(items: [movie("film")])
        let directory = MediaLibrary(
            id: "emby:collections", title: "Collections", kind: .collection, synthesizedName: .collections
        )
        await provider.replaceLibraries([
            MediaLibrary(id: "library", title: "Movies", kind: .movie),
            MediaLibrary(id: "42", title: "Collections", kind: .collection), directory
        ])
        service.setContexts([LibraryChannelProviderContext(
            accountID: "account", authorizationID: "authorized", provider: provider,
            allowedLibraryIDs: ["library", "42", directory.id]
        )])
        try await service.loadLibraries()
        XCTAssertEqual(service.libraryChoices.map(\.reference.libraryID), ["library", "42"])
        let result = try await service.refreshAutomaticChannels(at: now)
        XCTAssertTrue(result.unavailableSources.isEmpty)
        XCTAssertEqual(try currentItems("v1/movies", service: service).map(\.itemID), ["film"])
        let queries = await provider.queries
        XCTAssertEqual(Set(queries.map(\.libraryID)), ["library", "42"])
    }

    func testMixedLibraryAloneBuildsMovieAndEpisodeChannels() async throws {
        var episode = movie("pilot")
        episode.kind = .episode
        episode.seriesID = "show"
        var series = movie("show", runtime: nil)
        series.kind = .series
        let (service, provider, _) = try await service(items: [movie("film"), series, episode])
        await provider.replaceLibraries([MediaLibrary(id: "library", title: "Mixed", kind: .mixedLibrary)])
        let summary = try await service.refreshAutomaticChannels(at: now)
        XCTAssertEqual(summary.eligibleItemCount, 2)
        XCTAssertEqual(try currentItems("v1/movies", service: service).map(\.itemID), ["film"])
        XCTAssertEqual(try currentItems("v1/tv", service: service).map(\.itemID), ["pilot"])
    }

    func testPreparationProgressReportsActualPagesAndOrderedStages() async throws {
        let (service, _, _) = try await service(items: (0..<501).map { movie("m\($0)") })
        let records = PreparationRecords()
        _ = try await service.refreshAutomaticChannels(at: now) { records.updates.append($0) }

        let moviePages = records.updates.filter {
            $0.stage == .readingLibrary && $0.kind == .movie && $0.totalItems != nil
        }
        XCTAssertEqual(Set(moviePages.map(\.completedItems)), [250, 500, 501])
        XCTAssertTrue(moviePages.allSatisfy { $0.totalItems == 501 && $0.libraryName == "Library" })
        XCTAssertEqual(records.updates.first?.stage, .checkingServers)
        XCTAssertEqual(records.updates.last?.stage, .savingGuides)
        XCTAssertEqual(records.updates.last?.scannedItemCount, 501)
        XCTAssertGreaterThan(records.updates.last?.channelCount ?? 0, 0)
        let stages = records.updates.map { $0.stage.step }
        XCTAssertEqual(stages, stages.sorted())
    }

    func testPreparationProgressCountsDoNotFallBackWhenAnotherAccountFails() {
        let records = PreparationRecords()
        let reporter = LibraryChannelPreparationReporter { records.updates.append($0) }
        reporter.receive(.init(stage: .readingLibrary, scannedItemCount: 250), accountID: "first")
        reporter.receive(.init(stage: .checkingServers), accountID: "second")
        reporter.receive(.init(stage: .readingLibrary, scannedItemCount: 20), accountID: "second")
        XCTAssertEqual(records.updates.map(\.scannedItemCount), [250, 250, 270])
    }

    func testPreparationWaitingUsesRealLastUpdateAndResetClearsPreviousRun() {
        let progress = LibraryChannelPreparationProgress()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        progress.begin(at: start)
        XCTAssertFalse(progress.isWaiting(at: start.addingTimeInterval(14)))
        XCTAssertTrue(progress.isWaiting(at: start.addingTimeInterval(15)))
        progress.receive(.init(stage: .readingLibrary, scannedItemCount: 250), at: start.addingTimeInterval(20))
        XCTAssertFalse(progress.isWaiting(at: start.addingTimeInterval(30)))
        progress.receive(.init(stage: .buildingChannels, scannedItemCount: 250), at: start.addingTimeInterval(31))
        XCTAssertFalse(progress.isWaiting(at: start.addingTimeInterval(80)))
        progress.begin(at: start.addingTimeInterval(90))
        XCTAssertEqual(progress.update.scannedItemCount, 0)
        XCTAssertEqual(progress.update.stage, .checkingServers)
        XCTAssertEqual(progress.startedAt, start.addingTimeInterval(90))
    }

    @MainActor
    private final class PreparationRecords {
        var updates: [LibraryChannelPreparationUpdate] = []
    }

    func testCatalogueFailureOnOneAccountKeepsHealthyChannelsAndReportsTheFailedAccount() async throws {
        let (service, _, _) = try await service(items: [movie("healthy")])
        let other = LibraryCatalogFixture(items: [movie("other")])
        let healthy = LibraryCatalogFixture(items: [movie("healthy")])
        service.setContexts([
            LibraryChannelProviderContext(
                accountID: "account", authorizationID: "auth", provider: healthy, allowedLibraryIDs: ["library"]),
            LibraryChannelProviderContext(
                accountID: "offline", authorizationID: "auth", provider: other, allowedLibraryIDs: ["library"])
        ])
        await other.beforeNextPage { throw AppError.serverUnreachable }
        let result = try await service.refreshAutomaticChannels(at: now)

        XCTAssertEqual(result.eligibleItemCount, 1)
        XCTAssertEqual(result.unavailableSources.map(\.accountID), ["offline"])
        XCTAssertEqual(result.unavailableSources.first?.reason, .unreachable)
        XCTAssertEqual(try currentItems("v1/movies", service: service).map(\.itemID), ["healthy"])
        XCTAssertEqual(service.channels.count, 1)
    }

    func testUnavailableSourceRetainsItsSavedGroupsUntilDiscoveryRecovers() async throws {
        let (service, _, _) = try await service(items: [movie("saved")])
        _ = try await service.refreshAutomaticChannels(at: now)
        let before = service.definitions
        let held = try service.playbackContext(catalogID: before[0].catalogID)
        service.setContexts([])
        let result = try await service.refreshAutomaticChannels(at: now, unavailableAccountIDs: ["account"])

        XCTAssertEqual(result.eligibleItemCount, 0)
        XCTAssertEqual(service.definitions, before, "A failed connection is not deletion of its channel definitions")
        XCTAssertTrue(service.channels.isEmpty)
        XCTAssertNil(held.authorizationID)
        XCTAssertFalse(try service.portableState().snapshots.isEmpty)

        _ = try await service.refreshAutomaticChannels(at: now)
        XCTAssertTrue(service.definitions.isEmpty, "An explicitly removed source can retire its generated channels")
    }

    func testActualMetadataProducesDiverseThemesWithoutInventingKidsOrDirectors() throws {
        var entries: [LibraryChannelAutomaticCatalog.Entry] = []
        for index in 0..<80 {
            var media = movie("m\(index)")
            media.officialRating = index < 8 ? "G" : (index < 16 ? "PG" : "R")
            let item = try LibraryChannelItem(item: media, library: reference, serverID: "server", userID: "user")
            entries.append(.init(
                item: item,
                genres: index < 12 ? ["Comedy"] : (index < 24 ? ["Animation"] : ["Kids", "Family"]),
                studios: (24..<36).contains(index) ? ["Actual Studio"] : (index >= 70 ? ["COMEDY"] : []),
                directors: (36..<44).contains(index) ? ["Actual Director"] : [],
                year: (44..<56).contains(index) ? 1994 : nil
            ))
        }
        let groups = try LibraryChannelAutomaticPlanner.groups(
            catalog: LibraryChannelAutomaticCatalog(entries: entries), profileID: "profile"
        )
        let keys = Set(groups.map(\.key))
        XCTAssertTrue(keys.contains("v1/genre/comedy"))
        XCTAssertFalse(keys.contains("v1/studio/comedy"))
        XCTAssertEqual(groups.first { $0.key == "v1/decade/1990" }?.recipe.name, "1990–1999")
        XCTAssertFalse(keys.contains("v1/genre/kids"))
        XCTAssertFalse(keys.contains("v1/genre/family"))
        XCTAssertTrue(keys.contains("v1/studio/actual studio"))
        XCTAssertTrue(keys.contains("v1/director/actual director"))
        XCTAssertTrue(keys.contains("v1/kids"))
        XCTAssertTrue(keys.contains("v1/family"))
        let animation = try XCTUnwrap(groups.first { $0.key == "v1/animation" })
        XCTAssertTrue(animation.items.contains { $0.rating == "R" })
        XCTAssertTrue(try XCTUnwrap(groups.first { $0.key == "v1/kids" }).items.allSatisfy { $0.rating == "G" })
        XCTAssertTrue(try XCTUnwrap(groups.first { $0.key == "v1/family" }).items.allSatisfy { ["G", "PG"].contains($0.rating) })
        XCTAssertFalse(keys.contains(where: { $0.contains("spielberg") }))
        XCTAssertLessThanOrEqual(groups.count, 26)
    }

    func testAnimationKeepsItsKeyAndAllMatchingGenresWhenGenreRanksChange() async throws {
        var items = (0..<12).map { movie("m\($0)") }
        for index in 0..<4 { items[index].genres = ["Animation"] }
        items[4].genres = ["Anime"]
        items[5].genres = ["Animated"]
        let (service, provider, _) = try await service(items: items)
        for leadingGenre in [false, true] {
            if leadingGenre {
                for index in 6..<12 { items[index].genres = ["Comedy"] }
                await provider.replaceItems(items)
            }
            _ = try await service.refreshAutomaticChannels(at: now)
            XCTAssertFalse(service.definitions.contains { $0.automaticKey == "v1/genre/animation" })
            XCTAssertEqual(Set(try currentItems("v1/animation", service: service).map(\.itemID)),
                           Set(items.prefix(6).map(\.id)))
        }
    }

    func testGenreRankCannotTransferAnAliasLineupOrNameToAnotherChannel() async throws {
        var items = (0..<20).map { movie("m\($0)") }
        for index in 0..<6 { items[index].genres = ["Anime"] }
        for index in 6..<11 { items[index].genres = ["History"] }
        for index in 11..<17 { items[index].genres = ["Drama"] }
        for index in 11..<16 { items[index].studios = ["HISTORY"] }
        let (service, provider, _) = try await service(items: items)
        _ = try await service.refreshAutomaticChannels(at: now)
        let initial = service.definitions
        for index in 17..<20 { items[index].genres = ["History"] }
        await provider.replaceItems(items)
        _ = try await service.refreshAutomaticChannels(at: now.addingTimeInterval(10))
        for definitions in [initial, service.definitions] {
            XCTAssertEqual(Set(definitions.compactMap(\.automaticKey)),
                           ["v1/movies", "v1/animation", "v1/genre/history", "v1/genre/drama"])
        }
        let animation = try XCTUnwrap(initial.first { $0.automaticKey == "v1/animation" })
        XCTAssertEqual(service.definitions.first { $0.id == animation.id }, animation)
    }

    func testDecadeUsesEpisodeAirYearBeforeSeriesYearWithoutChangingChannelIdentity() async throws {
        var series = movie("show", runtime: nil)
        series.kind = .series
        series.productionYear = 1999
        var episode = movie("episode")
        episode.kind = .episode
        episode.seriesID = series.id
        episode.releaseDate = MediaItem.calendarDayReleaseDate(from: "2020-01-01")
        var movies = (0..<4).map { movie("m\($0)") }
        for index in movies.indices { movies[index].productionYear = index == 0 ? 2019 : 2029 }
        let items = [series, episode] + movies
        let store = LibraryDefinitionMemory()
        let (service, _, cache) = try await service(items: items, store: store)
        _ = try await service.refreshAutomaticChannels(at: now)
        let key = "v1/decade/2020"
        let channel = try XCTUnwrap(service.definitions.first { $0.automaticKey == key })
        XCTAssertEqual(Set(try currentItems(key, service: service).map(\.itemID)), ["episode", "m1", "m2", "m3"])

        let revision = try XCTUnwrap(channel.revisions.last)
        var legacy = channel
        var recipe = revision.recipe
        recipe.name = "2,020s"
        legacy.revisions = [.init(snapshotID: revision.snapshotID, recipe: recipe, epochSeconds: revision.epochSeconds)]
        try store.save([legacy])
        let (reloaded, _, _) = try await self.service(items: items, store: store, cache: cache)
        XCTAssertEqual(reloaded.channels.first?.name, "2,020s")
        _ = try await reloaded.refreshAutomaticChannels(at: now.addingTimeInterval(10))
        try await reloaded.load()
        XCTAssertEqual(reloaded.channels.first { $0.id == legacy.catalogID }?.name, "2020–2029")
        XCTAssertEqual(reloaded.definitions.first { $0.id == legacy.id }?.revisions.last?.snapshotID, revision.snapshotID)
    }

    func testSeriesGenresStudiosRatingsAndYearAreInheritedButNotDirectorCredits() async throws {
        var show = movie("show", runtime: nil)
        show.kind = .series
        show.title = "Show"
        show.genres = ["Comedy"]
        show.studios = ["Actual Network"]
        show.productionYear = 1994
        show.officialRating = "TV-G"
        show.people = [MediaPerson(id: "director", name: "Series Director", kind: "Director")]
        var episode = movie("episode")
        episode.kind = .episode
        episode.seriesID = show.id
        let provider = LibraryCatalogFixture(items: [show, episode])
        let catalog = try await LibraryChannelAutomaticCatalog.fetch(contexts: [
            LibraryChannelProviderContext(
                accountID: "account", authorizationID: "auth", provider: provider, allowedLibraryIDs: ["library"]
            )
        ], checkAuthorization: {})
        let entry = try XCTUnwrap(catalog.entries.first)
        XCTAssertEqual(entry.item.itemID, "episode")
        XCTAssertEqual(entry.item.seriesTitle, "Show")
        XCTAssertEqual(entry.genres, ["Comedy"])
        XCTAssertEqual(entry.studios, ["Actual Network"])
        XCTAssertEqual(entry.item.rating, "TV-G")
        XCTAssertEqual(entry.year, 1994)
        XCTAssertTrue(entry.directors.isEmpty)
    }

    func testUnratedAnimationAndOneTitleNichesDoNotBecomeKidsOrNicheChannels() throws {
        let entries = try (0..<12).map { index -> LibraryChannelAutomaticCatalog.Entry in
            var item = movie("e\(index)")
            item.kind = .episode
            item.seriesID = "one-show"
            return .init(
                item: try LibraryChannelItem(item: item, library: reference, serverID: "server", userID: "user"),
                genres: ["Animation"], studios: ["Studio"], directors: ["Director"], year: nil
            )
        }
        let groups = try LibraryChannelAutomaticPlanner.groups(
            catalog: LibraryChannelAutomaticCatalog(entries: entries), profileID: "profile"
        )
        XCTAssertEqual(groups.map(\.key), ["v1/tv"])
    }

    func testReorderedRefreshAndRestartPreserveIdentitiesRevisionsAndEpoch() async throws {
        let store = LibraryDefinitionMemory()
        let items = (0..<10).map { movie("m\($0)") }
        let (service, provider, cache) = try await service(items: items, store: store)
        _ = try await service.refreshAutomaticChannels(at: now)
        let before = try service.portableState()
        await provider.replaceItems(items.reversed())
        _ = try await service.refreshAutomaticChannels(at: now.addingTimeInterval(10))
        XCTAssertEqual(try service.portableState(), before)
        let reloaded = LibraryChannelService(profileID: "profile", store: store, snapshotStore: cache)
        reloaded.setContexts([LibraryChannelProviderContext(
            accountID: "account", authorizationID: "new", provider: provider, allowedLibraryIDs: ["library"]
        )])
        try await reloaded.load()
        _ = try await reloaded.refreshAutomaticChannels(at: now.addingTimeInterval(20))
        XCTAssertEqual(try reloaded.portableState(), before)
    }

    func testCachedLoadPreservesHeldAuthorityAndFrozenSchedulesWithoutCatalogQueries() async throws {
        let (service, provider, _) = try await service(items: (0..<12).map { movie("m\($0)") })
        _ = try await service.refreshAutomaticChannels(at: now)
        let definition = try XCTUnwrap(service.definitions.first)
        let programmes = try service.programmes(
            channelIDs: [definition.catalogID], from: now, to: now.addingTimeInterval(350)
        )
        let state = try service.portableState()
        let held = try service.playbackContext(catalogID: definition.catalogID)
        let authorization = held.authorizationID
        let generation = service.generation
        let queriesBefore = await provider.queries.count
        for _ in 0..<2 {
            try await service.load()
            XCTAssertEqual(service.generation, generation)
            XCTAssertEqual(held.authorizationID, authorization)
            XCTAssertEqual(try service.portableState(), state)
            XCTAssertEqual(try service.programmes(
                channelIDs: [definition.catalogID], from: now, to: now.addingTimeInterval(350)
            ), programmes)
        }
        let queriesAfter = await provider.queries.count
        XCTAssertEqual(queriesBefore, queriesAfter)
    }

    func testChangedCatalogAppendsBeyondPublishedGuideAndRemovesItemsOnlyInFuture() async throws {
        let (service, provider, _) = try await service(items: [movie("old"), movie("kept")])
        _ = try await service.refreshAutomaticChannels(at: now)
        let initial = try XCTUnwrap(service.definitions.first)
        let before = try service.programmes(
            channelIDs: [initial.catalogID], from: now, to: now.addingTimeInterval(350)
        )
        let frozenThrough = try XCTUnwrap(service.definitions.first?.publishedThrough)
        await provider.replaceItems([movie("kept"), movie("new")])
        _ = try await service.refreshAutomaticChannels(at: now.addingTimeInterval(10))
        let changed = try XCTUnwrap(service.definitions.first)
        XCTAssertEqual(changed.id, initial.id)
        XCTAssertEqual(changed.sourceID, initial.sourceID)
        XCTAssertEqual(changed.revisions.count, 2)
        XCTAssertGreaterThan(changed.revisions[1].epochSeconds, frozenThrough)
        XCTAssertEqual(try service.programmes(channelIDs: [initial.catalogID], from: now, to: now.addingTimeInterval(350)), before)
        XCTAssertEqual(Set(try currentItems("v1/movies", service: service).map(\.itemID)), ["kept", "new"])
        let future = Date(timeIntervalSince1970: Double(changed.revisions[1].epochSeconds))
        XCTAssertEqual(try service.slot(channelID: changed.id, at: future, now: now).revisionID, changed.revisions[1].id)
    }

    func testGlobalToggleRevokesHeldAutomaticPlaybackWithoutQueryingOrChangingCustoms() async throws {
        let (service, provider, _) = try await service(items: [movie("movie")])
        let preview = try await service.preview(recipe: LibraryChannelRecipe(
            name: "Custom", libraries: [reference], includesEpisodes: false
        ), at: now)
        let custom = try await service.publish(preview, at: now)
        _ = try await service.refreshAutomaticChannels(at: now)
        let automatic = try XCTUnwrap(service.definitions.first(where: \.isAutomatic))
        let held = try service.playbackContext(catalogID: automatic.catalogID)
        let customHeld = try service.playbackContext(catalogID: custom.catalogID)
        let before = await provider.queries.count
        try service.setAutomaticChannelsEnabled(false)
        XCTAssertNil(held.authorizationID)
        XCTAssertNil(held.schedule())
        XCTAssertNotNil(customHeld.authorizationID)
        XCTAssertEqual(service.definitions.first { !$0.isAutomatic }, custom)
        try service.setAutomaticChannelsEnabled(true)
        XCTAssertNotNil(held.authorizationID)
        XCTAssertEqual(service.definitions.first(where: \.isAutomatic), automatic)
        let after = await provider.queries.count
        XCTAssertEqual(before, after)
    }

    func testAutomaticDefinitionsRejectManualPreviewPublishAndDelete() async throws {
        let store = LibraryDefinitionMemory()
        let cache = LibrarySnapshotInterleavingStore()
        let (service, provider, _) = try await service(items: [movie("movie")], store: store, cache: cache)
        _ = try await service.refreshAutomaticChannels(at: now)
        let automatic = try XCTUnwrap(service.definitions.first)
        let recipe = try XCTUnwrap(automatic.revisions.last?.recipe)
        let customPreview = try await service.preview(recipe: recipe, at: now)
        let before = try service.portableState()
        let held = try service.playbackContext(catalogID: automatic.catalogID)
        let authorization = held.authorizationID
        let queriesBefore = await provider.queries.count
        do {
            _ = try await service.preview(recipe: recipe, editingChannelID: automatic.id, at: now)
            XCTFail("Automatic definitions have no manual editor")
        } catch { XCTAssertEqual(error as? LibraryChannelError, .invalidRecipe) }
        do {
            _ = try await service.publish(customPreview, editingChannelID: automatic.id, at: now)
            XCTFail("Manual publication cannot replace an automatic definition")
        } catch { XCTAssertEqual(error as? LibraryChannelError, .invalidRecipe) }
        do {
            try await service.delete(channelID: automatic.id)
            XCTFail("Only automatic refresh can retire a generated definition")
        } catch { XCTAssertEqual(error as? LibraryChannelError, .invalidRecipe) }
        let queriesAfter = await provider.queries.count
        let releases = await cache.releasedLeaseCount
        XCTAssertEqual(queriesAfter, queriesBefore)
        XCTAssertEqual(releases, 1)
        XCTAssertEqual(try service.portableState(), before)
        XCTAssertEqual(try store.load(), before.definitions)
        XCTAssertEqual(held.authorizationID, authorization)
        let custom = try await service.publish(customPreview, at: now)
        XCTAssertFalse(custom.isAutomatic)
        XCTAssertNotEqual(custom.id, automatic.id)
        XCTAssertEqual(service.definitions.first { $0.id == automatic.id }, automatic)
    }

    func testEmptyCatalogRetiresAutomaticDefinitionsWithoutDeletingCustoms() async throws {
        let (service, provider, _) = try await service(items: [movie("movie")])
        let preview = try await service.preview(recipe: LibraryChannelRecipe(name: "Custom", libraries: [reference]), at: now)
        let custom = try await service.publish(preview, at: now)
        _ = try await service.refreshAutomaticChannels(at: now)
        let automatic = try XCTUnwrap(service.definitions.first(where: \.isAutomatic))
        let held = try service.playbackContext(catalogID: automatic.catalogID)
        await provider.replaceItems([])
        let summary = try await service.refreshAutomaticChannels(at: now.addingTimeInterval(10))
        XCTAssertEqual(summary, LibraryChannelAutomaticGenerationSummary())
        XCTAssertNil(held.authorizationID)
        XCTAssertEqual(service.definitions.first { $0.id == custom.id }, custom)
        XCTAssertNil(service.definitions.first { $0.id == automatic.id })
        try service.setAutomaticChannelsEnabled(true)
        XCTAssertNil(held.authorizationID)
    }

    func testMissingSnapshotsRecoverSameIDsOnlyAfterFrozenHorizon() async throws {
        let store = LibraryDefinitionMemory()
        let (service, provider, _) = try await service(items: [movie("movie")], store: store)
        _ = try await service.refreshAutomaticChannels(at: now)
        let original = try XCTUnwrap(service.definitions.first)
        _ = try service.programmes(channelIDs: [original.catalogID], from: now, to: now.addingTimeInterval(400))
        let horizon = try XCTUnwrap(service.definitions.first?.publishedThrough)
        let fresh = LibraryChannelService(
            profileID: "profile", store: store, snapshotStore: LibraryChannelSnapshotStore(databaseURL: nil)
        )
        fresh.setContexts([LibraryChannelProviderContext(
            accountID: "account", authorizationID: "auth", provider: provider, allowedLibraryIDs: ["library"]
        )])
        try await fresh.load()
        XCTAssertEqual(fresh.issue, .snapshotUnavailable)
        _ = try await fresh.refreshAutomaticChannels(at: now.addingTimeInterval(10))
        let rebuilt = try XCTUnwrap(fresh.definitions.first)
        XCTAssertEqual(rebuilt.id, original.id)
        XCTAssertEqual(rebuilt.sourceID, original.sourceID)
        XCTAssertGreaterThan(rebuilt.revisions[0].epochSeconds, horizon)
        XCTAssertThrowsError(try fresh.slot(channelID: rebuilt.id, at: now, now: now))
        XCTAssertEqual(try fresh.slot(
            channelID: rebuilt.id, at: Date(timeIntervalSince1970: Double(rebuilt.revisions[0].epochSeconds)), now: now
        ).item.itemID, "movie")
    }

    func testEntirelyMalformedCatalogueRetainsSavedLineupAndReportsUnavailable() async throws {
        let store = LibraryDefinitionMemory()
        let (service, provider, _) = try await service(items: [movie("good")], store: store)
        _ = try await service.refreshAutomaticChannels(at: now)
        let previous = try store.load()
        await provider.replaceItems([movie("https://unsafe.invalid")])
        let result = try await service.refreshAutomaticChannels(at: now)
        XCTAssertEqual(result.eligibleItemCount, 0)
        XCTAssertEqual(result.skippedItemCount, 1)
        XCTAssertEqual(result.unavailableSources.map(\.accountID), ["account"])
        XCTAssertEqual(result.unavailableSources.first?.reason, .invalidResponse)
        XCTAssertEqual(try store.load(), previous)
        XCTAssertEqual(service.definitions, previous)
        XCTAssertTrue(service.channels.isEmpty)

        await provider.replaceItems([movie("good")])
        let recovered = try await service.refreshAutomaticChannels(at: now)
        XCTAssertTrue(recovered.unavailableSources.isEmpty)
        XCTAssertEqual(recovered.skippedItemCount, 0)
        XCTAssertEqual(service.definitions, previous)
        XCTAssertEqual(service.channels.count, 1)
    }

    func testMalformedItemsAcrossPagesDoNotDiscardHealthyCatalogue() async throws {
        var invalid = [movie(""), movie(""), movie("https://unsafe.invalid")]
        var badSource = movie("source")
        badSource.selectedVersionID = "source?token=fixture"
        invalid.append(badSource)
        var badRevision = movie("revision")
        badRevision.versions = [MediaVersion(
            id: "source", sourceMetadata: MediaSourceMetadata(sourceRevision: "invalid/revision")
        )]
        invalid.append(badRevision)
        var badSize = movie("size")
        badSize.versions = [MediaVersion(id: "source", sizeBytes: -1)]
        invalid.append(badSize)
        var badParent = movie("parent")
        badParent.seriesID = "invalid/parent"
        invalid.append(badParent)
        var badTitle = movie("title")
        badTitle.title = String(repeating: "x", count: 8_193)
        invalid.append(badTitle)
        var badRating = movie("rating")
        badRating.officialRating = String(repeating: "x", count: 513)
        invalid.append(badRating)
        let healthy = (0..<501).map { movie("good-\($0)") }
        let (service, provider, _) = try await service(
            items: [invalid[0]] + healthy + Array(invalid.dropFirst()) + [movie("duration", runtime: nil)]
        )
        let summary = try await service.refreshAutomaticChannels(at: now)
        XCTAssertEqual(summary.eligibleItemCount, healthy.count)
        XCTAssertEqual(summary.skippedItemCount, invalid.count + 1)
        XCTAssertTrue(summary.unavailableSources.isEmpty)
        XCTAssertEqual(Set(try currentItems("v1/movies", service: service).map(\.itemID)), Set(healthy.map(\.id)))
        let queries = await provider.queries
        XCTAssertEqual(queries.filter { $0.kind == .movie }.map(\.page.startIndex), [0, 250, 500])
        try service.portableState().validate()
    }

    func testSkippingMalformedItemPreservesPreviouslyPublishedPrograms() async throws {
        let (service, provider, _) = try await service(items: [movie("good"), movie("later-invalid")])
        _ = try await service.refreshAutomaticChannels(at: now)
        let channel = try XCTUnwrap(service.definitions.first)
        let from = now
        let to = now.addingTimeInterval(300)
        let programs = try service.programmes(channelIDs: [channel.catalogID], from: from, to: to)
        var invalid = movie("later-invalid")
        invalid.selectedVersionID = "invalid/source"
        await provider.replaceItems([movie("good"), invalid])
        let result = try await service.refreshAutomaticChannels(at: now.addingTimeInterval(10))
        XCTAssertEqual(result.skippedItemCount, 1)
        XCTAssertEqual(try currentItems("v1/movies", service: service).map(\.itemID), ["good"])
        XCTAssertEqual(try service.programmes(channelIDs: [channel.catalogID], from: from, to: to), programs)
    }

    func testMalformedSourceDoesNotBlockHealthySource() async throws {
        for failure in [LibraryChannelError.invalidSnapshot, .catalogChanged] {
            let (service, healthy, _) = try await service(items: [movie("healthy")])
            let malformed = LibraryCatalogFixture(items: [movie("bad")])
            service.setContexts([
                LibraryChannelProviderContext(
                    accountID: "account", authorizationID: "auth", provider: healthy, allowedLibraryIDs: ["library"]),
                LibraryChannelProviderContext(
                    accountID: "malformed", authorizationID: "auth", provider: malformed, allowedLibraryIDs: ["library"])
            ])
            await malformed.beforeNextPage { throw failure }
            let result = try await service.refreshAutomaticChannels(at: now)
            XCTAssertEqual(result.eligibleItemCount, 1)
            XCTAssertEqual(result.unavailableSources.map(\.accountID), ["malformed"])
            XCTAssertEqual(result.unavailableSources.first?.reason, .invalidResponse)
            XCTAssertEqual(try currentItems("v1/movies", service: service).map(\.itemID), ["healthy"])
        }
    }

    func testInvalidSourceIdentityFailsBeforeReadingAnyPages() async throws {
        let invalidSession = UserSession(
            server: MediaServer(id: "invalid/server", name: "Server", baseURL: URL(string: "https://server.invalid")!,
                                provider: .jellyfin),
            userID: "user", userName: "User", deviceID: "device", accessToken: "fixture"
        )
        let (service, _, _) = try await service(items: [])
        let provider = LibraryCatalogFixture(items: (0..<501).map { movie("good-\($0)") }, session: invalidSession)
        service.setContexts([LibraryChannelProviderContext(
            accountID: "account", authorizationID: "auth", provider: provider, allowedLibraryIDs: ["library"]
        )])
        let result = try await service.refreshAutomaticChannels(at: now)
        let queries = await provider.queries
        XCTAssertTrue(queries.isEmpty)
        XCTAssertEqual(result.unavailableSources.first?.reason, .invalidResponse)
        XCTAssertTrue(service.definitions.isEmpty)
    }

    func testUnexpectedMediaTypeIsSkippedButWrongLibraryDiscardsSource() async throws {
        for wrongLibrary in [false, true] {
            let (service, provider, _) = try await service(items: [movie("good"), movie("bad")])
            await provider.transformPages { page in
                var items = page.items
                if let index = items.firstIndex(where: { $0.id == "bad" }) {
                    if wrongLibrary { items[index].libraryID = "not-authorized" }
                    else { items[index].kind = .folder }
                }
                return MediaPage(items: items, startIndex: page.startIndex, totalCount: page.totalCount)
            }
            let result = try await service.refreshAutomaticChannels(at: now)
            if wrongLibrary {
                XCTAssertEqual(result.unavailableSources.first?.reason, .invalidResponse)
                XCTAssertTrue(service.definitions.isEmpty)
            } else {
                XCTAssertEqual(result.skippedItemCount, 1)
                XCTAssertTrue(result.unavailableSources.isEmpty)
                XCTAssertEqual(try currentItems("v1/movies", service: service).map(\.itemID), ["good"])
            }
        }
    }

    func testFatalLibraryErrorsAreNotConvertedIntoPartialSuccess() async throws {
        for failure in [LibraryChannelError.authorizationChanged, .catalogTooLarge, .storageFailed] {
            let store = LibraryDefinitionMemory()
            let (service, provider, _) = try await service(items: [movie("good")], store: store)
            _ = try await service.refreshAutomaticChannels(at: now)
            let previous = try store.load()
            await provider.beforeNextPage { throw failure }
            do {
                _ = try await service.refreshAutomaticChannels(at: now)
                XCTFail("Fatal failure must still abort publication")
            } catch { XCTAssertEqual(error as? LibraryChannelError, failure) }
            XCTAssertEqual(try store.load(), previous)
        }
    }

    func testLatePaginationFailureDiscardsPartialSourceButKeepsHealthyServer() async throws {
        let (service, healthy, _) = try await service(items: [movie("healthy")])
        let malformed = LibraryCatalogFixture(items: (0..<501).map { movie("partial-\($0)") })
        await malformed.transformPages { page in
            MediaPage(
                items: page.items, startIndex: page.startIndex,
                totalCount: page.startIndex > 0 ? page.totalCount + 1 : page.totalCount
            )
        }
        service.setContexts([
            LibraryChannelProviderContext(
                accountID: "account", authorizationID: "auth", provider: healthy, allowedLibraryIDs: ["library"]),
            LibraryChannelProviderContext(
                accountID: "malformed", authorizationID: "auth", provider: malformed, allowedLibraryIDs: ["library"])
        ])
        let result = try await service.refreshAutomaticChannels(at: now)
        XCTAssertEqual(result.unavailableSources.map(\.accountID), ["malformed"])
        XCTAssertEqual(result.unavailableSources.first?.reason, .invalidResponse)
        XCTAssertEqual(try currentItems("v1/movies", service: service).map(\.itemID), ["healthy"])
        let queries = await malformed.queries
        XCTAssertEqual(queries.filter { $0.kind == .movie }.map(\.page.startIndex), [0, 250])
    }

    func testAccessRevocationWinsOverMalformedResponse() async throws {
        let (service, provider, _) = try await service(items: [movie("good")])
        let gate = LibraryAutomaticGate()
        await provider.beforeNextPage {
            await gate.pause()
            throw LibraryChannelError.invalidSnapshot
        }
        let refresh = Task { try await service.refreshAutomaticChannels(at: now) }
        await gate.entered()
        service.setContexts([])
        await gate.resume()
        do {
            _ = try await refresh.value
            XCTFail("Revoked access must not become a partial success")
        } catch { XCTAssertEqual(error as? LibraryChannelError, .authorizationChanged) }
        XCTAssertTrue(service.definitions.isEmpty)
    }

    func testProviderCancellationRecordsCancelledWithoutCancellingCaller() async throws {
        let store = LibraryDefinitionMemory()
        let (service, provider, _) = try await service(items: [movie("old")], store: store)
        _ = try await service.refreshAutomaticChannels(at: now)
        let previous = try store.load()
        await provider.beforeNextPage { throw CancellationError() }
        PerformanceDiagnostics.shared.start()
        defer { PerformanceDiagnostics.shared.stop() }

        XCTAssertFalse(Task.isCancelled)
        do {
            _ = try await service.refreshAutomaticChannels(at: now.addingTimeInterval(10))
            XCTFail("A provider's cancellation must propagate to the caller.")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertFalse(Task.isCancelled)
        XCTAssertEqual(try store.load(), previous)
        XCTAssertEqual(service.definitions, previous)
        let snapshot = try XCTUnwrap(PerformanceDiagnostics.shared.snapshot())
        let records = (snapshot.recent + snapshot.slow).filter { $0.operation == .automaticChannels }
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.outcome, .cancelled)
        XCTAssertTrue(snapshot.active.isEmpty)
    }

    func testCancellationContextLossAndGlobalDisableFenceInFlightRefresh() async throws {
        for action in ["cancel", "context", "update", "disable"] {
            let store = LibraryDefinitionMemory()
            let (service, provider, _) = try await service(items: [movie("old")], store: store)
            _ = try await service.refreshAutomaticChannels(at: now)
            let gate = LibraryAutomaticGate()
            await provider.replaceItems([movie("new")])
            await provider.beforeNextPage { await gate.pause() }
            PerformanceDiagnostics.shared.start()
            defer { PerformanceDiagnostics.shared.stop() }
            let refresh = Task { try await service.refreshAutomaticChannels(at: now.addingTimeInterval(10)) }
            await gate.entered()
            switch action {
            case "cancel": refresh.cancel()
            case "context": service.setContexts([])
            case "update": service.updateContexts([])
            default: try service.setAutomaticChannelsEnabled(false)
            }
            let expected = try store.load()
            await gate.resume()
            do {
                _ = try await refresh.value
                XCTFail("Superseded refresh must not publish")
            } catch {
                if action == "cancel" { XCTAssertTrue(error is CancellationError) }
                else { XCTAssertEqual(error as? LibraryChannelError, .authorizationChanged) }
            }
            XCTAssertEqual(try store.load(), expected)
            XCTAssertEqual(service.definitions, expected)
            let snapshot = try XCTUnwrap(PerformanceDiagnostics.shared.snapshot())
            let diagnostic = try XCTUnwrap(
                (snapshot.recent + snapshot.slow).first { $0.operation == .automaticChannels }
            )
            XCTAssertEqual(
                diagnostic.outcome,
                action == "cancel" ? .cancelled : .failed
            )
            XCTAssertTrue(PerformanceDiagnostics.shared.snapshot()?.active.isEmpty == true)
        }
    }

    func testDisableFencesFirstGenerationWithNoAutomaticDefinitionsEvenWhenDisableThrows() async throws {
        for hasCustom in [false, true] {
            for failure in ["none", "storage", "cancelledCaller"] {
                let store = LibraryDefinitionMemory()
                let (service, provider, _) = try await service(items: [movie("movie")], store: store)
                var heldCustom: LibraryChannelPlaybackContext?
                if hasCustom {
                    let preview = try await service.preview(recipe: LibraryChannelRecipe(
                        name: "Custom", libraries: [reference], includesEpisodes: false
                    ), at: now)
                    let custom = try await service.publish(preview, at: now)
                    heldCustom = try service.playbackContext(catalogID: custom.catalogID)
                }
                let customAuthorization = heldCustom?.authorizationID
                let previous = try store.load()
                XCTAssertFalse(previous.contains(where: \.isAutomatic))
                let gate = LibraryAutomaticGate()
                await provider.beforeNextPage { await gate.pause() }
                let refresh = Task { try await service.refreshAutomaticChannels(at: now) }
                await gate.entered()
                let queriesBeforeDisable = await provider.queries.count
                if failure == "storage" { store.setWriteFailure(.storageFailed) }
                do {
                    if failure == "cancelledCaller" {
                        try await Task {
                            withUnsafeCurrentTask { $0?.cancel() }
                            try service.setAutomaticChannelsEnabled(false)
                        }.value
                    } else {
                        try service.setAutomaticChannelsEnabled(false)
                    }
                    XCTAssertEqual(failure, "none")
                } catch {
                    if failure == "cancelledCaller" { XCTAssertTrue(error is CancellationError) }
                    else {
                        XCTAssertEqual(failure, "storage")
                        XCTAssertEqual(error as? LibraryChannelError, .storageFailed)
                    }
                }
                await gate.resume()
                do {
                    _ = try await refresh.value
                    XCTFail("The first generation must not publish after disable")
                } catch { XCTAssertEqual(error as? LibraryChannelError, .authorizationChanged) }
                let queriesAfterDisable = await provider.queries.count
                XCTAssertEqual(queriesAfterDisable, queriesBeforeDisable)
                XCTAssertEqual(service.definitions, previous)
                XCTAssertEqual(try store.load(), previous)
                XCTAssertEqual(heldCustom?.authorizationID, customAuthorization)
            }
        }
    }

    func testStorageFailureAndConcurrentPortableCommitDoNotPublishPartialBatch() async throws {
        for failure in ["storage", "conflict"] {
            let store = LibraryDefinitionMemory()
            let cache = LibrarySnapshotInterleavingStore()
            let (service, provider, _) = try await service(items: [movie("old")], store: store, cache: cache)
            _ = try await service.refreshAutomaticChannels(at: now)
            let previous = try store.load()
            await provider.replaceItems([movie("new")])
            var remote = previous
            remote[0].isEnabled = false
            let incoming = remote
            if failure == "storage" { store.setWriteFailure(.storageFailed) }
            else { await cache.afterNextStage { try store.save(incoming) } }
            do {
                _ = try await service.refreshAutomaticChannels(at: now.addingTimeInterval(10))
                XCTFail("Failed commit must leave prior state")
            } catch {
                XCTAssertEqual(error as? LibraryChannelError, failure == "storage" ? .storageFailed : .publicationConflict)
            }
            XCTAssertEqual(service.definitions, previous)
            XCTAssertEqual(try store.load(), failure == "storage" ? previous : incoming)
            let releases = await cache.releasedLeaseCount
            XCTAssertEqual(releases, 2)
        }
    }

    func testSourceApprovalRevocationDuringStagingRejectsEntireBatch() async throws {
        let approval = LibraryAutomaticApproval()
        let store = LibraryDefinitionMemory()
        let cache = LibrarySnapshotInterleavingStore()
        let (service, provider, _) = try await service(
            items: [movie("old")], store: store, cache: cache, allowed: { _ in approval.isAllowed }
        )
        _ = try await service.refreshAutomaticChannels(at: now)
        let original = try store.load()
        await provider.replaceItems([movie("new")])
        await cache.afterNextStage { approval.revoke() }
        do {
            _ = try await service.refreshAutomaticChannels(at: now.addingTimeInterval(10))
            XCTFail("Revocation must win over staged snapshots")
        } catch { XCTAssertEqual(error as? LibraryChannelError, .authorizationChanged) }
        XCTAssertEqual(try store.load(), original)
        XCTAssertEqual(service.definitions, original)
        XCTAssertTrue(service.channels.isEmpty)
    }

    func testDuplicateProviderItemsRejectSourceWithoutChangingDurableLineup() async throws {
        let store = LibraryDefinitionMemory()
        let (service, provider, _) = try await service(items: [movie("old")], store: store)
        _ = try await service.refreshAutomaticChannels(at: now)
        let original = try store.load()
        await provider.replaceItems([movie("duplicate"), movie("duplicate")])
        let result = try await service.refreshAutomaticChannels(at: now.addingTimeInterval(10))
        XCTAssertEqual(result.unavailableSources.first?.reason, .invalidResponse)
        XCTAssertEqual(result.eligibleItemCount, 0)
        XCTAssertEqual(service.definitions, original)
        XCTAssertEqual(try store.load(), original)
    }

    func testDiscoveredLibraryLossRevokesHeldPlaybackEvenWhenPublicationFails() async throws {
        let store = LibraryDefinitionMemory()
        let (service, provider, _) = try await service(items: [movie("old")], store: store)
        var kept = movie("kept")
        kept.libraryID = "second"
        await provider.replaceItems([movie("old"), kept])
        await provider.replaceLibraries([
            MediaLibrary(id: "library", title: "Original", kind: .movie),
            MediaLibrary(id: "second", title: "Kept", kind: .movie)
        ])
        service.setContexts([LibraryChannelProviderContext(
            accountID: "account", authorizationID: "auth", provider: provider, allowedLibraryIDs: ["library", "second"]
        )])
        _ = try await service.refreshAutomaticChannels(at: now)
        let original = try store.load()
        let held = try service.playbackContext(catalogID: original[0].catalogID)
        let removed = try XCTUnwrap(currentItems("v1/movies", service: service).first { $0.library == reference })
        await provider.replaceLibraries([MediaLibrary(id: "second", title: "Kept", kind: .movie)])
        await provider.replaceItems([kept])
        store.setWriteFailure(.storageFailed)
        do {
            _ = try await service.refreshAutomaticChannels(at: now.addingTimeInterval(10))
            XCTFail("Publication should fail but permission loss must still take effect")
        } catch { XCTAssertEqual(error as? LibraryChannelError, .storageFailed) }
        XCTAssertNil(held.authorizationID)
        XCTAssertFalse(service.isAuthorized(removed))
        XCTAssertEqual(try store.load(), original)
        XCTAssertEqual(service.definitions, original)
    }

    func testAllowedLibrariesAndSourceApprovalsCannotBeBypassedByAutomaticPlanner() async throws {
        let movieSource = LibraryChannelAutomaticIdentity.sourceID(profileID: "profile", key: "v1/movies")
        let (service, provider, _) = try await service(items: [movie("allowed")], allowed: { $0 != movieSource })
        var hidden = movie("hidden")
        hidden.libraryID = "forbidden"
        await provider.replaceItems([movie("allowed"), hidden])
        await provider.replaceLibraries([
            MediaLibrary(id: "library", title: "Allowed", kind: .movie),
            MediaLibrary(id: "forbidden", title: "Forbidden", kind: .movie)
        ])
        let summary = try await service.refreshAutomaticChannels(at: now)
        XCTAssertEqual(summary.eligibleItemCount, 1)
        XCTAssertEqual(summary.channelCount, 0)
        XCTAssertTrue(service.channels.isEmpty)
        let queries = await provider.queries
        XCTAssertEqual(queries.map(\.libraryID), ["library"])
    }

    func testCatchallCapacityIsExplicitRatherThanTruncatingAuthorizedContent() throws {
        var catalog = LibraryChannelAutomaticCatalog(entries: try (0..<LibraryChannelSnapshot.maximumItems).map { index in
            LibraryChannelAutomaticCatalog.Entry(
                item: try LibraryChannelItem(item: movie("m\(index)"), library: reference, serverID: "server", userID: "user"),
                genres: [], studios: [], directors: [], year: nil
            )
        })
        let exact = try LibraryChannelAutomaticPlanner.groups(catalog: catalog, profileID: "profile")
        XCTAssertEqual(exact.first?.items.count, 50_000)
        XCTAssertEqual(Set(try XCTUnwrap(exact.first).items.map(\.itemID)).count, 50_000)
        catalog.entries.append(.init(
            item: try LibraryChannelItem(item: movie("extra"), library: reference, serverID: "server", userID: "user"),
            genres: [], studios: [], directors: [], year: nil
        ))
        XCTAssertThrowsError(try LibraryChannelAutomaticPlanner.groups(catalog: catalog, profileID: "profile")) {
            XCTAssertEqual($0 as? LibraryChannelError, .catalogTooLarge)
        }
    }

    func testAggregateSnapshotLimitIsEnforcedAtExactlyTwoHundredThousand() throws {
        let items = try (0..<50_000).map {
            try LibraryChannelItem(item: movie("m\($0)"), library: reference, serverID: "server", userID: "user")
        }
        let recipe = LibraryChannelRecipe(name: "Custom", libraries: [reference])
        var snapshots = try (0..<3).map { _ in try LibraryChannelSnapshot(items: items, createdAt: now) }
        snapshots.append(try LibraryChannelSnapshot(items: Array(items.dropLast()), createdAt: now))
        let customs = snapshots.map { snapshot in
            LibraryChannelDefinition(profileID: "profile", revisions: [
                LibraryChannelRevision(snapshotID: snapshot.id, recipe: recipe, epochSeconds: Int64(now.timeIntervalSince1970))
            ])
        }
        let one = LibraryChannelAutomaticPlanner.Group(key: "v1/movies", recipe: recipe, items: [items[0]], isCatchall: true)
        let exact = try LibraryChannelAutomaticPublication.prepare(
            groups: [one], profileID: "profile", previous: customs,
            snapshots: Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, $0) }),
            schedules: [:], blockedSourceIDs: [], now: now
        )
        XCTAssertEqual(exact.snapshots.values.reduce(0) { $0 + $1.items.count }, 200_000)
        let two = LibraryChannelAutomaticPlanner.Group(key: "v1/movies", recipe: recipe, items: Array(items.prefix(2)), isCatchall: true)
        XCTAssertThrowsError(try LibraryChannelAutomaticPublication.prepare(
            groups: [two], profileID: "profile", previous: customs,
            snapshots: Dictionary(uniqueKeysWithValues: snapshots.map { ($0.id, $0) }),
            schedules: [:], blockedSourceIDs: [], now: now
        )) { XCTAssertEqual($0 as? LibraryChannelError, .catalogTooLarge) }
    }

    func testCustomDefinitionsReserveTheirSlotsBeforeOptionalThemes() throws {
        let item = try LibraryChannelItem(item: movie("movie"), library: reference, serverID: "server", userID: "user")
        let snapshot = try LibraryChannelSnapshot(items: [item], createdAt: now)
        let recipe = LibraryChannelRecipe(name: "Custom", libraries: [reference])
        let customs = (0..<99).map { _ in
            LibraryChannelDefinition(profileID: "profile", revisions: [
                LibraryChannelRevision(snapshotID: snapshot.id, recipe: recipe, epochSeconds: Int64(now.timeIntervalSince1970))
            ])
        }
        let catchall = LibraryChannelAutomaticPlanner.Group(key: "v1/movies", recipe: recipe, items: [item], isCatchall: true)
        let theme = LibraryChannelAutomaticPlanner.Group(key: "v1/genre/comedy", recipe: recipe, items: [item], isCatchall: false)
        let publication = try LibraryChannelAutomaticPublication.prepare(
            groups: [catchall, theme], profileID: "profile", previous: customs,
            snapshots: [snapshot.id: snapshot], schedules: [:], blockedSourceIDs: [], now: now
        )
        XCTAssertEqual(publication.definitions.count, 100)
        XCTAssertEqual(publication.definitions.filter { !$0.isAutomatic }, customs)
        let required = LibraryChannelAutomaticPlanner.Group(key: "v1/tv", recipe: recipe, items: [item], isCatchall: true)
        XCTAssertThrowsError(try LibraryChannelAutomaticPublication.prepare(
            groups: [catchall, required], profileID: "profile", previous: customs,
            snapshots: [snapshot.id: snapshot], schedules: [:], blockedSourceIDs: [], now: now
        )) { XCTAssertEqual($0 as? LibraryChannelError, .catalogTooLarge) }
    }

    func testInvalidRefreshDateDoesNotQueryOrPublish() async throws {
        let (service, provider, _) = try await service(items: [movie("movie")])
        do {
            _ = try await service.refreshAutomaticChannels(at: Date(timeIntervalSince1970: .infinity))
            XCTFail("Invalid schedule epoch")
        } catch { XCTAssertEqual(error as? LibraryChannelError, .invalidSnapshot) }
        let queries = await provider.queries
        XCTAssertTrue(queries.isEmpty)
        XCTAssertTrue(service.definitions.isEmpty)
    }

    func testMetadataGroupCapIsDeterministicAcrossProviderReordering() throws {
        var policy = LibraryChannelAutomaticPlanner.Policy()
        policy.maximumMetadataGroups = 3
        policy.minimumThemeItems = 2
        let entries = try (0..<40).map { index in
            LibraryChannelAutomaticCatalog.Entry(
                item: try LibraryChannelItem(item: movie("m\(index)"), library: reference, serverID: "server", userID: "user"),
                genres: ["Genre \(index % 8)"], studios: [], directors: [], year: nil
            )
        }
        let forward = try LibraryChannelAutomaticPlanner.groups(
            catalog: LibraryChannelAutomaticCatalog(entries: entries), profileID: "profile", policy: policy
        )
        let reverse = try LibraryChannelAutomaticPlanner.groups(
            catalog: LibraryChannelAutomaticCatalog(entries: entries.reversed()), profileID: "profile", policy: policy
        )
        XCTAssertEqual(forward.map(\.key), reverse.map(\.key))
        XCTAssertEqual(forward.map { Set($0.items.map(\.id)) }, reverse.map { Set($0.items.map(\.id)) })
    }

    func testEquivalentContextUpdatesPreserveHeldPlaybackChoicesAndSchedules() async throws {
        let items = [movie("one"), movie("two")]
        let (service, provider, _) = try await service(items: items)
        let original = LibraryChannelProviderContext(
            accountID: "account", authorizationID: "authorized", provider: provider, allowedLibraryIDs: ["library"]
        )
        let unused = LibraryChannelProviderContext(
            accountID: "unused", authorizationID: "unused", provider: provider, allowedLibraryIDs: []
        )
        service.setContexts([original, unused])
        _ = try await service.refreshAutomaticChannels(at: now)
        let definition = try XCTUnwrap(service.definitions.first)
        let held = try service.playbackContext(catalogID: definition.catalogID)
        let authorization = held.authorizationID
        let generation = service.generation
        let choices = service.libraryChoices
        let state = try service.portableState()
        var renamed = provider.session
        renamed.server.name = "New display name"
        renamed.server.version = "New version"
        renamed.userName = "New display name"
        renamed.avatarURL = URL(string: "https://server.invalid/new-avatar")
        let recreated = LibraryCatalogFixture(items: items, session: renamed)
        service.updateContexts([
            unused,
            LibraryChannelProviderContext(
                accountID: "account", authorizationID: "authorized", provider: recreated, allowedLibraryIDs: ["library"]
            )
        ])
        XCTAssertEqual(service.generation, generation)
        XCTAssertEqual(service.libraryChoices, choices)
        XCTAssertEqual(held.authorizationID, authorization)
        let requests = await recreated.queries
        XCTAssertTrue(requests.isEmpty)
        _ = try await service.refreshAutomaticChannels(at: now.addingTimeInterval(10))
        XCTAssertEqual(try service.portableState(), state)
        XCTAssertEqual(held.authorizationID, authorization)
        XCTAssertNotNil(held.schedule())
    }

    func testContextAuthorityChangesInvalidateHeldPlaybackWithoutChangingDefinitions() async throws {
        for field in ["account", "authorization", "libraries", "provider", "serverProvider", "server", "url", "user", "device", "token"] {
            let (service, provider, _) = try await service(items: [movie("movie")])
            _ = try await service.refreshAutomaticChannels(at: now)
            let definitions = service.definitions
            let held = try service.playbackContext(catalogID: definitions[0].catalogID)
            let generation = service.generation
            var session = provider.session
            switch field {
            case "serverProvider": session.server.provider = .plex
            case "server": session.server.id = "another-server"
            case "url": session.server.baseURL = URL(string: "https://another.invalid")!
            case "user": session.userID = "another-user"
            case "device": session.deviceID = "another-device"
            case "token": session.accessToken = "another-fixture"
            default: break
            }
            let replacement = LibraryCatalogFixture(items: [], session: session, kind: field == "provider" ? .plex : .jellyfin)
            service.updateContexts([LibraryChannelProviderContext(
                accountID: field == "account" ? "another-account" : "account",
                authorizationID: field == "authorization" ? "another-authorization" : "authorized",
                provider: replacement, allowedLibraryIDs: field == "libraries" ? [] : ["library"]
            )])
            XCTAssertNotEqual(service.generation, generation, field)
            XCTAssertNil(held.authorizationID, field)
            XCTAssertNil(held.schedule(), field)
            XCTAssertTrue(service.libraryChoices.isEmpty, field)
            XCTAssertEqual(service.definitions, definitions, field)
        }
    }

    func testEquivalentContextUpdateDoesNotCancelInFlightAutomaticRefresh() async throws {
        let (service, provider, _) = try await service(items: [movie("movie")])
        _ = try await service.refreshAutomaticChannels(at: now)
        let state = try service.portableState()
        let held = try service.playbackContext(catalogID: service.definitions[0].catalogID)
        let gate = LibraryAutomaticGate()
        await provider.beforeNextPage { await gate.pause() }
        let refresh = Task { try await service.refreshAutomaticChannels(at: now.addingTimeInterval(10)) }
        await gate.entered()
        let generation = service.generation
        service.updateContexts([LibraryChannelProviderContext(
            accountID: "account", authorizationID: "authorized", provider: provider, allowedLibraryIDs: ["library"]
        )])
        XCTAssertEqual(service.generation, generation)
        await gate.resume()
        _ = try await refresh.value
        XCTAssertEqual(try service.portableState(), state)
        XCTAssertNotNil(held.authorizationID)
    }

    func testExplicitSetContextsStillInvalidatesEquivalentAuthorization() async throws {
        let (service, provider, _) = try await service(items: [movie("movie")])
        _ = try await service.refreshAutomaticChannels(at: now)
        let held = try service.playbackContext(catalogID: service.definitions[0].catalogID)
        let generation = service.generation
        service.setContexts([LibraryChannelProviderContext(
            accountID: "account", authorizationID: "authorized", provider: provider, allowedLibraryIDs: ["library"]
        )])
        XCTAssertNotEqual(service.generation, generation)
        XCTAssertNil(held.authorizationID)
        XCTAssertTrue(service.libraryChoices.isEmpty)
    }
}

private actor LibraryAutomaticGate {
    private var waiting: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    private var didEnter = false
    private var released = false

    func pause() async {
        guard !released else { return }
        await withCheckedContinuation { continuation in
            waiting = continuation
            didEnter = true
            observer?.resume()
            observer = nil
        }
    }

    func entered() async {
        if didEnter { return }
        await withCheckedContinuation { observer = $0 }
    }

    func resume() {
        released = true
        waiting?.resume()
        waiting = nil
    }
}

private final class LibraryAutomaticApproval: @unchecked Sendable {
    private let lock = NSLock()
    private var allowed = true
    var isAllowed: Bool { lock.withLock { allowed } }
    func revoke() { lock.withLock { allowed = false } }
}
#endif
