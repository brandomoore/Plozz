import CryptoKit
import Foundation
import XCTest
@testable import CoreModels

final class LiveTVPortableSyncTests: XCTestCase {
    private let profileID = "profile"
    private typealias StoredRecord = LiveTVPortableSyncAdapter.StoredRecord

    func testCategoryRulesRegionAndIndividualExceptionsSyncWithoutExpandingFavorites() throws {
        let sender = try makeFixture()
        let receiver = try makeFixture()
        var organization = LiveTVChannelOrganization()
        let category = LiveTVCategoryRule(sourceID: "playlist", name: "News", visibility: .hidden, isFavorite: true)
        organization.setCategory(category)
        organization.region = .init(isEnabled: true, countries: ["US"], languages: ["English"])
        organization.shownChannelIDs = ["shown"]
        organization.excludedFavoriteIDs = ["unfavorite"]
        try sender.preferences.save(.init(organization: organization))
        let records = try sender.adapter.capture(sourceStore: sender.sources, fallback: [:])
        XCTAssertEqual(records.count, 4)
        _ = try receiver.adapter.apply(records.mapValues(Optional.some), sourceStore: receiver.sources)
        XCTAssertEqual(try receiver.preferences.load().organization, organization)
        XCTAssertTrue(try receiver.preferences.load().favoriteIDs.isEmpty)
        XCTAssertEqual(try receiver.adapter.capture(sourceStore: receiver.sources, fallback: records), records)
        try sender.preferences.save(.empty)
        let cleared = try sender.adapter.capture(sourceStore: sender.sources, fallback: records)
        _ = try receiver.adapter.apply(cleared.mapValues(Optional.some), sourceStore: receiver.sources)
        XCTAssertEqual(try receiver.preferences.load().organization, .init())
        let bytes = try XCTUnwrap(cleared[recordKey(.category, category.id).recordName])
        XCTAssertTrue(try LiveTVPortableRecord.decode(bytes, key: recordKey(.category, category.id)).isDeleted)
    }

    func testCategoryAndRegionRecordsRejectWrongIdentityAndProfile() throws {
        let fixture = try makeFixture()
        let category = LiveTVCategoryRule(sourceID: "playlist", name: "News", visibility: .hidden)
        let invalid = try LiveTVPortableRecord(category: category).encoded()
        let changes: [String: Data?] = [
            recordKey(.category, "wrong-id").recordName: invalid,
            recordKey(.region, "wrong-region").recordName: try LiveTVPortableRecord(region: .init()).encoded(),
            LiveTVPortableRecordKey(profileID: "different-profile", kind: .category, entityID: category.id).recordName: invalid
        ]
        _ = try fixture.adapter.apply(changes, sourceStore: fixture.sources)
        XCTAssertEqual(try fixture.preferences.load(), .empty)
    }

    @MainActor
    func testCaptureInputsIgnoreRecentsButDetectPreferencesJournalEditsAndEviction() async throws {
        let fixture = try makeFixture()
        try fixture.preferences.save(.init(favoriteIDs: ["channel"]))
        let records = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        let initial = try await fixture.adapter.captureInputs(sourceStore: fixture.sources)
        let repeated = try await fixture.adapter.captureInputs(sourceStore: fixture.sources)
        XCTAssertEqual(initial, repeated)
        try fixture.preferences.save(.init(favoriteIDs: ["channel"], recentChannelIDs: ["recent"]))
        let recent = try await fixture.adapter.captureInputs(sourceStore: fixture.sources)
        XCTAssertEqual(initial, recent)
        try fixture.preferences.save(.init(favoriteIDs: ["channel", "another"]))
        let changed = try await fixture.adapter.captureInputs(sourceStore: fixture.sources)
        XCTAssertNotEqual(initial, changed)
        _ = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: records)
        let committed = try await fixture.adapter.captureInputs(sourceStore: fixture.sources)
        XCTAssertNotEqual(changed, committed)
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(
            at: fixture.root, includingPropertiesForKeys: nil
        ))
        let file = try XCTUnwrap((enumerator.allObjects as? [URL])?.first { $0.pathExtension == "record" })
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data("corrupt".utf8))
        try handle.close()
        let corrupted = try await fixture.adapter.captureInputs(sourceStore: fixture.sources)
        XCTAssertNotEqual(committed, corrupted, "In-place edits must invalidate without decoding payloads")
        try FileManager.default.removeItem(at: file)
        let evicted = try await fixture.adapter.captureInputs(sourceStore: fixture.sources)
        XCTAssertNotEqual(corrupted, evicted)
    }

    @MainActor
    func testJournalCommitKeepsMainActorResponsiveAndDoesNotExposeUncommittedRecords() async throws {
        let entered = expectation(description: "Background journal write")
        let release = DispatchSemaphore(value: 0)
        let fixture = try makeFixture(requiresPreparedJournal: true, writeFile: { data, url in
            XCTAssertFalse(Thread.isMainThread)
            if url.pathExtension == "record" {
                entered.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
            }
            try data.write(to: url, options: .atomic)
        })
        defer { release.signal() }
        try fixture.preferences.save(.init(favoriteIDs: ["channel"]))
        try await fixture.adapter.prepareForOperation()
        var returned = false
        let capture = Task { @MainActor in
            let records = try await fixture.adapter.committingJournal {
                XCTAssertTrue(Thread.isMainThread, "Authority and local-store application stay on main")
                return try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
            }
            returned = true
            return records
        }
        await fulfillment(of: [entered], timeout: 3)
        XCTAssertFalse(returned, "Cloud capture must await the durable journal")
        do {
            _ = try await fixture.adapter.captureInputs(sourceStore: fixture.sources)
            XCTFail("An in-flight commit must not authorize a no-op receipt")
        } catch {
            XCTAssertEqual(error as? LiveTVPortableSyncAdapter.PreparationError, .journalChanged)
        }
        XCTAssertThrowsError(try fixture.adapter.preparedJournalRevision()) {
            XCTAssertEqual($0 as? LiveTVPortableSyncAdapter.PreparationError, .journalChanged)
        }
        release.signal()
        let records = try await capture.value
        XCTAssertTrue(returned)
        let restarted = LiveTVPortableSyncAdapter(
            directory: fixture.root, profileID: profileID, defaults: fixture.defaults
        )
        XCTAssertEqual(try restarted.capture(sourceStore: fixture.sources, fallback: records), records)
    }

    @MainActor
    func testFailedBackgroundCommitDoesNotReturnCaptureAndCanRetry() async throws {
        let gate = PortableJournalWriteGate()
        gate.shouldFail = true
        let fixture = try makeFixture(requiresPreparedJournal: true, writeFile: { data, url in
            XCTAssertFalse(Thread.isMainThread)
            if gate.shouldFail { throw CocoaError(.fileWriteNoPermission) }
            try data.write(to: url, options: .atomic)
        })
        try fixture.preferences.save(.init(favoriteIDs: ["channel"]))
        try await fixture.adapter.prepareForOperation()
        do {
            _ = try await fixture.adapter.committingJournal {
                try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
            }
            XCTFail("A failed commit must not look like a successful cloud capture")
        } catch {
            XCTAssertEqual((error as NSError).code, CocoaError.fileWriteNoPermission.rawValue)
        }
        gate.shouldFail = false
        try await fixture.adapter.prepareForOperation()
        let retried = try await fixture.adapter.committingJournal {
            try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        }
        XCTAssertNotNil(retried[recordKey(.channel, "channel").recordName])
    }

    @MainActor
    func testUnchangedCaptureDoesNotRewriteJournalOrObservationReceipts() async throws {
        let gate = PortableJournalWriteGate()
        let fixture = try makeFixture(requiresPreparedJournal: true, writeFile: { data, url in
            gate.recordWrite()
            try data.write(to: url, options: .atomic)
        })
        try fixture.preferences.save(.init(favoriteIDs: ["channel"]))
        try await fixture.adapter.prepareForOperation()
        let initial = try await fixture.adapter.committingJournal {
            try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        }
        let initialCount = gate.writes
        XCTAssertGreaterThan(initialCount, 0)
        try await fixture.adapter.prepareForOperation(records: initial.mapValues(Optional.some))
        let repeated = try await fixture.adapter.committingJournal {
            try fixture.adapter.capture(sourceStore: fixture.sources, fallback: initial)
        }
        XCTAssertEqual(repeated, initial)
        XCTAssertEqual(gate.writes, initialCount)
    }

    @MainActor
    func testCancellationDuringJournalCommitReleasesFenceAndPreservesLocalEditForRetry() async throws {
        let entered = expectation(description: "Journal write blocked")
        let release = DispatchSemaphore(value: 0)
        let gate = PortableJournalWriteGate()
        let fixture = try makeFixture(requiresPreparedJournal: true, writeFile: { data, url in
            if url.pathExtension == "record", gate.writes == 0 {
                gate.recordWrite()
                entered.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
            }
            try data.write(to: url, options: .atomic)
        })
        defer { release.signal() }
        try fixture.preferences.save(.init(favoriteIDs: ["channel"]))
        try await fixture.adapter.prepareForOperation()
        let capture = Task { @MainActor in
            try await fixture.adapter.committingJournal {
                try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
            }
        }
        await fulfillment(of: [entered], timeout: 3)
        try fixture.preferences.save(.init(favoriteIDs: ["channel", "new-local-edit"]))
        capture.cancel()
        release.signal()
        do {
            _ = try await capture.value
            XCTFail("Cancelled capture must not publish")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        try await fixture.adapter.prepareForOperation()
        let retried = try await fixture.adapter.committingJournal {
            try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        }
        XCTAssertNotNil(retried[recordKey(.channel, "new-local-edit").recordName])
        XCTAssertEqual(try fixture.preferences.load().favoriteIDs, ["channel", "new-local-edit"])
    }

    @MainActor
    func testJournalObservationReceiptIsWrittenAfterAllRecords() async throws {
        let gate = PortableJournalWriteGate()
        let fixture = try makeFixture(requiresPreparedJournal: true, writeFile: { data, url in
            if url.lastPathComponent == "observed-local.json" {
                XCTAssertEqual(gate.writes, 2, "Receipt cannot get ahead of either record")
            } else {
                gate.recordWrite()
            }
            try data.write(to: url, options: .atomic)
        })
        try fixture.preferences.save(.init(favoriteIDs: ["first", "second"]))
        try await fixture.adapter.prepareForOperation()
        _ = try await fixture.adapter.committingJournal {
            try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        }
        XCTAssertEqual(gate.writes, 2)
    }

    func testConsentCannotBeBorrowedWhenRootNamespaceOwnerChanges() throws {
        let fixture = try makeFixture()
        let original = LiveTVPortableSyncPreferenceStore(
            defaults: fixture.defaults, profileID: "original", namespace: nil
        )
        let replacement = LiveTVPortableSyncPreferenceStore(
            defaults: fixture.defaults, profileID: "replacement", namespace: nil
        )
        original.isEnabled = true
        XCTAssertTrue(original.isEnabled)
        XCTAssertFalse(replacement.isEnabled)
        replacement.isEnabled = true
        XCTAssertTrue(replacement.isEnabled)
        XCTAssertFalse(original.isEnabled)
    }

    func testReenablingReplaysMissedRemoteChangesWithoutOverwritingOfflineEdits() throws {
        let fixture = try makeFixture()
        let consent = LiveTVPortableSyncPreferenceStore(defaults: fixture.defaults, profileID: profileID)
        try fixture.preferences.save(.init(
            favoriteIDs: ["a", "b"], channelOverrides: ["a": .init(name: "Original"), "b": .init(name: "Original")]
        ))
        let initial = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        var baseline = initial
        for id in ["a", "b"] {
            let key = recordKey(.channel, id)
            let previous = try LiveTVPortableRecord.decode(try XCTUnwrap(initial[key.recordName]), key: key)
            var value = try XCTUnwrap(previous.channel)
            value.metadata = .init(name: "Remote")
            baseline[key.recordName] = try LiveTVPortableRecord(channel: value).encoded()
        }
        consent.isEnabled = false
        _ = try fixture.adapter.apply(baseline.mapValues(Optional.some), sourceStore: fixture.sources)
        try fixture.preferences.save(.init(
            favoriteIDs: ["a", "b"], channelOverrides: ["a": .init(name: "Original"), "b": .init(name: "Local edit")]
        ))
        consent.isEnabled = true
        let captured = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: baseline)
        XCTAssertEqual(try fixture.preferences.load().channelOverrides["a"]?.name, "Remote")
        XCTAssertEqual(try fixture.preferences.load().channelOverrides["b"]?.name, "Local edit")
        XCTAssertEqual(captured[recordKey(.channel, "a").recordName], baseline[recordKey(.channel, "a").recordName])
        XCTAssertNotEqual(captured[recordKey(.channel, "b").recordName], baseline[recordKey(.channel, "b").recordName])
    }

    func testUnloadedCatalogDoesNotErasePreviouslyReceivedNativeIdentityHint() throws {
        let fixture = try makeFixture()
        let key = recordKey(.channel, "channel")
        let hint = LiveTVPortableChannelIdentityHint(sourceID: "source", nativeID: "native")
        let bytes = try LiveTVPortableRecord(channel: .init(isFavorite: true, identityHint: hint)).encoded()
        _ = try fixture.adapter.apply([key.recordName: bytes], sourceStore: fixture.sources)
        try fixture.adapter.acknowledgeIdentityHints(["channel"])
        let captured = try fixture.adapter.capture(
            sourceStore: fixture.sources, identityHints: [:], fallback: [key.recordName: bytes]
        )
        let result = try LiveTVPortableRecord.decode(try XCTUnwrap(captured[key.recordName]), key: key)
        XCTAssertEqual(result.channel?.identityHint, hint)
    }

    func testStaleFallbackCannotUndoFreshApplyBeforeOrAfterFirstCapture() throws {
        for capturesFirst in [false, true] {
            let fixture = try makeFixture()
            let key = recordKey(.channel, "channel")
            let old = try LiveTVPortableRecord(channel: .init(isFavorite: true)).encoded()
            let deleted = try LiveTVPortableRecord(isDeleted: true).encoded()
            _ = try fixture.adapter.apply([key.recordName: old], sourceStore: fixture.sources)
            if capturesFirst {
                _ = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [key.recordName: old])
            }
            _ = try fixture.adapter.apply([key.recordName: deleted], sourceStore: fixture.sources)
            for _ in 0..<2 {
                let captured = try fixture.adapter.capture(
                    sourceStore: fixture.sources, fallback: [key.recordName: old]
                )
                XCTAssertEqual(captured[key.recordName], deleted)
                XCTAssertTrue(try fixture.preferences.load().favoriteIDs.isEmpty)
            }
        }
    }

    func testFreshApplyDoesNotConsumeMissedReplayForUnrelatedRecords() throws {
        let fixture = try makeFixture()
        let consent = LiveTVPortableSyncPreferenceStore(defaults: fixture.defaults, profileID: profileID)
        try fixture.preferences.save(.init(
            favoriteIDs: ["a", "b"], channelOverrides: ["a": .init(name: "Initial"), "b": .init(name: "Initial")]
        ))
        let initial = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        consent.isEnabled = false
        var missed = initial
        for id in ["a", "b"] {
            let key = recordKey(.channel, id)
            var channel = try XCTUnwrap(LiveTVPortableRecord.decode(
                XCTUnwrap(initial[key.recordName]), key: key
            ).channel)
            channel.metadata = .init(name: "Missed")
            missed[key.recordName] = try LiveTVPortableRecord(channel: channel).encoded()
        }
        consent.isEnabled = true
        let freshKey = recordKey(.channel, "a")
        var fresh = try XCTUnwrap(LiveTVPortableRecord.decode(
            XCTUnwrap(missed[freshKey.recordName]), key: freshKey
        ).channel)
        fresh.metadata = .init(name: "Latest")
        _ = try fixture.adapter.apply(
            [freshKey.recordName: LiveTVPortableRecord(channel: fresh).encoded()], sourceStore: fixture.sources
        )
        _ = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: missed)
        XCTAssertEqual(try fixture.preferences.load().channelOverrides["a"]?.name, "Latest")
        XCTAssertEqual(try fixture.preferences.load().channelOverrides["b"]?.name, "Missed")
    }

    func testFailedApplyRetriesExactFallbackWithoutOverwritingLaterLocalEdit() throws {
        for editsLocally in [false, true] {
            let fixture = try makeFixture()
            try fixture.preferences.save(.init(
                favoriteIDs: ["channel"], channelOverrides: ["channel": .init(name: "Initial")]
            ))
            let initial = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
            let key = recordKey(.channel, "channel")
            var remote = try XCTUnwrap(LiveTVPortableRecord.decode(
                XCTUnwrap(initial[key.recordName]), key: key
            ).channel)
            remote.metadata = .init(name: "Remote")
            let bytes = try LiveTVPortableRecord(channel: remote).encoded()
            XCTAssertThrowsError(try fixture.adapter.apply(
                [key.recordName: bytes], sourceStore: UnavailablePortableSources()
            ))
            if editsLocally {
                try fixture.preferences.save(.init(
                    favoriteIDs: ["channel"], channelOverrides: ["channel": .init(name: "Local")]
                ))
            }
            for _ in 0..<2 {
                _ = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [key.recordName: bytes])
                XCTAssertEqual(
                    try fixture.preferences.load().channelOverrides["channel"]?.name,
                    editsLocally ? "Local" : "Remote"
                )
            }
        }
    }

    func testExplicitHintClearIsNotEchoedBackFromUnchangedCachedEvidence() throws {
        let fixture = try makeFixture()
        let key = recordKey(.channel, "channel")
        let hint = LiveTVPortableChannelIdentityHint(sourceID: "source", nativeID: "native")
        let original = try LiveTVPortableRecord(channel: .init(isFavorite: true, identityHint: hint)).encoded()
        _ = try fixture.adapter.apply([key.recordName: original], sourceStore: fixture.sources)
        try fixture.adapter.acknowledgeIdentityHints(["channel"])
        let cleared = try LiveTVPortableRecord(channel: .init(isFavorite: true)).encoded()
        _ = try fixture.adapter.apply([key.recordName: cleared], sourceStore: fixture.sources)
        let pending = try fixture.adapter.deferredIdentityHints()
        XCTAssertTrue(pending.keys.contains("channel"))
        XCTAssertNil(try XCTUnwrap(pending["channel"]))
        try fixture.adapter.acknowledgeIdentityHints(["channel"])
        let capture = try fixture.adapter.capture(
            sourceStore: fixture.sources, identityHints: ["channel": hint], fallback: [key.recordName: cleared]
        )
        let removed = try LiveTVPortableRecord.decode(try XCTUnwrap(capture[key.recordName]), key: key)
        XCTAssertNil(removed.channel?.identityHint)
        let changedHint = LiveTVPortableChannelIdentityHint(sourceID: "source", nativeID: "new-evidence")
        let changed = try fixture.adapter.capture(
            sourceStore: fixture.sources, identityHints: ["channel": changedHint], fallback: capture
        )
        XCTAssertEqual(
            try LiveTVPortableRecord.decode(XCTUnwrap(changed[key.recordName]), key: key).channel?.identityHint,
            changedHint
        )
    }

    func testCachedNativeHintCannotResurrectExplicitlyDeletedChannelState() throws {
        let fixture = try makeFixture()
        let key = recordKey(.channel, "channel")
        let hint = LiveTVPortableChannelIdentityHint(sourceID: "source", nativeID: "native")
        let original = try LiveTVPortableRecord(channel: .init(isFavorite: true, identityHint: hint)).encoded()
        _ = try fixture.adapter.apply([key.recordName: original], sourceStore: fixture.sources)
        let deleted = try LiveTVPortableRecord(isDeleted: true).encoded()
        _ = try fixture.adapter.apply([key.recordName: deleted], sourceStore: fixture.sources)
        try fixture.adapter.acknowledgeIdentityHints(["channel"])
        let capture = try fixture.adapter.capture(
            sourceStore: fixture.sources, identityHints: ["channel": hint], fallback: [key.recordName: deleted]
        )
        XCTAssertTrue(try LiveTVPortableRecord.decode(XCTUnwrap(capture[key.recordName]), key: key).isDeleted)
    }

    func testConsentDefaultsOffAndDoesNotTransferWithProfileSettings() throws {
        let fixture = try makeFixture(enabled: false)
        let key = recordKey(.channel, "channel")
        let bytes = try LiveTVPortableRecord(channel: .init(isFavorite: true)).encoded()
        XCTAssertFalse(fixture.adapter.isEnabled)
        XCTAssertEqual(try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [key.recordName: bytes]), [key.recordName: bytes])
        XCTAssertEqual(try fixture.adapter.apply([key.recordName: bytes], sourceStore: fixture.sources).appliedCount, 0)
        XCTAssertEqual(try fixture.preferences.load(), .empty)
        XCTAssertFalse(ProfileSettingsTransfer.transferableBaseKeys.contains("com.plozz.liveTV.portableSync.enabled"))
    }

    func testPreferencesRoundTripPreservesLocalRecentsBrowseAndCanonicalRemoteBytes() throws {
        let sender = try makeFixture()
        let receiver = try makeFixture()
        try sender.preferences.save(.init(
            favoriteIDs: ["b", "a"], recentChannelIDs: ["sender-recent"],
            hiddenChannels: [.init(id: "hidden", name: "Hidden")],
            favoriteOrder: ["b", "a"], favoriteChannels: [.init(id: "a", name: "Favorite A")],
            channelOverrides: ["a": .init(name: "My name", category: "My group", language: "en", country: "US")],
            browse: .init(sort: "sender-sort", favoritesOnly: true)
        ))
        try receiver.preferences.save(.init(
            recentChannelIDs: ["receiver-recent"], browse: .init(sort: "receiver-sort")
        ))
        let records = try sender.adapter.capture(sourceStore: sender.sources, fallback: [:])
        _ = try receiver.adapter.apply(records.mapValues(Optional.some), sourceStore: receiver.sources)
        let prefs = try receiver.preferences.load()
        XCTAssertEqual(prefs.favoriteIDs, ["a", "b"])
        XCTAssertEqual(prefs.favoriteOrder, ["b", "a"])
        XCTAssertEqual(prefs.favoriteChannels, [.init(id: "a", name: "Favorite A")])
        XCTAssertEqual(prefs.channelOverrides["a"]?.name, "My name")
        XCTAssertEqual(prefs.hiddenChannelIDs, ["hidden"])
        XCTAssertEqual(prefs.recentChannelIDs, ["receiver-recent"])
        XCTAssertEqual(prefs.browse.sort, "receiver-sort")
        XCTAssertTrue(try receiver.adapter.deferredIdentityHints().isEmpty)
        XCTAssertTrue(try receiver.adapter.deferredGuideMappings().isEmpty)
        let recaptured = try receiver.adapter.capture(sourceStore: receiver.sources, fallback: records)
        XCTAssertEqual(recaptured, records)
    }

    func testUnfavoriteAndUnhideAreExplicitAndDoNotDeleteUnrelatedPeerChanges() throws {
        let sender = try makeFixture()
        let receiver = try makeFixture()
        try sender.preferences.save(.init(favoriteIDs: ["a"], hiddenChannels: [.init(id: "a", name: "A")]))
        let initial = try sender.adapter.capture(sourceStore: sender.sources, fallback: [:])
        _ = try receiver.adapter.apply(initial.mapValues(Optional.some), sourceStore: receiver.sources)
        try sender.preferences.save(.empty)
        let cleared = try sender.adapter.capture(sourceStore: sender.sources, fallback: initial)
        try receiver.preferences.save(.init(favoriteIDs: ["a", "unrelated"], hiddenChannels: [.init(id: "a", name: "A")]))
        _ = try receiver.adapter.apply(cleared.mapValues(Optional.some), sourceStore: receiver.sources)
        XCTAssertEqual(try receiver.preferences.load().favoriteIDs, ["unrelated"])
        XCTAssertTrue(try receiver.preferences.load().hiddenChannels.isEmpty)
    }

    func testPlaylistCredentialsStayLocalAndPendingDescriptorPreservesPausedState() throws {
        let sender = try makeFixture()
        let receiver = try makeFixture()
        let source = LiveTVPlaylistSource(
            id: "source", name: "News",
            playlistURL: URL(string: "https://host.test/path-password/list.m3u?token=query-secret")!,
            guideURLs: [URL(string: "https://host.test/guide-secret.xml")!], isEnabled: false
        )
        try sender.sources.save(.init(playlists: [source]))
        let records = try sender.adapter.capture(sourceStore: sender.sources, fallback: [:])
        let encoded = records.values.map { String(decoding: $0, as: UTF8.self) }.joined()
        for secret in ["path-password", "query-secret", "guide-secret", "https://"] {
            XCTAssertFalse(encoded.contains(secret))
        }
        let report = try receiver.adapter.apply(records.mapValues(Optional.some), sourceStore: receiver.sources)
        XCTAssertTrue(try receiver.sources.load().playlists.isEmpty)
        XCTAssertEqual(report.pendingPlaylists["source"]?.isEnabled, false)
        XCTAssertEqual(try receiver.adapter.capture(sourceStore: receiver.sources, fallback: records), records)
    }

    func testRemovingSourceKeepsTombstoneAndFavoritesAndCannotRetargetServer() throws {
        let fixture = try makeFixture()
        let source = LiveTVPlaylistSource(id: "source", name: "News", playlistURL: URL(string: "https://host.test/list.m3u")!)
        try fixture.sources.save(.init(playlists: [source], servers: [
            .init(id: "server", name: "Original", accountID: "allowed-account")
        ]))
        try fixture.preferences.save(.init(favoriteIDs: ["recoverable-channel"]))
        let before = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        var config = try fixture.sources.load()
        config.playlists = []
        try fixture.sources.save(config)
        let after = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: before)
        let sourceKey = recordKey(.source, "source")
        XCTAssertTrue(try LiveTVPortableRecord.decode(XCTUnwrap(after[sourceKey.recordName]), key: sourceKey).isDeleted)
        XCTAssertEqual(try fixture.adapter.capture(sourceStore: fixture.sources, fallback: before), after)
        let malicious = try LiveTVPortableRecord(source: .init(
            kind: .server, name: "Different", isEnabled: true, accountID: "other-account"
        )).encoded()
        _ = try fixture.adapter.apply([recordKey(.source, "server").recordName: malicious], sourceStore: fixture.sources)
        XCTAssertEqual(try fixture.sources.load().servers.first?.accountID, "allowed-account")
        XCTAssertEqual(try fixture.preferences.load().favoriteIDs, ["recoverable-channel"])
    }

    func testServerDescriptorRoundTripAndUnavailableStorageDoNotDeleteSavedSources() throws {
        let sender = try makeFixture()
        let receiver = try makeFixture()
        let saved = LiveTVSourcesConfiguration(servers: [
            .init(id: "saved-server", name: "Live playlist", accountID: "iptv-account")
        ])
        try sender.sources.save(saved)
        let initial = try sender.adapter.capture(sourceStore: sender.sources, fallback: [:])
        _ = try receiver.adapter.apply(initial.mapValues(Optional.some), sourceStore: receiver.sources)
        XCTAssertTrue(try receiver.sources.load().servers.isEmpty, "A descriptor cannot enroll an account.")
        let returned = try receiver.adapter.capture(sourceStore: receiver.sources, fallback: initial)
        XCTAssertEqual(returned, initial, "An unconfigured peer must not invent source deletions.")
        _ = try sender.adapter.apply(returned.mapValues(Optional.some), sourceStore: sender.sources)
        let savedWithReceipt = try sender.sources.load()
        XCTAssertEqual(savedWithReceipt.servers, saved.servers)
        XCTAssertEqual(savedWithReceipt.playlists, saved.playlists)
        XCTAssertNotNil(savedWithReceipt.serverSyncCheckpoint)
        XCTAssertThrowsError(try sender.adapter.capture(sourceStore: UnavailablePortableSources(), fallback: initial))
        XCTAssertEqual(try sender.adapter.capture(sourceStore: sender.sources, fallback: initial), initial)
        XCTAssertEqual(try sender.sources.load(), savedWithReceipt)
        XCTAssertTrue(try LiveTVServerEnrollmentSuppressionStore(
            defaults: sender.defaults, profileID: profileID
        ).suppressedAccountIDs().isEmpty)
    }

    func testDelayedCloudRemovalCannotEraseServerReaddedBeforeCapture() throws {
        let fixture = try makeFixture()
        let source = LiveTVServerSource(id: "server", name: "IPTV", accountID: "iptv-account")
        let key = recordKey(.source, source.id)
        try fixture.sources.save(.init(servers: [source]))
        let initial = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        try fixture.sources.save(.empty)
        let removed = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: initial)
        try fixture.sources.save(.init(servers: [source]))
        try LiveTVServerEnrollmentSuppressionStore(defaults: fixture.defaults, profileID: profileID)
            .setSuppressed(false, accountID: source.accountID)

        _ = try fixture.adapter.apply(removed.mapValues(Optional.some), sourceStore: fixture.sources)

        XCTAssertEqual(try fixture.sources.load().servers, [source])
        XCTAssertTrue(try LiveTVServerEnrollmentSuppressionStore(
            defaults: fixture.defaults, profileID: profileID
        ).suppressedAccountIDs().isEmpty)
        let captured = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: removed)
        let record = try LiveTVPortableRecord.decode(XCTUnwrap(captured[key.recordName]), key: key)
        XCTAssertFalse(record.isDeleted)
        XCTAssertEqual(record.source?.isEnabled, true)
    }

    func testDelayedCloudDisableCannotUndoServerReenabledBeforeCapture() throws {
        let fixture = try makeFixture()
        let disabled = LiveTVServerSource(id: "server", name: "IPTV", accountID: "iptv-account", isEnabled: false)
        try fixture.sources.save(.init(servers: [disabled]))
        let previous = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        var enabled = disabled
        enabled.isEnabled = true
        try fixture.sources.save(.init(servers: [enabled]))
        try LiveTVServerEnrollmentSuppressionStore(defaults: fixture.defaults, profileID: profileID)
            .setSuppressed(false, accountID: enabled.accountID)

        _ = try fixture.adapter.apply(previous.mapValues(Optional.some), sourceStore: fixture.sources)

        XCTAssertEqual(try fixture.sources.load().servers, [enabled])
        XCTAssertTrue(try LiveTVServerEnrollmentSuppressionStore(
            defaults: fixture.defaults, profileID: profileID
        ).suppressedAccountIDs().isEmpty)
    }

    func testCapturedServerIntentSurvivesUnacknowledgedCloudApplyRestartAndFallback() throws {
        let fixture = try makeFixture()
        let key = recordKey(.source, "server")
        let disabled = LiveTVServerSource(id: "server", name: "IPTV", accountID: "iptv-account", isEnabled: false)
        try fixture.sources.save(.init(servers: [disabled]))
        let old = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        var enabled = disabled
        enabled.isEnabled = true
        try fixture.sources.save(.init(servers: [enabled]))
        try LiveTVServerEnrollmentSuppressionStore(defaults: fixture.defaults, profileID: profileID)
            .setSuppressed(false, accountID: enabled.accountID)
        let local = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: old)
        let restarted = LiveTVPortableSyncAdapter(
            directory: fixture.root, profileID: profileID, defaults: fixture.defaults, namespace: profileID
        )

        _ = try restarted.apply(old.mapValues(Optional.some), sourceStore: fixture.sources, localCaptureDigests: [:])
        XCTAssertEqual(try fixture.sources.load().servers, [enabled])
        XCTAssertEqual(try restarted.capture(sourceStore: fixture.sources, fallback: old), local)
        XCTAssertEqual(try fixture.sources.load().servers, [enabled])

        let receipts = local.mapValues { Data(SHA256.hash(data: $0)) }
        _ = try restarted.apply(
            [key.recordName: try XCTUnwrap(old[key.recordName])], sourceStore: fixture.sources,
            localCaptureDigests: receipts
        )
        XCTAssertEqual(try fixture.sources.load().servers, [disabled],
                       "A real server-wins conflict must still converge after the ledger recorded local intent")
    }

    func testCloudDeletionStillRemovesUnchangedAcknowledgedServer() throws {
        for hardDeletion in [false, true] {
            let fixture = try makeFixture()
            let key = recordKey(.source, "server")
            try fixture.sources.save(.init(servers: [
                .init(id: "server", name: "IPTV", accountID: "iptv-account")
            ]))
            let local = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
            let receipts = local.mapValues { Data(SHA256.hash(data: $0)) }
            let value = hardDeletion ? nil : try LiveTVPortableRecord(isDeleted: true).encoded()
            _ = try fixture.adapter.apply(
                [key.recordName: value], sourceStore: fixture.sources, localCaptureDigests: receipts
            )
            XCTAssertTrue(try fixture.sources.load().servers.isEmpty)
            XCTAssertEqual(try LiveTVServerEnrollmentSuppressionStore(
                defaults: fixture.defaults, profileID: profileID
            ).suppressedAccountIDs(), ["iptv-account"])
        }
    }

    func testOldCloudStateCannotOverrideFirstLocalServerEnrollment() throws {
        for deleted in [false, true] {
            let fixture = try makeFixture()
            let key = recordKey(.source, "server")
            let source = LiveTVServerSource(id: "server", name: "New IPTV", accountID: "iptv-account")
            try fixture.sources.save(.init(servers: [source]))
            let suppression = LiveTVServerEnrollmentSuppressionStore(defaults: fixture.defaults, profileID: profileID)
            try suppression.setSuppressed(false, accountID: source.accountID)
            let remote = deleted ? LiveTVPortableRecord(isDeleted: true) : LiveTVPortableRecord(source: .init(
                kind: .server, name: "Old IPTV", isEnabled: false, accountID: source.accountID
            ))
            _ = try fixture.adapter.apply([
                key.recordName: try remote.encoded(),
                recordKey(.serverEnrollment, source.accountID).recordName:
                    try LiveTVPortableRecord(serverEnrollmentSuppressed: true).encoded()
            ], sourceStore: fixture.sources, localCaptureDigests: [:])
            XCTAssertEqual(try fixture.sources.load().servers, [source])
            XCTAssertTrue(try suppression.suppressedAccountIDs().isEmpty)
        }
    }

    func testAcknowledgedEnrollmentTombstoneDoesNotBlockLaterPeerReenable() throws {
        let fixture = try makeFixture()
        let key = recordKey(.serverEnrollment, "iptv-account")
        _ = try fixture.adapter.apply([key.recordName: nil], sourceStore: fixture.sources, localCaptureDigests: [:])
        _ = try fixture.adapter.apply([
            key.recordName: try LiveTVPortableRecord(serverEnrollmentSuppressed: false).encoded()
        ], sourceStore: fixture.sources, localCaptureDigests: [:])
        XCTAssertTrue(try LiveTVServerEnrollmentSuppressionStore(
            defaults: fixture.defaults, profileID: profileID
        ).suppressedAccountIDs().isEmpty)
    }

    func testSourceFirstCloudDisableAndSplitReenableConvergeBeforeCapture() throws {
        for intermediateEnrollment in [false, true] {
            for sourceFirst in [false, true] {
                let fixture = try makeFixture(includesPlaylistSources: false)
                let store = LiveTVApprovalAwareSourcesStore(
                    underlying: fixture.sources,
                    approvals: .init(defaults: fixture.defaults, profileID: profileID, namespace: profileID)
                )
                let server = LiveTVServerSource(id: "server", name: "IPTV", accountID: "iptv-account")
                let sourceKey = recordKey(.source, server.id)
                let enrollmentKey = recordKey(.serverEnrollment, server.accountID)
                try store.save(.init(servers: [server]))
                let initial = try fixture.adapter.capture(sourceStore: store, fallback: [:])
                let receipts = initial.mapValues { Data(SHA256.hash(data: $0)) }
                let disabled = try LiveTVPortableRecord(source: .init(
                    kind: .server, name: server.name, isEnabled: false, accountID: server.accountID
                )).encoded()
                _ = try fixture.adapter.apply(
                    [sourceKey.recordName: disabled], sourceStore: store, localCaptureDigests: receipts
                )
                XCTAssertEqual(try store.load().servers.first?.isEnabled, false)
                if intermediateEnrollment {
                    let result = try fixture.adapter.apply([
                        enrollmentKey.recordName: try LiveTVPortableRecord(serverEnrollmentSuppressed: true).encoded()
                    ], sourceStore: store, localCaptureDigests: receipts)
                    XCTAssertEqual(result.appliedCount, 1)
                }
                let restarted = LiveTVPortableSyncAdapter(
                    directory: fixture.root, profileID: profileID, defaults: fixture.defaults,
                    namespace: profileID, includesPlaylistSources: false
                )
                let source: SyncLocalChanges = [sourceKey.recordName: try XCTUnwrap(initial[sourceKey.recordName])]
                let enrollment: SyncLocalChanges = [
                    enrollmentKey.recordName: try XCTUnwrap(initial[enrollmentKey.recordName])
                ]
                for changes in sourceFirst ? [source, enrollment] : [enrollment, source] {
                    _ = try restarted.apply(changes, sourceStore: store, localCaptureDigests: receipts)
                }
                XCTAssertEqual(try store.load().servers, [server])
                let captured = try restarted.capture(sourceStore: store, fallback: initial)
                XCTAssertEqual(captured[enrollmentKey.recordName], initial[enrollmentKey.recordName])
            }
        }
    }

    func testRemoteSuppressionSideEffectDoesNotAcknowledgeAnotherLocalDisable() throws {
        let fixture = try makeFixture(includesPlaylistSources: false)
        let store = LiveTVApprovalAwareSourcesStore(
            underlying: fixture.sources,
            approvals: .init(defaults: fixture.defaults, profileID: profileID, namespace: profileID)
        )
        let remoteServer = LiveTVServerSource(id: "remote", name: "Remote", accountID: "remote-account")
        var localServer = LiveTVServerSource(id: "local", name: "Local", accountID: "local-account")
        try store.save(.init(servers: [remoteServer, localServer]))
        let initial = try fixture.adapter.capture(sourceStore: store, fallback: [:])
        let receipts = initial.mapValues { Data(SHA256.hash(data: $0)) }
        localServer.isEnabled = false
        try store.save(.init(servers: [remoteServer, localServer]))
        _ = try fixture.adapter.apply([
            recordKey(.source, remoteServer.id).recordName: try LiveTVPortableRecord(source: .init(
                kind: .server, name: remoteServer.name, isEnabled: false, accountID: remoteServer.accountID
            )).encoded()
        ], sourceStore: store, localCaptureDigests: receipts)

        _ = try fixture.adapter.apply([
            recordKey(.serverEnrollment, localServer.accountID).recordName:
                try LiveTVPortableRecord(serverEnrollmentSuppressed: false).encoded()
        ], sourceStore: store, localCaptureDigests: receipts)

        XCTAssertEqual(try LiveTVServerEnrollmentSuppressionStore(
            defaults: fixture.defaults, profileID: profileID
        ).suppressedAccountIDs(), [remoteServer.accountID, localServer.accountID])
        XCTAssertEqual(try store.load().servers.first { $0.id == localServer.id }, localServer)
    }

    @MainActor
    func testRemoteSuppressionSurvivesFailedObservationCommitAndRetry() async throws {
        let gate = PortableJournalWriteGate()
        let fixture = try makeFixture(
            requiresPreparedJournal: true, includesPlaylistSources: false,
            writeFile: { data, url in
                if gate.shouldFail && url.lastPathComponent == "observed-local.json" {
                    gate.shouldFail = false
                    throw CocoaError(.fileWriteNoPermission)
                }
                try data.write(to: url, options: .atomic)
            }
        )
        let store = LiveTVApprovalAwareSourcesStore(
            underlying: fixture.sources,
            approvals: .init(defaults: fixture.defaults, profileID: profileID, namespace: profileID)
        )
        let server = LiveTVServerSource(id: "server", name: "IPTV", accountID: "iptv-account")
        let sourceKey = recordKey(.source, server.id).recordName
        let enrollmentKey = recordKey(.serverEnrollment, server.accountID).recordName
        try store.save(.init(servers: [server]))
        try await fixture.adapter.prepareForOperation()
        let initial = try await fixture.adapter.committingJournal {
            try fixture.adapter.capture(sourceStore: store, fallback: [:])
        }
        let receipts = initial.mapValues { Data(SHA256.hash(data: $0)) }
        let disable: SyncLocalChanges = [
            sourceKey: try LiveTVPortableRecord(source: .init(
                kind: .server, name: server.name, isEnabled: false, accountID: server.accountID
            )).encoded()
        ]
        try await fixture.adapter.prepareForOperation(records: disable)
        gate.shouldFail = true
        do {
            _ = try await fixture.adapter.committingJournal {
                try fixture.adapter.apply(disable, sourceStore: store, localCaptureDigests: receipts)
            }
            XCTFail("The observation commit must fail")
        } catch {
            XCTAssertEqual((error as NSError).code, CocoaError.fileWriteNoPermission.rawValue)
        }
        let restarted = LiveTVPortableSyncAdapter(
            directory: fixture.root, profileID: profileID, defaults: fixture.defaults,
            namespace: profileID, includesPlaylistSources: false
        )
        _ = try restarted.apply(disable, sourceStore: store, localCaptureDigests: receipts)
        _ = try restarted.apply([
            enrollmentKey: try LiveTVPortableRecord(serverEnrollmentSuppressed: true).encoded()
        ], sourceStore: store, localCaptureDigests: receipts)
        _ = try restarted.apply([
            sourceKey: try XCTUnwrap(initial[sourceKey]),
            enrollmentKey: try XCTUnwrap(initial[enrollmentKey])
        ], sourceStore: store, localCaptureDigests: receipts)
        XCTAssertEqual(try store.load().servers, [server])
        let captured = try restarted.capture(sourceStore: store, fallback: initial)
        XCTAssertEqual(captured[enrollmentKey], initial[enrollmentKey])
    }

    func testLocalSuppressionDecisionsReplaceDurableRemoteProvenance() throws {
        let fixture = try makeFixture()
        let suppression = LiveTVServerEnrollmentSuppressionStore(defaults: fixture.defaults, profileID: profileID)
        let disabled = LiveTVSourcesConfiguration(servers: [
            .init(id: "server", name: "IPTV", accountID: "iptv-account", isEnabled: false)
        ])
        try suppression.prepareChange(previous: .empty, updated: disabled, fromSync: true)
        XCTAssertTrue(try suppression.wasAppliedFromSync(accountID: "iptv-account"))
        try suppression.prepareChange(previous: disabled, updated: disabled)
        XCTAssertFalse(try suppression.wasAppliedFromSync(accountID: "iptv-account"))
        try suppression.prepareChange(previous: disabled, updated: disabled, fromSync: true)
        XCTAssertFalse(try suppression.wasAppliedFromSync(accountID: "iptv-account"),
                       "A remote save must not relabel an already-local restriction")
        try suppression.setSuppressed(false, accountID: "iptv-account", fromSync: true)
        let reopened = LiveTVServerEnrollmentSuppressionStore(defaults: fixture.defaults, profileID: profileID)
        XCTAssertTrue(try reopened.wasAppliedFromSync(accountID: "iptv-account"))
        try reopened.setSuppressed(false, accountID: "iptv-account")
        XCTAssertFalse(try reopened.wasAppliedFromSync(accountID: "iptv-account"))
    }

    @MainActor
    func testRemoteSourceSurvivesFailedWrapperCommitAndRetry() async throws {
        for captureFirst in [false, true] {
            for mutation in ["disable", "rename", "delete", "local-edit", "local-readd"] {
                let gate = PortableJournalWriteGate()
                let sourceKey = recordKey(.source, "server").recordName
                let fixture = try makeFixture(
                    requiresPreparedJournal: true, includesPlaylistSources: false,
                    writeFile: { data, url in
                        if gate.shouldFail, url.pathExtension == "record",
                           try StoredRecord.decode(data).name == sourceKey {
                            gate.shouldFail = false
                            throw CocoaError(.fileWriteNoPermission)
                        }
                        try data.write(to: url, options: .atomic)
                    }
                )
                let store = LiveTVApprovalAwareSourcesStore(
                    underlying: fixture.sources,
                    approvals: .init(defaults: fixture.defaults, profileID: profileID, namespace: profileID)
                )
                let server = LiveTVServerSource(id: "server", name: "IPTV", accountID: "iptv-account")
                let enrollmentKey = recordKey(.serverEnrollment, server.accountID).recordName
                try store.save(.init(servers: [server]))
                try await fixture.adapter.prepareForOperation()
                let initial = try await fixture.adapter.committingJournal {
                    try fixture.adapter.capture(sourceStore: store, fallback: [:])
                }
                let receipts = initial.mapValues { Data(SHA256.hash(data: $0)) }
                let remote = ["delete", "local-readd"].contains(mutation) ? LiveTVPortableRecord(isDeleted: true)
                    : LiveTVPortableRecord(source: .init(
                        kind: .server, name: mutation == "rename" ? "Renamed" : server.name,
                        isEnabled: mutation == "rename", accountID: server.accountID
                    ))
                let change: SyncLocalChanges = [sourceKey: try remote.encoded()]
                try await fixture.adapter.prepareForOperation(records: change)
                gate.shouldFail = true
                do {
                    _ = try await fixture.adapter.committingJournal {
                        try fixture.adapter.apply(change, sourceStore: store, localCaptureDigests: receipts)
                    }
                    XCTFail("The source wrapper commit must fail")
                } catch {
                    XCTAssertEqual((error as NSError).code, CocoaError.fileWriteNoPermission.rawValue)
                }
                XCTAssertFalse(gate.shouldFail)
                let restarted = LiveTVPortableSyncAdapter(
                    directory: fixture.root, profileID: profileID, defaults: fixture.defaults,
                    namespace: profileID, includesPlaylistSources: false
                )
                if mutation == "local-edit" {
                    var local = try store.load()
                    local.servers[0].name = "Local rename"
                    try store.save(local)
                }
                if mutation == "local-readd" {
                    try store.save(.init(servers: [.init(
                        id: "replacement", name: server.name, accountID: server.accountID
                    )]))
                }
                if captureFirst {
                    _ = try restarted.capture(sourceStore: store, fallback: initial)
                }
                if mutation == "local-readd" {
                    let report = try restarted.apply([
                        enrollmentKey: try LiveTVPortableRecord(serverEnrollmentSuppressed: true).encoded()
                    ], sourceStore: store, localCaptureDigests: receipts)
                    XCTAssertEqual(report.appliedCount, 0)
                    XCTAssertEqual(try store.load().servers.first?.isEnabled, true)
                    continue
                }
                let report = try restarted.apply(change, sourceStore: store, localCaptureDigests: receipts)
                if mutation == "local-edit" {
                    XCTAssertEqual(report.appliedCount, 0)
                    XCTAssertEqual(try store.load().servers.first?.name, "Local rename")
                    continue
                }
                XCTAssertEqual(report.appliedCount, 1, "\(mutation), capture first: \(captureFirst)")
                _ = try restarted.apply([
                    sourceKey: try XCTUnwrap(initial[sourceKey]),
                    enrollmentKey: try XCTUnwrap(initial[enrollmentKey])
                ], sourceStore: store, localCaptureDigests: receipts)
                if mutation != "delete" {
                    XCTAssertEqual(try store.load().servers, [server])
                }
                let suppression = LiveTVServerEnrollmentSuppressionStore(
                    defaults: fixture.defaults, profileID: profileID
                )
                XCTAssertFalse(try suppression.suppressedAccountIDs().contains(server.accountID))
            }
        }
    }

    func testCapturedRemoteDeletionCannotOverwriteNewerPendingServerDescriptor() throws {
        let fixture = try makeFixture(includesPlaylistSources: false)
        let store = LiveTVApprovalAwareSourcesStore(
            underlying: fixture.sources,
            approvals: .init(defaults: fixture.defaults, profileID: profileID, namespace: profileID)
        )
        let server = LiveTVServerSource(id: "server", name: "IPTV", accountID: "iptv-account")
        let sourceKey = recordKey(.source, server.id).recordName
        try store.save(.init(servers: [server]))
        let initial = try fixture.adapter.capture(sourceStore: store, fallback: [:])
        let receipts = initial.mapValues { Data(SHA256.hash(data: $0)) }
        let deletion = try LiveTVPortableRecord(isDeleted: true).encoded()
        _ = try fixture.adapter.apply([sourceKey: deletion], sourceStore: store, localCaptureDigests: receipts)
        var fallback = initial
        fallback[sourceKey] = deletion
        _ = try fixture.adapter.capture(sourceStore: store, fallback: fallback)
        let report = try fixture.adapter.apply(
            [sourceKey: try XCTUnwrap(initial[sourceKey])], sourceStore: store, localCaptureDigests: receipts
        )
        XCTAssertEqual(report.appliedCount, 1)
        XCTAssertTrue(try store.load().servers.isEmpty)
        let captured = try fixture.adapter.capture(sourceStore: store, fallback: initial)
        XCTAssertEqual(captured[sourceKey], initial[sourceKey])
    }

    @MainActor
    func testDeletionReplacesCheckpointOnlyPendingServerAfterFailedFirstCommit() async throws {
        for hardDelete in [false, true] {
            let sourceKey = recordKey(.source, "pending-server").recordName
            let fixture = try makeFixture(
                requiresPreparedJournal: true, includesPlaylistSources: false,
                writeFile: { data, url in
                    if url.pathExtension == "record", try StoredRecord.decode(data).name == sourceKey {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                    try data.write(to: url, options: .atomic)
                }
            )
            let descriptor = try LiveTVPortableRecord(source: .init(
                kind: .server, name: "Pending server", isEnabled: true, accountID: "account"
            )).encoded()
            let change: SyncLocalChanges = [sourceKey: descriptor]
            try await fixture.adapter.prepareForOperation(records: change)
            do {
                _ = try await fixture.adapter.committingJournal {
                    try fixture.adapter.apply(change, sourceStore: fixture.sources, localCaptureDigests: [:])
                }
                XCTFail("The first descriptor wrapper must fail after the source checkpoint is saved")
            } catch {
                XCTAssertEqual((error as NSError).code, CocoaError.fileWriteNoPermission.rawValue)
            }
            XCTAssertNotNil(try fixture.sources.load().serverSyncCheckpoint)
            let restarted = LiveTVPortableSyncAdapter(
                directory: fixture.root, profileID: profileID, defaults: fixture.defaults,
                namespace: profileID, includesPlaylistSources: false
            )
            let tombstone = try LiveTVPortableRecord(isDeleted: true).encoded()
            let removal: SyncLocalChanges = [sourceKey: hardDelete ? nil : tombstone]
            let report = try restarted.apply(removal, sourceStore: fixture.sources, localCaptureDigests: [:])
            XCTAssertEqual(report.appliedCount, 1)
            let captured = try restarted.capture(
                sourceStore: fixture.sources, fallback: hardDelete ? [:] : [sourceKey: tombstone]
            )
            XCTAssertEqual(captured[sourceKey], tombstone)
        }
    }

    func testRemovingRemotelyDisabledSourceProtectsEnrollmentBeforeLedgerAcknowledgment() throws {
        for captureRemoval in [false, true] {
            let fixture = try makeFixture(includesPlaylistSources: false)
            let store = LiveTVApprovalAwareSourcesStore(
                underlying: fixture.sources,
                approvals: .init(defaults: fixture.defaults, profileID: profileID, namespace: profileID)
            )
            let server = LiveTVServerSource(id: "server", name: "IPTV", accountID: "iptv-account")
            let sourceKey = recordKey(.source, server.id).recordName
            let enrollmentKey = recordKey(.serverEnrollment, server.accountID).recordName
            try store.save(.init(servers: [server]))
            let initial = try fixture.adapter.capture(sourceStore: store, fallback: [:])
            let oldReceipts = initial.mapValues { Data(SHA256.hash(data: $0)) }
            let disabled: [String: Data] = [
                sourceKey: try LiveTVPortableRecord(source: .init(
                    kind: .server, name: server.name, isEnabled: false, accountID: server.accountID
                )).encoded(),
                enrollmentKey: try LiveTVPortableRecord(serverEnrollmentSuppressed: true).encoded()
            ]
            _ = try fixture.adapter.apply(
                disabled.mapValues(Optional.some), sourceStore: store, localCaptureDigests: oldReceipts
            )
            try store.save(.empty)
            var removal: [String: Data]?
            if captureRemoval {
                removal = try fixture.adapter.capture(sourceStore: store, fallback: disabled)
            }
            let restarted = LiveTVPortableSyncAdapter(
                directory: fixture.root, profileID: profileID, defaults: fixture.defaults,
                namespace: profileID, includesPlaylistSources: false
            )
            _ = try restarted.apply([
                enrollmentKey: try XCTUnwrap(initial[enrollmentKey])
            ], sourceStore: store, localCaptureDigests: oldReceipts)
            _ = try restarted.apply([
                sourceKey: try XCTUnwrap(initial[sourceKey])
            ], sourceStore: store, localCaptureDigests: oldReceipts)
            XCTAssertTrue(try store.load().servers.isEmpty)
            XCTAssertEqual(try LiveTVServerEnrollmentSuppressionStore(
                defaults: fixture.defaults, profileID: profileID
            ).suppressedAccountIDs(), [server.accountID])

            if let removal {
                let receipts = removal.mapValues { Data(SHA256.hash(data: $0)) }
                _ = try restarted.apply([
                    enrollmentKey: try XCTUnwrap(initial[enrollmentKey])
                ], sourceStore: store, localCaptureDigests: receipts)
                XCTAssertTrue(try LiveTVServerEnrollmentSuppressionStore(
                    defaults: fixture.defaults, profileID: profileID
                ).suppressedAccountIDs().isEmpty)
            }
        }
    }

    func testOptInHydratesPreviouslyFetchedRemoteFavoritesWithoutErasingLocalChoices() throws {
        let fixture = try makeFixture(enabled: false)
        try fixture.preferences.save(.init(favoriteIDs: ["local"]))
        let remote = try LiveTVPortableRecord(channel: .init(isFavorite: true)).encoded()
        let baseline = [recordKey(.channel, "remote").recordName: remote]
        _ = try fixture.adapter.apply(baseline.mapValues(Optional.some), sourceStore: fixture.sources)
        LiveTVPortableSyncPreferenceStore(defaults: fixture.defaults, profileID: profileID).isEnabled = true
        _ = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: baseline)
        XCTAssertEqual(try fixture.preferences.load().favoriteIDs, ["local", "remote"])
    }

    func testUnknownProfileMalformedAndOversizedRecordsDoNotMutateStores() throws {
        let fixture = try makeFixture()
        let otherKey = LiveTVPortableRecordKey(profileID: "other", kind: .channel, entityID: "other-channel")
        let other = try LiveTVPortableRecord(channel: .init(isFavorite: true)).encoded()
        let report = try fixture.adapter.apply([
            otherKey.recordName: other,
            recordKey(.channel, "bad").recordName: Data("bad".utf8),
            recordKey(.channel, "large").recordName: Data(repeating: 0, count: LiveTVPortableRecord.maximumBytes + 1)
        ], sourceStore: fixture.sources)
        XCTAssertEqual(report.rejectedCount, 2)
        XCTAssertEqual(try fixture.preferences.load(), .empty)
        XCTAssertTrue(try fixture.sources.load().playlists.isEmpty)
    }

    func testCloudDeletionRemainsTombstoneAndAccountChangeRequiresNewConsent() throws {
        let fixture = try makeFixture()
        let key = recordKey(.channel, "deleted")
        var deletion: SyncLocalChanges = [:]
        deletion.updateValue(nil, forKey: key.recordName)
        _ = try fixture.adapter.apply(deletion, sourceStore: fixture.sources)
        let captured = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        XCTAssertTrue(try LiveTVPortableRecord.decode(XCTUnwrap(captured[key.recordName]), key: key).isDeleted)
        try fixture.adapter.resetForAccountChange()
        XCTAssertFalse(fixture.adapter.isEnabled)
    }

    func testMappingOverrideRoundTripsAndExplicitRemovalIsReported() throws {
        let fixture = try makeFixture()
        let mapping = LiveTVPortableGuideMapping(guideSourceID: "guide", guideChannelID: "station")
        let records = try fixture.adapter.capture(
            sourceStore: fixture.sources, guideMappings: ["channel": mapping], fallback: [:]
        )
        let key = recordKey(.channel, "channel")
        XCTAssertEqual(try LiveTVPortableRecord.decode(XCTUnwrap(records[key.recordName]), key: key).channel?.guideMapping, mapping)
        let removal = try LiveTVPortableRecord(channel: .init()).encoded()
        let report = try fixture.adapter.apply([key.recordName: removal], sourceStore: fixture.sources)
        XCTAssertTrue(report.guideMappings.keys.contains("channel"))
        XCTAssertNil(report.guideMappings["channel"]!)
        let recaptured = try fixture.adapter.capture(sourceStore: fixture.sources, guideMappings: [:], fallback: records)
        XCTAssertEqual(recaptured[key.recordName], removal)
    }

    func testUnavailableGuideExportPreservesMappingUntilAnActualLocalRemoval() throws {
        let fixture = try makeFixture()
        let key = recordKey(.channel, "channel")
        let mapping = LiveTVPortableGuideMapping(
            guideSourceID: "feed-v1-" + String(repeating: "a", count: 64), guideChannelID: "station"
        )
        let first = try fixture.adapter.capture(
            sourceStore: fixture.sources, guideMappings: ["channel": mapping], fallback: [:]
        )
        let unavailable = try fixture.adapter.capture(
            sourceStore: fixture.sources, guideMappings: [:],
            unresolvedGuideMappingIDs: ["channel"], fallback: first
        )
        let retained = try LiveTVPortableRecord.decode(XCTUnwrap(unavailable[key.recordName]), key: key)
        XCTAssertEqual(retained.channel?.guideMapping, mapping)
        let removed = try fixture.adapter.capture(
            sourceStore: fixture.sources, guideMappings: [:], fallback: unavailable
        )
        XCTAssertNil(try LiveTVPortableRecord.decode(XCTUnwrap(removed[key.recordName]), key: key).channel?.guideMapping)
    }

    func testPortableFeedBindingRetainsExactCredentialsWithoutExportingAddresses() throws {
        let source = LiveTVPlaylistSource(
            id: "source", name: "Source",
            playlistURL: try XCTUnwrap(URL(string: "https://host.test/list.m3u?token=playlist-secret"))
        )
        let guideURL = try XCTUnwrap(URL(string: "https://host.test/guide.xml?token=guide-secret"))
        let changedURL = try XCTUnwrap(URL(string: "https://host.test/guide.xml?token=changed-secret"))
        let identity = LiveTVPortableGuideMapping.boundSourceID(playlist: source, guideURL: guideURL)
        XCTAssertEqual(identity, LiveTVPortableGuideMapping.boundSourceID(playlist: source, guideURL: guideURL))
        XCTAssertNotEqual(identity, LiveTVPortableGuideMapping.boundSourceID(playlist: source, guideURL: changedURL))
        let mapping = LiveTVPortableGuideMapping(guideSourceID: identity, guideChannelID: "station")
        XCTAssertTrue(mapping.isSafe)
        XCTAssertTrue(mapping.hasBoundSourceIdentity)
        XCTAssertFalse(LiveTVPortableGuideMapping(guideSourceID: "guide-local", guideChannelID: "station").hasBoundSourceIdentity)
        let text = String(decoding: try JSONEncoder().encode(mapping), as: UTF8.self)
        for secret in ["https://", "playlist-secret", "guide-secret", "host.test"] {
            XCTAssertFalse(text.contains(secret))
        }
    }

    func testRecordNamesRoundTripWithoutDelimiterOrPathAmbiguity() {
        let key = LiveTVPortableRecordKey(profileID: "profile:/% ü", kind: .channel, entityID: "channel:a/b:?")
        XCTAssertEqual(LiveTVPortableRecordKey.parse(key.recordName), key)
        XCTAssertNil(LiveTVPortableRecordKey.parse(key.recordName + ":extra"))
        XCTAssertNil(LiveTVPortableRecordKey.parse("liveTV:::"))
    }

    func testRecordNamesKeepCanonicalUnpaddedBase64URLSpelling() {
        let key = LiveTVPortableRecordKey(profileID: "\u{ffff}", kind: .channel, entityID: "a")
        let name = "liveTV:77-_:channel:YQ"
        XCTAssertEqual(key.recordName, name)
        XCTAssertEqual(LiveTVPortableRecordKey.parse(name), key)
        for alias in ["liveTV:77+/:channel:YQ", name + "==", "liveTV:77-_:channel:YR"] {
            XCTAssertNil(LiveTVPortableRecordKey.parse(alias), "Reject aliases for an existing journal key.")
        }
    }

    func testLibraryDefinitionWaitsForEveryImmutableSnapshotPart() throws {
        let sender = try makeFixture()
        let receiver = try makeFixture()
        let library = LibraryChannelLibrary(accountID: "account", libraryID: "library")
        let snapshot = try LibraryChannelSnapshot(
            items: (0..<300).map {
                try LibraryChannelItem(
                    item: .init(id: "item-\($0)", title: "Item \($0)", kind: .movie, runtime: 60),
                    library: library, serverID: "server", userID: "user"
                )
            }, createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let definition = LibraryChannelDefinition(profileID: profileID, revisions: [
            .init(snapshotID: snapshot.id, recipe: .init(name: "Movies", libraries: [library]), epochSeconds: 1_700_000_000)
        ])
        XCTAssertThrowsError(try sender.adapter.capture(
            sourceStore: sender.sources, libraryDefinitions: [definition], snapshots: [], fallback: [:]
        ))
        XCTAssertThrowsError(try sender.adapter.capture(
            sourceStore: sender.sources, libraryDefinitions: [], snapshots: [snapshot], fallback: [:]
        ))
        let records = try sender.adapter.capture(
            sourceStore: sender.sources, libraryDefinitions: [definition], snapshots: [snapshot], fallback: [:]
        )
        let prepared = try LiveTVPortableLibraryExport(definitions: [definition], snapshots: [snapshot])
        XCTAssertEqual(try sender.adapter.capture(
            sourceStore: sender.sources, libraryDefinitions: [definition], snapshots: [snapshot],
            preparedLibrary: prepared, fallback: records
        ), records)
        var changedDefinition = definition
        changedDefinition.isEnabled = false
        XCTAssertThrowsError(try sender.adapter.capture(
            sourceStore: sender.sources, libraryDefinitions: [changedDefinition], snapshots: [snapshot],
            preparedLibrary: prepared, fallback: records
        ))
        let definitionKey = recordKey(.library, definition.id.uuidString)
        let definitionBytes = try XCTUnwrap(records[definitionKey.recordName])
        let partial = try receiver.adapter.apply(
            [definitionKey.recordName: definitionBytes], sourceStore: receiver.sources
        )
        XCTAssertTrue(partial.libraryDefinitions.isEmpty)
        XCTAssertEqual(partial.incompleteSnapshotIDs, [snapshot.id])
        let pendingCapture = try receiver.adapter.capture(
            sourceStore: receiver.sources, libraryDefinitions: [], fallback: [definitionKey.recordName: definitionBytes]
        )
        XCTAssertEqual(pendingCapture[definitionKey.recordName], definitionBytes)
        let unresolved = try receiver.adapter.apply(
            records.mapValues(Optional.some), sourceStore: receiver.sources, includeLibrarySnapshots: false
        )
        XCTAssertTrue(unresolved.snapshots.isEmpty)
        let complete = unresolved.resolvingLibrarySnapshots()
        XCTAssertEqual(complete.libraryDefinitions, [definition])
        XCTAssertEqual(complete.snapshots, [snapshot])
        XCTAssertTrue(complete.incompleteSnapshotIDs.isEmpty)
        XCTAssertEqual(try receiver.adapter.pending(
            sourceStore: receiver.sources, includeLibrarySnapshots: false
        ).resolvingLibrarySnapshots().snapshots, complete.snapshots)
        try receiver.adapter.acknowledgeLibraries([definition.id])
        XCTAssertTrue(try receiver.adapter.pending(sourceStore: receiver.sources).libraryDefinitions.isEmpty)
        _ = try sender.adapter.apply(
            [definitionKey.recordName: definitionBytes], sourceStore: sender.sources
        )
        try sender.adapter.markLibrariesForReview([definition.id])
        let locallyDeleted = try sender.adapter.capture(
            sourceStore: sender.sources, libraryDefinitions: [], fallback: records
        )
        XCTAssertTrue(try LiveTVPortableRecord.decode(
            XCTUnwrap(locallyDeleted[definitionKey.recordName]), key: definitionKey
        ).isDeleted)
        XCTAssertTrue(try sender.adapter.pending(sourceStore: sender.sources).libraryReviewIDs.isEmpty)
    }

    func testSnapshotRetirementPreservesSharedAndRetainedRevisions() throws {
        let fixture = try makeFixture()
        let old = try makeSnapshotExport()
        let next = try makeSnapshotExport()
        var updated = old.definition
        updated.revisions.append(contentsOf: next.definition.revisions.map {
            .init(snapshotID: $0.snapshotID, recipe: $0.recipe, epochSeconds: $0.epochSeconds + 86_400)
        })
        let shared = LibraryChannelDefinition(profileID: profileID, revisions: old.definition.revisions)
        var records = try fixture.adapter.capture(
            sourceStore: fixture.sources, libraryDefinitions: [old.definition, shared],
            snapshots: [old.snapshot], fallback: [:]
        )
        let oldParts = records.filter { LiveTVPortableRecordKey.parse($0.key)?.kind == .snapshot }
        records = try fixture.adapter.capture(
            sourceStore: fixture.sources, libraryDefinitions: [updated, shared],
            snapshots: [old.snapshot, next.snapshot], fallback: records
        )
        for (name, bytes) in oldParts { XCTAssertEqual(records[name], bytes) }
        updated.revisions.removeFirst()
        records = try fixture.adapter.capture(
            sourceStore: fixture.sources, libraryDefinitions: [updated, shared],
            snapshots: [old.snapshot, next.snapshot], fallback: records
        )
        for (name, bytes) in oldParts { XCTAssertEqual(records[name], bytes) }
        let staleFallback = records
        records = try fixture.adapter.capture(
            sourceStore: fixture.sources, libraryDefinitions: [updated],
            snapshots: [next.snapshot], fallback: records
        )
        for name in oldParts.keys {
            let key = try XCTUnwrap(LiveTVPortableRecordKey.parse(name))
            XCTAssertTrue(try LiveTVPortableRecord.decode(XCTUnwrap(records[name]), key: key).isDeleted)
        }
        XCTAssertEqual(try fixture.adapter.capture(
            sourceStore: fixture.sources, libraryDefinitions: [updated],
            snapshots: [next.snapshot], fallback: staleFallback
        ), records, "A stale cloud fallback cannot restore retired parts")
        let receiver = try makeFixture()
        let imported = try receiver.adapter.apply(records.mapValues(Optional.some), sourceStore: receiver.sources)
        XCTAssertEqual(imported.libraryDefinitions, [updated])
        XCTAssertEqual(imported.snapshots, [next.snapshot])
        XCTAssertTrue(imported.incompleteSnapshotIDs.isEmpty)
    }

    func testSnapshotRetirementWaitsForLocallyHeldPendingDefinition() throws {
        let fixture = try makeFixture()
        let old = try makeSnapshotExport()
        let next = try makeSnapshotExport()
        let pending = try makeSnapshotExport()
        let shared = LibraryChannelDefinition(profileID: profileID, revisions: old.definition.revisions)
        var records = try fixture.adapter.capture(
            sourceStore: fixture.sources, libraryDefinitions: [old.definition, shared],
            snapshots: [old.snapshot], fallback: [:]
        )
        let oldParts = records.filter { LiveTVPortableRecordKey.parse($0.key)?.kind == .snapshot }
        var incoming = shared
        incoming.revisions = pending.definition.revisions
        let incomingKey = recordKey(.library, shared.id.uuidString)
        _ = try fixture.adapter.apply(
            [incomingKey.recordName: LiveTVPortableRecord(library: incoming).encoded()],
            sourceStore: fixture.sources
        )
        try fixture.adapter.markLibrariesForReview([shared.id])
        var updated = old.definition
        updated.revisions = next.definition.revisions
        records = try fixture.adapter.capture(
            sourceStore: fixture.sources, libraryDefinitions: [updated, shared],
            snapshots: [old.snapshot, next.snapshot], fallback: records
        )
        for (name, bytes) in oldParts { XCTAssertEqual(records[name], bytes) }
        XCTAssertEqual(try fixture.adapter.capture(sourceStore: fixture.sources, fallback: records), records)
        let sender = try makeFixture()
        let transfer = try sender.adapter.capture(
            sourceStore: sender.sources, libraryDefinitions: [incoming],
            snapshots: [pending.snapshot], fallback: [:]
        )
        let parts = transfer.filter { LiveTVPortableRecordKey.parse($0.key)?.kind == .snapshot }
        _ = try fixture.adapter.apply(parts.mapValues(Optional.some), sourceStore: fixture.sources)
        try fixture.adapter.acknowledgeLibraries([shared.id])
        records = try fixture.adapter.capture(
            sourceStore: fixture.sources, libraryDefinitions: [updated, incoming],
            snapshots: [next.snapshot, pending.snapshot], fallback: records
        )
        for name in oldParts.keys {
            let key = try XCTUnwrap(LiveTVPortableRecordKey.parse(name))
            XCTAssertTrue(try LiveTVPortableRecord.decode(XCTUnwrap(records[name]), key: key).isDeleted)
        }
    }

    func testSnapshotPartsArrivingBeforeTheirDefinitionSurviveUnrelatedRetirement() throws {
        let fixture = try makeFixture()
        let sender = try makeFixture()
        let incoming = try makeSnapshotExport()
        let local = try makeSnapshotExport()
        let transfer = try sender.adapter.capture(
            sourceStore: sender.sources, libraryDefinitions: [incoming.definition],
            snapshots: [incoming.snapshot], fallback: [:]
        )
        let parts = transfer.filter { LiveTVPortableRecordKey.parse($0.key)?.kind == .snapshot }
        _ = try fixture.adapter.apply(parts.mapValues(Optional.some), sourceStore: fixture.sources)
        let initial = try fixture.adapter.capture(
            sourceStore: fixture.sources, libraryDefinitions: [local.definition],
            snapshots: [local.snapshot], fallback: parts
        )
        let retired = try fixture.adapter.capture(
            sourceStore: fixture.sources, libraryDefinitions: [], fallback: initial
        )
        for (name, bytes) in parts { XCTAssertEqual(retired[name], bytes) }
        let definitionKey = recordKey(.library, incoming.definition.id.uuidString)
        let imported = try fixture.adapter.apply(
            [definitionKey.recordName: XCTUnwrap(transfer[definitionKey.recordName])],
            sourceStore: fixture.sources
        )
        XCTAssertEqual(imported.libraryDefinitions, [incoming.definition])
        XCTAssertEqual(imported.snapshots, [incoming.snapshot])
        XCTAssertTrue(imported.incompleteSnapshotIDs.isEmpty)
    }

    @MainActor
    func testJournalUsesSerializedStorageBudgetNotPerOperationInputBudget() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with:
            LiveTVPortableRecord(source: .init(kind: .playlist, name: "Pending source", isEnabled: true)).encoded()
        ) as? [String: Any])
        object["futureField"] = String(repeating: "x", count: 128 * 1_024)
        let bytes = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        XCTAssertLessThan(bytes.count, LiveTVPortableRecord.maximumBytes)
        var records: [String: Data] = [:]
        for start in stride(from: 0, to: 540, by: 180) {
            let batch = Dictionary(uniqueKeysWithValues: (start..<(start + 180)).map {
                (recordKey(.source, "source-\($0)").recordName, bytes)
            })
            try await fixture.adapter.prepareForOperation(records: batch.mapValues(Optional.some))
            _ = try fixture.adapter.apply(batch.mapValues(Optional.some), sourceStore: fixture.sources)
            records.merge(batch, uniquingKeysWith: { _, new in new })
        }
        XCTAssertGreaterThan(records.values.reduce(0) { $0 + $1.count }, 64 * 1_024 * 1_024)
        // Base64 pushes this legacy journal over 128 MiB even though its raw payload fits.
        let directory = try journalRecordURL(in: fixture).deletingLastPathComponent()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        for index in 0..<768 {
            let name = recordKey(.source, "source-\(index)").recordName
            let stem = SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
            let file = directory.appendingPathComponent(stem).appendingPathExtension("record")
            let legacy = StoredRecord(name: name, value: bytes, appliedConsentRevision: nil,
                                      pendingRemoteFingerprint: nil, localCaptureDigest: nil, serverAccountID: nil)
            try autoreleasepool { try encoder.encode(legacy).write(to: file, options: .atomic) }
            records[name] = bytes
        }
        func journalBytes() throws -> Int {
            try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
                .filter { $0.pathExtension == "record" }
                .reduce(0) { try $0 + XCTUnwrap($1.resourceValues(forKeys: [.fileSizeKey]).fileSize) }
        }
        let limit = 128 * 1_024 * 1_024
        XCTAssertGreaterThan(try journalBytes(), limit)
        let restored = LiveTVPortableSyncAdapter(
            directory: fixture.root, profileID: profileID, defaults: fixture.defaults,
            requiresPreparedJournal: true
        )
        try await restored.prepareForOperation(records: records.mapValues(Optional.some))
        let captured = try await restored.committingJournal {
            try restored.capture(sourceStore: fixture.sources, fallback: records)
        }
        XCTAssertEqual(captured, records)
        XCTAssertLessThan(try journalBytes(), limit)
        let formerlyBlocked = Dictionary(uniqueKeysWithValues: (768..<810).map {
            (recordKey(.source, "source-\($0)").recordName, bytes)
        })
        try await restored.prepareForOperation(records: formerlyBlocked.mapValues(Optional.some))
        _ = try await restored.committingJournal {
            try restored.apply(formerlyBlocked.mapValues(Optional.some), sourceStore: fixture.sources)
        }
        records.merge(formerlyBlocked, uniquingKeysWith: { _, new in new })
        restored.discardPreparedJournal()
        try await restored.prepareForOperation()
        XCTAssertEqual(try restored.capture(sourceStore: fixture.sources, fallback: [:]), records)

        let largeUpdate = Dictionary(uniqueKeysWithValues: (810..<1_040).map {
            (recordKey(.source, "source-\($0)").recordName, bytes)
        })
        try await restored.prepareForOperation(records: largeUpdate.mapValues(Optional.some))
        _ = try await restored.committingJournal {
            try restored.apply(largeUpdate.mapValues(Optional.some), sourceStore: fixture.sources)
        }
        records.merge(largeUpdate, uniquingKeysWith: { _, new in new })
        XCTAssertGreaterThan(records.values.reduce(0) { $0 + $1.count }, limit)
        XCTAssertLessThan(try journalBytes(), limit)
        restored.discardPreparedJournal()
        try await restored.prepareForOperation()
        XCTAssertEqual(try restored.capture(sourceStore: fixture.sources, fallback: [:]), records)

        let overflow = Dictionary(uniqueKeysWithValues: (1_040..<2_060).map {
            (recordKey(.source, "source-\($0)").recordName, bytes)
        })
        try await restored.prepareForOperation(records: overflow.mapValues(Optional.some))
        XCTAssertThrowsError(try restored.apply(overflow.mapValues(Optional.some), sourceStore: fixture.sources)) {
            XCTAssertEqual($0 as? LiveTVPortableStateError, .tooLarge)
        }
        try await restored.prepareForOperation()
        XCTAssertEqual(try restored.capture(sourceStore: fixture.sources, fallback: [:]), records,
                       "The serialized 128 MiB bound must fail before writing any new journal records")
    }

    @MainActor
    func testMixedJournalResumesMigrationAfterInterruptedCommitWithoutLosingReceipts() async throws {
        let gate = PortableJournalWriteGate()
        let fixture = try makeFixture(requiresPreparedJournal: true, writeFile: { data, url in
            if gate.shouldFail, url.pathExtension == "record" {
                if gate.writes == 1 { throw CocoaError(.fileWriteNoPermission) }
                gate.recordWrite()
            }
            try data.write(to: url, options: .atomic)
        })
        let bytes = try LiveTVPortableRecord(isDeleted: true).encoded()
        let names = ["left", "right"].map { recordKey(.source, $0).recordName }
        let changes = Dictionary(uniqueKeysWithValues: names.map { ($0, Optional(bytes)) })
        try await fixture.adapter.prepareForOperation(records: changes)
        _ = try fixture.adapter.apply(changes, sourceStore: fixture.sources)
        var files: [URL: StoredRecord] = [:]
        for name in names {
            let file = try journalRecordURL(in: fixture, named: name)
            let legacy = StoredRecord(name: name, value: bytes, appliedConsentRevision: "old-consent",
                                      pendingRemoteFingerprint: "pending", localCaptureDigest: Data([1, 2]),
                                      serverAccountID: "original-account")
            try JSONEncoder().encode(legacy).write(to: file, options: .atomic)
            files[file] = legacy
        }
        fixture.adapter.discardPreparedJournal()
        try await fixture.adapter.prepareForOperation()
        gate.shouldFail = true
        do {
            _ = try await fixture.adapter.committingJournal { try fixture.adapter.apply([:], sourceStore: fixture.sources) }
            XCTFail("An interrupted migration must not report a durable commit")
        } catch {
            XCTAssertEqual((error as NSError).code, CocoaError.fileWriteNoPermission.rawValue)
        }
        XCTAssertEqual(try files.keys.filter { try StoredRecord.isLegacy(Data(contentsOf: $0)) }.count, 1)
        gate.shouldFail = false
        try await fixture.adapter.prepareForOperation()
        _ = try await fixture.adapter.committingJournal { try fixture.adapter.apply([:], sourceStore: fixture.sources) }
        for (file, original) in files {
            let data = try Data(contentsOf: file)
            XCTAssertFalse(StoredRecord.isLegacy(data))
            let migrated = try StoredRecord.decode(data)
            XCTAssertEqual(migrated.name, original.name)
            XCTAssertEqual(migrated.value, bytes)
            XCTAssertEqual(migrated.appliedConsentRevision, original.appliedConsentRevision)
            XCTAssertEqual(migrated.pendingRemoteFingerprint, original.pendingRemoteFingerprint)
            XCTAssertEqual(migrated.localCaptureDigest, original.localCaptureDigest)
            XCTAssertEqual(migrated.serverAccountID, original.serverAccountID)
        }
    }

    func testPackedJournalChecksIntegrityAndBoundedDecodedLength() throws {
        let bytes = Data(repeating: 65, count: LiveTVPortableRecord.maximumBytes)
        let receipt = StoredRecord(name: "name", value: bytes, appliedConsentRevision: "consent",
                                   pendingRemoteFingerprint: "pending", localCaptureDigest: Data([1]), serverAccountID: nil)
        let data = try receipt.encoded(packed: true)
        XCTAssertLessThan(data.count, bytes.count / 2)
        let decoded = try StoredRecord.decode(data)
        XCTAssertEqual(decoded.value, bytes)
        XCTAssertEqual(decoded.pendingRemoteFingerprint, receipt.pendingRemoteFingerprint)
        XCTAssertThrowsError(try StoredRecord.decode(data.dropLast()))
        XCTAssertThrowsError(try StoredRecord.decode(data + Data([0])))
        var oversized = receipt
        oversized.value.append(65)
        XCTAssertThrowsError(try StoredRecord.decode(oversized.encoded(packed: true)))
    }

    @MainActor
    func testMigrationFreesCompactBudgetBeforeGrowingAnExistingOrNewRecord() async throws {
        let names = ["shrinks", "grows-within-base64-overhead", "new"].map { recordKey(.source, $0).recordName }
        let gate = PortableJournalWriteGate()
        let fixture = try makeFixture(requiresPreparedJournal: true, writeFile: { data, url in
            if gate.shouldFail, url.pathExtension == "record" {
                let index = gate.writes
                gate.recordWrite()
                XCTAssertEqual(try StoredRecord.decode(data).name, names.indices.contains(index) ? names[index] : nil)
            }
            try data.write(to: url, options: .atomic)
        })
        func payload(_ padding: Int) throws -> Data {
            let source = LiveTVPortableRecord(source: .init(kind: .playlist, name: "Pending", isEnabled: true))
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: source.encoded()) as? [String: Any])
            object["futureField"] = String(repeating: "x", count: padding)
            return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        }
        let old = try payload(4_000)
        let initial: SyncLocalChanges = [names[0]: old, names[1]: old]
        try await fixture.adapter.prepareForOperation(records: initial)
        _ = try fixture.adapter.apply(initial, sourceStore: fixture.sources)
        for name in names.prefix(2) {
            let file = try journalRecordURL(in: fixture, named: name)
            let record = try StoredRecord.decode(Data(contentsOf: file))
            try JSONEncoder().encode(record).write(to: file, options: .atomic)
        }
        fixture.adapter.discardPreparedJournal()
        let changes: SyncLocalChanges = [names[0]: try payload(1_000), names[1]: try payload(4_500), names[2]: old]
        try await fixture.adapter.prepareForOperation(records: changes)
        gate.shouldFail = true
        _ = try await fixture.adapter.committingJournal { try fixture.adapter.apply(changes, sourceStore: fixture.sources) }
        XCTAssertEqual(gate.writes, 3)
    }

    func testRemovedServerSuppressionReachesDeviceWithoutLocalSource() throws {
        let sender = try makeFixture()
        let receiver = try makeFixture()
        try sender.sources.save(.init(servers: [
            .init(id: "manual-source", name: "Server", accountID: "account")
        ]))
        let initial = try sender.adapter.capture(sourceStore: sender.sources, fallback: [:])
        try sender.sources.save(.empty)
        let removed = try sender.adapter.capture(sourceStore: sender.sources, fallback: initial)
        _ = try receiver.adapter.apply(removed.mapValues(Optional.some), sourceStore: receiver.sources)
        let suppression = LiveTVServerEnrollmentSuppressionStore(defaults: receiver.defaults, profileID: profileID)
        XCTAssertEqual(try suppression.suppressedAccountIDs(), ["account"])
        XCTAssertTrue(try receiver.sources.load().servers.isEmpty)
    }

    func testSafeNativeIdentityHintsTransferButURLBasedHintsAreRejected() throws {
        let fixture = try makeFixture()
        try fixture.preferences.save(.init(favoriteIDs: ["channel"]))
        let hint = LiveTVPortableChannelIdentityHint(sourceID: "source", nativeID: "BBC.One")
        let capture = try fixture.adapter.capture(
            sourceStore: fixture.sources, identityHints: ["channel": hint], fallback: [:]
        )
        let key = recordKey(.channel, "channel")
        XCTAssertEqual(try LiveTVPortableRecord.decode(XCTUnwrap(capture[key.recordName]), key: key).channel?.identityHint, hint)
        let receiver = try makeFixture()
        _ = try receiver.adapter.apply(capture.mapValues(Optional.some), sourceStore: receiver.sources)
        XCTAssertEqual(try receiver.adapter.deferredIdentityHints()["channel"]!, hint)
        try receiver.adapter.acknowledgeIdentityHints(["channel"])
        XCTAssertTrue(try receiver.adapter.deferredIdentityHints().isEmpty)
        let favoriteOnlyChange = try LiveTVPortableRecord(channel: .init(
            isFavorite: false, identityHint: hint
        )).encoded()
        _ = try receiver.adapter.apply([key.recordName: favoriteOnlyChange], sourceStore: receiver.sources)
        XCTAssertTrue(try receiver.adapter.deferredIdentityHints().isEmpty, "Favorite edits must not trigger catalog re-import")
        let unsafe = LiveTVPortableRecord(channel: .init(identityHint: .init(
            sourceID: "source", nativeID: "https://host.test/secret?id=credential"
        )))
        XCTAssertThrowsError(try unsafe.validate(key: key))
    }

    func testIdentityHintsAloneDoNotPublishDownloadedCatalog() throws {
        let fixture = try makeFixture()
        let hints = Dictionary(uniqueKeysWithValues: (0..<50_000).map {
            ("channel-\($0)", LiveTVPortableChannelIdentityHint(sourceID: "source", nativeID: "station.\($0)"))
        })
        let records = try fixture.adapter.capture(
            sourceStore: fixture.sources, identityHints: hints, fallback: [:]
        )
        XCTAssertTrue(records.isEmpty)
        let favorites = Set((0..<20).map { "channel-\($0)" })
        try fixture.preferences.save(.init(favoriteIDs: favorites))
        let edited = try fixture.adapter.capture(
            sourceStore: fixture.sources, identityHints: hints, fallback: records
        )
        XCTAssertEqual(Set(edited.keys), Set(favorites.map { recordKey(.channel, $0).recordName }))
    }

    func testAccountChangeInvalidatesEvenMissingProfileConsentAndOldAdapterInstances() throws {
        let fixture = try makeFixture()
        let missingProfile = LiveTVPortableSyncPreferenceStore(defaults: fixture.defaults, profileID: "missing-profile")
        missingProfile.isEnabled = true
        XCTAssertTrue(fixture.adapter.isEnabled)
        LiveTVPortableSyncPreferenceStore.accountDidChange(defaults: fixture.defaults)
        XCTAssertFalse(missingProfile.isEnabled)
        XCTAssertFalse(fixture.adapter.isEnabled)
        LiveTVPortableSyncPreferenceStore(defaults: fixture.defaults, profileID: profileID).isEnabled = true
        XCTAssertFalse(fixture.adapter.isEnabled, "A stale adapter must not reopen the old household's journal")
        fixture.defaults.set("../old-household", forKey: "com.plozz.liveTV.portableSync.accountEpoch")
        let preference = LiveTVPortableSyncPreferenceStore(defaults: fixture.defaults, profileID: profileID)
        preference.isEnabled = true
        XCTAssertFalse(preference.isEnabled, "Corrupt epochs cannot opt in or select a journal path")
    }

    func testRemoteServerReenableAndSuppressionArriveInEitherOrderWithoutRecaptureClobber() throws {
        for sourceFirst in [true, false] {
            let fixture = try makeFixture()
            try fixture.sources.save(.init(servers: [.init(id: "server", name: "Server", accountID: "account", isEnabled: false)]))
            let policyStore = LiveTVApprovalAwareSourcesStore(
                underlying: fixture.sources,
                approvals: .init(defaults: fixture.defaults, profileID: profileID)
            )
            let baseline = try fixture.adapter.capture(sourceStore: policyStore, fallback: [:])
            let sourceKey = recordKey(.source, "server")
            let permissionKey = recordKey(.serverEnrollment, "account")
            let source = try LiveTVPortableRecord(source: .init(
                kind: .server, name: "Server", isEnabled: true, accountID: "account"
            )).encoded()
            let permission = try LiveTVPortableRecord(serverEnrollmentSuppressed: false).encoded()
            let first = sourceFirst ? [sourceKey.recordName: source] : [permissionKey.recordName: permission]
            let last = sourceFirst ? [permissionKey.recordName: permission] : [sourceKey.recordName: source]
            _ = try fixture.adapter.apply(first.mapValues(Optional.some), sourceStore: policyStore)
            XCTAssertEqual(try policyStore.load().servers.first?.isEnabled, false)
            let middle = try fixture.adapter.capture(sourceStore: policyStore, fallback: baseline)
            for (key, bytes) in first { XCTAssertEqual(middle[key], bytes) }
            _ = try fixture.adapter.apply(last.mapValues(Optional.some), sourceStore: policyStore)
            XCTAssertEqual(try policyStore.load().servers.first?.isEnabled, true)
        }
    }

    func testGuidePreferencesSyncWithoutRetargetingLocalURLsOrGuideIDs() throws {
        let sender = try makeFixture()
        let receiver = try makeFixture()
        let remote = LiveTVPlaylistSource(
            id: "source", name: "News", playlistURL: URL(string: "https://remote.test/secret.m3u")!,
            guideURLs: [URL(string: "https://remote.test/guide.xml")!], guideSourceIDs: ["remote-guide"],
            discoversPlaylistGuides: false, guideLookbackDays: 2, guideLookaheadDays: 14
        )
        let local = LiveTVPlaylistSource(
            id: "source", name: "News", playlistURL: URL(string: "https://local.test/secret.m3u")!,
            guideURLs: [URL(string: "https://local.test/guide.xml")!], guideSourceIDs: ["local-guide"]
        )
        try sender.sources.save(.init(playlists: [remote]))
        try receiver.sources.save(.init(playlists: [local]))
        let records = try sender.adapter.capture(sourceStore: sender.sources, fallback: [:])
        _ = try receiver.adapter.apply(records.mapValues(Optional.some), sourceStore: receiver.sources)
        let applied = try XCTUnwrap(receiver.sources.load().playlists.first)
        XCTAssertEqual(applied.playlistURL, local.playlistURL)
        XCTAssertEqual(applied.guideURLs, local.guideURLs)
        XCTAssertEqual(applied.guideSourceIDs, local.guideSourceIDs)
        XCTAssertFalse(applied.discoversPlaylistGuides)
        XCTAssertEqual(applied.guideLookbackDays, 2)
        XCTAssertEqual(applied.guideLookaheadDays, 14)
        XCTAssertEqual(try receiver.adapter.capture(sourceStore: receiver.sources, fallback: records), records)
    }

    func testCredentialLikeGuideIDsStayLocalWhileFavoritesStillSync() throws {
        let fixture = try makeFixture()
        try fixture.preferences.save(.init(favoriteIDs: ["channel"]))
        let unsafe = LiveTVPortableGuideMapping(
            guideSourceID: "guide", guideChannelID: "https://guide.test/path-secret?token=guide-secret"
        )
        XCTAssertFalse(unsafe.isSafe)
        XCTAssertTrue(LiveTVPortableGuideMapping(guideSourceID: "guide", guideChannelID: "station@West").isSafe)
        let records = try fixture.adapter.capture(
            sourceStore: fixture.sources, guideMappings: ["channel": unsafe], fallback: [:]
        )
        let key = recordKey(.channel, "channel")
        let bytes = try XCTUnwrap(records[key.recordName])
        let decoded = try LiveTVPortableRecord.decode(bytes, key: key)
        XCTAssertEqual(decoded.channel?.isFavorite, true)
        XCTAssertNil(decoded.channel?.guideMapping)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("guide-secret"))
        XCTAssertThrowsError(try LiveTVPortableRecord(channel: .init(guideMapping: unsafe)).validate(key: key))
    }

    func testImportedPlaylistMetadataNeverCreatesRemoteURLSetupOffer() throws {
        let sender = try makeFixture()
        let receiver = try makeFixture()
        let sourceID = UUID().uuidString
        let source = LiveTVPlaylistSource(
            id: sourceID, name: "Imported file",
            playlistURL: URL(string: "plozz-playlist://\(sourceID.lowercased())")!
        )
        try sender.sources.save(.init(playlists: [source]))
        let records = try sender.adapter.capture(sourceStore: sender.sources, fallback: [:])
        XCTAssertFalse(records.values.contains {
            String(decoding: $0, as: UTF8.self).contains("plozz-playlist")
        })
        let received = try receiver.adapter.apply(records.mapValues(Optional.some), sourceStore: receiver.sources)
        XCTAssertTrue(received.pendingPlaylists.isEmpty)
        XCTAssertEqual(received.localFileSources[sourceID]?.kind, .importedPlaylist)
        XCTAssertTrue(try receiver.sources.load().playlists.isEmpty)
        XCTAssertEqual(try receiver.adapter.capture(sourceStore: receiver.sources, fallback: records), records)

        let conflictingURLDescriptor = try LiveTVPortableRecord(source: .init(
            kind: .playlist, name: source.name, isEnabled: true
        )).encoded()
        let result = try sender.adapter.apply([
            recordKey(.source, sourceID).recordName: conflictingURLDescriptor
        ], sourceStore: sender.sources)
        XCTAssertEqual(result.rejectedCount, 1)
        XCTAssertEqual(try sender.sources.load().playlists.first?.playlistURL, source.playlistURL)
    }

    func testPreparedOnlyAccessRequiresPreparationAndPreservesExactIncomingBytes() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        XCTAssertThrowsError(try fixture.adapter.pending(sourceStore: fixture.sources)) {
            XCTAssertEqual($0 as? LiveTVPortableSyncAdapter.PreparationError, .preparationRequired)
        }
        let key = recordKey(.channel, "channel")
        let record = LiveTVPortableRecord(channel: .init(
            isFavorite: true,
            guideMapping: .init(guideSourceID: "guide", guideChannelID: "station"),
            identityHint: .init(sourceID: "source", nativeID: "native")
        ))
        let object = try JSONSerialization.jsonObject(with: record.encoded())
        let bytes = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try await fixture.adapter.prepareForOperation(records: [key.recordName: bytes])
        let applied = try fixture.adapter.apply([key.recordName: bytes], sourceStore: fixture.sources)
        XCTAssertEqual(applied.appliedCount, 1)
        let mapping = try XCTUnwrap(fixture.adapter.deferredGuideMappings()["channel"])
        let hint = try XCTUnwrap(fixture.adapter.deferredIdentityHints()["channel"])
        XCTAssertEqual(mapping?.guideChannelID, "station")
        XCTAssertEqual(hint?.nativeID, "native")
        try fixture.adapter.acknowledgeMappings(["channel"])
        try fixture.adapter.acknowledgeIdentityHints(["channel"])
        let fallback = [key.recordName: bytes]
        for _ in 0..<3 {
            XCTAssertEqual(try fixture.adapter.capture(
                sourceStore: fixture.sources, fallback: fallback
            ), fallback)
            XCTAssertTrue(try fixture.adapter.deferredGuideMappings().isEmpty)
            XCTAssertTrue(try fixture.adapter.deferredIdentityHints().isEmpty)
        }
        fixture.adapter.discardPreparedJournal()
        XCTAssertThrowsError(try fixture.adapter.capture(sourceStore: fixture.sources, fallback: fallback))
        try await fixture.adapter.prepareForOperation(records: fallback.mapValues(Optional.some))
        XCTAssertEqual(try fixture.adapter.capture(sourceStore: fixture.sources, fallback: fallback), fallback)
    }

    func testPreparedCaptureCachesNewlyEncodedLocalRecordsAndTombstones() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        try await fixture.adapter.prepareForOperation()
        try fixture.preferences.save(.init(favoriteIDs: ["local"]))
        let first = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        XCTAssertEqual(try fixture.adapter.capture(sourceStore: fixture.sources, fallback: first), first)
        let key = recordKey(.channel, "local")
        var deletion: SyncLocalChanges = [:]
        deletion.updateValue(nil, forKey: key.recordName)
        let applied = try fixture.adapter.apply(deletion, sourceStore: fixture.sources)
        XCTAssertEqual(applied.appliedCount, 1)
        let deleted = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        XCTAssertTrue(try LiveTVPortableRecord.decode(XCTUnwrap(deleted[key.recordName]), key: key).isDeleted)
        XCTAssertEqual(try fixture.adapter.capture(sourceStore: fixture.sources, fallback: deleted), deleted)
    }

    func testPreparedLibraryCaptureAndPendingReuseValidatedSnapshotParts() async throws {
        let sender = try makeFixture(requiresPreparedJournal: true)
        let receiver = try makeFixture(requiresPreparedJournal: true)
        let library = LibraryChannelLibrary(accountID: "account", libraryID: "library")
        let snapshot = try LibraryChannelSnapshot(
            items: (0..<300).map {
                try LibraryChannelItem(
                    item: .init(id: "item-\($0)", title: "Item \($0)", kind: .movie, runtime: 60),
                    library: library, serverID: "server", userID: "user"
                )
            }, createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let definition = LibraryChannelDefinition(profileID: profileID, revisions: [
            .init(snapshotID: snapshot.id, recipe: .init(name: "Movies", libraries: [library]), epochSeconds: 1_700_000_000)
        ])
        let export = try LiveTVPortableLibraryExport(definitions: [definition], snapshots: [snapshot])
        try await sender.adapter.prepareForOperation(preparedLibrary: export)
        let records = try sender.adapter.capture(
            sourceStore: sender.sources, libraryDefinitions: [definition], snapshots: [snapshot],
            preparedLibrary: export, fallback: [:]
        )
        XCTAssertEqual(try sender.adapter.capture(
            sourceStore: sender.sources, libraryDefinitions: [definition], snapshots: [snapshot],
            preparedLibrary: export, fallback: records
        ), records)
        try await receiver.adapter.prepareForOperation(records: records.mapValues(Optional.some))
        let imported = try receiver.adapter.apply(
            records.mapValues(Optional.some), sourceStore: receiver.sources, includeLibrarySnapshots: false
        ).resolvingLibrarySnapshots()
        XCTAssertEqual(imported.libraryDefinitions, [definition])
        XCTAssertEqual(imported.snapshots, [snapshot])
        let revision = try XCTUnwrap(imported.journalRevision)
        XCTAssertTrue(receiver.adapter.isCurrentJournalRevision(revision))
        for _ in 0..<3 {
            let pending = try receiver.adapter.pending(
                sourceStore: receiver.sources, includeLibrarySnapshots: false
            ).resolvingLibrarySnapshots()
            XCTAssertEqual(pending.snapshots, [snapshot])
        }
        XCTAssertTrue(try receiver.adapter.acknowledgeLibraries([definition.id], ifCurrent: revision))
        XCTAssertFalse(receiver.adapter.isCurrentJournalRevision(revision))
        XCTAssertTrue(try receiver.adapter.pending(sourceStore: receiver.sources).snapshots.isEmpty)
    }

    @MainActor
    func testLargeLibraryExportsAndImportsOnAFreshDeviceWithBoundedPreparation() async throws {
        let sender = try makeFixture(requiresPreparedJournal: true)
        let receiver = try makeFixture(requiresPreparedJournal: true)
        let library = LibraryChannelLibrary(accountID: "account", libraryID: "library")
        let title = String(repeating: "x", count: 8_000)
        let items = try (0..<8_400).map {
            try LibraryChannelItem(
                item: .init(id: "item-\($0)", title: title, kind: .movie, runtime: 60),
                library: library, serverID: "server", userID: "user"
            )
        }
        let snapshots = try stride(from: 0, to: items.count, by: 4_200).map {
            try LibraryChannelSnapshot(items: Array(items[$0..<($0 + 4_200)]),
                                       createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        }
        let definitions = snapshots.map {
            LibraryChannelDefinition(profileID: profileID, revisions: [
                .init(snapshotID: $0.id, recipe: .init(name: "Movies", libraries: [library]),
                      epochSeconds: 1_700_000_000)
            ])
        }
        let export = try await Task.detached {
            try LiveTVPortableLibraryExport(definitions: definitions, snapshots: snapshots)
        }.value
        XCTAssertGreaterThan(export.encodedRecordBytes, 64 * 1_024 * 1_024)
        XCTAssertLessThanOrEqual(export.residentRecordBytes, LiveTVPortableRecordStorage.maximumResidentBytes)
        try await sender.adapter.prepareForOperation(preparedLibrary: export)
        let records = try await sender.adapter.committingJournal {
            try sender.adapter.capture(
                sourceStore: sender.sources, libraryDefinitions: definitions, snapshots: snapshots,
                preparedLibrary: export, fallback: [:]
            )
        }
        XCTAssertGreaterThan(records.values.reduce(0) { $0 + $1.count }, 64 * 1_024 * 1_024)
        try await receiver.adapter.prepareForOperation(records: records.mapValues(Optional.some))
        XCTAssertLessThanOrEqual(receiver.adapter.residentPreparedRecordBytes,
                                 LiveTVPortableRecordStorage.maximumResidentBytes)
        let pending = try await receiver.adapter.committingJournal {
            try receiver.adapter.apply(
                records.mapValues(Optional.some), sourceStore: receiver.sources, includeLibrarySnapshots: false
            )
        }
        let imported = await Task.detached { pending.resolvingLibrarySnapshots() }.value
        XCTAssertEqual(Set(imported.libraryDefinitions.map(\.id)), Set(definitions.map(\.id)))
        XCTAssertEqual(Set(imported.snapshots.map(\.id)), Set(snapshots.map(\.id)))
        XCTAssertTrue(imported.incompleteSnapshotIDs.isEmpty)
        for snapshot in snapshots {
            XCTAssertEqual(imported.snapshots.first { $0.id == snapshot.id }, snapshot)
        }

        receiver.adapter.discardPreparedJournal()
        let reopened = LiveTVPortableSyncAdapter(
            directory: receiver.root, profileID: profileID, defaults: receiver.defaults, namespace: profileID,
            requiresPreparedJournal: true
        )
        try await reopened.prepareForOperation()
        XCTAssertLessThanOrEqual(reopened.residentPreparedRecordBytes,
                                 LiveTVPortableRecordStorage.maximumResidentBytes)
        XCTAssertEqual(try reopened.capture(sourceStore: receiver.sources, fallback: records), records)
        let restoredPending = try reopened.pending(sourceStore: receiver.sources, includeLibrarySnapshots: false)
        let restored = await Task.detached { restoredPending.resolvingLibrarySnapshots() }.value
        XCTAssertEqual(restored.snapshots, imported.snapshots)

        let consent = LiveTVPortableSyncPreferenceStore(
            defaults: receiver.defaults, profileID: profileID, namespace: profileID
        )
        consent.isEnabled = false
        let tombstone = try LiveTVPortableRecord(isDeleted: true).encoded()
        let retired = records.map { name, bytes in
            (name, LiveTVPortableRecordKey.parse(name)?.kind == .snapshot ? tombstone : bytes)
        }
        let retirement = Dictionary(uniqueKeysWithValues: retired)
        XCTAssertEqual(try reopened.capture(sourceStore: receiver.sources, fallback: retirement), retirement)
        consent.isEnabled = true
        try await reopened.prepareForOperation(records: retirement.mapValues(Optional.some))
        #if DEBUG
        let beforeReplay = reopened.mainThreadSnapshotBodyDecodes
        #endif
        let replayed = try await reopened.committingJournal {
            XCTAssertTrue(Thread.isMainThread)
            return try reopened.capture(sourceStore: receiver.sources, fallback: retirement)
        }
        XCTAssertEqual(replayed, retirement, "Opt-in must replay remote retirement without resurrecting old parts.")
        #if DEBUG
        XCTAssertEqual(reopened.mainThreadSnapshotBodyDecodes, beforeReplay,
                       "Consent replay must not decode the previous large snapshot bodies on the UI thread.")
        #endif
        let retiredPending = try reopened.pending(sourceStore: receiver.sources, includeLibrarySnapshots: false)
        let retiredReport = await Task.detached { retiredPending.resolvingLibrarySnapshots() }.value
        XCTAssertTrue(retiredReport.libraryDefinitions.isEmpty)
        XCTAssertEqual(retiredReport.incompleteSnapshotIDs, Set(snapshots.map(\.id)))

        let incompleteReceiver = try makeFixture(requiresPreparedJournal: true)
        let partNames = records.keys.filter { LiveTVPortableRecordKey.parse($0)?.kind == .snapshot }.sorted()
        let withheld = try XCTUnwrap(partNames.last)
        var incomplete = records
        incomplete[withheld] = nil
        try await incompleteReceiver.adapter.prepareForOperation(records: incomplete.mapValues(Optional.some))
        let incompletePending = try await incompleteReceiver.adapter.committingJournal {
            try incompleteReceiver.adapter.apply(
                incomplete.mapValues(Optional.some), sourceStore: incompleteReceiver.sources,
                includeLibrarySnapshots: false
            )
        }
        let partial = await Task.detached { incompletePending.resolvingLibrarySnapshots() }.value
        XCTAssertEqual(partial.incompleteSnapshotIDs.count, 1)
        XCTAssertEqual(partial.libraryDefinitions.count, definitions.count - 1)
        let last = [withheld: try XCTUnwrap(records[withheld])]
        try await incompleteReceiver.adapter.prepareForOperation(records: last.mapValues(Optional.some))
        let completedPending = try await incompleteReceiver.adapter.committingJournal {
            try incompleteReceiver.adapter.apply(
                last.mapValues(Optional.some), sourceStore: incompleteReceiver.sources, includeLibrarySnapshots: false
            )
        }
        let complete = await Task.detached { completedPending.resolvingLibrarySnapshots() }.value
        XCTAssertEqual(Set(complete.libraryDefinitions.map(\.id)), Set(definitions.map(\.id)))
        XCTAssertEqual(complete.snapshots, imported.snapshots)
        XCTAssertTrue(complete.incompleteSnapshotIDs.isEmpty)
    }

    func testPreparedSnapshotEquivalencePreservesOriginalOptionalFieldsAndFormatting() async throws {
        let inputs = try makeSnapshotExport()
        var wire = [recordKey(.library, inputs.definition.id.uuidString).recordName:
            try LiveTVPortableRecord(library: inputs.definition).encoded()]
        for part in try LiveTVPortableSnapshots.partition(inputs.snapshot) {
            let canonical = try LiveTVPortableRecord(snapshot: part).encoded()
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: canonical) as? [String: Any])
            object["channel"] = NSNull()
            object["library"] = NSNull()
            let original = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            XCTAssertNotEqual(original, canonical)
            wire[recordKey(.snapshot, part.entityID).recordName] = original
        }
        for persisted in [false, true] {
            let fixture = try makeFixture(requiresPreparedJournal: true)
            if persisted {
                try await fixture.adapter.prepareForOperation(records: wire.mapValues(Optional.some))
                _ = try fixture.adapter.apply(
                    wire.mapValues(Optional.some), sourceStore: fixture.sources, includeLibrarySnapshots: false
                )
                fixture.adapter.discardPreparedJournal()
            }
            try await fixture.adapter.prepareForOperation(
                records: wire.mapValues(Optional.some), preparedLibrary: inputs.export
            )
            for _ in 0..<2 {
                XCTAssertEqual(try fixture.adapter.capture(
                    sourceStore: fixture.sources, libraryDefinitions: [inputs.definition], snapshots: [inputs.snapshot],
                    preparedLibrary: inputs.export, fallback: wire
                ), wire)
                try await fixture.adapter.prepareForOperation()
            }
        }
    }

    func testSnapshotCandidateMustBePreparedAndIsBoundToExactCandidateBytes() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        let inputs = try makeSnapshotExport()
        try await fixture.adapter.prepareForOperation()
        XCTAssertThrowsError(try fixture.adapter.capture(
            sourceStore: UnavailablePortableSources(), libraryDefinitions: [inputs.definition],
            snapshots: [inputs.snapshot], preparedLibrary: inputs.export, fallback: [:]
        )) {
            XCTAssertEqual($0 as? LiveTVPortableSyncAdapter.PreparationError, .preparationRequired)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.path))
        try await fixture.adapter.prepareForOperation(preparedLibrary: inputs.export)
        let initial = try fixture.adapter.capture(
            sourceStore: fixture.sources, libraryDefinitions: [inputs.definition], snapshots: [inputs.snapshot],
            preparedLibrary: inputs.export, fallback: [:]
        )
        let changed = try LibraryChannelSnapshot(
            id: inputs.snapshot.id, items: inputs.snapshot.items,
            createdAt: inputs.snapshot.createdAt.addingTimeInterval(1)
        )
        let changedExport = try LiveTVPortableLibraryExport(definitions: [inputs.definition], snapshots: [changed])
        XCTAssertThrowsError(try fixture.adapter.capture(
            sourceStore: UnavailablePortableSources(), libraryDefinitions: [inputs.definition], snapshots: [changed],
            preparedLibrary: changedExport, fallback: initial
        )) {
            XCTAssertEqual($0 as? LiveTVPortableSyncAdapter.PreparationError, .preparationRequired)
        }
        try await fixture.adapter.prepareForOperation(preparedLibrary: changedExport)
        let captured = try fixture.adapter.capture(
            sourceStore: fixture.sources, libraryDefinitions: [inputs.definition], snapshots: [changed],
            preparedLibrary: changedExport, fallback: initial
        )
        for part in try LiveTVPortableSnapshots.partition(changed) {
            let name = recordKey(.snapshot, part.entityID).recordName
            XCTAssertNotEqual(captured[name], initial[name])
            XCTAssertEqual(captured[name], try LiveTVPortableRecord(snapshot: part).encoded())
        }
        try await fixture.adapter.prepareForOperation()
        XCTAssertEqual(try fixture.adapter.capture(
            sourceStore: fixture.sources, libraryDefinitions: [inputs.definition], snapshots: [changed],
            preparedLibrary: changedExport, fallback: captured
        ), captured)
    }

    func testPreparedSnapshotComparisonRejectsAnUncomparedExistingByteVariant() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        let inputs = try makeSnapshotExport()
        try await fixture.adapter.prepareForOperation(preparedLibrary: inputs.export)
        let initial = try fixture.adapter.capture(
            sourceStore: fixture.sources, libraryDefinitions: [inputs.definition], snapshots: [inputs.snapshot],
            preparedLibrary: inputs.export, fallback: [:]
        )
        let part = try XCTUnwrap(LiveTVPortableSnapshots.partition(inputs.snapshot).first)
        let name = recordKey(.snapshot, part.entityID).recordName
        let alternate = Data(" \n".utf8) + (try XCTUnwrap(initial[name]))
        try await fixture.adapter.prepareForOperation(records: [name: alternate])
        XCTAssertThrowsError(try fixture.adapter.capture(
            sourceStore: UnavailablePortableSources(), libraryDefinitions: [inputs.definition],
            snapshots: [inputs.snapshot], preparedLibrary: inputs.export, fallback: [name: alternate]
        )) {
            XCTAssertEqual($0 as? LiveTVPortableSyncAdapter.PreparationError, .preparationRequired)
        }
        try await fixture.adapter.prepareForOperation(records: [name: alternate], preparedLibrary: inputs.export)
        XCTAssertEqual(try fixture.adapter.capture(
            sourceStore: fixture.sources, libraryDefinitions: [inputs.definition], snapshots: [inputs.snapshot],
            preparedLibrary: inputs.export, fallback: [name: alternate]
        ), initial)
    }

    func testObsoleteLibraryReportCannotAcknowledgeOrMarkNewerDeferredLibraryWork() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        let library = LibraryChannelLibrary(accountID: "account", libraryID: "library")
        let definition = LibraryChannelDefinition(profileID: profileID, revisions: [
            .init(
                snapshotID: UUID(), recipe: .init(name: "Movies", libraries: [library]),
                epochSeconds: 1_700_000_000
            )
        ])
        let key = recordKey(.library, definition.id.uuidString)
        let bytes = try LiveTVPortableRecord(library: definition).encoded()
        try await fixture.adapter.prepareForOperation(records: [key.recordName: bytes])
        let report = try fixture.adapter.apply(
            [key.recordName: bytes], sourceStore: fixture.sources, includeLibrarySnapshots: false
        )
        let originalRevision = try XCTUnwrap(report.journalRevision)
        let peer = LiveTVPortableSyncAdapter(
            directory: fixture.root, profileID: profileID, defaults: fixture.defaults, requiresPreparedJournal: true
        )
        XCTAssertTrue(peer.isCurrentJournalRevision(originalRevision))
        let deleted = try LiveTVPortableRecord(isDeleted: true).encoded()
        try await peer.prepareForOperation(records: [key.recordName: deleted])
        _ = try peer.apply([key.recordName: deleted], sourceStore: fixture.sources, includeLibrarySnapshots: false)
        try await fixture.adapter.prepareForOperation()
        XCTAssertFalse(fixture.adapter.isCurrentJournalRevision(originalRevision))
        XCTAssertFalse(try fixture.adapter.acknowledgeLibraries([definition.id], ifCurrent: originalRevision))
        XCTAssertFalse(try fixture.adapter.markLibrariesForReview([definition.id], ifCurrent: originalRevision))
        let current = try fixture.adapter.pending(sourceStore: fixture.sources, includeLibrarySnapshots: false)
        XCTAssertEqual(current.deletedLibraryIDs, [definition.id])
        XCTAssertTrue(current.libraryReviewIDs.isEmpty)
        let currentRevision = try XCTUnwrap(current.journalRevision)
        XCTAssertTrue(try fixture.adapter.acknowledgeLibraries([definition.id], ifCurrent: currentRevision))
        XCTAssertTrue(try fixture.adapter.pending(sourceStore: fixture.sources).deletedLibraryIDs.isEmpty)
    }

    func testJournalRevisionIsBoundToJournalAndAccountAndDoesNotReadStorage() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        XCTAssertThrowsError(try fixture.adapter.preparedJournalRevision()) {
            XCTAssertEqual($0 as? LiveTVPortableSyncAdapter.PreparationError, .preparationRequired)
        }
        try await fixture.adapter.prepareForOperation()
        let revision = try fixture.adapter.preparedJournalRevision()
        XCTAssertTrue(fixture.adapter.isCurrentJournalRevision(revision))
        fixture.adapter.discardPreparedJournal()
        XCTAssertTrue(fixture.adapter.isCurrentJournalRevision(revision), "Discarding a cache does not mutate the journal")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.path))
        let unrelated = try makeFixture(requiresPreparedJournal: true)
        XCTAssertFalse(unrelated.adapter.isCurrentJournalRevision(revision))
        LiveTVPortableSyncPreferenceStore.accountDidChange(defaults: fixture.defaults)
        XCTAssertFalse(fixture.adapter.isCurrentJournalRevision(revision))
    }

    func testLibraryReportAcknowledgementAndReviewShareOneRevisionCheck() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        let acknowledged = UUID()
        let needsReview = UUID()
        let deletion = try LiveTVPortableRecord(isDeleted: true).encoded()
        let changes: SyncLocalChanges = [
            recordKey(.library, acknowledged.uuidString).recordName: deletion,
            recordKey(.library, needsReview.uuidString).recordName: deletion
        ]
        try await fixture.adapter.prepareForOperation(records: changes)
        let report = try fixture.adapter.apply(changes, sourceStore: fixture.sources, includeLibrarySnapshots: false)
        let revision = try XCTUnwrap(report.journalRevision)
        XCTAssertTrue(try fixture.adapter.acknowledgeLibraries(
            [acknowledged], markingForReview: [needsReview], ifCurrent: revision
        ))
        let pending = try fixture.adapter.pending(sourceStore: fixture.sources, includeLibrarySnapshots: false)
        XCTAssertEqual(pending.deletedLibraryIDs, [needsReview])
        XCTAssertEqual(pending.libraryReviewIDs, [needsReview])
        XCTAssertFalse(fixture.adapter.isCurrentJournalRevision(revision))
    }

    func testUnpreparedIncomingVariantFailsBeforeAnyLocalMutation() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        let key = recordKey(.channel, "channel")
        let original = try LiveTVPortableRecord(channel: .init(isFavorite: true)).encoded()
        let changed = try LiveTVPortableRecord(channel: .init(isFavorite: false)).encoded()
        try await fixture.adapter.prepareForOperation(records: [key.recordName: original])
        for value in [changed, Data("unvalidated".utf8)] {
            XCTAssertThrowsError(try fixture.adapter.apply(
                [key.recordName: value], sourceStore: UnavailablePortableSources()
            )) {
                XCTAssertEqual($0 as? LiveTVPortableSyncAdapter.PreparationError, .preparationRequired)
            }
            XCTAssertThrowsError(try fixture.adapter.capture(
                sourceStore: UnavailablePortableSources(), fallback: [key.recordName: value]
            )) {
                XCTAssertEqual($0 as? LiveTVPortableSyncAdapter.PreparationError, .preparationRequired)
            }
        }
        XCTAssertEqual(try fixture.preferences.load(), .empty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.path))
    }

    func testPreparedValidationRetainsRejectionAndWrongProfileSemantics() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        let wrongProfile = LiveTVPortableRecordKey(profileID: "other", kind: .channel, entityID: "other")
        let valid = try LiveTVPortableRecord(channel: .init(isFavorite: true)).encoded()
        let changes: SyncLocalChanges = [
            wrongProfile.recordName: valid,
            recordKey(.channel, "valid").recordName: valid,
            recordKey(.channel, "malformed").recordName: Data("bad".utf8),
            recordKey(.channel, "oversized").recordName: Data(repeating: 0, count: LiveTVPortableRecord.maximumBytes + 1),
            recordKey(.channel, "over-cache-budget").recordName: Data(repeating: 0, count: 64 * 1_024 * 1_024 + 1),
            recordKey(.source, "wrong-kind").recordName: valid
        ]
        try await fixture.adapter.prepareForOperation(records: changes)
        let result = try fixture.adapter.apply(changes, sourceStore: fixture.sources)
        XCTAssertEqual(result.appliedCount, 1)
        XCTAssertEqual(result.rejectedCount, 4)
        XCTAssertEqual(try fixture.preferences.load().favoriteIDs, ["valid"])
    }

    func testEmptyAndIncrementalWarmupsPreserveEarlierIncomingVariantsAndRejections() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        let later = recordKey(.channel, "later")
        let now = recordKey(.channel, "now")
        let invalid = recordKey(.channel, "invalid")
        let bytes = try LiveTVPortableRecord(channel: .init(isFavorite: true)).encoded()
        let malformed = Data("not JSON".utf8)
        try await fixture.adapter.prepareForOperation(records: [later.recordName: bytes, invalid.recordName: malformed])
        try await fixture.adapter.prepareForOperation(records: [now.recordName: bytes])
        try await fixture.adapter.prepareForOperation()
        XCTAssertEqual(try fixture.adapter.apply(
            [now.recordName: bytes], sourceStore: fixture.sources
        ).appliedCount, 1)
        try await fixture.adapter.prepareForOperation()
        _ = try fixture.adapter.pending(sourceStore: fixture.sources)
        try await fixture.adapter.prepareForOperation()
        let result = try fixture.adapter.apply(
            [later.recordName: bytes, invalid.recordName: malformed], sourceStore: fixture.sources
        )
        XCTAssertEqual(result.appliedCount, 1)
        XCTAssertEqual(result.rejectedCount, 1)
        XCTAssertEqual(try fixture.preferences.load().favoriteIDs, ["later", "now"])
    }

    func testWarmupsRetainFallbackAndIncomingVariantsForTheSameKey() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        let key = recordKey(.channel, "channel")
        let fallback = try LiveTVPortableRecord(channel: .init(isFavorite: true)).encoded()
        let incoming = try LiveTVPortableRecord(channel: .init(isFavorite: false)).encoded()
        try await fixture.adapter.prepareForOperation(records: [key.recordName: fallback])
        try await fixture.adapter.prepareForOperation(records: [key.recordName: incoming])
        try await fixture.adapter.prepareForOperation()
        _ = try fixture.adapter.apply([key.recordName: incoming], sourceStore: fixture.sources)
        try await fixture.adapter.prepareForOperation()
        let captured = try fixture.adapter.capture(
            sourceStore: fixture.sources, fallback: [key.recordName: fallback]
        )
        XCTAssertEqual(captured[key.recordName], incoming)
        XCTAssertTrue(try fixture.preferences.load().favoriteIDs.isEmpty)
    }

    func testSinglePlaylistDescriptorMatchesPendingWithoutRequiringPreparation() async throws {
        let records: [LiveTVPortableRecord] = [
            .init(source: .init(kind: .playlist, name: "Paused playlist", isEnabled: false)),
            .init(source: .init(kind: .importedPlaylist, name: "Local file", isEnabled: true)),
            .init(source: .init(kind: .server, name: "Server", isEnabled: true, accountID: "account")),
            .init(isDeleted: true)
        ]
        for record in records {
            let fixture = try makeFixture(requiresPreparedJournal: true)
            let key = recordKey(.source, "source")
            let bytes = try record.encoded()
            try await fixture.adapter.prepareForOperation(records: [key.recordName: bytes])
            _ = try fixture.adapter.apply([key.recordName: bytes], sourceStore: fixture.sources)
            let expected = try fixture.adapter.pending(sourceStore: fixture.sources).pendingPlaylists["source"]
            fixture.adapter.discardPreparedJournal()
            XCTAssertEqual(try fixture.adapter.pendingPlaylistDescriptor(
                sourceID: "source", sourceStore: fixture.sources
            ), expected)
            XCTAssertNil(try fixture.adapter.pendingPlaylistDescriptor(
                sourceID: "missing", sourceStore: fixture.sources
            ))
            XCTAssertTrue(try fixture.sources.load().playlists.isEmpty)
            XCTAssertTrue(try fixture.sources.load().servers.isEmpty)
            XCTAssertThrowsError(try fixture.adapter.pending(sourceStore: fixture.sources), "A targeted read is not full preparation")
            try fixture.sources.save(.init(playlists: [.init(
                id: "source", name: "Already configured", playlistURL: URL(string: "https://local.test/private.m3u")!
            )]))
            XCTAssertNil(try fixture.adapter.pendingPlaylistDescriptor(
                sourceID: "source", sourceStore: fixture.sources
            ))
            XCTAssertThrowsError(try fixture.adapter.pendingPlaylistDescriptor(
                sourceID: "source", sourceStore: UnavailablePortableSources()
            ))
        }
    }

    func testSinglePlaylistDescriptorDoesNotReadUnrelatedSnapshotRecords() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        let sourceKey = recordKey(.source, "source")
        let descriptor = LiveTVPortableSource(kind: .playlist, name: "Playlist", isEnabled: false)
        let sourceBytes = try LiveTVPortableRecord(source: descriptor).encoded()
        let library = LibraryChannelLibrary(accountID: "account", libraryID: "library")
        let snapshot = try LibraryChannelSnapshot(items: [
            LibraryChannelItem(
                item: .init(id: "movie", title: "Movie", kind: .movie, runtime: 60),
                library: library, serverID: "server", userID: "user"
            )
        ], createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let part = try XCTUnwrap(LiveTVPortableSnapshots.partition(snapshot).first)
        let snapshotKey = recordKey(.snapshot, part.entityID)
        let changes: SyncLocalChanges = [
            sourceKey.recordName: sourceBytes,
            snapshotKey.recordName: try LiveTVPortableRecord(snapshot: part).encoded()
        ]
        try await fixture.adapter.prepareForOperation(records: changes)
        _ = try fixture.adapter.apply(changes, sourceStore: fixture.sources, includeLibrarySnapshots: false)
        let file = try journalRecordURL(in: fixture, named: snapshotKey.recordName)
        fixture.adapter.discardPreparedJournal()
        try Data("corrupt unrelated snapshot wrapper".utf8).write(to: file, options: .atomic)
        try Data("corrupt unrelated observation".utf8).write(
            to: file.deletingLastPathComponent().appendingPathComponent("observed-local.json"), options: .atomic
        )
        XCTAssertEqual(try fixture.adapter.pendingPlaylistDescriptor(
            sourceID: "source", sourceStore: fixture.sources
        ), descriptor)
        do {
            try await fixture.adapter.prepareForOperation()
            XCTFail("Full journal preparation must still reject the damaged snapshot")
        } catch {}
        XCTAssertEqual(try fixture.adapter.pendingPlaylistDescriptor(
            sourceID: "source", sourceStore: fixture.sources
        ), descriptor)
        LiveTVPortableSyncPreferenceStore.accountDidChange(defaults: fixture.defaults)
        XCTAssertThrowsError(try fixture.adapter.pendingPlaylistDescriptor(
            sourceID: "source", sourceStore: fixture.sources
        )) {
            XCTAssertEqual($0 as? LiveTVPortableSyncAdapter.PreparationError, .accountChanged)
        }
    }

    func testSinglePlaylistDescriptorValidatesItsOwnWrapperRecordAndSize() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        let key = recordKey(.source, "source")
        let bytes = try LiveTVPortableRecord(source: .init(
            kind: .playlist, name: "Playlist", isEnabled: true
        )).encoded()
        try await fixture.adapter.prepareForOperation(records: [key.recordName: bytes])
        _ = try fixture.adapter.apply([key.recordName: bytes], sourceStore: fixture.sources)
        let file = try journalRecordURL(in: fixture, named: key.recordName)
        let wrapper = try StoredRecord.decode(Data(contentsOf: file))
        var wrongIdentity = wrapper
        wrongIdentity.name = LiveTVPortableRecordKey(
            profileID: "other", kind: .source, entityID: "source"
        ).recordName
        var wrongKind = wrapper
        wrongKind.value = try LiveTVPortableRecord(channel: .init(isFavorite: true)).encoded()
        var malformed = wrapper
        malformed.value = Data("not JSON".utf8)
        let damaged = try [wrongIdentity, wrongKind, malformed].map {
            try $0.encoded()
        } + [Data(repeating: 0, count: LiveTVPortableRecord.maximumBytes * 2 + 1)]
        for contents in damaged {
            fixture.adapter.discardPreparedJournal()
            try contents.write(to: file, options: .atomic)
            XCTAssertThrowsError(try fixture.adapter.pendingPlaylistDescriptor(
                sourceID: "source", sourceStore: fixture.sources
            ))
            XCTAssertTrue(try fixture.sources.load().playlists.isEmpty)
        }
    }

    func testPreparedJournalAndObservedWritesInvalidateOtherAdapterInstances() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        let key = recordKey(.channel, "channel")
        let bytes = try LiveTVPortableRecord(channel: .init(
            isFavorite: true, identityHint: .init(sourceID: "source", nativeID: "native")
        )).encoded()
        try await fixture.adapter.prepareForOperation(records: [key.recordName: bytes])
        _ = try fixture.adapter.apply([key.recordName: bytes], sourceStore: fixture.sources)
        let peer = LiveTVPortableSyncAdapter(
            directory: fixture.root, profileID: profileID, defaults: fixture.defaults, requiresPreparedJournal: true
        )
        try await peer.prepareForOperation()
        XCTAssertFalse(try peer.deferredIdentityHints().isEmpty)
        try fixture.adapter.acknowledgeIdentityHints(["channel"])
        XCTAssertThrowsError(try peer.deferredIdentityHints()) {
            XCTAssertEqual($0 as? LiveTVPortableSyncAdapter.PreparationError, .preparationRequired)
        }
        try await peer.prepareForOperation()
        XCTAssertTrue(try peer.deferredIdentityHints().isEmpty)
        let replacement = try LiveTVPortableRecord(channel: .init(isFavorite: false)).encoded()
        try await peer.prepareForOperation(records: [key.recordName: replacement])
        _ = try peer.apply([key.recordName: replacement], sourceStore: fixture.sources)
        XCTAssertThrowsError(try fixture.adapter.pending(sourceStore: fixture.sources))
        try await fixture.adapter.prepareForOperation()
        let current = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        XCTAssertEqual(current[key.recordName], replacement)
        try peer.resetForAccountChange()
        XCTAssertThrowsError(try fixture.adapter.pending(sourceStore: fixture.sources))
        try await fixture.adapter.prepareForOperation()
        XCTAssertTrue(try fixture.adapter.pending(sourceStore: fixture.sources).pendingPlaylists.isEmpty)
        XCTAssertFalse(fixture.adapter.isEnabled)
    }

    func testPreparedStateNeverGrantsConsentOrReopensAnOldAccountEpoch() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        let key = recordKey(.channel, "channel")
        let bytes = try LiveTVPortableRecord(channel: .init(isFavorite: true)).encoded()
        try await fixture.adapter.prepareForOperation(records: [key.recordName: bytes])
        let consent = LiveTVPortableSyncPreferenceStore(defaults: fixture.defaults, profileID: profileID)
        consent.isEnabled = false
        XCTAssertEqual(try fixture.adapter.apply(
            [key.recordName: bytes], sourceStore: fixture.sources
        ).appliedCount, 0)
        XCTAssertEqual(try fixture.preferences.load(), .empty)
        consent.isEnabled = true
        LiveTVPortableSyncPreferenceStore.accountDidChange(defaults: fixture.defaults)
        consent.isEnabled = true
        XCTAssertFalse(fixture.adapter.isEnabled)
        XCTAssertThrowsError(try fixture.adapter.pending(sourceStore: fixture.sources)) {
            XCTAssertEqual($0 as? LiveTVPortableSyncAdapter.PreparationError, .accountChanged)
        }
        do {
            try await fixture.adapter.prepareForOperation()
            XCTFail("An old adapter must not prepare the previous household's journal")
        } catch {
            XCTAssertEqual(error as? LiveTVPortableSyncAdapter.PreparationError, .accountChanged)
        }
    }

    func testEmptyDeferredSetsDoNotScanOrValidateUnrelatedJournalRecords() async throws {
        let fixture = try makeFixture()
        try fixture.preferences.save(.init(favoriteIDs: ["channel"]))
        _ = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        let file = try journalRecordURL(in: fixture)
        fixture.adapter.discardPreparedJournal()
        try Data("corrupt wrapper".utf8).write(to: file, options: .atomic)
        XCTAssertTrue(try fixture.adapter.deferredGuideMappings().isEmpty)
        XCTAssertTrue(try fixture.adapter.deferredIdentityHints().isEmpty)
        do {
            try await fixture.adapter.prepareForOperation()
            XCTFail("Full preparation must still validate the unrelated persisted record")
        } catch {}
        XCTAssertThrowsError(try fixture.adapter.pending(sourceStore: fixture.sources))
    }

    func testPreparationValidatesInnerJournalRecordAndWrapperIdentity() async throws {
        for corruptIdentity in [false, true] {
            let fixture = try makeFixture()
            try fixture.preferences.save(.init(favoriteIDs: ["channel"]))
            _ = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
            let file = try journalRecordURL(in: fixture)
            var wrapper = try StoredRecord.decode(Data(contentsOf: file))
            if corruptIdentity {
                wrapper.name = LiveTVPortableRecordKey(
                    profileID: "other", kind: .channel, entityID: "channel"
                ).recordName
            } else {
                wrapper.value = Data("invalid inner record".utf8)
            }
            try wrapper.encoded().write(to: file, options: .atomic)
            fixture.adapter.discardPreparedJournal()
            do {
                try await fixture.adapter.prepareForOperation()
                XCTFail("Preparation must reject invalid stored identity or record data")
            } catch {}
            XCTAssertEqual(try fixture.preferences.load().favoriteIDs, ["channel"])
        }
    }

    func testFailedPreparedApplyInvalidatesPeersAndPreservesExactReplayReceipt() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        try await fixture.adapter.prepareForOperation()
        try fixture.preferences.save(.init(
            favoriteIDs: ["channel"], channelOverrides: ["channel": .init(name: "Initial")]
        ))
        let initial = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        let key = recordKey(.channel, "channel")
        var remote = try XCTUnwrap(LiveTVPortableRecord.decode(XCTUnwrap(initial[key.recordName]), key: key).channel)
        remote.metadata = .init(name: "Remote")
        let bytes = try LiveTVPortableRecord(channel: remote).encoded()
        let peer = LiveTVPortableSyncAdapter(
            directory: fixture.root, profileID: profileID, defaults: fixture.defaults, requiresPreparedJournal: true
        )
        try await peer.prepareForOperation()
        try await fixture.adapter.prepareForOperation(records: [key.recordName: bytes])
        XCTAssertThrowsError(try fixture.adapter.apply(
            [key.recordName: bytes], sourceStore: UnavailablePortableSources()
        ))
        XCTAssertThrowsError(try peer.pending(sourceStore: fixture.sources))
        XCTAssertThrowsError(try fixture.adapter.pending(sourceStore: fixture.sources))
        try await fixture.adapter.prepareForOperation(records: [key.recordName: bytes])
        let recovered = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [key.recordName: bytes])
        XCTAssertEqual(try fixture.preferences.load().channelOverrides["channel"]?.name, "Remote")
        XCTAssertEqual(recovered[key.recordName], bytes)
    }

    func testFailedObservedWriteInvalidatesPartiallyWrittenPreparedJournal() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        try await fixture.adapter.prepareForOperation()
        try fixture.preferences.save(.init(favoriteIDs: ["initial"]))
        _ = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        let peer = LiveTVPortableSyncAdapter(
            directory: fixture.root, profileID: profileID, defaults: fixture.defaults, requiresPreparedJournal: true
        )
        try await peer.prepareForOperation()
        let observedURL = try journalRecordURL(in: fixture).deletingLastPathComponent()
            .appendingPathComponent("observed-local.json")
        let originalObserved = try Data(contentsOf: observedURL)
        try FileManager.default.removeItem(at: observedURL)
        try FileManager.default.createDirectory(at: observedURL, withIntermediateDirectories: false)
        try Data().write(to: observedURL.appendingPathComponent("blocker"))
        try fixture.preferences.save(.init(favoriteIDs: ["initial", "new"]))
        XCTAssertThrowsError(try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:]))
        XCTAssertThrowsError(try peer.pending(sourceStore: fixture.sources))
        XCTAssertThrowsError(try fixture.adapter.pending(sourceStore: fixture.sources))
        try FileManager.default.removeItem(at: observedURL)
        try originalObserved.write(to: observedURL, options: .atomic)
        try await fixture.adapter.prepareForOperation()
        let recovered = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        XCTAssertNotNil(recovered[recordKey(.channel, "new").recordName])
    }

    func testCancelledPreparationCannotPublishACache() async throws {
        let fixture = try makeFixture(requiresPreparedJournal: true)
        let adapter = fixture.adapter
        let task = Task {
            withUnsafeCurrentTask { task in
                if let task { task.cancel() }
            }
            try await adapter.prepareForOperation()
        }
        do {
            try await task.value
            XCTFail("Cancelled preparation should throw")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertThrowsError(try adapter.pending(sourceStore: fixture.sources))
        try await adapter.prepareForOperation()
        XCTAssertTrue(try adapter.pending(sourceStore: fixture.sources).pendingPlaylists.isEmpty)
    }

    private func makeSnapshotExport() throws -> (
        definition: LibraryChannelDefinition, snapshot: LibraryChannelSnapshot, export: LiveTVPortableLibraryExport
    ) {
        let library = LibraryChannelLibrary(accountID: "account", libraryID: "library")
        let snapshot = try LibraryChannelSnapshot(
            items: (0..<300).map {
                try LibraryChannelItem(
                    item: .init(id: "item-\($0)", title: "Item \($0)", kind: .movie, runtime: 60),
                    library: library, serverID: "server", userID: "user"
                )
            }, createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let definition = LibraryChannelDefinition(profileID: profileID, revisions: [
            .init(snapshotID: snapshot.id, recipe: .init(name: "Movies", libraries: [library]), epochSeconds: 1_700_000_000)
        ])
        return (
            definition, snapshot, try LiveTVPortableLibraryExport(definitions: [definition], snapshots: [snapshot])
        )
    }

    private func journalRecordURL(in fixture: Fixture, named name: String? = nil) throws -> URL {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(
            at: fixture.root, includingPropertiesForKeys: nil
        ))
        return try XCTUnwrap(enumerator.compactMap { $0 as? URL }.first { url in
            guard url.pathExtension == "record" else { return false }
            guard let name else { return true }
            guard let data = try? Data(contentsOf: url) else { return false }
            return (try? StoredRecord.decode(data).name) == name
        })
    }

    func testStableNumbersSyncAndTheEarliestAssignmentWinsWithoutSharingANumber() throws {
        let deviceA = try makeFixture()
        let deviceB = try makeFixture()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        // The two devices assign independently: A numbers "shared" 1 first, B numbers its own channel 1 and "shared" 2 later.
        let numbersA = LiveTVStableChannelNumbers.empty.assigning(orderedChannelIDs: ["shared", "only-a"], at: base)
        let numbersB = LiveTVStableChannelNumbers.empty.assigning(
            orderedChannelIDs: ["only-b", "shared"], at: base.addingTimeInterval(60))
        try deviceA.preferences.save(LiveTVPreferences(stableChannelNumbers: numbersA))
        try deviceB.preferences.save(LiveTVPreferences(stableChannelNumbers: numbersB))
        let recordsA = try deviceA.adapter.capture(sourceStore: deviceA.sources, fallback: [:])
        let recordsB = try deviceB.adapter.capture(sourceStore: deviceB.sources, fallback: [:])
        XCTAssertEqual(recordsA.count, 2)

        _ = try deviceB.adapter.apply(recordsA.mapValues(Optional.some), sourceStore: deviceB.sources)
        let mergedB = try deviceB.preferences.load().stableChannelNumbers
        XCTAssertEqual(mergedB.number(for: "shared"), 1, "The earlier assignment keeps its number")
        XCTAssertEqual(mergedB.number(for: "only-a"), 2)
        XCTAssertEqual(Set(mergedB.assignments.values.map(\.number)).count, 3, "No two channels share a number")

        // Device A learns B's numbers through its next capture, with B's records as the cloud baseline.
        _ = try deviceA.adapter.capture(sourceStore: deviceA.sources, fallback: recordsB)
        let mergedA = try deviceA.preferences.load().stableChannelNumbers
        XCTAssertEqual(mergedA, mergedB, "Both devices converge")

        // The merged numbers publish as the device's records and apply back unchanged.
        let published = try deviceB.adapter.capture(sourceStore: deviceB.sources, fallback: recordsA)
        let sharedRecord = try LiveTVPortableRecord.decode(
            try XCTUnwrap(published[recordKey(.channel, "shared").recordName]), key: recordKey(.channel, "shared"))
        XCTAssertEqual(sharedRecord.channel?.number, 1)
        XCTAssertEqual(sharedRecord.channel?.numberAssignedAt, Int(base.timeIntervalSince1970))
    }

    func testAPlaylistChannelsNumberIsSentOnlyWithItsOtherState() throws {
        let fixture = try makeFixture()
        let ids = (0..<3).map { _ in "channel-" + UUID().uuidString.lowercased() }
        let numbers = LiveTVStableChannelNumbers.empty.assigning(
            orderedChannelIDs: ids, at: Date(timeIntervalSince1970: 1_800_000_000))
        try fixture.preferences.save(LiveTVPreferences(favoriteIDs: [ids[1]], stableChannelNumbers: numbers))
        let records = try fixture.adapter.capture(sourceStore: fixture.sources, fallback: [:])
        let key = recordKey(.channel, ids[1])
        XCTAssertEqual(Array(records.keys), [key.recordName])
        XCTAssertEqual(
            try LiveTVPortableRecord.decode(XCTUnwrap(records[key.recordName]), key: key).channel?.number, 2)
        XCTAssertEqual(try fixture.preferences.load().stableChannelNumbers, numbers)
    }

    func testStableNumbersStayReservedWhenARecordHasNoNumberOrIsDeleted() throws {
        let fixture = try makeFixture()
        let numbers = LiveTVStableChannelNumbers.empty.assigning(
            orderedChannelIDs: ["a"], at: Date(timeIntervalSince1970: 1_800_000_000))
        try fixture.preferences.save(LiveTVPreferences(favoriteIDs: ["a"], stableChannelNumbers: numbers))
        let key = recordKey(.channel, "a")
        let unnumbered = try LiveTVPortableRecord(channel: .init(isFavorite: true)).encoded()
        _ = try fixture.adapter.apply([key.recordName: unnumbered], sourceStore: fixture.sources)
        XCTAssertEqual(try fixture.preferences.load().stableChannelNumbers, numbers)
        _ = try fixture.adapter.apply([key.recordName: nil], sourceStore: fixture.sources)
        XCTAssertEqual(try fixture.preferences.load().stableChannelNumbers, numbers)
    }

    func testStableNumbersStayLocalAndLoseNothingWithoutICloudSync() throws {
        let fixture = try makeFixture(enabled: false)
        let numbers = LiveTVStableChannelNumbers.empty.assigning(
            orderedChannelIDs: ["a", "b"], at: Date(timeIntervalSince1970: 1_800_000_000))
        try fixture.preferences.save(LiveTVPreferences(stableChannelNumbers: numbers))
        let baseline = [recordKey(.channel, "a").recordName: try LiveTVPortableRecord(channel: .init(
            number: 9, numberAssignedAt: 1)).encoded()]
        XCTAssertEqual(try fixture.adapter.capture(sourceStore: fixture.sources, fallback: baseline), baseline)
        _ = try fixture.adapter.apply(baseline.mapValues(Optional.some), sourceStore: fixture.sources)
        XCTAssertEqual(try fixture.preferences.load().stableChannelNumbers, numbers)
    }

    func testPortableNumberFieldsMustComeTogetherAndStayInRange() throws {
        let key = recordKey(.channel, "a")
        XCTAssertThrowsError(try LiveTVPortableRecord(channel: .init(number: 3)).validate(key: key))
        XCTAssertThrowsError(try LiveTVPortableRecord(channel: .init(number: 0, numberAssignedAt: 1)).validate(key: key))
        XCTAssertNoThrow(try LiveTVPortableRecord(channel: .init(number: 3, numberAssignedAt: 1)).validate(key: key))
    }

    private func recordKey(_ kind: LiveTVPortableRecordKey.Kind, _ id: String) -> LiveTVPortableRecordKey {
        .init(profileID: profileID, kind: kind, entityID: id)
    }

    private func makeFixture(
        enabled: Bool = true, requiresPreparedJournal: Bool = false,
        includesPlaylistSources: Bool = true,
        writeFile: @escaping @Sendable (Data, URL) throws -> Void = {
            try $0.write(to: $1, options: .atomic)
        }
    ) throws -> Fixture {
        let suite = "LiveTVPortableSyncTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/live-tv-portable-tests/\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
        }
        LiveTVPortableSyncPreferenceStore(defaults: defaults, profileID: profileID).isEnabled = enabled
        return Fixture(
            root: root,
            defaults: defaults,
            adapter: .init(
                directory: root, profileID: profileID, defaults: defaults, namespace: profileID,
                requiresPreparedJournal: requiresPreparedJournal, includesPlaylistSources: includesPlaylistSources,
                writeFile: writeFile
            ),
            sources: PortableTestSources(),
            preferences: .init(defaults: defaults, namespace: profileID)
        )
    }

    private final class PortableJournalWriteGate: @unchecked Sendable {
        private let lock = NSLock()
        private var failure = false
        private var count = 0
        var shouldFail: Bool {
            get { lock.withLock { failure } }
            set { lock.withLock { failure = newValue } }
        }
        var writes: Int { lock.withLock { count } }
        func recordWrite() { lock.withLock { count += 1 } }
    }

    private struct Fixture {
        let root: URL
        let defaults: UserDefaults
        let adapter: LiveTVPortableSyncAdapter
        let sources: PortableTestSources
        let preferences: LiveTVPreferencesStore
    }
}

private struct UnavailablePortableSources: LiveTVSourcesStoring {
    func load() throws -> LiveTVSourcesConfiguration { throw CocoaError(.fileReadNoPermission) }
    func save(_ configuration: LiveTVSourcesConfiguration) throws { throw CocoaError(.fileWriteNoPermission) }
}

private final class PortableTestSources: LiveTVSourcesStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var configuration = LiveTVSourcesConfiguration.empty

    func load() throws -> LiveTVSourcesConfiguration {
        lock.lock()
        defer { lock.unlock() }
        return configuration
    }

    func save(_ configuration: LiveTVSourcesConfiguration) throws {
        try configuration.validate()
        lock.lock()
        defer { lock.unlock() }
        self.configuration = configuration
    }
}
