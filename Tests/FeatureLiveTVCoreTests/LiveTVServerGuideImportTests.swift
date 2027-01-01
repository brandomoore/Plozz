import CoreModels
import Foundation
import Observation
import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVServerGuideImportTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testChannelBrowserLoadsIPTVLineupBeforeRequestingVisibleListings() async throws {
        let provider = WindowGuideProvider(channels: channels, programs: [program("current")], usesPerChannelLiveTVGuide: true)
        let (imports, model) = makeImport(provider, kind: .iptv)
        await imports.reload(into: model, forceServerRefresh: false, warmServerGuides: false)
        let id = try globalID("one", in: imports)
        let initialCalls = await provider.guideCalls
        XCTAssertTrue(initialCalls.isEmpty)
        XCTAssertNotNil(model.channel(id: id))
        await imports.reloadServerGuides(channelIDs: [id], from: now, to: now.addingTimeInterval(60), into: model)
        let calls = await provider.guideCalls
        XCTAssertEqual(calls.map(\.channelIDs), [["one"]])
        XCTAssertEqual(model.currentProgram(for: id)?.title, "current")
    }

    func testGuideOnlyKeepsUnrequestedPerChannelGuidesDiscoverableUntilChecked() async throws {
        let lineup = (0..<14).map { ServerLiveTVChannel(id: "channel-\($0)", name: "Channel \($0)") }
        let provider = WindowGuideProvider(
            channels: lineup, programs: [program("discovered", channelID: "channel-12")],
            usesPerChannelLiveTVGuide: true
        )
        let time = now
        let (imports, model) = makeImport(provider, kind: .iptv, guideClock: { time })
        model.guideOnly = true
        await imports.reload(into: model)
        let populated = try globalID("channel-12", in: imports)
        let empty = try globalID("channel-13", in: imports)
        XCTAssertEqual(Set(model.guideRowIDs.map(\.channelID)), [populated, empty])
        await imports.reloadServerGuides(
            channelIDs: model.guideRowIDs.map(\.channelID), from: now, to: now.addingTimeInterval(21_600), into: model
        )
        XCTAssertEqual(model.currentProgram(for: populated)?.title, "discovered")
        XCTAssertEqual(model.guideRowIDs.map(\.channelID), [populated])
        let calls = await provider.guideCalls
        XCTAssertEqual(calls.map { $0.channelIDs.count }, [12, 2])
        XCTAssertEqual(Set(calls.last?.channelIDs ?? []), ["channel-12", "channel-13"])
        await imports.reloadServers(into: model, forceRefresh: false)
        XCTAssertEqual(model.guideRowIDs.map(\.channelID), [populated], "Ordinary catalog reload must preserve confirmed empty results.")
    }

    func testUnchangedListingsDoNotRepublishTheCatalogOrItsPhase() async throws {
        let provider = WindowGuideProvider(channels: channels, programs: [program("news")])
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let id = try globalID("one", in: imports)
        let end = now.addingTimeInterval(21_600)
        await imports.reloadServerGuides(channelIDs: [id], from: now, to: end, into: model)
        XCTAssertEqual(model.currentProgram(for: id)?.title, "news")
        XCTAssertEqual(imports.catalogPhase, .loaded)
        let revision = imports.catalogRevision
        let modelRevision = model.catalogRevision
        var phaseInvalidated = false
        withObservationTracking { _ = imports.catalogPhase } onChange: { phaseInvalidated = true }

        // The same listings again: coverage is refreshed, the catalog is not rebuilt.
        await imports.reloadServerGuides(channelIDs: [id], from: now, to: end, into: model, force: true)
        let calls = await provider.guideCalls
        XCTAssertEqual(calls.count, 2)
        XCTAssertNotNil(imports.serverSources[0].lastGuideRefresh)
        XCTAssertEqual(imports.catalogRevision, revision)
        XCTAssertEqual(model.catalogRevision, modelRevision)
        XCTAssertFalse(phaseInvalidated, "Guide windows must not invalidate views reading the catalog phase")
        XCTAssertNotEqual(imports.serverGuideState(channelID: id, from: now, to: end), .loading)

        // New listings still publish.
        await provider.replacePrograms([program("weather")])
        await imports.reloadServerGuides(channelIDs: [id], from: now, to: end, into: model, force: true)
        XCTAssertEqual(model.currentProgram(for: id)?.title, "weather")
        XCTAssertNotEqual(imports.catalogRevision, revision)
    }

    func testExplicitSourceRefreshMakesPreviouslyBrowsedUnsampledWindowsDue() async throws {
        let lineup = (0..<13).map { ServerLiveTVChannel(id: "channel-\($0)", name: "Channel \($0)") }
        let provider = WindowGuideProvider(
            channels: lineup, programs: [program("old", channelID: "channel-12")],
            usesPerChannelLiveTVGuide: true
        )
        let time = now
        let (imports, model) = makeImport(provider, kind: .iptv, guideClock: { time })
        await imports.reload(into: model)
        let id = try globalID("channel-12", in: imports)
        let end = now.addingTimeInterval(21_600)
        await imports.reloadServerGuides(channelIDs: [id], from: now, to: end, into: model)
        await provider.replacePrograms([program("new", channelID: "channel-12")])
        try await imports.reloadSource(serverSource.id, into: model)
        XCTAssertEqual(model.currentProgram(for: id)?.title, "old", "Refresh must retain visible listings until replacement.")
        await imports.reloadServerGuides(channelIDs: [id], from: now, to: end, into: model)
        XCTAssertEqual(model.currentProgram(for: id)?.title, "new")
        await imports.reloadServerGuides(channelIDs: [id], from: now, to: end, into: model)
        let calls = await provider.guideCalls
        XCTAssertEqual(calls.map { $0.channelIDs.count }, [12, 1, 12, 1])
        XCTAssertEqual(calls.last?.channelIDs, ["channel-12"])
    }

    func testGuideOnlyRetainsPendingChannelsAfterPartialFailureButNotGuideDenial() async throws {
        let lineup = (0..<14).map { ServerLiveTVChannel(id: "channel-\($0)", name: "Channel \($0)") }
        let provider = WindowGuideProvider(
            channels: lineup, programs: [program("partial", channelID: "channel-12")],
            usesPerChannelLiveTVGuide: true
        )
        let time = now
        let (imports, model) = makeImport(provider, kind: .iptv, guideClock: { time })
        model.guideOnly = true
        await imports.reload(into: model)
        let populated = try globalID("channel-12", in: imports)
        let pending = try globalID("channel-13", in: imports)
        let end = now.addingTimeInterval(21_600)
        await provider.setPartialFailure(ServerLiveTVError.invalidGuideWindow)
        await imports.reloadServerGuides(channelIDs: model.guideRowIDs.map(\.channelID), from: now, to: end, into: model)
        XCTAssertEqual(model.currentProgram(for: populated)?.title, "partial")
        XCTAssertEqual(Set(model.guideRowIDs.map(\.channelID)), [populated, pending])
        XCTAssertEqual(imports.serverGuideState(channelID: pending, from: now, to: end), .failed)
        await provider.setPartialFailure(AppError.unauthorized)
        await imports.reloadServerGuides(channelIDs: [pending], from: now, to: end, into: model)
        XCTAssertTrue(model.guideRowIDs.isEmpty)
        XCTAssertEqual(imports.serverSources[0].guideFailure, .permissionDenied)
    }

    func testGuideOnlyDoesNotExposePendingChannelsWithoutGuideCapability() async throws {
        let provider = WindowGuideProvider(channels: channels, supportsGuide: false, usesPerChannelLiveTVGuide: true)
        let (imports, model) = makeImport(provider, kind: .iptv)
        model.guideOnly = true
        await imports.reload(into: model)
        XCTAssertEqual(model.channels.count, 2)
        XCTAssertTrue(model.guideRowIDs.isEmpty)
        let calls = await provider.guideCalls
        XCTAssertTrue(calls.isEmpty)
    }

    func testEmptyIPTVWindowRetriesOnUseWithoutWaitingTwelveHours() async throws {
        var time = now
        let provider = WindowGuideProvider(channels: channels)
        let (imports, model) = makeImport(provider, kind: .iptv, guideClock: { time })
        await imports.reload(into: model)
        let one = try globalID("one", in: imports)
        let end = now.addingTimeInterval(21_600)
        time = now.addingTimeInterval(59)
        await imports.reloadServerGuides(channelIDs: [one], from: now, to: end, into: model)
        let fresh = await provider.guideCalls
        XCTAssertEqual(fresh.count, 1)
        time = now.addingTimeInterval(60)
        await provider.replacePrograms([program("recovered")])
        await imports.reloadServerGuides(channelIDs: [one], from: now, to: end, into: model)
        XCTAssertEqual(model.currentProgram(for: one)?.title, "recovered")
        let calls = await provider.guideCalls
        XCTAssertEqual(calls.map(\.channelIDs), [["one", "two"], ["one"]])
    }

    func testPerChannelIPTVWarmupOnlyRequestsInitialViewportThenDemandedChannel() async throws {
        let lineup = (0..<2_001).map { ServerLiveTVChannel(id: "channel-\($0)", name: "Channel \($0)") }
        let provider = WindowGuideProvider(channels: lineup, usesPerChannelLiveTVGuide: true)
        let (imports, model) = makeImport(provider, kind: .iptv)
        await imports.reload(into: model)
        let initial = await provider.guideCalls
        XCTAssertEqual(initial.map(\.channelIDs), [Array(lineup.prefix(12).map(\.id))])
        let channelID = try globalID("channel-1000", in: imports)
        await imports.reloadServerGuides(
            channelIDs: [channelID], from: now, to: now.addingTimeInterval(21_600), into: model
        )
        let calls = await provider.guideCalls
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls.last?.channelIDs, ["channel-1000"])
        XCTAssertEqual(model.channels.count, 2_001)
    }

    func testReturningToIPTVWindowReusesFreshRowsAndRefreshesOnlyRequestedChannelsWhenDue() async throws {
        var time = now
        let provider = WindowGuideProvider(channels: channels, programs: [program("old-one"), program("old-two", channelID: "two")])
        let (imports, model) = makeImport(provider, kind: .iptv, guideClock: { time })
        await imports.reload(into: model)
        let one = try globalID("one", in: imports)
        let two = try globalID("two", in: imports)
        let end = now.addingTimeInterval(21_600)
        time = now.addingTimeInterval(43_199)
        await imports.reloadServerGuides(channelIDs: [one], from: now, to: end, into: model)
        let freshCalls = await provider.guideCalls
        XCTAssertEqual(freshCalls.count, 1)
        time = now.addingTimeInterval(43_200)
        await provider.failNextGuide(.invalidGuideWindow)
        await imports.reloadServerGuides(channelIDs: [one], from: now, to: end, into: model)
        XCTAssertEqual(model.currentProgram(for: one)?.title, "old-one")
        XCTAssertEqual(imports.serverGuideState(channelID: one, from: now, to: end), .failed)
        await provider.replacePrograms([program("new-one")])
        await imports.reloadServerGuides(channelIDs: [one], from: now, to: end, into: model)
        let calls = await provider.guideCalls
        XCTAssertEqual(calls.map(\.channelIDs), [["one", "two"], ["one"], ["one"]])
        XCTAssertEqual(model.currentProgram(for: one)?.title, "new-one")
        XCTAssertEqual(model.currentProgram(for: two)?.title, "old-two")
    }

    func testPlexDiscoversEntireLineupButOnlyWarmsFirstViewportAndFillsFocusedFutureChannel() async throws {
        let channels = (0..<2_000).map { ServerLiveTVChannel(id: "channel-\($0)", name: "Channel \($0)") }
        let provider = WindowGuideProvider(
            channels: channels, programs: [program("future", channelID: "channel-50", offset: 7 * 86_400)]
        )
        let (imports, model) = makeImport(provider, kind: .plex)
        await imports.reload(into: model)
        XCTAssertEqual(model.channels.count, 2_000)
        let initial = await provider.guideCalls
        XCTAssertEqual(initial.count, 1)
        XCTAssertEqual(initial[0].channelIDs, Array(channels.prefix(12).map(\.id)))
        let id = try globalID("channel-50", in: imports)
        let start = now.addingTimeInterval(7 * 86_400)
        let end = start.addingTimeInterval(21_600)
        XCTAssertEqual(imports.serverGuideState(channelID: id, from: start, to: end), .unrequested)
        XCTAssertEqual(imports.gapState(for: try XCTUnwrap(model.channel(id: id))), .unrequested)
        await imports.reloadServerGuides(channelIDs: [id], from: start, to: end, into: model)
        XCTAssertEqual(model.programs(for: id, from: start, hours: 6).map(\.title), ["future"])
        XCTAssertEqual(imports.serverGuideState(channelID: id, from: start, to: end), .noListings)
        let calls = await provider.guideCalls
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls[1].channelIDs, ["channel-50"])
        let catalogs = await provider.catalogLoads
        let opens = await provider.opens
        XCTAssertEqual(catalogs, 1)
        XCTAssertEqual(opens, 0)
    }

    func testFutureCoverageLongerThan48HoursSplitsRequestsWithoutLimitingOverallGuide() async throws {
        let provider = WindowGuideProvider(
            channels: channels,
            programs: [program("current", offset: 0), program("day-four", offset: 4 * 86_400)]
        )
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let id = try globalID("one", in: imports)
        let start = now.addingTimeInterval(86_400)
        let end = now.addingTimeInterval(7 * 86_400 + 21_600)
        await imports.reloadServerGuides(channelIDs: [id, id], from: start, to: end, into: model)
        let allCalls = await provider.guideCalls
        let calls = Array(allCalls.dropFirst())
        XCTAssertEqual(calls.count, 4)
        XCTAssertEqual(calls.first?.from, start)
        XCTAssertEqual(calls.last?.to, end)
        XCTAssertTrue(calls.allSatisfy { $0.to.timeIntervalSince($0.from) <= 48 * 3_600 })
        XCTAssertTrue(calls.allSatisfy { $0.channelIDs == ["one"] })
        XCTAssertEqual(model.currentProgram(for: id)?.title, "current")
        XCTAssertEqual(
            model.programs(for: id, from: now.addingTimeInterval(4 * 86_400), hours: 6).map(\.title),
            ["day-four"]
        )
        XCTAssertEqual(imports.serverGuideState(channelID: id, from: start, to: end), .noListings)
    }

    func testBulkGuideSplitsLargeLineupIntoProviderSupportedChannelBatches() async throws {
        let channels = (0..<2_001).map { ServerLiveTVChannel(id: "channel-\($0)", name: "Channel \($0)") }
        let provider = WindowGuideProvider(channels: channels)
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let calls = await provider.guideCalls
        XCTAssertEqual(model.channels.count, 2_001)
        XCTAssertEqual(calls.map { $0.channelIDs.count }, [2_000, 1])
        XCTAssertEqual(calls.flatMap(\.channelIDs), channels.map(\.id))
        XCTAssertTrue(calls.allSatisfy { $0.to.timeIntervalSince($0.from) <= 48 * 3_600 })
        XCTAssertTrue(imports.serverChannelReferences.values.allSatisfy { $0.authorizationID == "active-profile" })
        XCTAssertTrue(model.channels.allSatisfy {
            imports.serverGuideState(channelID: $0.id, from: now, to: now.addingTimeInterval(21_600)) == .noListings
        })
    }

    func testRefreshRetainsEarlyGuideBatchFailureAfterLaterSuccessWithoutContaminatingNextRequest() async throws {
        let channels = (0..<2_001).map { ServerLiveTVChannel(id: "channel-\($0)", name: "Channel \($0)") }
        let provider = WindowGuideProvider(channels: channels, programs: [
            program("first-batch", channelID: "channel-0"),
            program("second-batch", channelID: "channel-2000")
        ])
        await provider.failNextGuide(.invalidGuideWindow)
        let (imports, model) = makeImport(provider)
        PerformanceDiagnostics.shared.start()
        defer { PerformanceDiagnostics.shared.stop() }

        await imports.reload(into: model)
        let calls = await provider.guideCalls
        XCTAssertEqual(calls.map { $0.channelIDs.count }, [2_000, 1])
        XCTAssertEqual(model.channels.count, 2_001)
        XCTAssertEqual(imports.serverGuideWindows.map(\.phase), [.failed, .loaded])
        XCTAssertEqual(imports.serverSources[0].guidePhase, .loaded)
        XCTAssertNil(imports.serverSources[0].guideFailure, "The latest-window UI status must remain unchanged.")
        XCTAssertNil(model.currentProgram(for: try globalID("channel-0", in: imports)))
        XCTAssertEqual(model.currentProgram(for: try globalID("channel-2000", in: imports))?.title, "second-batch")
        let firstSnapshot = try XCTUnwrap(PerformanceDiagnostics.shared.snapshot())
        let firstRecords = (firstSnapshot.recent + firstSnapshot.slow).filter { $0.operation == .liveTVRefresh }
        XCTAssertEqual(firstRecords.count, 1)
        XCTAssertEqual(firstRecords.first?.outcome, .failed)
        XCTAssertTrue(firstSnapshot.active.isEmpty)

        await imports.reload(into: model)
        let allCalls = await provider.guideCalls
        XCTAssertEqual(allCalls.map { $0.channelIDs.count }, [2_000, 1, 2_000, 1])
        XCTAssertEqual(imports.serverSources[0].guidePhase, .loaded)
        XCTAssertNil(imports.serverSources[0].guideFailure)
        XCTAssertEqual(model.currentProgram(for: try globalID("channel-0", in: imports))?.title, "first-batch")
        XCTAssertEqual(model.currentProgram(for: try globalID("channel-2000", in: imports))?.title, "second-batch")
        let nextSnapshot = try XCTUnwrap(PerformanceDiagnostics.shared.snapshot())
        let records = (nextSnapshot.recent + nextSnapshot.slow).filter { $0.operation == .liveTVRefresh }
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.filter { $0.outcome == .failed }.count, 1)
        XCTAssertEqual(records.filter { $0.outcome == .succeeded }.count, 1)
        XCTAssertTrue(nextSnapshot.active.isEmpty)
    }

    func testReloadResultAccumulationPreservesFailureAndCancellationPrecedence() {
        typealias Result = LiveTVImportModel.ReloadResult
        XCTAssertEqual(Result.failed.merging(.completed), .failed)
        XCTAssertEqual(Result.completed.merging(.failed), .failed)
        XCTAssertEqual(Result.cancelled.merging(.failed), .cancelled)
        XCTAssertEqual(Result.failed.merging(.cancelled), .cancelled)
        XCTAssertEqual(Result.cancelled.merging(.completed), .cancelled)
        XCTAssertEqual(Result.completed.merging(.completed), .completed)
    }

    func testWindowReplacementPreservesOtherChannelsAndPreviouslyFetchedWindows() async throws {
        let current = [program("one-now"), program("two-now", channelID: "two")]
        let firstFuture = now.addingTimeInterval(2 * 86_400)
        let secondFuture = now.addingTimeInterval(3 * 86_400)
        let provider = WindowGuideProvider(
            channels: channels,
            programs: current + [
                program("one-future", offset: 2 * 86_400),
                program("two-future", channelID: "two", offset: 2 * 86_400),
                program("one-later", offset: 3 * 86_400)
            ]
        )
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let one = try globalID("one", in: imports)
        let two = try globalID("two", in: imports)
        await imports.reloadServerGuides(
            channelIDs: [one, two], from: firstFuture, to: firstFuture.addingTimeInterval(21_600), into: model
        )
        await imports.reloadServerGuides(
            channelIDs: [one], from: secondFuture, to: secondFuture.addingTimeInterval(21_600), into: model
        )
        await provider.replacePrograms(current)
        await imports.reloadServerGuides(
            channelIDs: [one], from: firstFuture, to: firstFuture.addingTimeInterval(21_600),
            into: model, force: true
        )
        XCTAssertTrue(model.programs(for: one, from: firstFuture, hours: 6).isEmpty)
        XCTAssertEqual(model.programs(for: two, from: firstFuture, hours: 6).map(\.title), ["two-future"])
        XCTAssertEqual(model.programs(for: one, from: secondFuture, hours: 6).map(\.title), ["one-later"])
        XCTAssertEqual(model.currentProgram(for: one)?.title, "one-now")
        XCTAssertEqual(model.currentProgram(for: two)?.title, "two-now")
        XCTAssertEqual(imports.programCount, 4)
    }

    func testGuidePreviewFillsBlankChannelsBeforeNativeCompletionAndClearsOnDenial() async throws {
        let provider = WindowGuideProvider(channels: channels, programs: [program("saved", channelID: "two")])
        let (imports, model) = makeImport(provider, kind: .iptv)
        await imports.reload(into: model)
        let one = try globalID("one", in: imports), two = try globalID("two", in: imports)
        let end = now.addingTimeInterval(21_600)
        await provider.setPreview([program("indexed"), program("incomplete", channelID: "two")])
        await provider.failNextGuide(.permissionDenied)
        let started = expectation(description: "Native guide suspended after publishing indexed listings")
        await provider.suspendNextGuide(started)
        let task = Task {
            await imports.reloadServerGuidesResult(channelIDs: [one, two], from: now, to: end, into: model, force: true)
        }
        await fulfillment(of: [started], timeout: 3)
        XCTAssertEqual(model.currentProgram(for: one)?.title, "indexed")
        XCTAssertEqual(model.currentProgram(for: two)?.title, "saved")
        XCTAssertEqual(imports.serverGuideState(channelID: one, from: now, to: end), .loading)
        await provider.resume()
        let result = await task.value
        XCTAssertEqual(result, .failed)
        XCTAssertNil(model.currentProgram(for: one))
        XCTAssertNil(model.currentProgram(for: two))
        XCTAssertEqual(imports.serverSources[0].guideFailure, .permissionDenied)
    }

    func testPartialGuidePublishesNewListingsPreservesMissingChannelsAndRemainsRetryable() async throws {
        let provider = WindowGuideProvider(channels: channels, programs: [
            program("old-one"), program("old-two", channelID: "two")
        ])
        let (imports, model) = makeImport(provider, kind: .iptv)
        await imports.reload(into: model)
        let one = try globalID("one", in: imports)
        let two = try globalID("two", in: imports)
        await provider.replacePrograms([program("new-one")])
        await provider.setPartialFailure(AppError.serverUnreachable)
        let end = now.addingTimeInterval(21_600)
        let result = await imports.reloadServerGuidesResult(
            channelIDs: [one, two], from: now, to: end, into: model, force: true
        )
        XCTAssertEqual(result, .failed)
        XCTAssertEqual(model.currentProgram(for: one)?.title, "new-one")
        XCTAssertEqual(model.currentProgram(for: two)?.title, "old-two")
        XCTAssertEqual(imports.serverSources[0].guideFailure, .guideUnavailable)
        XCTAssertEqual(imports.serverGuideState(channelID: two, from: now, to: end), .failed)
        await provider.setPartialFailure(nil)
        await provider.replacePrograms([program("new-two", channelID: "two")])
        await imports.reloadServerGuides(channelIDs: [one, two], from: now, to: end, into: model)
        XCTAssertNil(imports.serverSources[0].guideFailure)
        XCTAssertNil(model.currentProgram(for: one), "Only a complete successful response may establish empty coverage.")
        XCTAssertEqual(model.currentProgram(for: two)?.title, "new-two")
    }

    func testPartialGuideDoesNotBypassRevokedAuthorizationOrCancellation() async throws {
        let failures: [any Error] = [AppError.unauthorized, CancellationError()]
        for failure in failures {
            let provider = WindowGuideProvider(channels: channels, programs: [program("saved")])
            let (imports, model) = makeImport(provider)
            await imports.reload(into: model)
            let id = try globalID("one", in: imports)
            await provider.replacePrograms([program("must-not-publish")])
            await provider.setPartialFailure(failure)
            await imports.reloadServerGuides(
                channelIDs: [id], from: now, to: now.addingTimeInterval(21_600), into: model, force: true
            )
            if failure is CancellationError {
                XCTAssertEqual(model.currentProgram(for: id)?.title, "saved")
                XCTAssertNil(imports.serverSources[0].guideFailure)
            } else {
                XCTAssertNil(model.currentProgram(for: id))
                XCTAssertEqual(imports.serverSources[0].guideFailure, .permissionDenied)
            }
        }
    }

    func testNeighborhoodRequestsReuseLoadedCoverageAndOnlyFetchMissingChannels() async throws {
        let provider = WindowGuideProvider(channels: channels)
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let one = try globalID("one", in: imports)
        let two = try globalID("two", in: imports)
        let start = now.addingTimeInterval(86_400)
        let end = start.addingTimeInterval(21_600)
        await imports.reloadServerGuides(channelIDs: [one], from: start, to: end, into: model)
        await imports.reloadServerGuides(channelIDs: [one, two], from: start, to: end, into: model)
        await imports.reloadServerGuides(channelIDs: [one, two], from: start, to: end, into: model)
        let calls = await provider.guideCalls
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(calls[1].channelIDs, ["one"])
        XCTAssertEqual(calls[2].channelIDs, ["two"])
        XCTAssertEqual(imports.serverGuideState(channelID: one, from: start, to: end), .noListings)
        XCTAssertEqual(imports.serverGuideState(channelID: two, from: start, to: end), .noListings)
    }

    func testXtreamWarmupCoversTheGridWhenOpeningBetweenHalfHours() async throws {
        let provider = WindowGuideProvider(channels: channels, programs: [program("current")], usesPerChannelLiveTVGuide: true)
        let (imports, model) = makeImport(provider, kind: .iptv)
        model.synchronizeClock(to: now.addingTimeInterval(137))
        let started = expectation(description: "Warmup in progress")
        await provider.suspendNextGuide(started)
        let warmup = Task { await imports.reload(into: model, forceServerRefresh: false) }
        await fulfillment(of: [started], timeout: 2)
        let ids = model.channels.map(\.id)
        let end = now.addingTimeInterval(21_600)
        await imports.reloadServerGuides(channelIDs: ids, from: now, to: end, into: model)
        await provider.resume()
        await warmup.value
        await imports.reloadServerGuides(channelIDs: ids, from: now, to: end, into: model)
        let calls = await provider.guideCalls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(model.currentProgram(for: try globalID("one", in: imports))?.title, "current")
    }

    func testViewportReusesIdenticalAndContainedInFlightInitialWarmup() async throws {
        let provider = WindowGuideProvider(channels: channels, programs: [program("current")])
        let (imports, model) = makeImport(provider)
        let started = expectation(description: "Initial warmup suspended")
        await provider.suspendNextGuide(started)
        let warmup = Task { await imports.reload(into: model) }
        await fulfillment(of: [started], timeout: 2)
        let id = try globalID("one", in: imports)
        await imports.reloadServerGuides(
            channelIDs: model.channels.map(\.id), from: now, to: now.addingTimeInterval(21_600), into: model
        )
        await imports.reloadServerGuides(
            channelIDs: [id], from: now.addingTimeInterval(3_600), to: now.addingTimeInterval(10_800), into: model
        )
        let calls = await provider.guideCalls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(imports.serverGuideState(channelID: id, from: now, to: now.addingTimeInterval(7_200)), .loading)
        await provider.resume()
        await warmup.value
        XCTAssertEqual(model.currentProgram(for: id)?.title, "current")
        XCTAssertFalse(imports.isLoading)
    }

    func testViewportFetchesOnlyNewChannelsWhileExistingNeighborhoodIsLoading() async throws {
        let channels = (0..<13).map { ServerLiveTVChannel(id: "channel-\($0)", name: "Channel \($0)") }
        let provider = WindowGuideProvider(
            channels: channels,
            programs: [
                program("warming", channelID: "channel-11"),
                program("new-channel", channelID: "channel-12")
            ]
        )
        let (imports, model) = makeImport(provider, kind: .plex)
        let started = expectation(description: "Initial neighborhood suspended")
        await provider.suspendNextGuide(started)
        let warmup = Task { await imports.reload(into: model) }
        await fulfillment(of: [started], timeout: 2)
        let warming = try globalID("channel-11", in: imports)
        let next = try globalID("channel-12", in: imports)
        await imports.reloadServerGuides(
            channelIDs: [warming, next], from: now, to: now.addingTimeInterval(21_600), into: model
        )
        let calls = await provider.guideCalls
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls.last?.channelIDs, ["channel-12"])
        await provider.resume()
        await warmup.value
        XCTAssertEqual(model.currentProgram(for: warming)?.title, "warming")
        XCTAssertEqual(model.currentProgram(for: next)?.title, "new-channel")
        XCTAssertFalse(imports.isLoading)
    }

    func testPartialLoadingCoverageDoesNotSuppressFetchingUncoveredWindowTail() async throws {
        let start = now.addingTimeInterval(86_400)
        let provider = WindowGuideProvider(
            channels: channels, programs: [program("uncovered", offset: 86_400 + 12_600)]
        )
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let id = try globalID("one", in: imports)
        let started = expectation(description: "Partial window suspended")
        await provider.suspendNextGuide(started)
        let pending = Task {
            await imports.reloadServerGuides(
                channelIDs: [id], from: start, to: start.addingTimeInterval(10_800), into: model
            )
        }
        await fulfillment(of: [started], timeout: 2)
        await imports.reloadServerGuides(
            channelIDs: [id], from: start.addingTimeInterval(7_200),
            to: start.addingTimeInterval(14_400), into: model
        )
        let calls = await provider.guideCalls
        XCTAssertEqual(calls.count, 3)
        await provider.resume()
        await pending.value
        XCTAssertEqual(model.programs(for: id, from: start.addingTimeInterval(10_800), hours: 1).map(\.title), ["uncovered"])
        XCTAssertFalse(imports.isLoading)
    }

    func testGuideOnlyFetchDoesNotRefreshOrAlterOtherConfiguredServers() async throws {
        let first = serverSource
        let second = LiveTVServerSource(id: "second", name: "Second", accountID: "other-account")
        let firstProvider = WindowGuideProvider(
            channels: channels, programs: [program("first-now"), program("first-future", offset: 86_400)]
        )
        let secondProvider = WindowGuideProvider(channels: channels, programs: [program("second-now")])
        let contexts = [
            first.accountID: context(firstProvider),
            second.accountID: LiveTVAuthorizedServerProvider(
                accountID: second.accountID, authorizationID: "other-profile", kind: .emby, provider: secondProvider
            )
        ]
        let imports = LiveTVImportModel(
            configuration: LiveTVSourcesConfiguration(servers: [first, second]),
            serverProviderResolver: { contexts[$0] }
        )
        let model = LiveTVModel(now: now, channels: [])
        await imports.reload(into: model)
        let one = try XCTUnwrap(imports.serverChannelReferences.first {
            $0.value.sourceID == first.id && $0.value.channelID == "one"
        }?.key)
        let two = try XCTUnwrap(imports.serverChannelReferences.first {
            $0.value.sourceID == second.id && $0.value.channelID == "one"
        }?.key)
        let originalStatus = imports.serverSources.first { $0.id == second.id }
        let originalWindows = imports.serverGuideWindows.filter { $0.sourceID == second.id }
        await imports.reloadServerGuides(
            channelIDs: [one], from: now.addingTimeInterval(86_400),
            to: now.addingTimeInterval(86_400 + 21_600), into: model
        )
        XCTAssertEqual(model.currentProgram(for: two)?.title, "second-now")
        XCTAssertEqual(imports.serverSources.first { $0.id == second.id }, originalStatus)
        XCTAssertEqual(imports.serverGuideWindows.filter { $0.sourceID == second.id }, originalWindows)
        let calls = await secondProvider.guideCalls
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0].channelIDs, ["one", "two"])
    }

    func testPendingFirstSourceGuideDoesNotBlockSecondSourceCatalogueOrViewport() async throws {
        let first = serverSource
        let second = LiveTVServerSource(id: "second", name: "Second", accountID: "other-account")
        let firstProvider = WindowGuideProvider(channels: channels, usesPerChannelLiveTVGuide: true)
        let secondProvider = WindowGuideProvider(channels: channels, programs: [program("second-now")],
                                                 usesPerChannelLiveTVGuide: true)
        let started = expectation(description: "First source native guide is pending")
        await firstProvider.suspendNextGuide(started)
        let contexts = [
            first.accountID: context(firstProvider, kind: .iptv),
            second.accountID: LiveTVAuthorizedServerProvider(
                accountID: second.accountID, authorizationID: "other-profile", kind: .iptv, provider: secondProvider
            )
        ]
        let imports = LiveTVImportModel(
            configuration: .init(servers: [first, second]), serverProviderResolver: { contexts[$0] }
        )
        let model = LiveTVModel(now: now, channels: [])
        let load = Task { await imports.reload(into: model) }
        await fulfillment(of: [started], timeout: 2)
        do {
            let secondID = try XCTUnwrap(imports.serverChannelReferences.first {
                $0.value.sourceID == second.id && $0.value.channelID == "one"
            }?.key, "Admit all source catalogues before waiting on any guide.")
            XCTAssertEqual(model.channels.count, channels.count * 2)
            await imports.reloadServerGuides(channelIDs: [secondID], from: now,
                                            to: now.addingTimeInterval(21_600), into: model)
            XCTAssertEqual(model.currentProgram(for: secondID)?.title, "second-now")
            XCTAssertEqual(imports.serverSources.first { $0.id == first.id }?.guidePhase, .loading)
        } catch {
            await firstProvider.resume()
            await load.value
            throw error
        }
        await firstProvider.resume()
        await load.value
        let warmup = await secondProvider.guideCalls
        XCTAssertEqual(warmup.map(\.channelIDs), [["one"], ["two"]],
                       "The later warmup must not refetch the second source's already visible channel.")
    }

    func testFailureIsWindowSpecificAndDoesNotLabelLoadedEarlierGuideAsFailed() async throws {
        let provider = WindowGuideProvider(channels: channels, programs: [program("current")])
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let id = try globalID("one", in: imports)
        let start = now.addingTimeInterval(86_400)
        let end = start.addingTimeInterval(21_600)
        await provider.setGuideFailure(.invalidGuideWindow)
        await imports.reloadServerGuides(channelIDs: [id], from: start, to: end, into: model)
        XCTAssertEqual(imports.serverGuideState(channelID: id, from: start, to: end), .failed)
        XCTAssertEqual(imports.serverGuideState(channelID: id, from: now, to: now.addingTimeInterval(21_600)), .noListings)
        XCTAssertEqual(model.currentProgram(for: id)?.title, "current")
        XCTAssertEqual(imports.serverSources[0].guideFailure, .invalidGuide)
        await provider.setGuideFailure(nil)
        await imports.reloadServerGuides(channelIDs: [id], from: start, to: end, into: model)
        XCTAssertEqual(imports.serverGuideState(channelID: id, from: start, to: end), .noListings)
        XCTAssertNil(imports.serverSources[0].guideFailure)
    }

    func testUnsupportedGuideKeepsChannelsPlayableAndDoesNotLabelServerUnsupported() async throws {
        let provider = WindowGuideProvider(channels: channels, programs: [program("current")])
        let (imports, model) = makeImport(provider, kind: .iptv)
        await imports.reload(into: model)
        let id = try globalID("one", in: imports)
        await provider.setGuideFailure(.unsupportedAPI)
        await imports.reloadServerGuides(
            channelIDs: [id], from: now, to: now.addingTimeInterval(21_600), into: model, force: true
        )
        let status = try XCTUnwrap(imports.serverSources.first)
        XCTAssertNil(status.failure)
        XCTAssertEqual(status.guideFailure, .guideUnavailable)
        XCTAssertEqual(String(localized: LiveTVServerImportError.guideUnavailable.userDescription), "Guide unavailable")
        XCTAssertTrue(status.supportsPlayback)
        XCTAssertEqual(model.channels.count, channels.count)
        XCTAssertEqual(model.currentProgram(for: id)?.title, "current")
        XCTAssertEqual(imports.serverGuideState(channelID: id, from: now, to: now.addingTimeInterval(21_600)), .failed)
    }

    func testGuideErrorMappingIsSeparateFromCatalogAndPreservesAuthorization() {
        XCTAssertEqual(LiveTVServerImportError.sanitizedGuide(AppError.notFound), .guideUnavailable)
        XCTAssertEqual(LiveTVServerImportError.sanitizedGuide(AppError.serverUnreachable), .guideUnavailable)
        XCTAssertEqual(LiveTVServerImportError.sanitizedGuide(AppError.invalidResponse), .invalidGuide)
        XCTAssertEqual(LiveTVServerImportError.sanitizedGuide(AppError.unauthorized), .permissionDenied)
        XCTAssertEqual(LiveTVServerImportError.sanitizedGuide(ServerLiveTVError.subscriptionRequired), .subscriptionRequired)
        XCTAssertEqual(LiveTVServerImportError.sanitized(AppError.notFound, fallback: .serviceUnavailable), .unsupportedAPI)
    }

    /// The guide hero and programme details show the provider's synopsis; a window load must not drop it.
    func testWindowProgrammesKeepTheProviderSynopsisCategoriesAndArtwork() async throws {
        let start = now.addingTimeInterval(86_400)
        let end = start.addingTimeInterval(21_600)
        let artwork = URL(string: "https://example.invalid/briefing.jpg")!
        let provider = WindowGuideProvider(channels: channels, programs: [
            ServerLiveTVProgramme(
                id: "briefing", channelID: "one", title: "The Sunday Briefing",
                overview: "  The week's political stories.\n", startDate: start, endDate: start.addingTimeInterval(3_600),
                imageURL: artwork, categories: ["News"]
            ),
            ServerLiveTVProgramme(
                id: "bare", channelID: "one", title: "Bare", overview: "   ",
                startDate: start.addingTimeInterval(3_600), endDate: start.addingTimeInterval(7_200)
            )
        ])
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let id = try globalID("one", in: imports)
        await imports.reloadServerGuides(channelIDs: [id], from: start, to: end, into: model)
        let programs = model.programs(for: id, from: start, hours: 6)
        XCTAssertEqual(programs.map(\.title), ["The Sunday Briefing", "Bare"])
        XCTAssertEqual(programs[0].playerInfo.description, "The week's political stories.")
        XCTAssertEqual(programs[0].details?.categories, ["News"])
        XCTAssertEqual(programs[0].details?.artworkURL, artwork)
        XCTAssertNil(programs[1].details, "a blank synopsis stores no details")
    }

    func testOversizedWindowPreservesLastGoodScheduleAndReportsSanitizedGuideFailure() async throws {
        let provider = WindowGuideProvider(
            channels: channels, programs: [program("current"), program("last-good", offset: 86_400)]
        )
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let id = try globalID("one", in: imports)
        let start = now.addingTimeInterval(86_400)
        let end = start.addingTimeInterval(21_600)
        await imports.reloadServerGuides(channelIDs: [id], from: start, to: end, into: model)
        await provider.replacePrograms([
            ServerLiveTVProgramme(
                id: "oversized", channelID: "one",
                title: String(repeating: "x", count: LiveTVXMLTVParser.maximumRetainedTextBytes + 1),
                startDate: start, endDate: start.addingTimeInterval(3_600)
            )
        ])
        await imports.reloadServerGuides(channelIDs: [id], from: start, to: end, into: model, force: true)
        XCTAssertEqual(model.currentProgram(for: id)?.title, "current")
        XCTAssertEqual(model.programs(for: id, from: start, hours: 6).map(\.title), ["last-good"])
        XCTAssertEqual(imports.serverSources[0].guideFailure, .invalidGuide)
        XCTAssertEqual(imports.serverGuideState(channelID: id, from: start, to: end), .failed)
        XCTAssertNotNil(imports.serverGuideWindows.last?.lastRefresh)
    }

    func testLateOverlappingRequestCannotOverwriteNewerWindowResults() async throws {
        let start = now.addingTimeInterval(86_400)
        let end = start.addingTimeInterval(21_600)
        let provider = WindowGuideProvider(channels: channels, programs: [program("stale", offset: 86_400)])
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let id = try globalID("one", in: imports)
        let started = expectation(description: "Old window suspended")
        await provider.suspendNextGuide(started)
        let old = Task { await imports.reloadServerGuides(channelIDs: [id], from: start, to: end, into: model) }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(imports.serverGuideState(channelID: id, from: start, to: end), .loading)
        await provider.replacePrograms([program("fresh", offset: 86_400)])
        await imports.reloadServerGuides(channelIDs: [id], from: start, to: end, into: model, force: true)
        await provider.resume()
        await old.value
        let calls = await provider.guideCalls
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(model.programs(for: id, from: start, hours: 6).map(\.title), ["fresh"])
        XCTAssertEqual(imports.serverGuideState(channelID: id, from: start, to: end), .noListings)
    }

    func testDisjointWindowsCanFinishOutOfOrderWithoutLosingEitherSchedule() async throws {
        let first = now.addingTimeInterval(86_400)
        let second = now.addingTimeInterval(2 * 86_400)
        let provider = WindowGuideProvider(
            channels: channels, programs: [program("first", offset: 86_400), program("second", offset: 2 * 86_400)]
        )
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let id = try globalID("one", in: imports)
        let started = expectation(description: "First window suspended")
        await provider.suspendNextGuide(started)
        let old = Task {
            await imports.reloadServerGuides(
                channelIDs: [id], from: first, to: first.addingTimeInterval(21_600), into: model
            )
        }
        await fulfillment(of: [started], timeout: 2)
        await imports.reloadServerGuides(
            channelIDs: [id], from: second, to: second.addingTimeInterval(21_600), into: model
        )
        await provider.resume()
        await old.value
        XCTAssertEqual(model.programs(for: id, from: first, hours: 6).map(\.title), ["first"])
        XCTAssertEqual(model.programs(for: id, from: second, hours: 6).map(\.title), ["second"])
        XCTAssertFalse(imports.isLoading)
    }

    func testRemovingSourceDuringWindowFetchCannotRepublishItsGuideOrChannels() async throws {
        let provider = WindowGuideProvider(channels: channels, programs: [program("future", offset: 86_400)])
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let id = try globalID("one", in: imports)
        let started = expectation(description: "Window suspended")
        await provider.suspendNextGuide(started)
        let task = Task {
            await imports.reloadServerGuides(
                channelIDs: [id], from: now.addingTimeInterval(86_400),
                to: now.addingTimeInterval(86_400 + 21_600), into: model
            )
        }
        await fulfillment(of: [started], timeout: 2)
        try imports.applyConfiguration(.empty, into: model)
        await provider.resume()
        await task.value
        XCTAssertTrue(model.channels.isEmpty)
        XCTAssertTrue(imports.serverGuideWindows.isEmpty)
        XCTAssertEqual(imports.programCount, 0)
        XCTAssertFalse(imports.isLoading)
    }

    func testProfileChangeDuringWindowFetchRejectsDataFromPreviousAuthorization() async throws {
        let provider = WindowGuideProvider(channels: channels, programs: [program("future", offset: 86_400)])
        let authorization = WindowAuthorization()
        let source = serverSource
        authorization.context = context(provider, authorizationID: "old-profile")
        let imports = LiveTVImportModel(
            configuration: LiveTVSourcesConfiguration(servers: [source]),
            serverProviderResolver: { _ in authorization.context }
        )
        let model = LiveTVModel(now: now, channels: [])
        await imports.reload(into: model)
        let id = try globalID("one", in: imports)
        let started = expectation(description: "Window suspended")
        await provider.suspendNextGuide(started)
        let task = Task {
            await imports.reloadServerGuides(
                channelIDs: [id], from: now.addingTimeInterval(86_400),
                to: now.addingTimeInterval(86_400 + 21_600), into: model
            )
        }
        await fulfillment(of: [started], timeout: 2)
        authorization.context = context(provider, authorizationID: "new-profile")
        await provider.resume()
        await task.value
        XCTAssertTrue(model.channels.isEmpty)
        XCTAssertTrue(imports.serverGuideWindows.isEmpty)
        XCTAssertEqual(imports.serverSources[0].failure, .accountUnavailable)
    }

    func testCancelledWindowRemainsUnrequestedWhilePreviouslyLoadedGuideSurvives() async throws {
        let provider = WindowGuideProvider(channels: channels, programs: [program("current")])
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let id = try globalID("one", in: imports)
        let start = now.addingTimeInterval(86_400)
        let end = start.addingTimeInterval(21_600)
        let started = expectation(description: "Window suspended")
        await provider.suspendNextGuide(started)
        let task = Task { await imports.reloadServerGuides(channelIDs: [id], from: start, to: end, into: model) }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        await provider.resume()
        await task.value
        XCTAssertEqual(imports.serverGuideState(channelID: id, from: start, to: end), .unrequested)
        XCTAssertEqual(model.currentProgram(for: id)?.title, "current")
        XCTAssertNil(imports.serverSources[0].guideFailure)
        XCTAssertFalse(imports.isLoading)
    }

    func testCancelledExplicitRefreshRetainsPreviouslyLoadedWindowCoverage() async throws {
        let provider = WindowGuideProvider(channels: channels, programs: [program("current")])
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let ids = model.channels.map(\.id)
        let start = now
        let end = now.addingTimeInterval(21_600)
        let started = expectation(description: "Refresh suspended")
        await provider.suspendNextGuide(started)
        let task = Task {
            await imports.reloadServerGuides(channelIDs: ids, from: start, to: end, into: model, force: true)
        }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        await provider.resume()
        await task.value
        XCTAssertTrue(ids.allSatisfy {
            imports.serverGuideState(channelID: $0, from: start, to: end) == .noListings
        })
        XCTAssertEqual(imports.serverSources[0].guidePhase, .loaded)
        XCTAssertFalse(imports.isLoading)
    }

    func testDisablingOrChangingAccountDuringWindowFetchInvalidatesOnlyThatSource() async throws {
        for disable in [true, false] {
            let provider = WindowGuideProvider(channels: channels, programs: [program("future", offset: 86_400)])
            let (imports, model) = makeImport(provider)
            await imports.reload(into: model)
            let id = try globalID("one", in: imports)
            let start = now.addingTimeInterval(86_400)
            let started = expectation(description: "Window suspended")
            await provider.suspendNextGuide(started)
            let task = Task {
                await imports.reloadServerGuides(
                    channelIDs: [id], from: start, to: start.addingTimeInterval(21_600), into: model
                )
            }
            await fulfillment(of: [started], timeout: 2)
            var updated = serverSource
            if disable { updated.isEnabled = false }
            else { updated.accountID = "different-account" }
            try imports.applyConfiguration(LiveTVSourcesConfiguration(servers: [updated]), into: model)
            await provider.resume()
            await task.value
            XCTAssertTrue(model.channels.isEmpty)
            XCTAssertTrue(imports.serverGuideWindows.isEmpty)
            XCTAssertEqual(imports.programCount, 0)
            XCTAssertFalse(imports.isLoading)
        }
    }

    func testNoGuideCapabilityAndInvalidWindowDoNotTriggerRequests() async throws {
        let provider = WindowGuideProvider(channels: channels, supportsGuide: false)
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let id = try globalID("one", in: imports)
        await imports.reloadServerGuides(channelIDs: [id], from: now, to: now.addingTimeInterval(21_600), into: model)
        XCTAssertEqual(imports.serverGuideState(channelID: id, from: now, to: now.addingTimeInterval(21_600)), .disabled)
        await imports.reloadServerGuides(channelIDs: [id], from: now, to: now, into: model)
        let calls = await provider.guideCalls
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(imports.serverSources[0].guideFailure, .invalidGuide)
    }

    func testWindowMetadataIsBoundedWithoutDeletingUnrelatedRetainedProgrammes() async throws {
        let provider = WindowGuideProvider(channels: channels, programs: [program("current")])
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let id = try globalID("one", in: imports)
        for offset in 1...140 {
            let start = now.addingTimeInterval(Double(offset) * 21_600)
            await imports.reloadServerGuides(
                channelIDs: [id], from: start, to: start.addingTimeInterval(21_600), into: model
            )
        }
        XCTAssertLessThanOrEqual(imports.serverGuideWindows.count, 128)
        XCTAssertEqual(model.currentProgram(for: id)?.title, "current")
        XCTAssertFalse(imports.isLoading)
    }

    /// Every batch is merged and published with all listings held, on the main actor: browsing on and on must not make each one
    /// slower, nor reach the size at which the guide refuses more.
    func testLongBrowsingKeepsHeldListingsBoundedAndReadsDroppedRowsAgain() async throws {
        let perChannel = 60, screen = 40, places = 150
        let lineup = (0..<(screen * places)).map { ServerLiveTVChannel(id: "channel-\($0)", name: "Channel \($0)") }
        let provider = LongGuideProvider(channels: lineup, perChannel: perChannel, start: now)
        let time = now
        let context = LiveTVAuthorizedServerProvider(
            accountID: serverSource.accountID, authorizationID: "active-profile", kind: .iptv, provider: provider)
        let imports = LiveTVImportModel(
            configuration: LiveTVSourcesConfiguration(servers: [serverSource]),
            serverProviderResolver: { _ in context }, guideClock: { time })
        let model = LiveTVModel(now: now, channels: [])
        await imports.reload(into: model, forceServerRefresh: false, warmServerGuides: false)
        let ids = Dictionary(uniqueKeysWithValues: imports.serverChannelReferences.map { ($0.value.channelID, $0.key) })
        let end = now.addingTimeInterval(6 * 3_600)
        var durations: [Duration] = []
        for place in 0..<places {
            let rows = try (0..<screen).map { try XCTUnwrap(ids["channel-\(place * screen + $0)"]) }
            durations.append(await ContinuousClock().measure {
                await imports.reloadServerGuides(channelIDs: rows, from: now, to: end, into: model)
            })
            let held = try XCTUnwrap(imports.cachedServerCatalogs[serverSource.id]).programs.count
            XCTAssertLessThanOrEqual(held, LiveTVImportModel.maximumHeldServerListings)
            XCTAssertNotNil(model.currentProgram(for: rows[0]), "The rows on screen keep their listings (place \(place)).")
            XCTAssertEqual(imports.serverGuideState(channelID: rows[0], from: now, to: end), .noListings)
        }
        XCTAssertNil(imports.serverSources[0].guideFailure, "360,000 listings were read; the guide never refuses more.")
        func total(_ part: ArraySlice<Duration>) -> Duration { part.reduce(.zero, +) }
        print("GUIDE_BROWSE places=\(places) first20=\(total(durations[0..<20])) mid20=\(total(durations[60..<80])) last20=\(total(durations[130..<150]))")
        XCTAssertLessThan(total(durations[130..<150]), total(durations[60..<80]) * 3, "The last places cost no more than the middle.")

        let first = try XCTUnwrap(ids["channel-0"])
        XCTAssertNil(model.currentProgram(for: first))
        XCTAssertEqual(imports.serverGuideState(channelID: first, from: now, to: end), .unrequested)
        model.guideOnly = true
        XCTAssertTrue(model.guideRowIDs.contains { $0.channelID == first }, "A dropped row isn't a channel without listings.")
        let calls = await provider.calls
        await imports.reloadServerGuides(channelIDs: [first], from: now, to: end, into: model)
        let after = await provider.calls
        XCTAssertEqual(after, calls + 1)
        XCTAssertNotNil(model.currentProgram(for: first), "Scrolling back reads the row again.")
        let checks = await provider.discontinuedChecks
        XCTAssertEqual(checks, 1, "The whole saved guide is searched once, not once per batch.")
    }

    /// The watched channel's listings are read once, when it starts, so browsing far away must not take them from the player.
    func testLongBrowsingKeepsTheWatchedChannelsListings() async throws {
        let perChannel = 60, screen = 40, places = 40
        let lineup = (0..<(screen * places)).map { ServerLiveTVChannel(id: "channel-\($0)", name: "Channel \($0)") }
        let provider = LongGuideProvider(channels: lineup, perChannel: perChannel, start: now)
        let time = now
        let context = LiveTVAuthorizedServerProvider(
            accountID: serverSource.accountID, authorizationID: "active-profile", kind: .iptv, provider: provider)
        let imports = LiveTVImportModel(
            configuration: LiveTVSourcesConfiguration(servers: [serverSource]),
            serverProviderResolver: { _ in context }, guideClock: { time })
        let model = LiveTVModel(now: now, channels: [])
        await imports.reload(into: model, forceServerRefresh: false, warmServerGuides: false)
        let end = now.addingTimeInterval(6 * 3_600)
        let watched = try globalID("channel-0", in: imports)
        let neighbour = try globalID("channel-1", in: imports)
        await imports.reloadServerGuides(channelIDs: [watched, neighbour], from: now, to: end, into: model)
        model.tune(watched)
        XCTAssertEqual(model.playingChannelID, watched)
        for place in 1..<places {
            let rows = try (0..<screen).map { try globalID("channel-\(place * screen + $0)", in: imports) }
            await imports.reloadServerGuides(channelIDs: rows, from: now, to: end, into: model)
        }
        XCTAssertNil(model.currentProgram(for: neighbour), "Browsing went far enough to drop listings.")
        XCTAssertNotNil(model.currentProgram(for: watched))
        XCTAssertEqual(imports.serverGuideState(channelID: watched, from: now, to: end), .noListings)
        let held = try XCTUnwrap(imports.cachedServerCatalogs[serverSource.id]).programs
        XCTAssertEqual(held.filter { $0.channelID == watched }.count, perChannel)
        XCTAssertLessThanOrEqual(held.count, LiveTVImportModel.maximumHeldServerListings)
    }

    func testMediaServerChannelsKeepTheirLogoAndIPTVProvidersDoNot() async throws {
        let image = try XCTUnwrap(URL(string: "https://server.example/logo.png"))
        for kind in [LiveTVSource.jellyfin, .plex, .emby, .iptv] {
            let provider = WindowGuideProvider(channels: [ServerLiveTVChannel(id: "one", name: "One", imageURL: image)])
            let (imports, model) = makeImport(provider, kind: kind)
            await imports.reload(into: model)
            let channel = try XCTUnwrap(model.channel(id: globalID("one", in: imports)))
            #if os(tvOS)
            XCTAssertEqual(LiveTVChannelLogoService.shared.displayedLogoURL(for: channel), kind == .iptv ? nil : image)
            #else
            XCTAssertEqual(LiveTVChannelLogoService.shared.displayedLogoURL(for: channel), image)
            #endif
        }
    }

    func testChannelRemovedThenRediscoveredDoesNotReuseCoverageForDiscardedSchedule() async throws {
        let channels = (0..<30).map { ServerLiveTVChannel(id: "channel-\($0)", name: "Channel \($0)") }
        let provider = WindowGuideProvider(
            channels: channels, programs: [program("twenty", channelID: "channel-20")]
        )
        let (imports, model) = makeImport(provider, kind: .plex)
        await imports.reload(into: model)
        let id = try globalID("channel-20", in: imports)
        let end = now.addingTimeInterval(21_600)
        await imports.reloadServerGuides(channelIDs: [id], from: now, to: end, into: model)
        XCTAssertEqual(model.currentProgram(for: id)?.title, "twenty")
        await provider.replaceChannels(Array(channels.prefix(12)))
        await imports.reloadServers(into: model)
        XCTAssertNil(model.channel(id: id))
        await provider.replaceChannels(channels)
        await imports.reloadServers(into: model)
        XCTAssertNotNil(model.channel(id: id))
        XCTAssertNil(model.currentProgram(for: id))
        XCTAssertEqual(imports.serverGuideState(channelID: id, from: now, to: end), .unrequested)
    }

    private var channels: [ServerLiveTVChannel] {
        ["one", "two"].map { ServerLiveTVChannel(id: $0, name: $0) }
    }

    private var serverSource: LiveTVServerSource {
        LiveTVServerSource(id: "server", name: "Server", accountID: "account")
    }

    private func program(_ title: String, channelID: String = "one", offset: TimeInterval = 0) -> ServerLiveTVProgramme {
        ServerLiveTVProgramme(
            id: title, channelID: channelID, title: title,
            startDate: now.addingTimeInterval(offset), endDate: now.addingTimeInterval(offset + 3_600)
        )
    }

    private func context(
        _ provider: WindowGuideProvider, kind: LiveTVSource = .jellyfin,
        authorizationID: String = "active-profile"
    ) -> LiveTVAuthorizedServerProvider {
        LiveTVAuthorizedServerProvider(
            accountID: serverSource.accountID, authorizationID: authorizationID, kind: kind, provider: provider
        )
    }

    private func makeImport(
        _ provider: WindowGuideProvider, kind: LiveTVSource = .jellyfin,
        guideClock: @escaping @MainActor () -> Date = Date.init
    ) -> (LiveTVImportModel, LiveTVModel) {
        let authorized = context(provider, kind: kind)
        return (
            LiveTVImportModel(
                configuration: LiveTVSourcesConfiguration(servers: [serverSource]),
                serverProviderResolver: { _ in authorized }, guideClock: guideClock
            ),
            LiveTVModel(now: now, channels: [])
        )
    }

    func testPreloadCachedServerGuidesPublishesSavedListingsImmediatelyWithoutBlockingOnNetwork() async throws {
        let cachedShow = program("cached-now", channelID: "one")
        let networkShow = program("network-now", channelID: "two")
        let provider = WindowGuideProvider(
            channels: channels,
            programs: [cachedShow, networkShow],
            cachedPrograms: [cachedShow]
        )
        let (imports, model) = makeImport(provider)
        // Initial load with empty programs so we can test scrolling to a new future window.
        await provider.replacePrograms([])
        await imports.reload(into: model)
        let one = try globalID("one", in: imports)
        let two = try globalID("two", in: imports)

        let future = now.addingTimeInterval(2 * 86_400)
        let futureEnd = future.addingTimeInterval(21_600)
        let cachedFuture = program("cached-future", channelID: "one", offset: 2 * 86_400)
        let networkFuture = program("network-future", channelID: "two", offset: 2 * 86_400)
        await provider.replacePrograms([cachedFuture, networkFuture])
        await provider.replaceCachedPrograms([cachedFuture])
        let callsBefore = await provider.guideCalls.count

        // Preload publishes the saved XMLTV programme immediately with zero network liveTVGuide calls.
        await imports.preloadCachedServerGuides(channelIDs: [one, two], from: future, to: futureEnd, into: model)
        let callsAfterPreload = await provider.guideCalls.count
        XCTAssertEqual(callsAfterPreload, callsBefore)
        XCTAssertEqual(model.programs(for: one, from: future, hours: 6).map(\.title), ["cached-future"])
        XCTAssertTrue(model.programs(for: two, from: future, hours: 6).isEmpty)
        XCTAssertNotEqual(
            imports.serverGuideState(channelID: two, from: future, to: futureEnd), .noListings,
            "Preload must not mark uncovered channels as having no listings before network gap-fill runs."
        )

        // Follow-up reloadServerGuides still fills the uncovered channel from network.
        await imports.reloadServerGuides(channelIDs: [one, two], from: future, to: futureEnd, into: model)
        XCTAssertEqual(model.programs(for: one, from: future, hours: 6).map(\.title), ["cached-future"])
        XCTAssertEqual(model.programs(for: two, from: future, hours: 6).map(\.title), ["network-future"])
    }

    /// SIRI_LIVE_TV "Unvisited channel, offline": the guide search reaches an account's saved guide for channels whose
    /// listings were never loaded, without a guide request, and ranks name matches above details-only ones.
    func testSearchProgramsIncludesSavedAccountGuideMatch() async throws {
        let start = now.addingTimeInterval(3_600)
        let provider = WindowGuideProvider(channels: channels, savedSearchPrograms: [
            ServerLiveTVProgramme(
                id: "cartoons", channelID: "one", title: "Cartoon Hour", overview: "Starring Pokémon.",
                startDate: now, endDate: now.addingTimeInterval(1_800)
            ),
            ServerLiveTVProgramme(
                id: "pokemon", channelID: "two", title: "Pokémon Journeys",
                startDate: start, endDate: start.addingTimeInterval(1_800)
            ),
        ])
        let (imports, model) = makeImport(provider)
        await imports.reload(into: model)
        let two = try globalID("two", in: imports)
        let callsBefore = await provider.guideCalls.count

        let found = try await imports.searchPrograms(
            query: "find channels with pokemon", range: DateInterval(start: now, duration: 86_400), catalog: model
        )
        XCTAssertEqual(found.map(\.title), ["Pokémon Journeys", "Cartoon Hour"])
        XCTAssertEqual(found.first?.channelID, two)
        XCTAssertTrue(found.allSatisfy { imports.isProgramSearchResultAvailable($0, catalog: model) })
        let callsAfter = await provider.guideCalls.count
        XCTAssertEqual(callsAfter, callsBefore, "Searching reads the saved guide; it never requests listings.")
        let queries = await provider.savedSearches
        XCTAssertEqual(queries, ["pokemon"], "The dictated request reaches the provider as the name it asks for.")
    }

    private func globalID(_ nativeID: String, in imports: LiveTVImportModel) throws -> String {
        try XCTUnwrap(imports.serverChannelReferences.first { $0.value.channelID == nativeID }?.key)
    }
}

@MainActor
private final class WindowAuthorization {
    var context: LiveTVAuthorizedServerProvider?
}

/// A large lineup whose listings are made on request.
private actor LongGuideProvider: ServerLiveTVProviding {
    nonisolated let usesPerChannelLiveTVGuide = true
    let channels: [ServerLiveTVChannel]
    let perChannel: Int
    let start: Date
    private(set) var calls = 0
    private(set) var discontinuedChecks = 0

    init(channels: [ServerLiveTVChannel], perChannel: Int, start: Date) {
        self.channels = channels
        self.perChannel = perChannel
        self.start = start
    }

    func liveTVAvailability() async throws -> ServerLiveTVAvailability {
        ServerLiveTVAvailability(status: .available, channelCount: channels.count, supportsGuide: true)
    }

    func liveTVChannels() async throws -> [ServerLiveTVChannel] { channels }

    func cachedDiscontinuedLiveTVChannelIDs(at now: Date) async throws -> Set<String> {
        discontinuedChecks += 1
        return []
    }

    func liveTVGuide(
        channelIDs: [String], from: Date, to: Date, onPreview: ServerLiveTVGuidePreview?
    ) async throws -> [ServerLiveTVProgramme] {
        calls += 1
        let length = 6 * 3_600 / Double(perChannel)
        return channelIDs.flatMap { id in
            (0..<perChannel).map { index in
                ServerLiveTVProgramme(
                    id: "\(id)-\(index)", channelID: id, title: "Show \(index)",
                    startDate: start.addingTimeInterval(Double(index) * length),
                    endDate: start.addingTimeInterval(Double(index + 1) * length))
            }
        }
    }

    func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] {
        try await liveTVGuide(channelIDs: channelIDs, from: from, to: to, onPreview: nil)
    }

    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease { throw CancellationError() }
}

private actor WindowGuideProvider: ServerLiveTVProviding {
    nonisolated let usesPerChannelLiveTVGuide: Bool
    struct GuideCall: Sendable {
        let channelIDs: [String]
        let from: Date
        let to: Date
    }

    var channels: [ServerLiveTVChannel]
    var programs: [ServerLiveTVProgramme]
    var cachedPrograms: [ServerLiveTVProgramme]?
    let supportsGuide: Bool
    var suspended: XCTestExpectation?
    var continuation: CheckedContinuation<Void, Never>?
    var guideFailure: ServerLiveTVError?
    private var nextGuideFailure: ServerLiveTVError?
    private var partialFailure: (any Error)?
    private var preview: [ServerLiveTVProgramme]?
    private(set) var guideCalls: [GuideCall] = []
    private(set) var savedSearches: [String] = []
    let savedSearchPrograms: [ServerLiveTVProgramme]
    private(set) var catalogLoads = 0
    private(set) var opens = 0

    init(
        channels: [ServerLiveTVChannel], programs: [ServerLiveTVProgramme] = [], supportsGuide: Bool = true,
        usesPerChannelLiveTVGuide: Bool = false, cachedPrograms: [ServerLiveTVProgramme]? = nil,
        savedSearchPrograms: [ServerLiveTVProgramme] = []
    ) {
        self.savedSearchPrograms = savedSearchPrograms
        self.channels = channels
        self.programs = programs
        self.supportsGuide = supportsGuide
        self.usesPerChannelLiveTVGuide = usesPerChannelLiveTVGuide
        self.cachedPrograms = cachedPrograms
    }

    func replacePrograms(_ value: [ServerLiveTVProgramme]) { programs = value }
    func replaceCachedPrograms(_ value: [ServerLiveTVProgramme]?) { cachedPrograms = value }
    func replaceChannels(_ value: [ServerLiveTVChannel]) { channels = value }
    func setGuideFailure(_ value: ServerLiveTVError?) { guideFailure = value }
    func failNextGuide(_ value: ServerLiveTVError) { nextGuideFailure = value }
    func setPartialFailure(_ value: (any Error)?) { partialFailure = value }
    func setPreview(_ rows: [ServerLiveTVProgramme]) { preview = rows }
    func suspendNextGuide(_ expectation: XCTestExpectation) { suspended = expectation }

    func liveTVAvailability() async throws -> ServerLiveTVAvailability {
        ServerLiveTVAvailability(status: .available, channelCount: channels.count, supportsGuide: supportsGuide)
    }

    func liveTVChannels() async throws -> [ServerLiveTVChannel] {
        catalogLoads += 1
        return channels
    }

    func cachedLiveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme]? {
        guard let cachedPrograms else { return nil }
        let requested = Set(channelIDs)
        return cachedPrograms.filter { requested.contains($0.channelID) && $0.endDate > from && $0.startDate < to }
    }

    func searchSavedLiveTVGuide(
        query: String, channelIDs: [String]?, from: Date, to: Date, limit: Int
    ) async throws -> [ServerLiveTVProgramme] {
        savedSearches.append(query)
        let requested = channelIDs.map(Set.init)
        return Array(savedSearchPrograms.filter {
            requested?.contains($0.channelID) ?? true && $0.endDate > from && $0.startDate < to
        }.prefix(limit))
    }

    func liveTVGuide(
        channelIDs: [String], from: Date, to: Date, onPreview: ServerLiveTVGuidePreview?
    ) async throws -> [ServerLiveTVProgramme] {
        if let rows = preview {
            preview = nil
            try await onPreview?(rows)
        }
        return try await liveTVGuide(channelIDs: channelIDs, from: from, to: to)
    }

    func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] {
        guideCalls.append(GuideCall(channelIDs: channelIDs, from: from, to: to))
        let requested = Set(channelIDs)
        let response = programs.filter { requested.contains($0.channelID) && $0.endDate > from && $0.startDate < to }
        let failure = nextGuideFailure ?? guideFailure
        nextGuideFailure = nil
        if let expectation = suspended {
            suspended = nil
            await withCheckedContinuation {
                continuation = $0
                expectation.fulfill()
            }
        }
        if let failure { throw failure }
        if let partialFailure {
            throw ServerLiveTVPartialGuideError(programmes: response, failure: partialFailure)
        }
        return response
    }

    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease {
        opens += 1
        throw ServerLiveTVError.unsupportedPlaybackMode
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}
