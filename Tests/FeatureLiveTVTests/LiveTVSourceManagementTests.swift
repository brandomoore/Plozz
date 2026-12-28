#if DEBUG
import CoreModels
import FeatureLiveTVCore
import Foundation
import XCTest
@testable import FeatureLiveTV

@MainActor
final class LiveTVSourceManagementTests: XCTestCase {
    func testRemovingSelectedAlternateAddressesWritesOnceAndPreservesCurrentUnselectedAddresses() throws {
        let urls = try (1...4).map { try XCTUnwrap(URL(string: "https://tv\($0).example.com")) }
        var stored = Array(urls.prefix(3))
        var writes = 0
        let model = LiveTVAlternateAddressesModel(
            load: { _ in stored },
            save: { account, updated in
                XCTAssertEqual(account, "source")
                writes += 1
                stored = updated
            }
        )
        let selected: Set = [urls[0], urls[2]]
        stored.insert(urls[3], at: 0)
        XCTAssertTrue(model.remove(selected, accountID: "source"))
        XCTAssertEqual(stored, [urls[3], urls[1]])
        XCTAssertEqual(writes, 1)

        XCTAssertTrue(model.remove(selected, accountID: "source"))
        XCTAssertEqual(writes, 1, "An already-removed selection must not invalidate the provider again")
    }

    func testFailedBulkAddressRemovalIsNotReportedAsSuccess() throws {
        let urls = try ["one", "two"].map { try XCTUnwrap(URL(string: "https://\($0).example.com")) }
        let model = LiveTVAlternateAddressesModel(
            load: { _ in urls },
            save: { _, _ in throw CocoaError(.fileWriteUnknown) }
        )
        XCTAssertFalse(model.remove(Set(urls), accountID: "source"))
        XCTAssertEqual(model.issue, .couldNotSave)
        XCTAssertEqual(model.alternateAddresses(accountID: "source"), urls)
    }

    func testWarmupRequiresBothAnActiveAccountAndAnEnabledGuideEnrollment() {
        let choices = ["watching", "watching", "disabled", "never-enrolled"].map {
            LiveTVServerChoice(id: $0, name: "Server", userName: "", kind: .iptv)
        }
        let saved = LiveTVSourcesConfiguration(servers: [
            .init(id: "first", name: "One", accountID: "watching"),
            .init(id: "second", name: "Two", accountID: "disabled", isEnabled: false),
            .init(id: "third", name: "Three", accountID: "other-profile")
        ])
        XCTAssertEqual(LiveTVSourcesConfiguration.empty.warmupAccountIDs(for: choices), [])
        XCTAssertEqual(saved.warmupAccountIDs(for: choices), ["watching"])
    }

    func testSourceListUsesOnlyEligibleAccountsAndKeepsGuideNamesWithoutAnOverride() {
        let playlist = source("playlist")
        let saved = LiveTVSourcesConfiguration(playlists: [playlist], servers: [
            .init(id: "renamed", name: "Original", accountID: "one"),
            .init(id: "legacy", name: "Guide name", accountID: "two", isEnabled: false),
            .init(id: "gone", name: "Private", accountID: "other")
        ])
        let choices = ["one", "two"].map { LiveTVServerChoice(id: $0, name: "Server", userName: "", kind: .plex) }
        let display = saved.presented(for: choices, names: ["one": "My source", "other": "Also private"])
        XCTAssertEqual(display.playlists, [playlist])
        XCTAssertEqual(display.servers.map(\.name), ["My source", "Guide name"])
        XCTAssertEqual(display.servers.filter(\.isEnabled).map(\.id), ["renamed"])
        XCTAssertEqual(saved.servers.map(\.name), ["Original", "Guide name", "Private"])
    }

    func testGuideToggleRejectsAReassignedEnrollment() throws {
        let source = LiveTVServerSource(id: "source", name: "Guide", accountID: "first")
        let store = SourceManagementTestStore(.init(servers: [source]))
        let model = LiveTVSourceManagementModel(store: store)
        model.reload()
        var reassigned = source
        reassigned.accountID = "second"
        try store.save(.init(servers: [reassigned]))
        XCTAssertThrowsError(try model.setServerEnabled(source, enabled: false))
        XCTAssertEqual(store.snapshot.servers, [reassigned])
    }

    func testExplicitRecoveryRechecksTheSavedEnrollmentAndPreservesUnrelatedSources() throws {
        let enrolled = LiveTVServerSource(id: "enrolled", name: "Local name", accountID: "account")
        let store = SourceManagementTestStore(.init(servers: [enrolled]))
        let model = LiveTVSourceManagementModel(store: store)
        model.reload()
        let latest = LiveTVSourcesConfiguration(playlists: [source("added")], servers: [enrolled])
        try store.save(latest)
        var restored: [String] = []
        let recovery = LiveTVPlaylistAccountRecovery(eligible: { _ in ["account"] }, restore: { id, saved, profile in
            XCTAssertEqual(saved, latest)
            XCTAssertEqual(profile, "owner")
            restored.append(id)
        })
        model.restorePlaylistAccount(enrolled, for: "owner", using: recovery)
        XCTAssertEqual(restored, ["account"])
        XCTAssertEqual(model.configuration, latest)
        XCTAssertEqual(store.writeCount, 1)

        try store.save(.init(playlists: latest.playlists))
        model.restorePlaylistAccount(enrolled, for: "owner", using: recovery)
        XCTAssertEqual(model.mutationIssue, .changedSource)
        XCTAssertEqual(restored, ["account"])
        store.setReadFailure(true)
        model.restorePlaylistAccount(enrolled, for: "owner", using: recovery)
        XCTAssertEqual(model.loadIssue, .load)
        XCTAssertEqual(restored, ["account"])
    }

    func testBrowseMenuSimplifiesOnlyOneEnabledPlaylistOrServer() {
        let playlist = source("playlist")
        let server = LiveTVServerSource(id: "server", name: "Server", accountID: "account")
        let disabledPlaylist = source("disabled", enabled: false)
        let disabledServer = LiveTVServerSource(
            id: "disabled-server", name: "Disabled server", accountID: "other-account", isEnabled: false
        )
        for (configuration, expectedID) in [
            (LiveTVSourcesConfiguration(playlists: [playlist, disabledPlaylist], servers: [disabledServer]), "playlist"),
            (LiveTVSourcesConfiguration(playlists: [disabledPlaylist], servers: [server, disabledServer]), "server")
        ] {
            let menu = PrototypeBrowseSourceMenu(
                configuration: configuration, selectedSourceID: nil, includesLibraryChannels: false,
                selectSource: { _ in XCTFail("Presenting a sole source must not change the saved filter.") },
                addSource: {}
            )
            XCTAssertEqual(menu.singleSourceID, expectedID)
        }
    }

    func testBrowseMenuRetainsAllWhenThereIsNotExactlyOneSource() {
        let playlist = source("playlist")
        let server = LiveTVServerSource(id: "server", name: "Server", accountID: "account")
        for (configuration, includesLibraryChannels) in [
            (LiveTVSourcesConfiguration.empty, false),
            (LiveTVSourcesConfiguration(playlists: [source("disabled", enabled: false)]), false),
            (LiveTVSourcesConfiguration(playlists: [playlist], servers: [server]), false),
            (LiveTVSourcesConfiguration(playlists: [playlist]), true)
        ] {
            let menu = PrototypeBrowseSourceMenu(
                configuration: configuration, selectedSourceID: nil,
                includesLibraryChannels: includesLibraryChannels, selectSource: { _ in }, addSource: {}
            )
            XCTAssertNil(menu.singleSourceID)
        }
    }

    func testImportedSourceEditsPreserveOpaqueIdentityAndRejectStaleChanges() throws {
        let id = UUID()
        let locator = try XCTUnwrap(URL(string: "plozz-playlist://" + id.uuidString.lowercased()))
        let original = LiveTVPlaylistSource(id: id.uuidString, name: "Imported", playlistURL: locator)
        let store = SourceManagementTestStore()
        let model = LiveTVSourceManagementModel(store: store, canMutate: { true })
        model.reload()
        try model.saveImportedPlaylist(original)
        var updated = original
        updated.name = "Renamed import"
        updated.guideURLs = [try XCTUnwrap(URL(string: "https://example.test/guide.xml"))]
        try model.saveImportedPlaylist(updated, replacing: original)
        XCTAssertEqual(store.snapshot.playlists, [updated])
        XCTAssertEqual(updated.importedPlaylistID, id)
        XCTAssertThrowsError(try model.saveImportedPlaylist(original, replacing: original))
        model.authorizeMutations { false }
        XCTAssertThrowsError(try model.saveImportedPlaylist(original, replacing: updated))
        XCTAssertEqual(store.snapshot.playlists, [updated])
    }

    func testEmptyStorageDoesNotEnablePublicFeeds() {
        let store = SourceManagementTestStore()
        let model = LiveTVSourceManagementModel(store: store)
        model.reload()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertEqual(model.configuration, .empty)
        XCTAssertEqual(store.writeCount, 0)
    }

    func testUnreadableStorageCannotBeOverwrittenByPlaylistSetup() {
        let original = LiveTVSourcesConfiguration(playlists: [source("existing")])
        let store = SourceManagementTestStore(original)
        store.setReadFailure(true)
        let model = LiveTVSourceManagementModel(store: store)
        model.reload()
        XCTAssertThrowsError(try model.savePlaylist(input: input("new")))
        XCTAssertFalse(model.hasLoaded)
        XCTAssertEqual(model.loadIssue, .load)
        XCTAssertEqual(store.snapshot, original)
        XCTAssertEqual(store.writeCount, 0)
    }

    func testAddRebasesOnLatestConfiguration() throws {
        let first = source("first")
        let second = source("second")
        let store = SourceManagementTestStore(.init(playlists: [first]))
        let model = LiveTVSourceManagementModel(store: store)
        model.reload()
        try store.save(.init(playlists: [first, second]))
        try model.savePlaylist(input: input("third"))
        XCTAssertEqual(model.configuration.playlists.map(\.name), ["first", "second", "third"])
        XCTAssertEqual(model.configuration, store.snapshot)
    }

    func testEditPreservesIdentityAndDisabledState() throws {
        let original = source("first", enabled: false)
        let store = SourceManagementTestStore(.init(playlists: [original]))
        let model = LiveTVSourceManagementModel(store: store)
        model.reload()
        try model.savePlaylist(input: input("renamed"), replacing: original)
        let updated = try XCTUnwrap(model.configuration.playlists.first)
        XCTAssertEqual(updated.id, original.id)
        XCTAssertEqual(updated.name, "renamed")
        XCTAssertFalse(updated.isEnabled)
    }

    func testStaleEditDoesNotOverwriteNewerSource() throws {
        let original = source("first")
        let store = SourceManagementTestStore(.init(playlists: [original]))
        let model = LiveTVSourceManagementModel(store: store)
        model.reload()
        var latest = original
        latest.name = "Edited in another scene"
        try store.save(.init(playlists: [latest]))
        XCTAssertThrowsError(try model.savePlaylist(input: input("stale"), replacing: original))
        XCTAssertEqual(store.snapshot.playlists, [latest])
        XCTAssertEqual(store.writeCount, 1)
    }

    func testFailedSaveDoesNotPublishOrApplyConfiguration() {
        let original = LiveTVSourcesConfiguration(playlists: [source("first")])
        let store = SourceManagementTestStore(original)
        let model = LiveTVSourceManagementModel(store: store)
        model.reload()
        store.setWriteFailure(true)
        model.setPlaylistEnabled("first", enabled: false)
        XCTAssertEqual(model.configuration, original)
        XCTAssertEqual(store.snapshot, original)
        XCTAssertEqual(model.mutationRevision, 0)
        XCTAssertEqual(model.mutationIssue, .save)
    }

    func testRemovingFinalSourceReturnsToEmptyConfiguration() {
        let store = SourceManagementTestStore(.init(playlists: [source("first")]))
        let model = LiveTVSourceManagementModel(store: store)
        model.reload()
        model.removePlaylist("first")
        XCTAssertTrue(model.hasLoaded)
        XCTAssertEqual(model.configuration, .empty)
        XCTAssertEqual(store.snapshot, .empty)
        XCTAssertEqual(model.mutationRevision, 1)
    }

    func testReloadPreservesPreviouslyAddedTestSourcesWithoutWriting() {
        let custom = source("custom")
        let legacy = source("free-us", enabled: false)
        let original = LiveTVSourcesConfiguration(playlists: [custom, legacy])
        let store = SourceManagementTestStore(original)
        let model = LiveTVSourceManagementModel(store: store)
        model.reload()
        XCTAssertEqual(model.configuration, original)
        XCTAssertEqual(store.snapshot, original)
        XCTAssertEqual(store.writeCount, 0)
    }

    func testRevokedSourceManagementCannotPersistChanges() {
        let store = SourceManagementTestStore()
        var allowed = true
        let model = LiveTVSourceManagementModel(store: store, canMutate: { allowed })
        model.reload()
        allowed = false
        model.setPlaylistEnabled("missing", enabled: true)
        XCTAssertEqual(model.mutationIssue, .accessDenied)
        XCTAssertEqual(store.writeCount, 0)
        XCTAssertEqual(model.configuration, .empty)
    }

    private func source(_ name: String, enabled: Bool = true) -> LiveTVPlaylistSource {
        LiveTVPlaylistSource(
            id: name, name: name, playlistURL: URL(string: "https://example.invalid/\(name).m3u")!,
            isEnabled: enabled
        )
    }

    private func input(_ name: String) -> LiveTVPlaylistEditorModel.ValidatedInput {
        .init(name: name, playlistURL: URL(string: "https://example.invalid/\(name).m3u")!, guideURLs: [])
    }
}

private extension LiveTVSourceManagementModel {
    convenience init(store: any LiveTVSourcesStoring) {
        self.init(store: store, canMutate: { true })
    }
}

private final class SourceManagementTestStore: LiveTVSourcesStoring, @unchecked Sendable {
    enum Failure: Error { case unavailable }
    private let lock = NSLock()
    private var value: LiveTVSourcesConfiguration
    private var writes = 0
    private var readFailure = false
    private var writeFailure = false

    init(_ value: LiveTVSourcesConfiguration = .empty) { self.value = value }
    var writeCount: Int { lock.withLock { writes } }
    var snapshot: LiveTVSourcesConfiguration { lock.withLock { value } }
    func setReadFailure(_ failure: Bool) { lock.withLock { readFailure = failure } }
    func setWriteFailure(_ failure: Bool) { lock.withLock { writeFailure = failure } }

    func load() throws -> LiveTVSourcesConfiguration {
        try lock.withLock {
            if readFailure { throw Failure.unavailable }
            return value
        }
    }

    func save(_ configuration: LiveTVSourcesConfiguration) throws {
        try configuration.validate()
        try lock.withLock {
            if writeFailure { throw Failure.unavailable }
            value = configuration
            writes += 1
        }
    }
}
#endif
