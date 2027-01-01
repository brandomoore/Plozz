import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVPlaybackCoordinatorTests: XCTestCase {
    func testExplicitInlineWatchStartsWithoutAutoPreviewAndExpandsWithoutReplacingPlayback() async throws {
        let fixture = CoordinatorFixture()
        fixture.preview.setFollowsFocus(false)
        fixture.preview.setKeepWatchingWhileBrowsing(false)
        let accepted = await fixture.coordinator.watch("iptv", expandsPlayer: false).value
        XCTAssertTrue(accepted)
        XCTAssertEqual(fixture.model.playingChannelID, "iptv")
        XCTAssertFalse(fixture.preview.isExpanded)
        XCTAssertTrue(fixture.preview.isWatchingInline)
        XCTAssertTrue(fixture.preview.isHoldingWatchedChannel)
        let prepared = try XCTUnwrap(fixture.preparation.current?.id)
        let presentation = fixture.coordinator.presentationID
        let expanded = fixture.coordinator.expandPreview(presentationID: presentation, preparedID: prepared)
        XCTAssertTrue(expanded)
        XCTAssertNil(fixture.coordinator.pendingWatchChannelID)
        XCTAssertFalse(fixture.preparation.isPreparing)
        XCTAssertTrue(fixture.preview.isExpanded)
        XCTAssertFalse(fixture.preview.isWatchingInline)
        XCTAssertEqual(fixture.preparation.current?.id, prepared)
        XCTAssertEqual(fixture.coordinator.presentationID, presentation)
        fixture.coordinator.stop()
        XCTAssertFalse(fixture.preview.isWatchingInline)
        await fixture.preparation.close()
    }

    func testPreviewExpansionRejectsRevokedAuthorizationAndStaleOwnership() async throws {
        let fixture = CoordinatorFixture()
        _ = await fixture.coordinator.watch("iptv", expandsPlayer: false).value
        let prepared = try XCTUnwrap(fixture.preparation.current?.id)
        let presentation = fixture.coordinator.presentationID
        XCTAssertFalse(fixture.coordinator.expandPreview(presentationID: UUID(), preparedID: prepared))
        XCTAssertFalse(fixture.coordinator.expandPreview(presentationID: presentation, preparedID: UUID()))
        XCTAssertFalse(fixture.preview.isExpanded)
        fixture.coordinator.setInteractionActive(false)
        XCTAssertFalse(fixture.coordinator.expandPreview(presentationID: presentation, preparedID: prepared))
        fixture.coordinator.setInteractionActive(true)
        fixture.scope.profileID = "replacement-profile"
        XCTAssertFalse(fixture.coordinator.expandPreview(presentationID: presentation, preparedID: prepared))
        XCTAssertFalse(fixture.preview.isExpanded)
        XCTAssertNil(fixture.preparation.current)
        await fixture.preparation.close()
    }

    func testCancelledInlineSelectionCannotReplaceTheCurrentPreview() async throws {
        let entered = expectation(description: "Inline channel preparation started")
        let gate = CoordinatorFixtureGate()
        let candidate = try CoordinatorFixtureLease("one")
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: candidate, entered: entered, gate: gate)]
        ])
        _ = await fixture.coordinator.watch("iptv", expandsPlayer: false).value
        let original = fixture.preparation.current?.id
        let pending = fixture.coordinator.watch("one", expandsPlayer: false)
        await fulfillment(of: [entered], timeout: 2)
        fixture.coordinator.cancelWatch()
        await gate.release()
        let accepted = await pending.value
        XCTAssertFalse(accepted)
        XCTAssertEqual(fixture.preparation.current?.id, original)
        XCTAssertEqual(fixture.model.playingChannelID, "iptv")
        XCTAssertFalse(fixture.preview.isExpanded)
        XCTAssertTrue(fixture.preview.isWatchingInline)
        let closes = await candidate.closeCalls
        XCTAssertEqual(closes, 1)
        await fixture.preparation.close()
    }

    func testIPTVPreviewKeepsItsTaskKeyUntilCleanupFinishes() async throws {
        let closing = expectation(description: "Previous IPTV preview is draining")
        let gate = CoordinatorFixtureGate()
        let old = try CoordinatorFixtureLease("one", closeEntered: closing, closeGate: gate, iptv: true)
        let fixture = CoordinatorFixture(kind: .iptv, replies: [
            "one": [.init(lease: old)],
            "two": [.init(lease: try CoordinatorFixtureLease("two", iptv: true))]
        ])
        fixture.coordinator.focus("one")
        let first = try XCTUnwrap(fixture.preview.pendingRequest)
        let seeded = await fixture.coordinator.preparePreview(first)
        XCTAssertTrue(seeded)
        fixture.coordinator.focus("two")
        let request = try XCTUnwrap(fixture.preview.pendingRequest)
        let replacement = Task { await fixture.coordinator.preparePreview(request) }
        await fulfillment(of: [closing], timeout: 2)
        XCTAssertNil(fixture.preparation.current)
        XCTAssertEqual(fixture.preview.pendingRequest, request)
        if fixture.preview.pendingRequest != request { replacement.cancel() }
        fixture.coordinator.synchronizePlayerState()
        await gate.release()
        let accepted = await replacement.value
        XCTAssertTrue(accepted)
        XCTAssertEqual(fixture.preparation.current?.channel.id, "two")
        XCTAssertEqual(fixture.model.playingChannelID, "two")
        XCTAssertNil(fixture.preview.pendingRequest)
        XCTAssertFalse(fixture.preview.isExpanded)
        await fixture.preparation.close()
    }

    func testIPTVWatchCommitsItsTuneAfterCleanupNotBefore() async throws {
        let closing = expectation(description: "Previous watched IPTV channel is draining")
        let gate = CoordinatorFixtureGate()
        let old = try CoordinatorFixtureLease("one", closeEntered: closing, closeGate: gate, iptv: true)
        let fixture = CoordinatorFixture(kind: .iptv, replies: [
            "one": [.init(lease: old)],
            "two": [.init(lease: try CoordinatorFixtureLease("two", iptv: true))]
        ])
        _ = await fixture.coordinator.watch("one").value
        let replacement = fixture.coordinator.watch("two")
        await fulfillment(of: [closing], timeout: 2)
        fixture.coordinator.synchronizePlayerState()
        await gate.release()
        let accepted = await replacement.value
        XCTAssertTrue(accepted)
        XCTAssertEqual(fixture.preparation.current?.channel.id, "two")
        XCTAssertEqual(fixture.model.playingChannelID, "two")
        XCTAssertTrue(fixture.preview.isExpanded)
        await fixture.preparation.close()
    }

    func testRejectedIPTVPreviewKeepsThePreviousStream() async throws {
        let old = try CoordinatorFixtureLease("one", iptv: true)
        let rejected = try CoordinatorFixtureLease("two", iptv: true)
        let fixture = CoordinatorFixture(kind: .iptv, replies: [
            "one": [.init(lease: old)], "two": [.init(lease: rejected)]
        ])
        fixture.coordinator.focus("one")
        _ = await fixture.coordinator.preparePreview(try XCTUnwrap(fixture.preview.pendingRequest))
        let oldID = fixture.preparation.current?.id
        fixture.coordinator.focus("two")
        let request = try XCTUnwrap(fixture.preview.pendingRequest)
        fixture.model.query = "not in the channel list"
        let accepted = await fixture.coordinator.preparePreview(request)
        XCTAssertFalse(accepted)
        XCTAssertEqual(fixture.preparation.current?.id, oldID)
        let closes = await old.closeCalls
        XCTAssertEqual(closes, 0)
        await fixture.preparation.close()
    }

    func testIPTVPreviewRechecksIntentAndAuthorityAfterDraining() async throws {
        for change in ["focus", "inactivity", "profile", "cancellation"] {
            let closing = expectation(description: "IPTV preview cleanup pending")
            let gate = CoordinatorFixtureGate()
            let old = try CoordinatorFixtureLease("one", closeEntered: closing, closeGate: gate, iptv: true)
            let candidate = try CoordinatorFixtureLease("two", iptv: true)
            let fixture = CoordinatorFixture(kind: .iptv, replies: [
                "one": [.init(lease: old)], "two": [.init(lease: candidate)]
            ])
            fixture.coordinator.focus("one")
            _ = await fixture.coordinator.preparePreview(try XCTUnwrap(fixture.preview.pendingRequest))
            fixture.coordinator.focus("two")
            let request = try XCTUnwrap(fixture.preview.pendingRequest)
            let replacement = Task { await fixture.coordinator.preparePreview(request) }
            await fulfillment(of: [closing], timeout: 2)
            switch change {
            case "focus": fixture.coordinator.focus("iptv")
            case "inactivity": fixture.coordinator.setInteractionActive(false)
            case "profile": fixture.scope.profileID = "different-profile"
            default: replacement.cancel()
            }
            let pending = fixture.preview.pendingRequest
            await gate.release()
            let accepted = await replacement.value
            XCTAssertFalse(accepted, change)
            XCTAssertNil(fixture.preparation.current, change)
            XCTAssertEqual(fixture.preview.pendingRequest, pending, change)
            let closes = await candidate.closeCalls
            XCTAssertEqual(closes, 1, change)
            await fixture.preparation.close()
        }
    }

    func testAdoptingMultiviewOwnerRetainsPreparedIdentityAndNormalStopOwnership() async throws {
        let fixture = CoordinatorFixture()
        let retained = LiveTVPlaybackPreparation()
        let channel = try XCTUnwrap(fixture.model.channel(id: "iptv"))
        _ = await retained.prepare(channel, isAuthorized: { true }, accept: { true })
        let preparedID = retained.current?.id
        XCTAssertTrue(fixture.coordinator.adoptPreparation(retained))
        XCTAssertTrue(fixture.coordinator.preparation === retained)
        XCTAssertEqual(retained.current?.id, preparedID)
        XCTAssertEqual(fixture.model.playingChannelID, "iptv")
        XCTAssertTrue(fixture.preview.isExpanded)
        fixture.coordinator.setActive(false)
        XCTAssertNil(retained.current)
        await retained.close()
    }

    func testAdoptingMultiviewOwnerRechecksCurrentCatalogNotOnlyItsOriginalClosure() async throws {
        let fixture = CoordinatorFixture()
        let retained = LiveTVPlaybackPreparation()
        let channel = try XCTUnwrap(fixture.model.channel(id: "iptv"))
        _ = await retained.prepare(channel, isAuthorized: { true }, accept: { true })
        fixture.scope.enabledSources.remove("playlist")
        XCTAssertFalse(fixture.coordinator.adoptPreparation(retained))
        XCTAssertTrue(fixture.coordinator.preparation === retained)
        XCTAssertNil(retained.current)
        XCTAssertEqual(retained.failure, .sourceUnavailable)
        await retained.close()
    }

    func testCancelledWatchCannotReopenFullscreenOrReplacePreviousFeed() async throws {
        let entered = expectation(description: "Watch opens")
        let gate = CoordinatorFixtureGate()
        let candidate = try CoordinatorFixtureLease("one")
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: candidate, entered: entered, gate: gate)]
        ])
        _ = await fixture.coordinator.watch("iptv").value
        fixture.preview.returnToGuide(restoresFocus: false)
        let oldID = fixture.preparation.current?.id
        let watch = fixture.coordinator.watch("one")
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertEqual(fixture.model.playingChannelID, "iptv")
        XCTAssertFalse(fixture.preview.isExpanded)
        fixture.coordinator.cancelWatch()
        await gate.release()
        let accepted = await watch.value
        XCTAssertFalse(accepted)
        XCTAssertNil(fixture.coordinator.pendingWatchChannelID)
        XCTAssertNil(fixture.coordinator.watchFailure)
        XCTAssertFalse(fixture.preview.isExpanded)
        XCTAssertEqual(fixture.preparation.current?.id, oldID)
        let closes = await candidate.closeCalls
        XCTAssertEqual(closes, 1)
        await fixture.preparation.close()
    }

    func testLatestWatchWinsWhenEarlierOpenIgnoresCancellation() async throws {
        let entered = expectation(description: "Older Watch opens")
        let gate = CoordinatorFixtureGate()
        let first = try CoordinatorFixtureLease("one")
        let second = try CoordinatorFixtureLease("two")
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: first, entered: entered, gate: gate)],
            "two": [.init(lease: second)]
        ])
        let older = fixture.coordinator.watch("one")
        await fulfillment(of: [entered], timeout: 2)
        let latest = await fixture.coordinator.watch("two").value
        let currentID = fixture.preparation.current?.id
        await gate.release()
        let stale = await older.value
        XCTAssertTrue(latest)
        XCTAssertFalse(stale)
        XCTAssertEqual(fixture.preparation.current?.id, currentID)
        XCTAssertEqual(fixture.model.playingChannelID, "two")
        XCTAssertTrue(fixture.preview.isExpanded)
        let closes = await first.closeCalls
        XCTAssertEqual(closes, 1)
        await fixture.preparation.close()
    }

    func testFocusPreviewCannotStealPendingWatch() async throws {
        let entered = expectation(description: "Watch opens")
        let gate = CoordinatorFixtureGate()
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: try CoordinatorFixtureLease("one"), entered: entered, gate: gate)]
        ])
        let watch = fixture.coordinator.watch("one")
        await fulfillment(of: [entered], timeout: 2)
        fixture.preview.focus("two")
        let request = try XCTUnwrap(fixture.preview.pendingRequest)
        let previewed = await fixture.coordinator.preparePreview(request)
        XCTAssertFalse(previewed)
        let opens = await fixture.provider.opens
        XCTAssertEqual(opens, ["one"])
        XCTAssertEqual(fixture.coordinator.pendingWatchChannelID, "one")
        await gate.release()
        let accepted = await watch.value
        XCTAssertTrue(accepted)
        XCTAssertEqual(fixture.model.playingChannelID, "one")
        await fixture.preparation.close()
    }

    func testWatchSupersedesAnAlreadyOpeningPreview() async throws {
        let entered = expectation(description: "Preview opens")
        let gate = CoordinatorFixtureGate()
        let first = try CoordinatorFixtureLease("one")
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: first, entered: entered, gate: gate)],
            "two": [.init(lease: try CoordinatorFixtureLease("two"))]
        ])
        fixture.preview.focus("one")
        let request = try XCTUnwrap(fixture.preview.pendingRequest)
        let preview = Task { await fixture.coordinator.preparePreview(request) }
        await fulfillment(of: [entered], timeout: 2)
        let watched = await fixture.coordinator.watch("two").value
        await gate.release()
        let stale = await preview.value
        XCTAssertTrue(watched)
        XCTAssertFalse(stale)
        XCTAssertEqual(fixture.preparation.current?.channel.id, "two")
        XCTAssertTrue(fixture.preview.isExpanded)
        let closes = await first.closeCalls
        XCTAssertEqual(closes, 1)
        await fixture.preparation.close()
    }

    func testCancelledPreviewDoesNotDiscardNewFocusSettlingRequest() async throws {
        let entered = expectation(description: "Older preview opens")
        let gate = CoordinatorFixtureGate()
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: try CoordinatorFixtureLease("one"), entered: entered, gate: gate)],
            "two": [.init(lease: try CoordinatorFixtureLease("two"))]
        ])
        fixture.preview.focus("one")
        let firstRequest = try XCTUnwrap(fixture.preview.pendingRequest)
        let older = Task { await fixture.coordinator.preparePreview(firstRequest) }
        await fulfillment(of: [entered], timeout: 2)
        fixture.preview.focus("two")
        let latestRequest = try XCTUnwrap(fixture.preview.pendingRequest)
        older.cancel()
        await gate.release()
        let stale = await older.value
        XCTAssertFalse(stale)
        XCTAssertEqual(fixture.preview.pendingRequest, latestRequest)
        let latest = await fixture.coordinator.preparePreview(latestRequest)
        XCTAssertTrue(latest)
        XCTAssertEqual(fixture.preparation.current?.channel.id, "two")
        await fixture.preparation.close()
    }

    func testSameChannelFocusAndPromotionReusePreparedIdentityWithoutRecordingPreview() async throws {
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: try CoordinatorFixtureLease("one"))]
        ])
        fixture.preview.focus("one")
        let request = try XCTUnwrap(fixture.preview.pendingRequest)
        let previewed = await fixture.coordinator.preparePreview(request)
        XCTAssertTrue(previewed)
        let id = try XCTUnwrap(fixture.preparation.current?.id)
        fixture.coordinator.confirmWatching(id)
        XCTAssertTrue(fixture.model.recentChannelIDs.isEmpty)
        fixture.preview.focus("one")
        XCTAssertNil(fixture.preview.pendingRequest)
        let watched = await fixture.coordinator.watch("one").value
        XCTAssertTrue(watched)
        XCTAssertEqual(fixture.preparation.current?.id, id)
        XCTAssertTrue(fixture.model.recentChannelIDs.isEmpty, "Intent alone is not a presented first frame")
        fixture.coordinator.confirmWatching(id)
        XCTAssertEqual(fixture.model.recentChannelIDs, ["one"])
        let opens = await fixture.provider.opens
        XCTAssertEqual(opens, ["one"])
        await fixture.preparation.close()
    }

    func testPreviewOpenFailureIsQuietAndKeepsPreviousFeed() async throws {
        let fixture = CoordinatorFixture(replies: ["one": [.init(error: .tunerUnavailable)]])
        _ = await fixture.coordinator.watch("iptv").value
        fixture.preview.returnToGuide(restoresFocus: false)
        let id = fixture.preparation.current?.id
        fixture.preview.focus("one")
        let request = try XCTUnwrap(fixture.preview.pendingRequest)
        let accepted = await fixture.coordinator.preparePreview(request)
        XCTAssertFalse(accepted)
        XCTAssertNil(fixture.coordinator.watchFailure)
        XCTAssertEqual(fixture.preparation.current?.id, id)
        XCTAssertFalse(fixture.preview.isExpanded)
        await fixture.preparation.close()
    }

    func testReportsAreOrderedEvenWhileFirstReportIsSuspended() async throws {
        let entered = expectation(description: "Started report enters lease")
        let gate = CoordinatorFixtureGate()
        let lease = try CoordinatorFixtureLease("one", reportEntered: entered, reportGate: gate)
        let fixture = CoordinatorFixture(replies: ["one": [.init(lease: lease)]])
        _ = await fixture.coordinator.watch("one").value
        let id = try XCTUnwrap(fixture.preparation.current?.id)
        fixture.coordinator.report(.init(state: .started), for: id)
        await fulfillment(of: [entered], timeout: 2)
        fixture.coordinator.report(.init(state: .playing, positionSeconds: 5), for: id)
        let last = fixture.coordinator.report(.init(state: .paused, positionSeconds: 6), for: id)
        let before = await lease.reports
        XCTAssertEqual(before.map(\.state), [.started])
        await gate.release()
        await last.value
        let reports = await lease.reports
        XCTAssertEqual(reports.map(\.state), [.started, .playing, .paused])
        await fixture.preparation.close()
    }

    func testOldCallbacksCannotReportFailOrRecordNewCurrent() async throws {
        let first = try CoordinatorFixtureLease("one")
        let second = try CoordinatorFixtureLease("two")
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: first)], "two": [.init(lease: second)]
        ])
        _ = await fixture.coordinator.watch("one").value
        let oldID = try XCTUnwrap(fixture.preparation.current?.id)
        _ = await fixture.coordinator.watch("two").value
        let newID = try XCTUnwrap(fixture.preparation.current?.id)
        await fixture.coordinator.report(.init(state: .started), for: oldID).value
        fixture.coordinator.playbackFailed(oldID)
        fixture.coordinator.confirmWatching(oldID)
        XCTAssertEqual(fixture.preparation.current?.id, newID)
        XCTAssertTrue(fixture.model.recentChannelIDs.isEmpty)
        let reports = await second.reports
        XCTAssertTrue(reports.isEmpty)
        fixture.coordinator.confirmWatching(newID)
        XCTAssertEqual(fixture.model.recentChannelIDs, ["two"])
        await fixture.preparation.close()
    }

    func testNewCurrentReportingDoesNotWaitForOldSessionReport() async throws {
        let entered = expectation(description: "Old report is suspended")
        let gate = CoordinatorFixtureGate()
        let first = try CoordinatorFixtureLease("one", reportEntered: entered, reportGate: gate)
        let second = try CoordinatorFixtureLease("two")
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: first)], "two": [.init(lease: second)]
        ])
        _ = await fixture.coordinator.watch("one").value
        let oldID = try XCTUnwrap(fixture.preparation.current?.id)
        let oldReport = fixture.coordinator.report(.init(state: .started), for: oldID)
        await fulfillment(of: [entered], timeout: 2)
        _ = await fixture.coordinator.watch("two").value
        let newID = try XCTUnwrap(fixture.preparation.current?.id)
        let finished = expectation(description: "New report finishes independently")
        let newReport = fixture.coordinator.report(.init(state: .started), for: newID)
        let observed = Task {
            await newReport.value
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 2)
        let reports = await second.reports
        XCTAssertEqual(reports.map(\.state), [.started])
        await gate.release()
        await observed.value
        await oldReport.value
        await fixture.preparation.close()
    }

    func testTerminalCurrentFailurePreservesDifferentPendingTarget() async throws {
        let entered = expectation(description: "Replacement opens")
        let gate = CoordinatorFixtureGate()
        let first = try CoordinatorFixtureLease("one")
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: first)],
            "two": [.init(lease: try CoordinatorFixtureLease("two"), entered: entered, gate: gate)]
        ])
        _ = await fixture.coordinator.watch("one").value
        let oldID = try XCTUnwrap(fixture.preparation.current?.id)
        let replacement = fixture.coordinator.watch("two")
        await fulfillment(of: [entered], timeout: 2)
        fixture.coordinator.playbackFailed(oldID)
        XCTAssertNil(fixture.preparation.current)
        XCTAssertEqual(fixture.preparation.preparingChannelID, "two")
        XCTAssertEqual(fixture.coordinator.pendingWatchChannelID, "two")
        XCTAssertTrue(fixture.preview.isExpanded)
        XCTAssertNil(fixture.coordinator.watchFailure)
        await gate.release()
        let accepted = await replacement.value
        XCTAssertTrue(accepted)
        XCTAssertEqual(fixture.preparation.current?.channel.id, "two")
        XCTAssertTrue(fixture.preview.isExpanded)
        await fixture.preparation.close()
        let closes = await first.closeCalls
        XCTAssertEqual(closes, 1)
    }

    func testFailedCurrentIsNotReusedWhenSameChannelIsChosenAgain() async throws {
        let first = try CoordinatorFixtureLease("one")
        let second = try CoordinatorFixtureLease("one")
        let fixture = CoordinatorFixture(replies: ["one": [.init(lease: first), .init(lease: second)]])
        _ = await fixture.coordinator.watch("one").value
        let oldID = try XCTUnwrap(fixture.preparation.current?.id)
        let report = LiveChannelFailureReport(failure: .bufferingTimedOut)
        fixture.coordinator.playbackFailed(oldID, report: report)
        XCTAssertEqual(fixture.coordinator.watchFailure?.playbackFailure, report)
        XCTAssertEqual(fixture.coordinator.watchFailure?.message, report.message)
        XCTAssertEqual(fixture.preparation.playbackFailure, report)
        XCTAssertNil(fixture.preparation.current)
        XCTAssertFalse(fixture.preview.isExpanded)
        _ = await fixture.coordinator.watch("one").value
        XCTAssertNil(fixture.preparation.playbackFailure)
        XCTAssertNotEqual(fixture.preparation.current?.id, oldID)
        fixture.coordinator.playbackFailed(oldID, report: report)
        XCTAssertNil(fixture.preparation.playbackFailure)
        XCTAssertNotNil(fixture.preparation.current)
        let opens = await fixture.provider.opens
        XCTAssertEqual(opens, ["one", "one"])
        await fixture.preparation.close()
    }

    func testVisibleIPTVRetryReleasesTheRefusedLeaseAndOpensANewOne() async throws {
        for error in [AppError.rateLimited(retryAfter: 10), .conflict] {
            let first = try CoordinatorFixtureLease("one", iptv: true)
            let second = try CoordinatorFixtureLease("one", iptv: true)
            let fixture = CoordinatorFixture(kind: .iptv, replies: [
                "one": [.init(lease: first), .init(lease: second)]
            ])
            let opened = await fixture.coordinator.watch("one").value
            XCTAssertTrue(opened)
            let oldID = try XCTUnwrap(fixture.preparation.current?.id)
            let report = LiveChannelFailureReport(failure: .engine(error))
            fixture.coordinator.playbackFailed(oldID, report: report)
            XCTAssertEqual(fixture.coordinator.watchFailure?.playbackFailure, report)
            XCTAssertNil(fixture.preparation.current)
            let retried = await fixture.coordinator.watch("one").value
            XCTAssertTrue(retried)
            XCTAssertNotEqual(fixture.preparation.current?.id, oldID)
            XCTAssertNil(fixture.preparation.playbackFailure)
            let opens = await fixture.provider.opens
            let oldCloses = await first.closeCalls
            let currentCloses = await second.closeCalls
            XCTAssertEqual(opens, ["one", "one"])
            XCTAssertEqual(oldCloses, 1)
            XCTAssertEqual(currentCloses, 0)
            await fixture.preparation.close()
        }
    }

    func testNativePresentationSurvivesZapsButRetiredDismissalCannotAffectReplacement() async throws {
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: try CoordinatorFixtureLease("one"))],
            "two": [
                .init(lease: try CoordinatorFixtureLease("two")),
                .init(lease: try CoordinatorFixtureLease("two"))
            ]
        ])
        _ = await fixture.coordinator.watch("one").value
        let presentationID = fixture.coordinator.presentationID
        _ = await fixture.coordinator.watch("two").value
        XCTAssertTrue(fixture.coordinator.ownsPlayerPresentation(presentationID))
        fixture.coordinator.playbackFailed(try XCTUnwrap(fixture.preparation.current?.id))
        XCTAssertFalse(fixture.coordinator.ownsPlayerPresentation(presentationID))
        _ = await fixture.coordinator.watch("two").value
        XCTAssertFalse(fixture.coordinator.ownsPlayerPresentation(presentationID))
        XCTAssertTrue(fixture.coordinator.ownsPlayerPresentation(fixture.coordinator.presentationID))
        await fixture.preparation.close()
    }

    func testSourceRevocationStopsIPTVButUnrelatedAccountChangeDoesNot() async throws {
        let fixture = CoordinatorFixture()
        _ = await fixture.coordinator.watch("iptv").value
        let id = fixture.preparation.current?.id
        fixture.scope.authorizationID = "another-server-user"
        fixture.coordinator.validateAuthorization()
        XCTAssertEqual(fixture.preparation.current?.id, id)
        fixture.scope.enabledSources.remove("playlist")
        fixture.coordinator.validateAuthorization()
        XCTAssertNil(fixture.preparation.current)
        XCTAssertNil(fixture.model.playingChannelID)
        XCTAssertFalse(fixture.preview.isExpanded)
        await fixture.preparation.close()
    }

    func testProfileRevocationStopsIPTVWithoutDependingOnServerAccounts() async throws {
        let fixture = CoordinatorFixture()
        _ = await fixture.coordinator.watch("iptv").value
        fixture.scope.profileID = "other-profile"
        fixture.coordinator.validateAuthorization()
        XCTAssertNil(fixture.preparation.current)
        XCTAssertFalse(fixture.preview.isExpanded)
        await fixture.preparation.close()
    }

    func testSourceRevocationCancelsWatchButKeepsUnrelatedIPTV() async throws {
        let entered = expectation(description: "Watch opens")
        let gate = CoordinatorFixtureGate()
        let lease = try CoordinatorFixtureLease("one")
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: lease, entered: entered, gate: gate)]
        ])
        _ = await fixture.coordinator.watch("iptv").value
        let id = fixture.preparation.current?.id
        let watch = fixture.coordinator.watch("one")
        await fulfillment(of: [entered], timeout: 2)
        fixture.scope.enabledSources.remove("server")
        fixture.coordinator.validateAuthorization()
        XCTAssertNil(fixture.coordinator.pendingWatchChannelID)
        XCTAssertEqual(fixture.preparation.current?.id, id)
        await gate.release()
        let accepted = await watch.value
        XCTAssertFalse(accepted)
        XCTAssertEqual(fixture.preparation.current?.id, id)
        let closes = await lease.closeCalls
        XCTAssertEqual(closes, 1)
        await fixture.preparation.close()
    }

    func testBackgroundStopsCurrentAndFencesLateWatch() async throws {
        let entered = expectation(description: "Watch opens")
        let gate = CoordinatorFixtureGate()
        let lease = try CoordinatorFixtureLease("one")
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: lease, entered: entered, gate: gate)]
        ])
        _ = await fixture.coordinator.watch("iptv").value
        let watch = fixture.coordinator.watch("one")
        await fulfillment(of: [entered], timeout: 2)
        fixture.coordinator.setActive(false)
        XCTAssertNil(fixture.preparation.current)
        XCTAssertFalse(fixture.preview.isExpanded)
        fixture.coordinator.setActive(true)
        await gate.release()
        let accepted = await watch.value
        XCTAssertFalse(accepted)
        XCTAssertNil(fixture.preparation.current)
        XCTAssertFalse(fixture.preview.isExpanded)
        let closes = await lease.closeCalls
        XCTAssertEqual(closes, 1)
        await fixture.preparation.close()
    }

    func testInactiveCancelsWatchWithoutReleasingCurrentOrResurrectingFocusedTarget() async throws {
        let entered = expectation(description: "Watch is opening before inactivity")
        let gate = CoordinatorFixtureGate()
        defer { Task { await gate.release() } }
        let cancelled = try CoordinatorFixtureLease("one")
        let replacement = try CoordinatorFixtureLease("one")
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: cancelled, entered: entered, gate: gate), .init(lease: replacement)]
        ])
        _ = await fixture.coordinator.watch("iptv").value
        fixture.preview.returnToGuide(restoresFocus: false)
        fixture.coordinator.focus("one")
        let currentID = fixture.preparation.current?.id
        let acceptedWatchID = fixture.coordinator.acceptedWatchID
        let watch = fixture.coordinator.watch("one")
        await fulfillment(of: [entered], timeout: 2)
        fixture.coordinator.setInteractionActive(false)
        fixture.coordinator.validateAuthorization()
        XCTAssertTrue(fixture.coordinator.isActive)
        XCTAssertFalse(fixture.coordinator.canAutoPreview)
        XCTAssertNil(fixture.coordinator.pendingWatchChannelID)
        XCTAssertEqual(fixture.preparation.current?.id, currentID)
        XCTAssertFalse(fixture.preview.isExpanded)
        let inactiveWatch = await fixture.coordinator.watch("one").value
        XCTAssertFalse(inactiveWatch)
        fixture.coordinator.setInteractionActive(true)
        fixture.coordinator.focus("one")
        fixture.preview.setBrowsingActive(true)
        let resumedRequest = try XCTUnwrap(fixture.preview.pendingRequest)
        let resumedPreview = await fixture.coordinator.preparePreview(resumedRequest)
        XCTAssertFalse(resumedPreview)
        await gate.release()
        let accepted = await watch.value
        XCTAssertFalse(accepted)
        XCTAssertFalse(fixture.preview.isExpanded)
        XCTAssertEqual(fixture.preparation.current?.id, currentID)
        XCTAssertEqual(fixture.coordinator.acceptedWatchID, acceptedWatchID)
        let opensBeforeNewIntent = await fixture.provider.opens
        let closes = await cancelled.closeCalls
        XCTAssertEqual(opensBeforeNewIntent, ["one"])
        XCTAssertEqual(closes, 1)
        let deliberateWatch = await fixture.coordinator.watch("one").value
        XCTAssertTrue(deliberateWatch)
        XCTAssertNotEqual(fixture.coordinator.acceptedWatchID, acceptedWatchID)
        await fixture.preparation.close()
    }

    func testInactiveCancelsOwnedPreviewEvenIfCallerTaskRemainsAlive() async throws {
        let entered = expectation(description: "Preview is opening before inactivity")
        let gate = CoordinatorFixtureGate()
        defer { Task { await gate.release() } }
        let cancelled = try CoordinatorFixtureLease("one")
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: cancelled, entered: entered, gate: gate)]
        ])
        _ = await fixture.coordinator.watch("iptv").value
        fixture.preview.returnToGuide(restoresFocus: false)
        fixture.coordinator.focus("one")
        let request = try XCTUnwrap(fixture.preview.pendingRequest)
        let currentID = fixture.preparation.current?.id
        let preview = Task { await fixture.coordinator.preparePreview(request) }
        await fulfillment(of: [entered], timeout: 2)
        fixture.coordinator.setInteractionActive(false)
        fixture.coordinator.setInteractionActive(true)
        await gate.release()
        let accepted = await preview.value
        XCTAssertFalse(accepted)
        XCTAssertEqual(fixture.preparation.current?.id, currentID)
        XCTAssertFalse(fixture.preview.isExpanded)
        XCTAssertFalse(fixture.coordinator.canAutoPreview)
        fixture.coordinator.focus("one")
        fixture.preview.setBrowsingActive(true)
        let sameChannel = try XCTUnwrap(fixture.preview.pendingRequest)
        let restarted = await fixture.coordinator.preparePreview(sameChannel)
        XCTAssertFalse(restarted)
        let opens = await fixture.provider.opens
        let closes = await cancelled.closeCalls
        XCTAssertEqual(opens, ["one"])
        XCTAssertEqual(closes, 1)
        await fixture.preparation.close()
    }

    func testInactiveRetainsCurrentLeaseAndPausedReportsButBackgroundClosesIt() async throws {
        let lease = try CoordinatorFixtureLease("one")
        let fixture = CoordinatorFixture(replies: ["one": [.init(lease: lease)]])
        _ = await fixture.coordinator.watch("one").value
        let id = try XCTUnwrap(fixture.preparation.current?.id)
        let presentationID = fixture.coordinator.presentationID
        fixture.coordinator.setInteractionActive(false)
        fixture.coordinator.validateAuthorization()
        await fixture.coordinator.report(.init(state: .paused, positionSeconds: 12), for: id).value
        XCTAssertEqual(fixture.preparation.current?.id, id)
        XCTAssertEqual(fixture.coordinator.presentationID, presentationID)
        XCTAssertTrue(fixture.preview.isExpanded)
        let reports = await lease.reports
        let inactiveCloses = await lease.closeCalls
        XCTAssertEqual(reports.map(\.state), [.paused])
        XCTAssertEqual(inactiveCloses, 0)
        let rejected = await fixture.coordinator.watch("two").value
        XCTAssertFalse(rejected)
        XCTAssertEqual(fixture.preparation.current?.id, id)
        fixture.coordinator.setActive(false)
        XCTAssertNil(fixture.preparation.current)
        XCTAssertFalse(fixture.preview.isExpanded)
        await fixture.preparation.close()
        let backgroundCloses = await lease.closeCalls
        let opens = await fixture.provider.opens
        XCTAssertEqual(backgroundCloses, 1)
        XCTAssertEqual(opens, ["one"])
    }

    func testFailedAlternateRetriesItsOwnChannelAndServerAndStillRequiresAuthorization() async throws {
        for revokes in [false, true] {
            let primary = CoordinatorFixtureProvider(["primary": [.init(error: .noCompatibleStream)]], channels: [
                .init(id: "primary", name: "Aurora News", guideID: "aurora.ca", guideCountry: "CA")])
            let alternate = CoordinatorFixtureProvider([
                "current": [.init(lease: try CoordinatorFixtureLease("current"))],
                "alternate": [.init(error: .tunerUnavailable), .init(lease: try CoordinatorFixtureLease("alternate"))]
            ], channels: [
                .init(id: "alternate", name: "Aurora News", guideID: "aurora.ca", guideCountry: "CA"),
                .init(id: "current", name: "Boreal Weather", guideID: "boreal.ca", guideCountry: "CA")])
            let contexts: [String: LiveTVAuthorizedServerProvider] = [
                "a": .init(accountID: "a", authorizationID: "profile", kind: .jellyfin, provider: primary),
                "b": .init(accountID: "b", authorizationID: "profile", kind: .jellyfin, provider: alternate)]
            let configuration = LiveTVSourcesConfiguration(servers: [
                .init(id: "a", name: "A", accountID: "a"), .init(id: "b", name: "B", accountID: "b")])
            let imports = LiveTVImportModel(configuration: configuration, serverProviderResolver: { contexts[$0] })
            let model = LiveTVModel(channels: [])
            model.deduplicateChannels = true
            model.providerPriority = ["a", "b"]
            await imports.reload(into: model)
            let current = try XCTUnwrap(imports.serverChannelReferences.first { $0.value.channelID == "current" }?.key)
            let row = try XCTUnwrap(model.channels.first { $0.guideID == "aurora.ca" })
            var authorized = true
            let preparation = LiveTVPlaybackPreparation(serverProviderResolver: { authorized ? contexts[$0] : nil })
            let coordinator = LiveTVPlaybackCoordinator(model: model, preview: LiveTVPreviewController(model: model),
                preparation: preparation, reference: { imports.serverChannelReferences[$0] }, isAuthorized: { channel, ref in
                    authorized && LiveTVPlaybackCatalogAuthorization.allows(channel, reference: ref, model: model,
                        imports: imports, configuration: configuration)
                })
            let seeded = await coordinator.watch(current).value
            XCTAssertTrue(seeded)
            let currentID = try XCTUnwrap(preparation.current?.id)
            let failed = await coordinator.watch(row.id).value
            XCTAssertFalse(failed)
            let failure = try XCTUnwrap(coordinator.watchFailure)
            XCTAssertEqual(failure.currentToStop, currentID)
            if revokes { authorized = false }
            let retried = await coordinator.stopCurrentAndRetry(failure).value
            XCTAssertEqual(retried, !revokes)
            let opened = await alternate.opens
            XCTAssertEqual(opened, revokes ? ["current", "alternate"] : ["current", "alternate", "alternate"])
            if revokes { XCTAssertEqual(preparation.current?.id, currentID) }
            else {
                XCTAssertEqual(preparation.current?.serverReference?.channelID, "alternate")
                XCTAssertEqual(preparation.current?.channel.configuredSourceID, "b")
            }
            coordinator.stop()
            await preparation.close()
        }
    }

    func testSourceFilterUsesSelectedBackingForWatchAndPreview() async throws {
        let a = CoordinatorFixtureProvider([:], channels: [
            .init(id: "a", name: "Aurora News", guideID: "aurora.ca", guideCountry: "CA")])
        let b = CoordinatorFixtureProvider(["b": [.init(lease: try CoordinatorFixtureLease("b")),
                                                 .init(lease: try CoordinatorFixtureLease("b"))]], channels: [
            .init(id: "b", name: "Aurora News", guideID: "aurora.ca", guideCountry: "CA")])
        let contexts: [String: LiveTVAuthorizedServerProvider] = [
            "a": .init(accountID: "a", authorizationID: "profile", kind: .jellyfin, provider: a),
            "b": .init(accountID: "b", authorizationID: "profile", kind: .jellyfin, provider: b)]
        let configuration = LiveTVSourcesConfiguration(servers: [
            .init(id: "a", name: "A", accountID: "a"), .init(id: "b", name: "B", accountID: "b")])
        let imports = LiveTVImportModel(configuration: configuration, serverProviderResolver: { contexts[$0] })
        let model = LiveTVModel(channels: [])
        model.deduplicateChannels = true
        model.providerPriority = ["a", "b"]
        await imports.reload(into: model)
        let row = try XCTUnwrap(model.channels.first)
        model.configuredSourceID = "b"
        let preview = LiveTVPreviewController(model: model)
        let preparation = LiveTVPlaybackPreparation(serverProviderResolver: { contexts[$0] })
        let coordinator = LiveTVPlaybackCoordinator(model: model, preview: preview, preparation: preparation,
            reference: { imports.serverChannelReferences[$0] }, isAuthorized: { channel, ref in
                LiveTVPlaybackCatalogAuthorization.allows(channel, reference: ref, model: model, imports: imports,
                                                         configuration: configuration)
            })
        coordinator.focus(row.id)
        let request = try XCTUnwrap(preview.pendingRequest)
        let previewed = await coordinator.preparePreview(request)
        XCTAssertTrue(previewed)
        XCTAssertEqual(preparation.current?.channel.configuredSourceID, "b")
        coordinator.stop()
        let watched = await coordinator.watch(row.id).value
        XCTAssertTrue(watched)
        XCTAssertEqual(preparation.current?.channel.configuredSourceID, "b")
        let wrongProviderOpens = await a.opens
        XCTAssertTrue(wrongProviderOpens.isEmpty)
        coordinator.stop()
        await preparation.close()
    }

    func testTunerRecoveryRequiresExplicitConsentAndAwaitsCurrentCleanup() async throws {
        let closing = expectation(description: "Old tuner starts closing")
        let closeGate = CoordinatorFixtureGate()
        let first = try CoordinatorFixtureLease("one", closeEntered: closing, closeGate: closeGate)
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: first)],
            "two": [.init(error: .tunerUnavailable), .init(lease: try CoordinatorFixtureLease("two"))]
        ])
        _ = await fixture.coordinator.watch("one").value
        let oldID = try XCTUnwrap(fixture.preparation.current?.id)
        let failed = await fixture.coordinator.watch("two").value
        XCTAssertFalse(failed)
        let failure = try XCTUnwrap(fixture.coordinator.watchFailure)
        XCTAssertEqual(failure.currentToStop, oldID)
        XCTAssertEqual(fixture.preparation.current?.id, oldID)
        let before = await first.closeCalls
        XCTAssertEqual(before, 0)
        // SwiftUI can dismiss an alert before it delivers the selected action.
        fixture.coordinator.dismissFailure()
        let retry = fixture.coordinator.stopCurrentAndRetry(failure)
        await fulfillment(of: [closing], timeout: 2)
        XCTAssertNil(fixture.preparation.current)
        let beforeCleanup = await fixture.provider.opens
        XCTAssertEqual(beforeCleanup, ["one", "two"])
        await closeGate.release()
        let accepted = await retry.value
        XCTAssertTrue(accepted)
        XCTAssertEqual(fixture.preparation.current?.channel.id, "two")
        let afterCleanup = await fixture.provider.opens
        XCTAssertEqual(afterCleanup, ["one", "two", "two"])
        await fixture.preparation.close()
    }

    func testTunerFailureNeverOffersToInterruptUnrelatedIPTV() async throws {
        let fixture = CoordinatorFixture(replies: ["one": [.init(error: .tunerUnavailable)]])
        _ = await fixture.coordinator.watch("iptv").value
        let oldID = fixture.preparation.current?.id
        _ = await fixture.coordinator.watch("one").value
        let failure = try XCTUnwrap(fixture.coordinator.watchFailure)
        XCTAssertNil(failure.currentToStop)
        let retried = await fixture.coordinator.stopCurrentAndRetry(failure).value
        XCTAssertFalse(retried)
        XCTAssertEqual(fixture.preparation.current?.id, oldID)
        await fixture.preparation.close()
    }

    func testNewWatchDuringRecoveryCleanupFencesTheOldRetry() async throws {
        let closing = expectation(description: "Consented cleanup enters")
        let gate = CoordinatorFixtureGate()
        let old = try CoordinatorFixtureLease("one", closeEntered: closing, closeGate: gate)
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: old)], "two": [.init(error: .tunerUnavailable)]
        ])
        _ = await fixture.coordinator.watch("one").value
        _ = await fixture.coordinator.watch("two").value
        let failure = try XCTUnwrap(fixture.coordinator.watchFailure)
        let retry = fixture.coordinator.stopCurrentAndRetry(failure)
        await fulfillment(of: [closing], timeout: 2)
        let watched = await fixture.coordinator.watch("iptv").value
        let newID = fixture.preparation.current?.id
        await gate.release()
        let retried = await retry.value
        XCTAssertTrue(watched)
        XCTAssertFalse(retried)
        XCTAssertEqual(fixture.preparation.current?.id, newID)
        XCTAssertEqual(fixture.model.playingChannelID, "iptv")
        let opens = await fixture.provider.opens
        XCTAssertEqual(opens, ["one", "two"])
        await fixture.preparation.close()
    }

    func testCancelledRecoveryBlocksResumedPreviewUntilCleanupAndFreshChannelFocus() async throws {
        let closing = expectation(description: "Consented cleanup is suspended")
        let gate = CoordinatorFixtureGate()
        defer { Task { await gate.release() } }
        let old = try CoordinatorFixtureLease("one", closeEntered: closing, closeGate: gate)
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: old)],
            "two": [.init(error: .tunerUnavailable), .init(lease: try CoordinatorFixtureLease("two"))]
        ])
        _ = await fixture.coordinator.watch("one").value
        fixture.preview.returnToGuide(restoresFocus: false)
        fixture.coordinator.focus("two")
        _ = await fixture.coordinator.watch("two").value
        let failure = try XCTUnwrap(fixture.coordinator.watchFailure)
        fixture.preview.setBrowsingActive(false)
        let retry = fixture.coordinator.stopCurrentAndRetry(failure)
        await fulfillment(of: [closing], timeout: 2)
        fixture.coordinator.cancelWatch()
        XCTAssertNil(fixture.coordinator.pendingWatchChannelID)
        XCTAssertTrue(fixture.coordinator.isCleaningUp)
        XCTAssertFalse(fixture.coordinator.canAutoPreview)

        fixture.preview.setBrowsingActive(true)
        let cancelledFocus = try XCTUnwrap(fixture.preview.pendingRequest)
        let duringCleanup = await fixture.coordinator.preparePreview(cancelledFocus)
        XCTAssertFalse(duringCleanup)
        let beforeCleanup = await fixture.provider.opens
        XCTAssertEqual(beforeCleanup, ["one", "two"])
        await gate.release()
        let retried = await retry.value
        XCTAssertFalse(retried)
        XCTAssertFalse(fixture.coordinator.isCleaningUp)
        XCTAssertFalse(fixture.coordinator.canAutoPreview)
        fixture.coordinator.focus("two")
        let unchangedProgrammeFocus = await fixture.coordinator.preparePreview(cancelledFocus)
        XCTAssertFalse(unchangedProgrammeFocus)
        XCTAssertFalse(fixture.coordinator.canAutoPreview)

        fixture.coordinator.focus("iptv")
        fixture.coordinator.focus("two")
        XCTAssertTrue(fixture.coordinator.canAutoPreview)
        let freshFocus = try XCTUnwrap(fixture.preview.pendingRequest)
        let previewed = await fixture.coordinator.preparePreview(freshFocus)
        XCTAssertTrue(previewed)
        XCTAssertFalse(fixture.preview.isExpanded)
        XCTAssertEqual(fixture.preparation.current?.channel.id, "two")
        let opens = await fixture.provider.opens
        XCTAssertEqual(opens, ["one", "two", "two"])
        await fixture.preparation.close()
    }

    func testFreshFocusStillCannotPreviewWhileCancelledCleanupIsOutstanding() async throws {
        let closing = expectation(description: "Cleanup remains outstanding")
        let gate = CoordinatorFixtureGate()
        defer { Task { await gate.release() } }
        let old = try CoordinatorFixtureLease("one", closeEntered: closing, closeGate: gate)
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: old)], "two": [.init(error: .tunerUnavailable)]
        ])
        _ = await fixture.coordinator.watch("one").value
        fixture.preview.returnToGuide(restoresFocus: false)
        fixture.coordinator.focus("two")
        _ = await fixture.coordinator.watch("two").value
        let retry = fixture.coordinator.stopCurrentAndRetry(try XCTUnwrap(fixture.coordinator.watchFailure))
        await fulfillment(of: [closing], timeout: 2)
        fixture.coordinator.cancelWatch()
        fixture.coordinator.focus("iptv")
        fixture.preview.setBrowsingActive(true)
        let freshFocus = try XCTUnwrap(fixture.preview.pendingRequest)
        XCTAssertTrue(fixture.coordinator.isCleaningUp)
        XCTAssertFalse(fixture.coordinator.canAutoPreview)
        let blocked = await fixture.coordinator.preparePreview(freshFocus)
        XCTAssertFalse(blocked)
        XCTAssertNil(fixture.preparation.current)
        await gate.release()
        _ = await retry.value
        XCTAssertTrue(fixture.coordinator.canAutoPreview)
        let afterCleanup = await fixture.coordinator.preparePreview(freshFocus)
        XCTAssertTrue(afterCleanup)
        XCTAssertEqual(fixture.preparation.current?.channel.id, "iptv")
        await fixture.preparation.close()
    }

    func testStaleTunerRecoveryCannotStopNewCurrent() async throws {
        let fixture = CoordinatorFixture(replies: [
            "one": [.init(lease: try CoordinatorFixtureLease("one"))],
            "two": [.init(error: .tunerUnavailable)]
        ])
        _ = await fixture.coordinator.watch("one").value
        _ = await fixture.coordinator.watch("two").value
        let failure = try XCTUnwrap(fixture.coordinator.watchFailure)
        _ = await fixture.coordinator.watch("iptv").value
        let newID = fixture.preparation.current?.id
        let retried = await fixture.coordinator.stopCurrentAndRetry(failure).value
        XCTAssertFalse(retried)
        XCTAssertEqual(fixture.preparation.current?.id, newID)
        await fixture.preparation.close()
    }

    func testGuideOnlySkipsFocusOpenAndExplainsExplicitWatchWithoutOpening() async throws {
        let fixture = CoordinatorFixture()
        fixture.scope.guideOnly.insert("one")
        fixture.preview.focus("one")
        let request = try XCTUnwrap(fixture.preview.pendingRequest)
        let previewed = await fixture.coordinator.preparePreview(request)
        XCTAssertFalse(previewed)
        XCTAssertNil(fixture.coordinator.watchFailure)
        let watched = await fixture.coordinator.watch("one").value
        XCTAssertFalse(watched)
        XCTAssertEqual(fixture.coordinator.watchFailure?.isGuideOnly, true)
        let opens = await fixture.provider.opens
        XCTAssertTrue(opens.isEmpty)
        await fixture.preparation.close()
    }

    func testCatalogAuthorizationIgnoresFiltersButDetectsSourceEditsBeforeReload() async throws {
        let playlist = LiveTVPlaylistSource(
            id: "playlist", name: "Fixture", playlistURL: URL(string: "https://fixture.invalid/list.m3u")!
        )
        let configuration = LiveTVSourcesConfiguration(playlists: [playlist])
        let model = LiveTVModel(channels: [])
        let imports = LiveTVImportModel(configuration: configuration, loader: CoordinatorCatalogLoader())
        await imports.reload(into: model)
        let channel = try XCTUnwrap(model.channels.first)
        model.query = "not in this catalog"
        XCTAssertTrue(model.visibleChannels.isEmpty)
        XCTAssertTrue(LiveTVPlaybackCatalogAuthorization.allows(
            channel, reference: nil, model: model, imports: imports, configuration: configuration
        ))
        var disabled = configuration
        disabled.playlists[0].isEnabled = false
        XCTAssertFalse(LiveTVPlaybackCatalogAuthorization.allows(
            channel, reference: nil, model: model, imports: imports, configuration: disabled
        ))
        var edited = configuration
        edited.playlists[0].playlistURL = URL(string: "https://fixture.invalid/other.m3u")!
        XCTAssertFalse(LiveTVPlaybackCatalogAuthorization.allows(
            channel, reference: nil, model: model, imports: imports, configuration: edited
        ))
        var renamed = configuration
        renamed.playlists[0].name = "A different name"
        XCTAssertTrue(LiveTVPlaybackCatalogAuthorization.allows(
            channel, reference: nil, model: model, imports: imports, configuration: renamed
        ))
    }

    func testReplayReplacesPreviewAndSameChannelCanReturnToLive() async throws {
        let live = try CoordinatorFixtureLease("one", iptv: true)
        let archive = try CoordinatorFixtureLease("one", iptv: true)
        let fixture = CoordinatorFixture(kind: .iptv, replies: [
            "one": [.init(lease: live), .init(lease: try CoordinatorFixtureLease("one", iptv: true))],
            "archive-one": [.init(lease: archive)]
        ])
        fixture.coordinator.focus("one")
        let preview = await fixture.coordinator.preparePreview(try XCTUnwrap(fixture.preview.pendingRequest))
        XCTAssertTrue(preview)
        let liveID = try XCTUnwrap(fixture.preparation.current?.id)
        let end = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 60) * 60)
        let program = LiveTVProgram(id: "earlier", channelID: "one", title: "Earlier broadcast",
                                             subtitle: "", start: end.addingTimeInterval(-1800), end: end)
        let replay = await fixture.coordinator.watch("one", expandsPlayer: false, archiveProgram: program).value
        XCTAssertTrue(replay)
        let prepared = try XCTUnwrap(fixture.preparation.current)
        XCTAssertNotEqual(prepared.id, liveID)
        XCTAssertEqual(prepared.archiveProgram, program)
        guard case .archive(_, _, let duration) = prepared.input else { return XCTFail("Expected finite archive input") }
        XCTAssertEqual(duration, 1800)
        XCTAssertTrue(fixture.preview.isExpanded)
        let returned = await fixture.coordinator.watch("one").value
        XCTAssertTrue(returned)
        let returnedStream = try XCTUnwrap(fixture.preparation.current)
        XCTAssertNotEqual(returnedStream.id, prepared.id)
        XCTAssertNil(returnedStream.archiveProgram)
        guard case .stream = returnedStream.input else { return XCTFail("Expected live input") }
        let calls = await fixture.provider.opens
        let ranges = await fixture.provider.replayRequests
        XCTAssertEqual(calls, ["one", "archive-one", "one"])
        XCTAssertEqual(ranges, [DateInterval(start: program.start, end: program.end)])
        await fixture.preparation.close()
        let liveCloses = await live.closeCalls
        let archiveCloses = await archive.closeCalls
        XCTAssertEqual(liveCloses, 1)
        XCTAssertEqual(archiveCloses, 1)
    }

    func testReplayRejectsMismatchedFutureAndExpiredProgramWithoutTuningLive() async {
        let fixture = CoordinatorFixture(kind: .iptv)
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 60) * 60)
        for (channelID, offset) in [("two", -3600), ("one", 3600), ("one", -3 * 86_400)] {
            let start = now.addingTimeInterval(Double(offset))
            let program = LiveTVProgram(id: "programme", channelID: channelID, title: "", subtitle: "",
                                                 start: start, end: start.addingTimeInterval(1800))
            let accepted = await fixture.coordinator.watch("one", archiveProgram: program).value
            XCTAssertFalse(accepted)
            XCTAssertEqual(fixture.coordinator.watchFailure?.error, .archiveUnavailable)
        }
        let calls = await fixture.provider.opens
        XCTAssertTrue(calls.isEmpty)
        XCTAssertNil(fixture.preparation.current)
    }

    func testReplayDropsDelayedLeaseWhenProfileChanges() async throws {
        let gate = CoordinatorFixtureGate()
        let entered = expectation(description: "Archive lease requested")
        let lease = try CoordinatorFixtureLease("one", iptv: true)
        let fixture = CoordinatorFixture(kind: .iptv, replies: [
            "archive-one": [.init(lease: lease, entered: entered, gate: gate)]
        ])
        let end = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 60) * 60)
        let program = LiveTVProgram(id: "airing", channelID: "one", title: "", subtitle: "",
                                             start: end.addingTimeInterval(-900), end: end.addingTimeInterval(900))
        let request = fixture.coordinator.watch("one", archiveProgram: program)
        await fulfillment(of: [entered], timeout: 2)
        fixture.scope.profileID = "other"
        await gate.release()
        let accepted = await request.value
        XCTAssertFalse(accepted)
        XCTAssertNil(fixture.preparation.current)
        let closes = await lease.closeCalls
        XCTAssertEqual(closes, 1)
    }

    func testReturnToGuideDuringProxyDrainCancelsTheIncomingChannel() async throws {
        let closing = expectation(description: "previous proxy closing")
        let gate = CoordinatorFixtureGate()
        let first = try CoordinatorFixtureLease("one", closeEntered: closing, closeGate: gate, iptv: true)
        let second = try CoordinatorFixtureLease("two", iptv: true)
        let fixture = CoordinatorFixture(kind: .iptv, replies: ["one": [.init(lease: first)], "two": [.init(lease: second)]])
        fixture.coordinator.setActive(true)
        fixture.coordinator.setInteractionActive(true)
        let started = await fixture.coordinator.watch("one").value
        XCTAssertTrue(started)
        let presentation = fixture.coordinator.presentationID
        let replacement = fixture.coordinator.watch("two")
        await fulfillment(of: [closing], timeout: 2)
        XCTAssertNil(fixture.preparation.current)
        XCTAssertFalse(fixture.coordinator.ownsPlayerPresentation(UUID()))
        if fixture.coordinator.ownsPlayerPresentation(presentation) {
            fixture.coordinator.cancelWatch()
            fixture.preview.returnToGuide(restoresFocus: false)
        }
        await gate.release()
        let didReplace = await replacement.value
        XCTAssertFalse(didReplace)
        XCTAssertNotEqual(fixture.preparation.current?.channel.id, "two")
        await fixture.preparation.close()
        let closes = await second.closeCalls
        XCTAssertEqual(closes, 1)
    }

    func testSynchronizePlayerStatePreservesPresentationAndPlaybackWhileRetainedForReplacement() async throws {
        let closing = expectation(description: "Previous IPTV lease draining")
        let closeGate = CoordinatorFixtureGate()
        let first = try CoordinatorFixtureLease("one", closeEntered: closing, closeGate: closeGate, iptv: true)
        let second = try CoordinatorFixtureLease("two", iptv: true)
        let fixture = CoordinatorFixture(
            kind: .iptv,
            replies: ["one": [.init(lease: first)], "two": [.init(lease: second)]]
        )
        fixture.coordinator.setActive(true)
        fixture.coordinator.setInteractionActive(true)

        let seeded = await fixture.coordinator.watch("one").value
        XCTAssertTrue(seeded)
        let presentationID = fixture.coordinator.presentationID
        XCTAssertEqual(fixture.model.playingChannelID, "one")

        let replacement = fixture.coordinator.watch("two")
        await fulfillment(of: [closing], timeout: 2)
        XCTAssertNil(fixture.preparation.current)
        XCTAssertEqual(fixture.preparation.retainedForReplacement?.channel.id, "one")

        fixture.coordinator.synchronizePlayerState()
        XCTAssertEqual(fixture.coordinator.presentationID, presentationID)
        XCTAssertEqual(fixture.model.playingChannelID, "one")
        XCTAssertEqual(fixture.preparation.retainedForReplacement?.channel.id, "one")

        await closeGate.release()
        let replaced = await replacement.value
        XCTAssertTrue(replaced)
        XCTAssertEqual(fixture.preparation.current?.channel.id, "two")
        XCTAssertNil(fixture.preparation.retainedForReplacement)
        XCTAssertEqual(fixture.coordinator.presentationID, presentationID)
        XCTAssertEqual(fixture.model.playingChannelID, "two")
        await fixture.preparation.close()
    }

    func testWatchSynchronousCancelAndImmediateReuse() async throws {
        let openGate = CoordinatorFixtureGate()
        let first = try CoordinatorFixtureLease("one")
        let second = try CoordinatorFixtureLease("two")
        let fixture = CoordinatorFixture(
            replies: [
                "one": [.init(lease: first)],
                "two": [.init(lease: second, gate: openGate)]
            ]
        )
        fixture.coordinator.setActive(true)
        fixture.coordinator.setInteractionActive(true)

        let started = await fixture.coordinator.watch("one").value
        XCTAssertTrue(started)
        let firstPreparedID = try XCTUnwrap(fixture.preparation.current?.id)

        let reuseTask = fixture.coordinator.watch("one")
        let reused = await reuseTask.value
        XCTAssertTrue(reused)
        XCTAssertEqual(fixture.preparation.current?.id, firstPreparedID)
        XCTAssertNil(fixture.coordinator.pendingWatchChannelID)
        let opensAfterReuse = await fixture.provider.opens
        XCTAssertEqual(opensAfterReuse, ["one"])

        let cancelledTask = fixture.coordinator.watch("two")
        fixture.coordinator.cancelWatch()
        XCTAssertNil(fixture.coordinator.pendingWatchChannelID)
        await openGate.release()
        let cancelledResult = await cancelledTask.value
        XCTAssertFalse(cancelledResult)
        XCTAssertEqual(fixture.preparation.current?.id, firstPreparedID)
        await fixture.preparation.close()
        let opensAfterCancel = await fixture.provider.opens
        let secondCloses = await second.closeCalls
        if opensAfterCancel.contains("two") {
            XCTAssertEqual(secondCloses, 1)
        } else {
            XCTAssertEqual(secondCloses, 0)
        }
    }
}

@MainActor
private final class CoordinatorFixture {
    let model: LiveTVModel
    let preview: LiveTVPreviewController
    let preparation: LiveTVPlaybackPreparation
    let coordinator: LiveTVPlaybackCoordinator
    let scope = CoordinatorFixtureScope()
    let provider: CoordinatorFixtureProvider

    init(kind: LiveTVSource = .jellyfin, replies: [String: [CoordinatorFixtureProvider.Reply]] = [:]) {
        let provider = CoordinatorFixtureProvider(replies)
        self.provider = provider
        let channels = ["iptv", "one", "two"].enumerated().map { index, id in
            LiveTVChannel(
                id: id, number: index + 1, name: id, category: "Fixture", symbol: "tv",
                accent: 0, source: id == "iptv" ? .iptv : kind, tagline: "",
                streamURL: id == "iptv" ? URL(string: "https://fixture.invalid/public.m3u8") : nil,
                configuredSourceID: id == "iptv" ? "playlist" : "server",
                replayAvailability: id != "iptv" && kind == .iptv ? .init(retentionDays: 2) : nil
            )
        }
        model = LiveTVModel(channels: channels)
        preview = LiveTVPreviewController(model: model)
        let scope = scope
        let profile = scope.profileID
        let model = model
        preparation = LiveTVPlaybackPreparation(serverProviderResolver: { id in
            guard id == "account", scope.profileID == profile else { return nil }
            return LiveTVAuthorizedServerProvider(
                accountID: id, authorizationID: scope.authorizationID, kind: kind, provider: provider
            )
        }, authenticatedHTTPResolver: CoordinatorFixtureResolver())
        coordinator = LiveTVPlaybackCoordinator(
            model: model, preview: preview, preparation: preparation,
            reference: { id in
                guard id != "iptv" else { return nil }
                return LiveTVServerChannelReference(
                    sourceID: "server", accountID: "account",
                    authorizationID: scope.authorizationID, channelID: id
                )
            },
            isAuthorized: { channel, _ in
                scope.profileID == profile && model.channel(id: channel.id) != nil
                    && scope.enabledSources.contains(channel.configuredSourceID ?? "")
            },
            isGuideOnly: { scope.guideOnly.contains($0) }
        )
    }
}

@MainActor
private final class CoordinatorFixtureScope {
    var profileID = "profile"
    var authorizationID = "server-user"
    var enabledSources: Set<String> = ["playlist", "server"]
    var guideOnly: Set<String> = []
}

private actor CoordinatorFixtureGate {
    private var isReleased = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isReleased else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        isReleased = true
        let waiters = waiters
        self.waiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}

private actor CoordinatorFixtureLease: LiveTVStreamLease {
    nonisolated let playbackSource: PlaybackSource
    let reportEntered: XCTestExpectation?
    let reportGate: CoordinatorFixtureGate?
    let closeEntered: XCTestExpectation?
    let closeGate: CoordinatorFixtureGate?
    private(set) var reports: [LiveTVPlaybackUpdate] = []
    private(set) var closeCalls = 0

    init(
        _ channel: String,
        reportEntered: XCTestExpectation? = nil,
        reportGate: CoordinatorFixtureGate? = nil,
        closeEntered: XCTestExpectation? = nil,
        closeGate: CoordinatorFixtureGate? = nil,
        iptv: Bool = false
    ) throws {
        if iptv {
            playbackSource = .authenticatedHTTP(try AuthenticatedHTTPPlaybackLocator(
                provider: .iptv, accountID: "account", credentialRevision: .init(), itemID: channel,
                deliveryMode: .hls,
                resource: .init(pathBase: .configuredBaseURL, path: "\(channel).m3u8"),
                playSessionID: channel
            ))
        } else {
            playbackSource = .publicURL(try SecretFreeURLSource(
                url: URL(string: "https://fixture.invalid/\(channel).m3u8")!
            ))
        }
        self.reportEntered = reportEntered
        self.reportGate = reportGate
        self.closeEntered = closeEntered
        self.closeGate = closeGate
    }

    func report(_ update: LiveTVPlaybackUpdate) async {
        reports.append(update)
        if update.state == .started {
            reportEntered?.fulfill()
            await reportGate?.wait()
        }
    }

    func close() async {
        closeCalls += 1
        closeEntered?.fulfill()
        await closeGate?.wait()
    }
}

@MainActor
private final class CoordinatorFixtureResolver: AuthenticatedHTTPResourceResolving {
    func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL {
        URL(string: "https://fixture.invalid/\(locator.itemID).m3u8")!
    }
}

private actor CoordinatorFixtureProvider: ServerLiveTVProviding {
    struct Reply: Sendable {
        var lease: CoordinatorFixtureLease?
        var error: ServerLiveTVError?
        var entered: XCTestExpectation?
        var gate: CoordinatorFixtureGate?
    }

    private var replies: [String: [Reply]]
    private let channels: [ServerLiveTVChannel]
    private(set) var opens: [String] = []
    private(set) var replayRequests: [DateInterval] = []

    init(_ replies: [String: [Reply]], channels: [ServerLiveTVChannel] = []) {
        self.replies = replies
        self.channels = channels
    }
    func liveTVAvailability() -> ServerLiveTVAvailability {
        .init(status: .available, channelCount: replies.count)
    }
    func liveTVChannels() -> [ServerLiveTVChannel] { channels }
    func liveTVGuide(channelIDs: [String], from: Date, to: Date) -> [ServerLiveTVProgramme] { [] }

    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease {
        try await open(id)
    }

    func openLiveTVReplay(id: String, start: Date, end: Date) async throws -> any LiveTVStreamLease {
        replayRequests.append(DateInterval(start: start, end: end))
        return try await open("archive-\(id)")
    }

    private func open(_ id: String) async throws -> any LiveTVStreamLease {
        opens.append(id)
        guard var responses = replies[id], !responses.isEmpty else {
            XCTFail("Unexpected fixture open")
            throw ServerLiveTVError.invalidChannel
        }
        let response = responses.removeFirst()
        replies[id] = responses
        response.entered?.fulfill()
        await response.gate?.wait()
        if let error = response.error { throw error }
        guard let lease = response.lease else { throw ServerLiveTVError.noCompatibleStream }
        return lease
    }
}

private struct CoordinatorCatalogLoader: LiveTVSourceLoading {
    func loadPlaylist(from url: URL) async throws -> LiveTVPlaylistImport {
        try LiveTVPlaylistParser(baseURL: url).parse("""
        #EXTM3U
        #EXTINF:-1 tvg-id="fixture",Fixture channel
        https://fixture.invalid/channel.m3u8
        """)
    }

    func loadGuide(
        from url: URL, channels: [LiveTVChannel], now: Date
    ) async throws -> LiveTVGuideImport {
        XCTFail("Fixture has no guide source")
        throw LiveTVSourceImportError.invalidGuide
    }
}
