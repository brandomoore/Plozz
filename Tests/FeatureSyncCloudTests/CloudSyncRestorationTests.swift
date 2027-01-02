import Foundation
import os
import XCTest
import CoreModels
@testable import FeatureSyncCloud

final class CloudSyncRestorationTests: XCTestCase {
    private struct PrimaryState: Encodable {
        let ledger: SyncLedger
    }

    private func ledger(_ id: String) -> SyncLedger {
        var result = SyncLedger()
        _ = result.reconcileLocal(desired: [id: Data(id.utf8)], now: 1)
        return result
    }

    private func configuration(_ file: URL) -> CloudConfigSyncService.Configuration {
        .init(containerIdentifier: "iCloud.test", stateFileURL: file,
              isEnabled: { false }, captureRecords: { $0 }, applyRecords: { _ in })
    }

    func testRestorationRecognizesOnlyCompleteServerProfilesAcrossRetries() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var ledger = SyncLedger()
        let ready = Profile(name: "Ready")
        var pending = Profile(name: "Pending")
        pending.needsSetup = true
        let records = try [ready, pending].map { profile in
            SyncRemoteRecord(recordName: "profile:\(profile.id)", value: try XCTUnwrap(CanonicalJSON.encode(ProfileSyncDTO(profile: profile))),
                             editedAt: 1, systemFields: Data())
        }
        _ = ledger.applyFetched(saved: records, deleted: [], now: 1)
        try JSONEncoder().encode(PrimaryState(ledger: ledger)).write(to: file)
        var config = configuration(file)
        config.isEnabled = { true }
        let service = CloudConfigSyncService(config)
        let admitted = await service.confirmAccountIdentity("account", reverifyIdentity: { "account" })
        XCTAssertTrue(admitted)
        _ = try await service.restoredLedgers()
        let complete = await service.hasRestoredProfile(ready.id)
        let unfinished = await service.hasRestoredProfile(pending.id)
        let missing = await service.hasRestoredProfile("local-only")
        XCTAssertTrue(complete)
        XCTAssertFalse(unfinished)
        XCTAssertFalse(missing)
    }

    func testConstructionDoesNotReadFilesAndRestoreHappensOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("primary.json")
        try JSONEncoder().encode(PrimaryState(ledger: ledger("before"))).write(to: file)
        let service = CloudConfigSyncService(configuration(file))
        let initiallyRestored = await service.hasRestoredLocalState
        XCTAssertFalse(initiallyRestored)

        let expected = ledger("after-construction")
        try JSONEncoder().encode(PrimaryState(ledger: expected)).write(to: file)
        let first = try await service.restoredLedgers()
        XCTAssertEqual(first.count, 1)
        XCTAssertTrue(try XCTUnwrap(first.first).hasSamePersistedState(as: expected))

        try JSONEncoder().encode(PrimaryState(ledger: ledger("later"))).write(to: file)
        let second = try await service.restoredLedgers()
        XCTAssertTrue(try XCTUnwrap(second.first).hasSamePersistedState(as: expected))
    }

    func testFirstFetchDoesNotStagePreviouslyLocalNavigationOverAnotherDevice() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("primary.json")
        let layout = SyncRecordKey(kind: .setting, id: "viewer", subkey: "layout", deviceFamily: "tv").recordName
        let style = SyncRecordKey(kind: .setting, id: "viewer", subkey: "style", deviceFamily: "tv").recordName
        let title = SyncRecordKey(kind: .setting, id: "viewer", subkey: "watchlistName", deviceFamily: "tv").recordName
        var baseline = SyncLedger()
        _ = baseline.applyFetched(saved: [
            .init(recordName: style, value: Data([1]), editedAt: 1, systemFields: Data())
        ], deleted: [], now: 1)
        try JSONEncoder().encode(PrimaryState(ledger: baseline)).write(to: file)
        var config = configuration(file)
        config.isEnabled = { true }
        let local = OSAllocatedUnfairLock(initialState: [layout: Data([2]), style: Data([3]), title: Data([5])])
        config.captureRecords = { _ in local.withLock { $0 } }
        config.applyRecords = { changes in
            local.withLock { values in
                for (key, value) in changes { values[key] = value }
            }
        }
        func stage() async throws -> SyncLedger {
            let service = CloudConfigSyncService(config)
            let admitted = await service.confirmAccountIdentity("account", reverifyIdentity: { "account" })
            XCTAssertTrue(admitted)
            let staged = await service.stageLocalChangesBeforeFetch()
            XCTAssertTrue(staged)
            let ledgers = try await service.restoredLedgers()
            return try XCTUnwrap(ledgers.first)
        }
        var result = try await stage()
        XCTAssertEqual(local.withLock { $0[style] }, Data([1]))
        XCTAssertNil(result.entries[title])
        let remote = SyncRemoteRecord(recordName: layout, value: Data([4]), editedAt: 2, systemFields: Data())
        XCTAssertEqual(result.applyFetched(saved: [remote], deleted: [], now: 3)[layout], .some(remote.value))
        local.withLock { $0[style] = Data([6]) }
        let restarted = try await stage()
        XCTAssertEqual(restarted.entries[style]?.localValue, Data([6]))
        XCTAssertTrue(restarted.entries[style]?.dirty == true)
    }

    func testRestoresEveryChannelIncludingLegacyWrappedLedger() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let primaryFile = folder.appendingPathComponent("primary.json")
        let secondaryFile = folder.appendingPathComponent("secondary.json")
        let expectedPrimary = ledger("primary")
        let expectedSecondary = ledger("secondary")
        try JSONEncoder().encode(PrimaryState(ledger: expectedPrimary)).write(to: primaryFile)
        try JSONEncoder().encode(PrimaryState(ledger: expectedSecondary)).write(to: secondaryFile)
        let service = CloudConfigSyncService(configuration(primaryFile), channels: [
            .init(schema: .mediaStateV1, stateFileURL: secondaryFile,
                  captureRecords: { $0 }, applyRecords: { _ in })
        ])
        let restored = try await service.restoredLedgers()
        XCTAssertEqual(restored.count, 2)
        guard restored.count == 2 else { return }
        XCTAssertTrue(restored[0].hasSamePersistedState(as: expectedPrimary))
        XCTAssertTrue(restored[1].hasSamePersistedState(as: expectedSecondary))
    }

    func testRestoredLedgersAreWrittenOnlyOnceTheyChange() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let primaryFile = folder.appendingPathComponent("primary.json")
        let mediaFile = folder.appendingPathComponent("media.json")
        let liveFile = folder.appendingPathComponent("live.json")
        var media = SyncLedger()
        _ = media.applyFetched(saved: [.init(recordName: "item", value: Data("saved".utf8),
                                             editedAt: 1, systemFields: Data())], deleted: [], now: 1)
        try JSONEncoder().encode(PrimaryState(ledger: ledger("primary"))).write(to: primaryFile)
        try JSONEncoder().encode(media).write(to: mediaFile)
        try CloudSyncSealedLedger.save(ledger("live"), to: liveFile)
        var config = configuration(primaryFile)
        config.isEnabled = { true }
        func service() -> CloudConfigSyncService {
            CloudConfigSyncService(config, channels: [
                .init(schema: .mediaStateV1, stateFileURL: mediaFile,
                      captureRecords: { _ in ["item": Data("edited".utf8)] }, applyRecords: { _ in }),
                .init(schema: .liveTVStateV1, stateFileURL: liveFile,
                      captureRecords: { $0 }, applyRecords: { _ in })
            ])
        }

        let first = service()
        _ = try await first.restoredLedgers()
        for file in [primaryFile, mediaFile, liveFile] { try FileManager.default.removeItem(at: file) }
        let persisted = await first.persist()
        XCTAssertTrue(persisted)
        for file in [primaryFile, mediaFile, liveFile] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), file.lastPathComponent)
        }

        let admitted = await first.confirmAccountIdentity("account", reverifyIdentity: { "account" })
        XCTAssertTrue(admitted)
        let staged = await first.stageLocalChangesBeforeFetch()
        XCTAssertTrue(staged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: primaryFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: liveFile.path))
        let relaunched = try await service().restoredLedgers()
        XCTAssertEqual(relaunched[1].entries["item"]?.localValue, Data("edited".utf8))
    }

    func testRestoreStillWritesAfterFilteringRecordsOrLosingAChannel() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("primary.json")
        let retired = SyncRecordKey(kind: .setting, id: "p1", subkey: NightShiftSettingsStore.storageKey).recordName
        var before = ledger("kept")
        _ = before.reconcileLocal(desired: ["kept": Data("kept".utf8), retired: Data([1])], now: 2)
        try JSONEncoder().encode(PrimaryState(ledger: before)).write(to: file)
        let filtering = CloudConfigSyncService(configuration(file))
        let filtered = await filtering.persist()
        XCTAssertTrue(filtered)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains(retired))

        let missingChannel = CloudConfigSyncService(configuration(file), channels: [
            .init(schema: .liveTVStateV1, stateFileURL: folder.appendingPathComponent("live.json"),
                  captureRecords: { $0 }, applyRecords: { _ in })
        ])
        _ = try await missingChannel.restoredLedgers()
        try FileManager.default.removeItem(at: file)
        let persisted = await missingChannel.persist()
        XCTAssertTrue(persisted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "The cleared engine state must be saved.")
    }

    func testRestoredLedgerIsReplacedWhenItsAuthorityChanges() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mediaFile = folder.appendingPathComponent("media.json")
        try JSONEncoder().encode(ledger("old-account")).write(to: mediaFile)
        let authority = OSAllocatedUnfairLock(initialState: "old")
        let service = CloudConfigSyncService(configuration(folder.appendingPathComponent("primary.json")), channels: [
            .init(schema: .mediaStateV1, stateFileURL: mediaFile,
                  captureRecords: { $0 }, applyRecords: { _ in },
                  captureSnapshot: { $0.records }, snapshotAuthority: { authority.withLock { $0 } })
        ])
        let restored = try await service.restoredLedgers()
        XCTAssertNotNil(restored[1].entries["old-account"])
        authority.withLock { $0 = "new" }
        let continued = await service.persist()
        XCTAssertFalse(continued)
        let saved = try JSONDecoder().decode(SyncLedger.self, from: Data(contentsOf: mediaFile))
        XCTAssertTrue(saved.entries.isEmpty)
    }

    func testUpgradeDropsLegacyCircadianRecordsWithoutUploadingOrDeletingThem() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let enabled = SyncRecordKey(kind: .setting, id: "p1", subkey: NightShiftSettingsStore.storageKey).recordName
        let removed = SyncRecordKey(kind: .setting, id: "p2", subkey: NightShiftSettingsStore.storageKey).recordName
        let theme = SyncRecordKey(kind: .setting, id: "p1", subkey: "com.plozz.appTheme").recordName
        var before = ledger(removed)
        _ = before.reconcileLocal(desired: [enabled: Data([1]), theme: Data([2])], now: 2)
        XCTAssertEqual(before.pendingDeletes(), [removed])
        XCTAssertTrue(before.pendingUploads().contains { $0.recordName == enabled })
        try JSONEncoder().encode(PrimaryState(ledger: before)).write(to: file)

        let service = CloudConfigSyncService(configuration(file))
        let ledgers = try await service.restoredLedgers()
        let after = try XCTUnwrap(ledgers.first)
        XCTAssertEqual(after.entries, [theme: try XCTUnwrap(before.entries[theme])])
        XCTAssertTrue(after.pendingDeletes().isEmpty)
        XCTAssertEqual(after.pendingUploads().map(\.recordName), [theme])
    }

    func testDisabledServiceDoesNotRestoreOrCreateFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent("primary.json")
        let service = CloudConfigSyncService(configuration(file))
        let fetched = await service.activate()
        XCTAssertFalse(fetched, "A disabled service must not report a completed initial restore.")
        let restored = await service.hasRestoredLocalState
        XCTAssertFalse(restored)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        let initialFetched = await service.activate(initialSetupOnly: true)
        XCTAssertFalse(initialFetched)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testInitialSetupFetchIncludesRoutingEssentialsButNotOptionalContent() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let extras: [CloudSyncSchemaDescriptor] = [
            .mediaStateV1, .trackerTokensV1, .providerCredentialsV1, .seerCredentialsV1, .liveTVStateV1, .liveTVSourcesV1
        ]
        let service = CloudConfigSyncService(configuration(folder.appendingPathComponent("config.json")), channels:
            extras.map { schema in
                .init(schema: schema, stateFileURL: folder.appendingPathComponent(schema.zoneName),
                      captureRecords: { $0 }, applyRecords: { _ in })
            })
        let zones = await service.initialSetupZoneIDs
        XCTAssertEqual(Set(zones), Set([
            CloudSyncSchemaDescriptor.configV3.zoneID, CloudSyncSchemaDescriptor.providerCredentialsV1.zoneID,
            CloudSyncSchemaDescriptor.liveTVSourcesV1.zoneID, CloudSyncSchemaDescriptor.seerCredentialsV1.zoneID
        ]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        let configActivity = await service.initialSetupActivity(for: CloudSyncSchemaDescriptor.configV3.zoneID)
        let serverActivity = await service.initialSetupActivity(for: CloudSyncSchemaDescriptor.providerCredentialsV1.zoneID)
        let sourceActivity = await service.initialSetupActivity(for: CloudSyncSchemaDescriptor.liveTVSourcesV1.zoneID)
        let guideActivity = await service.initialSetupActivity(for: CloudSyncSchemaDescriptor.liveTVStateV1.zoneID)
        XCTAssertEqual(configActivity, .profilesAndSettings)
        XCTAssertEqual(serverActivity, .servers)
        XCTAssertEqual(sourceActivity, .liveTVSources)
        XCTAssertNil(guideActivity, "Guide/channel content is not an initial setup stage")
    }

    func testConcurrentFetchesKeepTheCurrentActivityUntilItsActualCompletion() {
        var progress = CloudConfigSyncService.InitialSetupFetchProgress()
        let profileZone = CloudSyncSchemaDescriptor.configV3.zoneID
        let sourceZone = CloudSyncSchemaDescriptor.liveTVSourcesV1.zoneID
        let serverZone = CloudSyncSchemaDescriptor.providerCredentialsV1.zoneID
        XCTAssertNil(progress.activity)
        progress.begin(profileZone, activity: .profilesAndSettings)
        progress.begin(sourceZone, activity: .liveTVSources)
        progress.begin(serverZone, activity: .servers)
        XCTAssertEqual(progress.activity, .profilesAndSettings)
        progress.end(serverZone)
        XCTAssertEqual(progress.activity, .profilesAndSettings, "Other completions must not churn the visible status")
        progress.end(profileZone)
        XCTAssertEqual(progress.activity, .liveTVSources, "Show the actual outstanding source fetch")
        progress.begin(sourceZone, activity: .liveTVSources)
        progress.end(sourceZone)
        XCTAssertNil(progress.activity, "Duplicate starts must not leave a phantom loading stage")
    }

    func testReloadOfAnInactiveServiceReportsUnavailableWithoutTouchingStorage() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = CloudConfigSyncService(configuration(folder.appendingPathComponent("primary.json")))
        let result = await service.redownloadFromCloud()
        XCTAssertEqual(result, .unavailable)
        let restored = await service.hasRestoredLocalState
        XCTAssertFalse(restored)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testInventoryRepairWithoutAnActiveEngineDoesNotTouchCloudOrStorage() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var config = configuration(folder.appendingPathComponent("primary.json"))
        config.isEnabled = { true }
        let service = CloudConfigSyncService(config)
        let result = await service.reconcileServerInventory()
        XCTAssertFalse(result)
        let restored = await service.hasRestoredLocalState
        XCTAssertFalse(restored)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }
}
