#if DEBUG
import CoreModels
import FeatureLiveTVCore
import Foundation
import XCTest
@testable import CloudSyncRuntime

@MainActor
final class LiveTVPortableLibraryImportTests: XCTestCase {
    func testReturningDeviceKeepsLocalGuideUntilCompleteThenAdoptsWithoutEcho() async throws {
        let f = try fixture()
        let id = f.profiles.activeProfileID
        let category = DeviceSyncCategory.channelSchedules
        let (snapshot, shared) = try library(profileID: id)
        var divergent = shared
        divergent.publishedThrough += 600
        let (privateSnapshot, handmade) = try library(profileID: id)
        let local = PortableImportDefinitions(values: [divergent, handmade])
        let snapshots = RetainingImportSnapshots()
        try await snapshots.seed(privateSnapshot, profileID: id)
        let bridge = f.bridge(definitions: local, snapshots: snapshots, followsMainSync: true)
        let all = try records(snapshot: snapshot, definition: shared).compactMapValues { $0 }
        let key = try XCTUnwrap(all.keys.first { LiveTVPortableRecordKey.parse($0)?.kind == .library })
        category.setEnabled(false, defaults: f.defaults)
        let preference = LiveTVPortableRecordKey(profileID: id, kind: .channel, entityID: "favorite").recordName
        var changes = all.mapValues(Optional.some)
        changes[preference] = try LiveTVPortableRecord(channel: .init(isFavorite: true)).encoded()
        await bridge.apply(changes)
        let off = await bridge.capture(fallback: [:])
        XCTAssertNotNil(off[preference])
        XCTAssertNil(off[key])
        XCTAssertEqual(try local.load(), [divergent, handmade])

        category.setEnabled(true, defaults: f.defaults)
        let revision = category.participation(defaults: f.defaults).revision
        await bridge.joinScheduleSync(.init(profiles: [id], records: [key: try XCTUnwrap(all[key])]), revision: revision)
        XCTAssertFalse(category.participation(defaults: f.defaults).includes(id))
        XCTAssertEqual(try local.load(), [divergent, handmade])
        await bridge.joinScheduleSync(.init(profiles: [id], records: all), revision: revision)
        XCTAssertTrue(category.participation(defaults: f.defaults).includes(id))
        XCTAssertEqual(try local.load(), [handmade, shared])
        let restarted = f.bridge(definitions: local, snapshots: snapshots, followsMainSync: true)
        let captured = await restarted.capture(fallback: all)
        XCTAssertEqual(captured.filter { LiveTVPortableRecordKey.parse($0.key)?.isSchedule == true }, all)
        XCTAssertNotNil(captured[preference])
    }

    func testEmptyVerifiedGuideSeedsOnlyWithoutPriorSharedHistory() async throws {
        let f = try fixture()
        let id = f.profiles.activeProfileID
        let category = DeviceSyncCategory.channelSchedules
        let (snapshot, channel) = try library(profileID: id)
        let automatic = LibraryChannelDefinition(
            id: LibraryChannelAutomaticIdentity.channelID(profileID: id, key: "v1/movies"),
            sourceID: LibraryChannelAutomaticIdentity.sourceID(profileID: id, key: "v1/movies"),
            profileID: id, revisions: channel.revisions, automaticKey: "v1/movies"
        )
        let snapshots = RetainingImportSnapshots()
        try await snapshots.seed(snapshot, profileID: id)
        let local = PortableImportDefinitions(values: [automatic])
        // An upgrade can have captured local journal files without ever reaching the server.
        let legacy = f.bridge(definitions: local, snapshots: snapshots)
        let pending = await legacy.capture(fallback: [:])
        XCTAssertFalse(pending.isEmpty)
        let bridge = f.bridge(definitions: local, snapshots: snapshots, followsMainSync: true)
        let empty = ScheduleJoinBaseline(profiles: [id], records: [:])
        let initial = category.participation(defaults: f.defaults)
        XCTAssertTrue(initial.enabled)
        await bridge.joinScheduleSync(empty, revision: initial.revision)
        XCTAssertEqual(try local.load(), [automatic])
        let seed = await bridge.capture(fallback: [:])
        XCTAssertTrue(seed.keys.contains { LiveTVPortableRecordKey.parse($0)?.kind == .library })

        category.noteSharedSchedules(for: [id], defaults: f.defaults)
        category.setEnabled(false, defaults: f.defaults)
        category.setEnabled(true, defaults: f.defaults)
        await bridge.joinScheduleSync(empty, revision: category.participation(defaults: f.defaults).revision)
        XCTAssertTrue(try local.load().isEmpty)
        let afterDeletion = await bridge.capture(fallback: [:])
        XCTAssertFalse(afterDeletion.keys.contains { LiveTVPortableRecordKey.parse($0)?.isSchedule == true })
    }

    func testSupersededBaselineCannotCommitAfterSnapshotStaging() async throws {
        let f = try fixture()
        let id = f.profiles.activeProfileID
        let (snapshot, shared) = try library(profileID: id)
        var original = shared
        original.isEnabled = false
        let local = PortableImportDefinitions(values: [original])
        let baseline = try ScheduleJoinBaseline(profiles: [id], records: records(snapshot: snapshot, definition: shared).compactMapValues { $0 })
        let staging = RetainingImportSnapshots { baseline.invalidate() }
        let bridge = f.bridge(definitions: local, snapshots: staging, followsMainSync: true)
        let category = DeviceSyncCategory.channelSchedules
        await bridge.joinScheduleSync(baseline, revision: category.participation(defaults: f.defaults).revision)
        XCTAssertEqual(try local.load(), [original])
        XCTAssertFalse(category.participation(defaults: f.defaults).includes(id))
        let counts = await staging.counts()
        XCTAssertEqual(counts.stages, 1)
        XCTAssertEqual(counts.releases, 1)
    }

    func testRejoinHonorsManualChannelTombstoneAndMasterConsent() async throws {
        let f = try fixture()
        let id = f.profiles.activeProfileID
        let (_, deleted) = try library(profileID: id)
        let local = PortableImportDefinitions(values: [deleted])
        let bridge = f.bridge(definitions: local, snapshots: RetainingImportSnapshots(), followsMainSync: true)
        let name = LiveTVPortableRecordKey(profileID: id, kind: .library, entityID: deleted.id.uuidString).recordName
        let baseline = try ScheduleJoinBaseline(profiles: [id], records: [name: LiveTVPortableRecord(isDeleted: true).encoded()])
        let category = DeviceSyncCategory.channelSchedules
        let revision = category.participation(defaults: f.defaults).revision
        let master = SyncSetupFeatureFlag(defaults: f.defaults)
        master.isEnabled = false
        await bridge.joinScheduleSync(baseline, revision: revision)
        XCTAssertEqual(try local.load(), [deleted])
        XCTAssertFalse(category.participation(defaults: f.defaults).includes(id))
        master.isEnabled = true
        await bridge.joinScheduleSync(baseline, revision: revision)
        XCTAssertEqual(try local.load(), [deleted], "A fetch begun under earlier consent must not commit.")
        await bridge.joinScheduleSync(baseline, revision: category.participation(defaults: f.defaults).revision)
        XCTAssertTrue(try local.load().isEmpty)
        XCTAssertTrue(category.participation(defaults: f.defaults).includes(id))
        XCTAssertFalse(category.participation(defaults: f.defaults).includes("another-profile"))
        LiveTVPortableSyncPreferenceStore.accountDidChange(defaults: f.defaults)
        XCTAssertFalse(category.participation(defaults: f.defaults).includes(id))
    }

    func testLargePublishedLineupSurvivesScheduleReplacementAndFreshDeviceImport() async throws {
        let source = try fixture()
        let destination = try fixture()
        let profileID = source.profiles.activeProfileID
        let library = LibraryChannelLibrary(accountID: "account", libraryID: "library")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let recipe = LibraryChannelRecipe(name: "Movies", libraries: [library])
        // Five published snapshots overlap in membership. These are schedule entries,
        // not 212,752 channels or 212,752 distinct movies.
        let title = String(repeating: "Movie title ", count: 43)
        let items = try (0..<42_551).map { index in
            try LibraryChannelItem(
                item: .init(id: "movie-\(index)", title: "\(title)\(index)", kind: .movie, runtime: 60),
                library: library, serverID: "server", userID: "user"
            )
        }
        let sourceStore = LibraryChannelSnapshotStore(databaseURL: nil)
        let peerStore = LibraryChannelSnapshotStore(databaseURL: nil)
        var snapshots: [LibraryChannelSnapshot] = []
        var definitions: [LibraryChannelDefinition] = []
        for count in [42_551, 42_551, 42_550, 42_550, 42_550] {
            let snapshot = try LibraryChannelSnapshot(items: Array(items.prefix(count)), createdAt: date)
            try await sourceStore.insert(snapshot, profileID: profileID)
            snapshots.append(snapshot)
            definitions.append(.init(profileID: profileID, revisions: [
                .init(snapshotID: snapshot.id, recipe: recipe, epochSeconds: 1_700_000_000)
            ]))
        }
        let local = PortableImportDefinitions(values: definitions)
        let peer = PortableImportDefinitions()
        let sourceBridge = source.bridge(definitions: local, snapshots: sourceStore)
        let captured = await sourceBridge.capture(fallback: [:])
        XCTAssertEqual(sourceBridge.statuses[profileID], .ready)
        let wireBytes = captured.values.reduce(0) { $0 + $1.count }
        let journalFiles = try XCTUnwrap(FileManager.default.enumerator(
            at: source.directory, includingPropertiesForKeys: [.fileSizeKey]
        )).compactMap { $0 as? URL }.filter { $0.pathExtension == "record" }
        let diskBytes = try journalFiles.reduce(0) { try $0 + XCTUnwrap($1.resourceValues(forKeys: [.fileSizeKey]).fileSize) }
        print("Published lineup: 212752 entries, \(captured.count) records, \(wireBytes) wire bytes, \(diskBytes) journal bytes")
        XCTAssertGreaterThan(wireBytes, 128 * 1_024 * 1_024)
        XCTAssertGreaterThan(diskBytes, 0)
        XCTAssertLessThanOrEqual(diskBytes, 128 * 1_024 * 1_024)
        let peerBridge = destination.bridge(definitions: peer, snapshots: peerStore)
        await peerBridge.apply(captured.mapValues(Optional.some))
        XCTAssertEqual(peerBridge.statuses[profileID], .ready)
        XCTAssertEqual(Set(try peer.load().map(\.id)), Set(definitions.map(\.id)))
        do {
            let service = LibraryChannelService(profileID: profileID, store: peer, snapshotStore: peerStore)
            try await service.load()
            XCTAssertNil(service.issue)
            XCTAssertEqual(Set(service.definitions.map(\.id)), Set(definitions.map(\.id)))
        }
        for snapshot in snapshots {
            let restored = try await peerStore.snapshot(id: snapshot.id, profileID: profileID)
            XCTAssertEqual(restored, snapshot)
        }
        let removed = definitions.removeLast()
        let replacement = try LibraryChannelSnapshot(items: [items[0]], createdAt: date)
        try await sourceStore.insert(replacement, profileID: profileID)
        definitions.append(.init(profileID: profileID, revisions: [
            .init(snapshotID: replacement.id, recipe: recipe, epochSeconds: 1_700_000_000)
        ]))
        try local.save(definitions)
        let reopened = source.bridge(definitions: local, snapshots: sourceStore)
        let updated = await reopened.capture(fallback: captured)
        XCTAssertEqual(reopened.statuses[profileID], .ready)
        let deleted = LiveTVPortableRecordKey(profileID: profileID, kind: .library, entityID: removed.id.uuidString)
        XCTAssertTrue(try LiveTVPortableRecord.decode(XCTUnwrap(updated[deleted.recordName]), key: deleted).isDeleted)
        let changes = updated.filter { captured[$0.key] != $0.value }
        await peerBridge.apply(changes.mapValues(Optional.some))
        XCTAssertEqual(peerBridge.statuses[profileID], .ready)
        XCTAssertEqual(Set(try peer.load().map(\.id)), Set(definitions.map(\.id)))
        let restoredReplacement = try await peerStore.snapshot(id: replacement.id, profileID: profileID)
        XCTAssertEqual(restoredReplacement, replacement)
    }

    func testSettledLargeExportSkipsRepeatedSnapshotReadsAndInvalidatesAfterAnEdit() async throws {
        let fixture = try fixture()
        let profileID = fixture.profiles.activeProfileID
        let library = LibraryChannelLibrary(accountID: "account", libraryID: "library")
        let title = String(repeating: "x", count: 8_000)
        let items = try (0..<8_400).map { index in
            try LibraryChannelItem(
                item: .init(id: "movie-\(index)", title: title, kind: .movie, runtime: 60),
                library: library, serverID: "server", userID: "user"
            )
        }
        let snapshot = try LibraryChannelSnapshot(
            items: Array(items.prefix(4_200)), createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let secondSnapshot = try LibraryChannelSnapshot(
            items: Array(items.dropFirst(4_200)), createdAt: snapshot.createdAt
        )
        var definition = LibraryChannelDefinition(profileID: profileID, revisions: [
            .init(snapshotID: snapshot.id, recipe: .init(name: "Channel", libraries: [library]),
                  epochSeconds: 1_700_000_000)
        ])
        let secondDefinition = LibraryChannelDefinition(profileID: profileID, revisions: [
            .init(snapshotID: secondSnapshot.id, recipe: definition.revisions[0].recipe,
                  epochSeconds: 1_700_000_000)
        ])
        let definitions = PortableImportDefinitions(values: [definition, secondDefinition])
        let snapshots = RetainingImportSnapshots()
        try await snapshots.seed(snapshot, profileID: profileID)
        try await snapshots.seed(secondSnapshot, profileID: profileID)
        var revision = UUID()
        let bridge = fixture.bridge(
            definitions: definitions, snapshots: snapshots, captureIdentityRevision: { _ in revision }
        )
        var output = await bridge.capture(fallback: [:])
        output = await bridge.capture(fallback: output)
        XCTAssertEqual(bridge.statuses[profileID], .ready)
        XCTAssertGreaterThan(output.values.reduce(0) { $0 + $1.count }, 64 * 1_024 * 1_024)
        let destination = try self.fixture()
        XCTAssertEqual(destination.profiles.activeProfileID, profileID)
        let importedDefinitions = PortableImportDefinitions()
        let importedSnapshots = RetainingImportSnapshots()
        let destinationBridge = destination.bridge(definitions: importedDefinitions, snapshots: importedSnapshots)
        await destinationBridge.apply(output.mapValues(Optional.some))
        XCTAssertEqual(destinationBridge.statuses[profileID], .ready)
        XCTAssertEqual(Set(try importedDefinitions.load().map(\.id)), Set([definition.id, secondDefinition.id]))
        let importedSnapshot = try await importedSnapshots.snapshot(id: snapshot.id, profileID: profileID)
        XCTAssertEqual(importedSnapshot, snapshot, "Fresh-device activation must publish the exact complete schedule.")
        let before = await snapshots.readCount
        for _ in 0..<3 {
            let repeated = await bridge.capture(fallback: output)
            XCTAssertEqual(repeated, output)
            XCTAssertEqual(bridge.statuses[profileID], .ready)
        }
        let after = await snapshots.readCount
        print("Large settled export: snapshot reads before=\(before) after=\(after)")
        XCTAssertEqual(after, before, "Unchanged inputs must not be decoded and encoded on every poll.")

        revision = UUID()
        output = await bridge.capture(fallback: output)
        let afterIdentityChange = await snapshots.readCount
        XCTAssertGreaterThan(afterIdentityChange, after, "A changed identity revision must invalidate a capture receipt.")
        output = await bridge.capture(fallback: output)
        let consent = LiveTVPortableSyncPreferenceStore(
            defaults: fixture.defaults, profileID: profileID, namespace: fixture.profiles.activeNamespace
        )
        consent.isEnabled = false
        let optedOut = await bridge.capture(fallback: output)
        XCTAssertEqual(optedOut, output)
        consent.isEnabled = true
        output = await bridge.capture(fallback: output)
        let afterConsentChange = await snapshots.readCount
        XCTAssertGreaterThan(afterConsentChange, afterIdentityChange, "New consent must not reuse an old attempt.")

        let replacement = try LibraryChannelSnapshot(
            items: [items[0]], createdAt: snapshot.createdAt.addingTimeInterval(1)
        )
        try await snapshots.seed(replacement, profileID: profileID)
        definition.revisions = [
            .init(snapshotID: replacement.id, recipe: definition.revisions[0].recipe,
                  epochSeconds: 1_700_000_000)
        ]
        try definitions.save([definition])
        let recovered = await bridge.capture(fallback: output)
        XCTAssertEqual(bridge.statuses[profileID], .ready)
        let key = LiveTVPortableRecordKey(
            profileID: profileID, kind: .library, entityID: definition.id.uuidString
        )
        let record = try LiveTVPortableRecord.decode(XCTUnwrap(recovered[key.recordName]), key: key)
        XCTAssertEqual(record.library, definition)
        let recoveredReads = await snapshots.readCount
        XCTAssertGreaterThan(recoveredReads, after, "Changed inputs must retry export immediately.")
    }

    func testTransientFailureWithStableRevisionsStillRetriesAndRecovers() async throws {
        let fixture = try fixture()
        let profileID = fixture.profiles.activeProfileID
        let (snapshot, definition) = try library(profileID: profileID)
        let definitions = PortableImportDefinitions(values: [definition])
        let snapshots = RetainingImportSnapshots()
        try await snapshots.seed(snapshot, profileID: profileID)
        let revision = UUID()
        var shouldFail = true
        var identityCaptures = 0
        let bridge = LiveTVPortableSyncBridge(
            profiles: fixture.profiles, directory: fixture.directory, defaults: fixture.defaults,
            sourceStore: { _ in PortableImportSources() }, definitions: { _ in definitions }, snapshots: snapshots,
            captureIdentityHints: { _ in
                identityCaptures += 1
                if shouldFail { throw LibraryChannelError.storageFailed }
                return nil
            },
            captureIdentityRevision: { _ in revision }
        )
        for _ in 0..<2 {
            let output = await bridge.capture(fallback: [:])
            XCTAssertTrue(output.isEmpty)
            XCTAssertEqual(bridge.statuses[profileID], .unavailable)
        }
        XCTAssertEqual(identityCaptures, 2, "Stable revisions must not suppress retries of transient storage failures.")
        shouldFail = false
        let recovered = await bridge.capture(fallback: [:])
        XCTAssertFalse(recovered.isEmpty)
        XCTAssertEqual(bridge.statuses[profileID], .ready)
        XCTAssertEqual(identityCaptures, 3)
    }

    func testOversizedCaptureReportsLimitWithoutReadingSnapshotsOrReplacingFallback() async throws {
        let fixture = try fixture()
        let profileID = fixture.profiles.activeProfileID
        let (_, definition) = try library(profileID: profileID)
        let maximum = LibraryChannelPortableState.maximumDefinitions
        let values = (0...maximum).map { _ in
            LibraryChannelDefinition(profileID: profileID, revisions: definition.revisions)
        }
        let definitions = PortableImportDefinitions(values: values)
        let snapshots = RetainingImportSnapshots()
        let bridge = fixture.bridge(definitions: definitions, snapshots: snapshots)
        let key = LiveTVPortableRecordKey(
            profileID: profileID, kind: .library, entityID: definition.id.uuidString
        ).recordName
        let previous = try LiveTVPortableRecord(library: definition).encoded()
        let measured = expectation(forNotification: LiveTVSyncLimitDiagnostic.notification, object: nil) { note in
            guard let value = note.object as? LiveTVSyncLimitDiagnostic else { return false }
            return value.limit == .libraryDefinitions && value.observed == maximum + 1 && value.maximum == maximum
        }
        let failed = expectation(forNotification: LiveTVSyncDiagnostic.notification, object: nil) { note in
            guard let value = note.object as? LiveTVSyncDiagnostic else { return false }
            return value.operation == .capture && value.stage == .libraryState
                && value.outcome == .failed && value.failure?.reason == .tooLarge
        }
        let result = await bridge.capture(fallback: [key: previous])
        await fulfillment(of: [measured, failed], timeout: 1)
        let reads = await snapshots.readCount
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(result[key], previous)
        XCTAssertEqual(try definitions.load(), values)
        XCTAssertEqual(bridge.statuses[profileID], .unavailable)
    }

    func testProfilePartitionReusesParsedIDsButAlwaysUsesCurrentPayloads() async throws {
        let worker = LiveTVPortableLibraryPreparation()
        let first = LiveTVPortableRecordKey(profileID: "first", kind: .channel, entityID: "one").recordName
        let second = LiveTVPortableRecordKey(profileID: "second", kind: .channel, entityID: "two").recordName
        let unknown = "unrecognized-record"
        let original = Data("original".utf8)
        var input = [first: original, second: original, unknown: original]
        let partitioned = await worker.partitionByProfile(input)
        XCTAssertEqual(partitioned, ["first": [first: original], "second": [second: original]])
        let initialParses = await worker.recordIDParseCount
        XCTAssertEqual(initialParses, 3)

        let edited = Data("edited".utf8)
        input[first] = edited
        let updated = await worker.partitionByProfile(input)
        XCTAssertEqual(updated["first"], [first: edited])
        let repeatedParses = await worker.recordIDParseCount
        XCTAssertEqual(repeatedParses, initialParses, "Unchanged IDs, even unknown ones, must not be decoded again.")

        input[second] = nil
        let third = LiveTVPortableRecordKey(profileID: "third", kind: .channel, entityID: "three").recordName
        input[third] = original
        let replaced = await worker.partitionByProfile(input)
        XCTAssertNil(replaced["second"])
        XCTAssertEqual(replaced["third"], [third: original])
        let finalParses = await worker.recordIDParseCount
        let retained = await worker.cachedRecordIDCount
        XCTAssertEqual(finalParses, initialParses + 1)
        XCTAssertEqual(retained, input.count)
        _ = await worker.partitionByProfile([:])
        let cleared = await worker.cachedRecordIDCount
        XCTAssertEqual(cleared, 0)
    }

    func testCachedRecordOwnersRespectCurrentScheduleParticipationWithoutDroppingPreferences() async throws {
        let f = try fixture()
        let worker = LiveTVPortableLibraryPreparation()
        let id = f.profiles.activeProfileID
        let category = DeviceSyncCategory.channelSchedules
        let first = LiveTVPortableRecordKey(profileID: id, kind: .library, entityID: "library").recordName
        let second = LiveTVPortableRecordKey(profileID: "other", kind: .snapshot, entityID: "part").recordName
        let favorite = LiveTVPortableRecordKey(profileID: "other", kind: .channel, entityID: "favorite").recordName
        let bytes = Data([1])
        let records = [first: bytes, second: bytes, favorite: bytes]
        let initial = category.participation(defaults: f.defaults)
        let pending = await worker.partitionByProfile(records, selection: initial)
        XCTAssertEqual(pending, ["other": [favorite: bytes]])

        try category.finishJoin(profileID: id, revision: initial.revision, defaults: f.defaults)
        let joined = await worker.partitionByProfile(records, selection: category.participation(defaults: f.defaults))
        XCTAssertEqual(joined, [id: [first: bytes], "other": [favorite: bytes]])
        category.setEnabled(false, defaults: f.defaults)
        let disabled = await worker.partitionByProfile(records, selection: category.participation(defaults: f.defaults))
        XCTAssertEqual(disabled, pending)
    }

    func testCaptureReceiptDoesNotRetainAnUnchangedCollectionAbove64MiB() async throws {
        let worker = LiveTVPortableLibraryPreparation()
        let bytes = Data(repeating: 42, count: 51_280)
        let records = Dictionary(uniqueKeysWithValues: (0..<1_478).map { ("record-\($0)", bytes) })
        XCTAssertGreaterThan(records.values.reduce(0) { $0 + $1.count }, 64 * 1_024 * 1_024)
        let prepared = try await worker.captureRecords(records, fallback: records)
        let receipt = try XCTUnwrap(prepared)
        XCTAssertTrue(receipt.changes.isEmpty)
        XCTAssertEqual(receipt.byteCount, 0)
        XCTAssertEqual(receipt.fingerprints.count, records.count)
        let matches = try await worker.matches(records, fingerprints: receipt.fingerprints)
        XCTAssertTrue(matches)
        var edited = records
        edited["record-0"] = Data(repeating: 43, count: bytes.count)
        let changed = try await worker.matches(edited, fingerprints: receipt.fingerprints)
        XCTAssertFalse(changed)
        edited = records
        edited["record-0"] = nil
        let removed = try await worker.matches(edited, fingerprints: receipt.fingerprints)
        XCTAssertFalse(removed)
    }

    func testUnacknowledgedLocalOutputReusesCaptureAgainstTheUnchangedServerFallback() async throws {
        let fixture = try fixture()
        let profileID = fixture.profiles.activeProfileID
        let (snapshot, definition) = try library(profileID: profileID)
        let definitions = PortableImportDefinitions(values: [definition])
        let snapshots = RetainingImportSnapshots()
        try await snapshots.seed(snapshot, profileID: profileID)
        let revision = UUID()
        let bridge = fixture.bridge(
            definitions: definitions, snapshots: snapshots, captureIdentityRevision: { _ in revision }
        )
        let output = await bridge.capture(fallback: [:])
        XCTAssertFalse(output.isEmpty)
        let stabilized = await bridge.capture(fallback: [:])
        XCTAssertEqual(stabilized, output)
        let before = await snapshots.readCount
        for _ in 0..<4 {
            let retried = await bridge.capture(fallback: [:])
            XCTAssertEqual(retried, output, "Reuse local output, not the older server fallback")
        }
        let after = await snapshots.readCount
        XCTAssertEqual(before, after, "Pending uploads must not force schedule reconstruction")
    }

    func testSettledCapturesSkipSnapshotsAndIdentityExportsAcrossProfiles() async throws {
        let fixture = try fixture()
        let profileID = fixture.profiles.activeProfileID
        let other = fixture.profiles.add(name: "Other")
        LiveTVPortableSyncPreferenceStore(
            defaults: fixture.defaults, profileID: other.id, namespace: other.id
        ).isEnabled = true
        let (snapshot, definition) = try library(profileID: profileID)
        let definitions = PortableImportDefinitions(values: [definition])
        let empty = PortableImportDefinitions()
        let snapshots = RetainingImportSnapshots()
        try await snapshots.seed(snapshot, profileID: profileID)
        var identityCaptures = 0
        var identityRevision = UUID()
        let bridge = LiveTVPortableSyncBridge(
            profiles: fixture.profiles, directory: fixture.directory, defaults: fixture.defaults,
            sourceStore: { _ in PortableImportSources() },
            definitions: { $0 == profileID ? definitions : empty }, snapshots: snapshots,
            captureIdentityHints: { _ in identityCaptures += 1; return [:] },
            captureIdentityRevision: { _ in identityRevision }
        )
        var records = await bridge.capture(fallback: [:])
        records = await bridge.capture(fallback: records)
        XCTAssertEqual(bridge.statuses[profileID], .ready)
        XCTAssertEqual(bridge.statuses[other.id], .ready)
        let readCount = await snapshots.readCount
        let captures = identityCaptures
        for _ in 0..<4 {
            let repeated = await bridge.capture(fallback: records)
            XCTAssertEqual(repeated, records)
        }
        let repeatedReads = await snapshots.readCount
        XCTAssertEqual(repeatedReads, readCount, "No schedule payload may be read on a settled poll")
        XCTAssertEqual(identityCaptures, captures, "Empty profiles must not evict another profile's receipt")

        try LiveTVPreferencesStore(defaults: fixture.defaults, namespace: nil).save(
            .init(favoriteIDs: ["changed"])
        )
        records = await bridge.capture(fallback: records)
        XCTAssertNotNil(records[LiveTVPortableRecordKey(
            profileID: profileID, kind: .channel, entityID: "changed"
        ).recordName])
        XCTAssertGreaterThan(identityCaptures, captures)
        records = await bridge.capture(fallback: records)
        let beforeIdentityChange = identityCaptures
        identityRevision = UUID()
        _ = await bridge.capture(fallback: records)
        XCTAssertGreaterThan(identityCaptures, beforeIdentityChange)
    }

    func testSettledCaptureInvalidatesForDefinitionsSnapshotsFallbackAndConsent() async throws {
        let fixture = try fixture()
        let profileID = fixture.profiles.activeProfileID
        let (snapshot, definition) = try library(profileID: profileID)
        let definitions = PortableImportDefinitions(values: [definition])
        let snapshots = RetainingImportSnapshots()
        try await snapshots.seed(snapshot, profileID: profileID)
        let revision = UUID()
        let bridge = fixture.bridge(
            definitions: definitions, snapshots: snapshots, captureIdentityRevision: { _ in revision }
        )
        var records = await bridge.capture(fallback: [:])
        records = await bridge.capture(fallback: records)
        var disabled = definition
        disabled.isEnabled = false
        try definitions.save([disabled])
        records = await bridge.capture(fallback: records)
        let key = LiveTVPortableRecordKey(
            profileID: profileID, kind: .library, entityID: definition.id.uuidString
        )
        let exported = try JSONDecoder().decode(
            LiveTVPortableRecord.self, from: XCTUnwrap(records[key.recordName])
        )
        XCTAssertEqual(exported.library, disabled)
        records = await bridge.capture(fallback: records)
        let beforeFallbackChange = await snapshots.readCount
        _ = await bridge.capture(fallback: [:])
        let afterFallbackChange = await snapshots.readCount
        XCTAssertGreaterThan(afterFallbackChange, beforeFallbackChange)

        let consent = LiveTVPortableSyncPreferenceStore(
            defaults: fixture.defaults, profileID: profileID, namespace: fixture.profiles.activeNamespace
        )
        consent.isEnabled = false
        let optedOut = await bridge.capture(fallback: records)
        XCTAssertEqual(optedOut, records)
        consent.isEnabled = true
        _ = await bridge.capture(fallback: records)
        let afterConsent = await snapshots.readCount
        XCTAssertGreaterThan(afterConsent, afterFallbackChange)

        _ = await bridge.capture(fallback: records)
        try await snapshots.retain(ids: [], profileID: profileID)
        _ = await bridge.capture(fallback: records)
        XCTAssertEqual(bridge.statuses[profileID], .pendingLibraryInputs)
    }

    func testSettledCaptureDoesNotHideJournalEditsFromAnotherAdapter() async throws {
        let fixture = try fixture()
        let profileID = fixture.profiles.activeProfileID
        let (snapshot, definition) = try library(profileID: profileID)
        let definitions = PortableImportDefinitions(values: [definition])
        let snapshots = RetainingImportSnapshots()
        try await snapshots.seed(snapshot, profileID: profileID)
        let revision = UUID()
        let bridge = fixture.bridge(
            definitions: definitions, snapshots: snapshots, captureIdentityRevision: { _ in revision }
        )
        var records = await bridge.capture(fallback: [:])
        records = await bridge.capture(fallback: records)
        let before = await snapshots.readCount
        let other = LiveTVPortableSyncAdapter(
            directory: fixture.directory, profileID: profileID, defaults: fixture.defaults,
            namespace: fixture.profiles.activeNamespace
        )
        var remote = definition
        remote.isEnabled = false
        _ = try other.apply(
            self.records(snapshot: snapshot, definition: remote),
            sourceStore: PortableImportSources(), includeLibrarySnapshots: false
        )
        records = await bridge.capture(fallback: records)
        let afterApply = await snapshots.readCount
        XCTAssertGreaterThan(afterApply, before)
        XCTAssertEqual(try definitions.load(), [remote])
        _ = await bridge.capture(fallback: records)
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(
            at: fixture.directory, includingPropertiesForKeys: nil
        ))
        let file = try XCTUnwrap((enumerator.allObjects as? [URL])?.first { $0.pathExtension == "record" })
        try Data("corrupt".utf8).write(to: file, options: .atomic)
        _ = await bridge.capture(fallback: records)
        XCTAssertEqual(bridge.statuses[profileID], .unavailable)
    }

    func testExportPreparationReusesOnlyMatchingSnapshotInputsAndKeepsDefinitionEdits() async throws {
        let builds = PortableExportBuilds()
        let worker = LiveTVPortableLibraryPreparation(makeExport: builds.make)
        let (snapshot, definition) = try library(profileID: "profile")
        let first = try await worker.prepare(definitions: [definition], snapshots: [snapshot])
        let repeated = try await worker.prepare(definitions: [definition], snapshots: [snapshot])
        XCTAssertEqual(first.state, repeated.state)
        XCTAssertEqual(builds.count, 1)

        let changed = try LibraryChannelSnapshot(
            id: snapshot.id, items: snapshot.items,
            createdAt: snapshot.createdAt.addingTimeInterval(1)
        )
        let updated = try await worker.prepare(definitions: [definition], snapshots: [changed])
        XCTAssertEqual(updated.state.snapshots, [changed])
        XCTAssertEqual(builds.count, 2, "Snapshot ID alone must not authorize cache reuse")
        var paused = definition
        paused.isEnabled = false
        let edited = try await worker.prepare(definitions: [paused], snapshots: [changed])
        XCTAssertEqual(edited.state.definitions, [paused])
        XCTAssertEqual(edited.state.snapshots, [changed])
        XCTAssertEqual(updated.state.definitions, [definition])
        XCTAssertEqual(builds.count, 2, "A definition edit must not re-encode unchanged snapshot inputs.")
        await worker.discardExport()
        _ = try await worker.prepare(definitions: [paused], snapshots: [changed])
        XCTAssertEqual(builds.count, 3)
    }

    func testImmutableInputsStayPinnedDuringConcurrentRetentionUntilDefinitionCommit() async throws {
        let fixture = try fixture()
        let (snapshot, definition) = try library(profileID: fixture.profiles.activeProfileID)
        let definitions = PortableImportDefinitions()
        let snapshots = RetainingImportSnapshots()
        let bridge = fixture.bridge(definitions: definitions, snapshots: snapshots)
        await bridge.apply(try records(snapshot: snapshot, definition: definition))
        XCTAssertEqual(try definitions.load(), [definition])
        let saved = try await snapshots.snapshot(id: snapshot.id, profileID: definition.profileID)
        XCTAssertEqual(saved, snapshot)
        let counts = await snapshots.counts()
        XCTAssertEqual(counts.stages, 1)
        XCTAssertEqual(counts.inserts, 0)
        XCTAssertEqual(counts.releases, 1)
    }

    func testFailedDefinitionCommitReleasesStagedSnapshotLease() async throws {
        let fixture = try fixture()
        let (snapshot, definition) = try library(profileID: fixture.profiles.activeProfileID)
        let definitions = PortableImportDefinitions(failsSave: true)
        let snapshots = RetainingImportSnapshots()
        let bridge = fixture.bridge(definitions: definitions, snapshots: snapshots)
        await bridge.apply(try records(snapshot: snapshot, definition: definition))
        XCTAssertTrue(try definitions.load().isEmpty)
        XCTAssertEqual(bridge.statuses[definition.profileID], .unavailable)
        let counts = await snapshots.counts()
        XCTAssertEqual(counts.releases, 1)
        try await snapshots.retain(ids: [], profileID: definition.profileID)
        let removed = try await snapshots.snapshot(id: snapshot.id, profileID: definition.profileID)
        XCTAssertNil(removed)
    }

    func testDisableTakesEffectWhileNewImmutableInputsAreStillMissing() async throws {
        let fixture = try fixture()
        let (snapshot, definition) = try library(profileID: fixture.profiles.activeProfileID)
        let definitions = PortableImportDefinitions(values: [definition])
        let snapshots = LibraryChannelSnapshotStore(databaseURL: nil)
        try await snapshots.insert(snapshot, profileID: definition.profileID)
        let bridge = fixture.bridge(definitions: definitions, snapshots: snapshots)
        await bridge.apply(try records(snapshot: snapshot, definition: definition))
        var incoming = definition
        incoming.isEnabled = false
        incoming.revisions.append(.init(
            snapshotID: UUID(), recipe: definition.revisions[0].recipe, epochSeconds: 1_700_000_060
        ))
        let key = LiveTVPortableRecordKey(
            profileID: definition.profileID, kind: .library, entityID: definition.id.uuidString
        ).recordName
        await bridge.apply([key: try LiveTVPortableRecord(library: incoming).encoded()])
        let current = try XCTUnwrap(definitions.load().first)
        XCTAssertFalse(current.isEnabled)
        XCTAssertEqual(current.revisions, definition.revisions)
        XCTAssertEqual(bridge.statuses[definition.profileID], .pendingSchedules(1))
    }

    func testPublishedRevisionMutationStaysPendingWithoutRewritingOrAcknowledging() async throws {
        let fixture = try fixture()
        let (snapshot, definition) = try library(profileID: fixture.profiles.activeProfileID)
        let definitions = PortableImportDefinitions(values: [definition])
        let snapshots = LibraryChannelSnapshotStore(databaseURL: nil)
        try await snapshots.insert(snapshot, profileID: definition.profileID)
        let bridge = fixture.bridge(definitions: definitions, snapshots: snapshots)
        var recipe = definition.revisions[0].recipe
        recipe.seed += 1
        var changed = definition
        changed.revisions = [.init(
            id: definition.revisions[0].id, snapshotID: snapshot.id, recipe: recipe,
            epochSeconds: definition.revisions[0].epochSeconds
        )]
        await bridge.apply(try records(snapshot: snapshot, definition: changed))
        XCTAssertEqual(try definitions.load(), [definition])
        XCTAssertEqual(bridge.statuses[definition.profileID], .pendingLibraryReview)
        XCTAssertEqual(try fixture.pending().libraryReviewIDs, [definition.id])
        _ = await bridge.capture(fallback: [:])
        XCTAssertEqual(try definitions.load(), [definition])
        XCTAssertEqual(try fixture.pending().libraryDefinitions, [changed])
        XCTAssertEqual(try fixture.pending().libraryReviewIDs, [definition.id])
    }

    func testStaleRemoteDefinitionPreservesFutureRevisionAndItsLocalSnapshot() async throws {
        let fixture = try fixture()
        let (old, remote) = try library(profileID: fixture.profiles.activeProfileID)
        let (future, _) = try library(profileID: remote.profileID)
        let schedule = try LibraryChannelSchedule(definition: remote, snapshots: [old.id: old])
        let boundary = try schedule.slot(at: Date().addingTimeInterval(3_600)).endSeconds
        var local = remote
        local.revisions.append(.init(
            snapshotID: future.id, recipe: remote.revisions[0].recipe, epochSeconds: boundary
        ))
        local.publishedThrough = boundary
        let definitions = PortableImportDefinitions(values: [local])
        let snapshots = RetainingImportSnapshots()
        try await snapshots.seed(old, profileID: remote.profileID)
        try await snapshots.seed(future, profileID: remote.profileID)
        let bridge = fixture.bridge(definitions: definitions, snapshots: snapshots)
        await bridge.apply(try records(snapshot: old, definition: remote))
        XCTAssertEqual(try definitions.load(), [local])
        let retained = try await snapshots.snapshot(id: future.id, profileID: remote.profileID)
        XCTAssertEqual(retained, future)
        XCTAssertTrue(try fixture.pending().libraryDefinitions.isEmpty)
    }

    func testMissingExportSnapshotPreservesFallbackWhileChannelPreferencesStillCapture() async throws {
        let fixture = try fixture()
        let (_, definition) = try library(profileID: fixture.profiles.activeProfileID)
        let definitions = PortableImportDefinitions(values: [definition])
        let snapshots = LibraryChannelSnapshotStore(databaseURL: nil)
        let bridge = fixture.bridge(definitions: definitions, snapshots: snapshots)
        try LiveTVPreferencesStore(
            defaults: fixture.defaults, namespace: fixture.profiles.activeNamespace
        ).save(.init(favoriteIDs: ["favorite"]))
        let first = await bridge.capture(fallback: [:])
        XCTAssertFalse(first.keys.contains { LiveTVPortableRecordKey.parse($0)?.kind == .library })
        XCTAssertTrue(first.keys.contains { LiveTVPortableRecordKey.parse($0)?.entityID == "favorite" })
        XCTAssertEqual(bridge.statuses[definition.profileID], .pendingLibraryInputs)
        let key = LiveTVPortableRecordKey(
            profileID: definition.profileID, kind: .library, entityID: definition.id.uuidString
        ).recordName
        let previous = try LiveTVPortableRecord(library: definition).encoded()
        let next = await bridge.capture(fallback: [key: previous])
        XCTAssertEqual(next[key], previous)
        XCTAssertEqual(bridge.statuses[definition.profileID], .pendingLibraryInputs)
    }

    func testConcurrentLocalEditRemainsPendingAcrossLaterCapture() async throws {
        let fixture = try fixture()
        let (snapshot, definition) = try library(profileID: fixture.profiles.activeProfileID)
        let definitions = PortableImportDefinitions(values: [definition])
        var paused = definition
        paused.isEnabled = false
        let snapshots = RetainingImportSnapshots(afterStage: { [paused] in
            try definitions.save([paused])
        })
        try await snapshots.seed(snapshot, profileID: definition.profileID)
        let bridge = fixture.bridge(definitions: definitions, snapshots: snapshots)
        await bridge.apply(try records(snapshot: snapshot, definition: definition))
        XCTAssertEqual(try definitions.load(), [paused])
        XCTAssertEqual(bridge.statuses[definition.profileID], .pendingLibraryReview)
        _ = await bridge.capture(fallback: [:])
        XCTAssertEqual(try definitions.load(), [paused])
        XCTAssertEqual(try fixture.pending().libraryReviewIDs, [definition.id])
        let counts = await snapshots.counts()
        XCTAssertEqual(counts.stages, 1)
    }

    func testConsentRevokedAndReenabledDuringStagingCannotCommitUnderNewConsent() async throws {
        let fixture = try fixture()
        let (snapshot, definition) = try library(profileID: fixture.profiles.activeProfileID)
        let definitions = PortableImportDefinitions()
        let snapshots = RetainingImportSnapshots(afterStage: {
            await MainActor.run {
                let consent = LiveTVPortableSyncPreferenceStore(
                    defaults: fixture.defaults, profileID: definition.profileID,
                    namespace: fixture.profiles.activeNamespace
                )
                consent.isEnabled = false
                consent.isEnabled = true
            }
        })
        let bridge = fixture.bridge(definitions: definitions, snapshots: snapshots)
        await bridge.apply(try records(snapshot: snapshot, definition: definition))
        XCTAssertTrue(try definitions.load().isEmpty)
        XCTAssertEqual(try fixture.pending().libraryDefinitions, [definition])
        let counts = await snapshots.counts()
        XCTAssertEqual(counts.releases, 1)
    }

    func testNewerJournalDefinitionDuringStagingCannotBePublishedOrAcknowledgedAsOlderInput() async throws {
        let fixture = try fixture()
        let (snapshot, definition) = try library(profileID: fixture.profiles.activeProfileID)
        let definitions = PortableImportDefinitions()
        var changed = definition
        changed.isEnabled = false
        let newer = try records(snapshot: snapshot, definition: changed)
        let writer = LiveTVPortableSyncAdapter(
            directory: fixture.directory, profileID: definition.profileID, defaults: fixture.defaults,
            namespace: fixture.profiles.activeNamespace
        )
        let snapshots = RetainingImportSnapshots(afterStage: {
            _ = try writer.apply(newer, sourceStore: PortableImportSources())
        })
        let bridge = fixture.bridge(definitions: definitions, snapshots: snapshots)
        await bridge.apply(try records(snapshot: snapshot, definition: definition))
        XCTAssertTrue(try definitions.load().isEmpty)
        XCTAssertEqual(try fixture.pending().libraryDefinitions, [changed])
        let counts = await snapshots.counts()
        XCTAssertEqual(counts.releases, 1)
    }

    func testAccountChangeDuringStagingReleasesInputsWithoutCommitting() async throws {
        let fixture = try fixture()
        let (snapshot, definition) = try library(profileID: fixture.profiles.activeProfileID)
        let definitions = PortableImportDefinitions()
        let snapshots = RetainingImportSnapshots(afterStage: {
            await MainActor.run {
                LiveTVPortableSyncPreferenceStore.accountDidChange(defaults: fixture.defaults)
            }
        })
        let bridge = fixture.bridge(definitions: definitions, snapshots: snapshots)
        await bridge.apply(try records(snapshot: snapshot, definition: definition))
        XCTAssertTrue(try definitions.load().isEmpty)
        XCTAssertTrue(try fixture.pending().libraryDefinitions.isEmpty)
        let counts = await snapshots.counts()
        XCTAssertEqual(counts.releases, 1)
    }

    func testDeletedDefinitionRevokesAuthorityWithoutItsOldSnapshot() async throws {
        let fixture = try fixture()
        let (_, definition) = try library(profileID: fixture.profiles.activeProfileID)
        let definitions = PortableImportDefinitions(values: [definition])
        let snapshots = RetainingImportSnapshots()
        let bridge = fixture.bridge(definitions: definitions, snapshots: snapshots)
        let key = LiveTVPortableRecordKey(
            profileID: definition.profileID, kind: .library, entityID: definition.id.uuidString
        ).recordName
        await bridge.apply([key: try LiveTVPortableRecord(isDeleted: true).encoded()])
        XCTAssertTrue(try definitions.load().isEmpty)
        XCTAssertTrue(try fixture.pending().deletedLibraryIDs.isEmpty)
        let counts = await snapshots.counts()
        XCTAssertEqual(counts.stages, 0)
    }

    private func records(
        snapshot: LibraryChannelSnapshot, definition: LibraryChannelDefinition
    ) throws -> SyncLocalChanges {
        var changes: SyncLocalChanges = [:]
        let definitionKey = LiveTVPortableRecordKey(
            profileID: definition.profileID, kind: .library, entityID: definition.id.uuidString
        ).recordName
        changes[definitionKey] = try LiveTVPortableRecord(library: definition).encoded()
        for part in try LiveTVPortableSnapshots.partition(snapshot) {
            let key = LiveTVPortableRecordKey(
                profileID: definition.profileID, kind: .snapshot, entityID: part.entityID
            ).recordName
            changes[key] = try LiveTVPortableRecord(snapshot: part).encoded()
        }
        return changes
    }

    private func library(profileID: String) throws -> (LibraryChannelSnapshot, LibraryChannelDefinition) {
        let library = LibraryChannelLibrary(accountID: "account", libraryID: "library")
        let item = try LibraryChannelItem(
            item: MediaItem(id: "movie", title: "Programme", kind: .movie, runtime: 60),
            library: library, serverID: "server", userID: "user"
        )
        let snapshot = try LibraryChannelSnapshot(
            items: [item], createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let definition = LibraryChannelDefinition(profileID: profileID, revisions: [
            .init(snapshotID: snapshot.id, recipe: .init(name: "Channel", libraries: [library]), epochSeconds: 1_700_000_000)
        ], publishedThrough: 1_700_000_060)
        return (snapshot, definition)
    }

    private func fixture() throws -> PortableLibraryImportFixture {
        let suite = "LiveTVPortableLibraryImportTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        LiveTVPortableSyncPreferenceStore(
            defaults: defaults, profileID: profiles.activeProfileID, namespace: profiles.activeNamespace
        ).isEnabled = true
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/live-tv-library-import-tests/" + UUID().uuidString, isDirectory: true)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }
        return PortableLibraryImportFixture(profiles: profiles, defaults: defaults, directory: directory)
    }
}

@MainActor
private struct PortableLibraryImportFixture {
    let profiles: ProfilesModel
    let defaults: UserDefaults
    let directory: URL
    func pending() throws -> LiveTVPortableImport {
        try LiveTVPortableSyncAdapter(
            directory: directory, profileID: profiles.activeProfileID, defaults: defaults,
            namespace: profiles.activeNamespace
        ).pending(sourceStore: PortableImportSources())
    }
    func bridge(
        definitions: any LibraryChannelDefinitionStoring, snapshots: any LibraryChannelSnapshotStoring,
        followsMainSync: Bool = false,
        captureIdentityRevision: (@MainActor (String) async throws -> UUID)? = nil
    ) -> LiveTVPortableSyncBridge {
        LiveTVPortableSyncBridge(
            profiles: profiles, directory: directory, defaults: defaults, followsMainSync: followsMainSync,
            sourceStore: { _ in PortableImportSources() }, definitions: { _ in definitions }, snapshots: snapshots,
            captureIdentityRevision: captureIdentityRevision
        )
    }
}

private final class PortableExportBuilds: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func make(
        _ definitions: [LibraryChannelDefinition], _ snapshots: [LibraryChannelSnapshot]
    ) throws -> LiveTVPortableLibraryExport {
        lock.withLock { value += 1 }
        return try LiveTVPortableLibraryExport(definitions: definitions, snapshots: snapshots)
    }
}

private struct PortableImportSources: LiveTVSourcesStoring {
    func load() throws -> LiveTVSourcesConfiguration { .empty }
    func save(_ configuration: LiveTVSourcesConfiguration) throws {}
}

private final class PortableImportDefinitions: LibraryChannelDefinitionCompareAndSwapping, @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var values: [LibraryChannelDefinition]
    private let failsSave: Bool
    init(values: [LibraryChannelDefinition] = [], failsSave: Bool = false) {
        self.values = values
        self.failsSave = failsSave
    }
    func load() throws -> [LibraryChannelDefinition] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
    func save(_ definitions: [LibraryChannelDefinition]) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !failsSave else { throw LibraryChannelError.storageFailed }
        values = definitions
    }
    func save(_ definitions: [LibraryChannelDefinition], ifUnchangedFrom expected: [LibraryChannelDefinition]) throws {
        lock.lock()
        defer { lock.unlock() }
        guard values == expected else { throw LibraryChannelError.publicationConflict }
        try save(definitions)
    }
}

private actor RetainingImportSnapshots: LibraryChannelSnapshotStaging {
    private let store = LibraryChannelSnapshotStore(databaseURL: nil)
    private var stageCount = 0
    private var insertCount = 0
    private var releaseCount = 0
    private(set) var readCount = 0
    private let afterStage: (@Sendable () async throws -> Void)?
    init(afterStage: (@Sendable () async throws -> Void)? = nil) { self.afterStage = afterStage }
    func seed(_ snapshot: LibraryChannelSnapshot, profileID: String) async throws {
        try await store.insert(snapshot, profileID: profileID)
    }
    func counts() -> (stages: Int, inserts: Int, releases: Int) { (stageCount, insertCount, releaseCount) }
    func snapshot(id: UUID, profileID: String) async throws -> LibraryChannelSnapshot? {
        readCount += 1
        return try await store.snapshot(id: id, profileID: profileID)
    }
    func changeRevision() async throws -> UUID? {
        try await store.changeRevision()
    }
    func insert(_ snapshot: LibraryChannelSnapshot, profileID: String) async throws {
        insertCount += 1
        try await store.insert(snapshot, profileID: profileID)
        try await store.retain(ids: [], profileID: profileID)
    }
    func stage(_ snapshots: [LibraryChannelSnapshot], profileID: String) async throws -> LibraryChannelSnapshotLease {
        stageCount += 1
        let lease = try await store.stage(snapshots, profileID: profileID)
        do {
            try await store.retain(ids: [], profileID: profileID)
            try await afterStage?()
            return lease
        } catch {
            await store.release(lease)
            throw error
        }
    }
    func release(_ lease: LibraryChannelSnapshotLease) async {
        releaseCount += 1
        await store.release(lease)
    }
    func retain(ids: Set<UUID>, profileID: String) async throws {
        try await store.retain(ids: ids, profileID: profileID)
    }
    func retainReferenced(by definitions: any LibraryChannelDefinitionStoring, profileID: String) async throws {
        try await store.retainReferenced(by: definitions, profileID: profileID)
    }
}
#endif
