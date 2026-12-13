import AppRuntime
import CoreModels
import FeatureAuthCore
@testable import FeatureHomeCore
import Foundation
import ProviderJellyfin
import ProviderPlex
@testable import ProviderShare
import XCTest

/// Opt-in protocol checks. The private broker must authorize disposable test-user
/// history and keep all credentials in memory.
final class LiveWatchProgressTests: XCTestCase {
    func testJellyfinSavedProgressAndHomeAdmission() async throws {
        try await verify(.jellyfin)
    }

    func testEmbySavedProgressAndHomeAdmission() async throws {
        try await verify(.emby)
    }

    func testPlexSavedProgressAndHomeAdmission() async throws {
        try await verify(.plex)
    }

    @MainActor
    func testJellyfinUnwatchedResetPersistsAcrossHomeAndOutboxRecreation() async throws {
        try await verifyUnwatchedReset(.jellyfin)
    }

    @MainActor
    func testEmbyUnwatchedResetPersistsAcrossHomeAndOutboxRecreation() async throws {
        try await verifyUnwatchedReset(.emby)
    }

    @MainActor
    func testPlexUnwatchedResetPersistsAcrossHomeAndOutboxRecreation() async throws {
        try await verifyUnwatchedReset(.plex)
    }

    private struct Configuration: Decodable {
        let baseURL: URL
        let username: String
        let userID: String
        let serverID: String
        let deviceID: String
        let token: String
        let allowWatchStateWrites: Bool
        let resetEpisodeIDs: [String]?
        let dismissalIDs: [String]?
        let matchedEpisodeID: String?
        let matchedMovieID: String?
        let matchedSeriesID: String?
        let precedingEpisodeID: String?
        let brokerRestoresHistory: Bool?
    }

    private struct InvalidConfiguration: Error {}

    private struct Fixture {
        let provider: any MediaProvider
        let raw: any MediaProvider
        var rebuild: (() throws -> PlexProvider)?
        var resetEpisodeIDs: [String] = []
    }

    private func configuration(_ kind: ProviderKind, variable: String) async throws -> Configuration {
        guard let input = ProcessInfo.processInfo.environment[variable] else {
            throw XCTSkip("Set \(variable) for explicitly authorized internal watch-history tests.")
        }
        guard let broker = URL(string: input), broker.scheme == "http", broker.host == "127.0.0.1",
              broker.port != nil, broker.path.count > 1, broker.user == nil,
              broker.password == nil, broker.query == nil, broker.fragment == nil else {
            throw InvalidConfiguration()
        }
        let (data, response) = try await URLSession.shared.data(for: URLRequest(
            url: broker.appendingPathComponent(kind.rawValue), timeoutInterval: 10
        ))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw InvalidConfiguration() }
        let config = try JSONDecoder().decode(Configuration.self, from: data)
        guard config.allowWatchStateWrites, !config.token.isEmpty,
              ["http", "https"].contains(config.baseURL.scheme),
              config.baseURL.host != nil, config.baseURL.user == nil,
              config.baseURL.password == nil, config.baseURL.query == nil else {
            throw InvalidConfiguration()
        }
        return config
    }

    private func session(_ config: Configuration, kind: ProviderKind) -> UserSession {
        UserSession(
            server: .init(id: config.serverID, name: "Internal watch verification", baseURL: config.baseURL, provider: kind),
            userID: config.userID, userName: config.username, deviceID: config.deviceID, accessToken: config.token
        )
    }

    private func provider(_ kind: ProviderKind) async throws -> Fixture {
        let config = try await configuration(kind, variable: "PLOZZ_LIVE_WATCH_BROKER")
        let session = session(config, kind: kind)
        if kind == .plex {
            try await PlexProvider.verifyAddress(config.baseURL, serverID: config.serverID)
            let backend = InMemorySecureStore()
            let context = LocalMediaContext(
                accountID: "test-origin", profileID: UUID().uuidString,
                profileNamespace: nil, serverUserID: config.userID
            )
            let rebuild = {
                try PlexProvider(
                    session: session, localMediaContext: context,
                    durableStore: DurableLocalStateStore(secureStore: backend)
                )
            }
            return Fixture(provider: try rebuild(), raw: PlexProvider(session: session), rebuild: rebuild)
        }
        let provider = JellyfinProvider(session: session, playbackRequests: .init())
        return Fixture(provider: provider, raw: provider, resetEpisodeIDs: config.resetEpisodeIDs ?? [])
    }

    private final class SourceAllowlist: Sendable {
        let ids: [String: String]
        init(_ ids: [String: String]) { self.ids = ids }
    }

    func testRealFiveSourceMovieHistoryWebDAV() async throws { try await verifyMixedHistory(.webDAV) }
    func testRealFiveSourceMovieHistorySMB() async throws { try await verifyMixedHistory(.smb) }
    func testRealFiveSourceMovieHistoryNFS() async throws { try await verifyMixedHistory(.nfs) }
    func testRealFiveSourceMovieHistorySFTP() async throws { try await verifyMixedHistory(.sftp) }
    func testRealFiveSourceMovieHistoryFTP() async throws { try await verifyMixedHistory(.ftp) }

    func testPlexDisappearanceAcrossFiveSources() async throws { try await verifyMixedHistory(.webDAV, removalOrigin: .plex) }
    func testJellyfinDisappearanceAcrossFiveSources() async throws { try await verifyMixedHistory(.webDAV, removalOrigin: .jellyfin) }
    func testEmbyDisappearanceAcrossFiveSources() async throws { try await verifyMixedHistory(.webDAV, removalOrigin: .emby) }
    func testSiloDisappearanceAcrossFiveSources() async throws { try await verifyMixedHistory(.webDAV, removalOrigin: .silo) }
    func testShareDisappearanceAcrossFiveSources() async throws { try await verifyMixedHistory(.webDAV, removalOrigin: .mediaShare) }

    private struct DismissalAllowlist: WatchMutationAuthorizationEnforcing {
        let ids: [String: String]
        let origin: String
        let base: AppShellWatchMutationApplier
        func requireServerScope(_ scope: WatchMutationServerScope) async throws { try await base.requireServerScope(scope) }
        func serverPlaybackSupersedes(_ mutation: WatchMutation, on target: WatchMutationTarget) async throws -> Bool {
            try await base.serverPlaybackSupersedes(mutation, on: target)
        }
        func removeFromContinueWatching(on target: WatchMutationTarget, capturedAt: Date) async throws {
            guard target.accountID != origin, ids[target.accountID] == target.itemID else {
                throw InvalidConfiguration()
            }
            try await base.removeFromContinueWatching(on: target, capturedAt: capturedAt)
        }
        func setPlayed(_ played: Bool, on target: WatchMutationTarget) async throws { throw InvalidConfiguration() }
        func setResumePosition(_ seconds: TimeInterval, on target: WatchMutationTarget, capturedAt: Date) async throws { throw InvalidConfiguration() }
        func scrobbleTrakt(_ intent: TraktScrobbleIntent) async throws { throw InvalidConfiguration() }
    }

    @MainActor
    private func managedHistoryProvider(_ config: Configuration, kind: ProviderKind, profile: Profile) throws -> any MediaProvider {
        let backing = InMemorySecureStore()
        let accounts = AccountStore(secureStore: backing)
        let session = session(config, kind: kind)
        try accounts.add(Account(id: kind.rawValue, from: session), token: config.token)
        let account = try XCTUnwrap(accounts.loadAccounts().first)
        let context = ProviderResolutionContext(
            session: session, accountID: account.id, credentialRevision: account.credentialRevision,
            localMediaContext: .init(accountID: account.id, profileID: profile.id,
                                     profileNamespace: nil, serverUserID: session.userID)
        )
        return try ManagedProviderRegistry.make(siloCredentials: accounts, durableStore: DurableLocalStateStore(secureStore: backing))
            .provider(for: context)
    }

    @MainActor
    func testRealMixedSeriesUsesOnlyItsPlaybackSourcesEpisodes() async throws {
        let broker = "PLOZZ_LIVE_SERIES_HISTORY_BROKER"
        let profile = Profile(name: "Internal series test")
        var sources: [ResolvedAccount] = []
        var anchors: [MediaItem] = []
        var shows: [String: String] = [:]
        let index = IdentityIndex()
        for kind in [ProviderKind.plex, .emby, .jellyfin, .silo, .mediaShare] {
            let provider: any MediaProvider
            let anchor: MediaItem
            let showID: String
            if kind == .mediaShare {
                let fixture = try await liveHistoryShareFixture(.webDAV, broker: broker)
                let previous = try XCTUnwrap(fixture.previousEpisode), next = try XCTUnwrap(fixture.nextEpisode)
                let reopen = try await openHistoryShare(fixture, kind: .webDAV, paths: [previous, next])
                let share = try reopen()
                let item = try await share.item(id: ShareCatalogID.file(previous))
                try await share.setPlayed(true, itemID: item.id)
                provider = share
                anchor = item
                showID = try XCTUnwrap(item.seriesID)
            } else {
                let config = try await configuration(kind, variable: broker)
                provider = try managedHistoryProvider(config, kind: kind, profile: profile)
                anchor = try await provider.item(id: XCTUnwrap(config.matchedEpisodeID))
                showID = try XCTUnwrap(config.matchedSeriesID)
            }
            let source = ResolvedAccount(account: .init(id: kind.rawValue, from: provider.session), provider: provider)
            let show = try await provider.item(id: showID)
            guard anchor.kind == .episode, anchor.seriesID == show.id, show.kind == .series,
                  let number = anchor.episodeNumber, let season = anchor.seasonNumber,
                  anchors.first.map({ $0.seasonNumber == season && $0.episodeNumber == number }) ?? true else {
                XCTFail("\(kind.rawValue): fixture did not resolve the same episode in its native series")
                return
            }
            await index.ingest([show], accountID: kind.rawValue, serverInfo: [source].sourceServerInfo()[kind.rawValue])
            sources.append(source)
            shows[kind.rawValue] = showID
            anchors.append(anchor.taggingSource(kind.rawValue))
        }
        let snapshot = await index.snapshot()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: profile.id))
        defer { defaults.removePersistentDomain(forName: profile.id) }
        let row: HomeRowID = .global(.continueWatching)
        let visibility = HomeLibraryVisibility(rowCustomization: .init(defaults: .custom, order: [row], shown: [row]))
        var nativeChoices = Set<Int>()
        var hadEmptyFeed = false
        for (i, source) in sources.enumerated() {
            let key = source.account.id
            let native = try await source.provider.homeContinueWatching(limit: 100, inLibraries: nil, separateNextUp: false)
                .filter { $0.kind == .episode && $0.seriesID == shows[key] }
            nativeChoices.formUnion(native.compactMap(\.episodeNumber))
            if native.isEmpty { hadEmptyFeed = true }
            ContinueWatchingOrigin.record(anchors[i], viewer: .init(account: source.account, profile: profile),
                                          namespace: profile.id, defaults: defaults)
            var home = HomeAggregator()
            home.historyOrigin = .init(namespace: profile.id, accounts: sources, defaults: defaults)
            let fetched = Dictionary(uniqueKeysWithValues: sources.map {
                ($0.account.id, expectation(description: "\(key): fetched \($0.account.id) history"))
            })
            let result = await home.content(
                from: sources, continueWatchingLimit: 100, visibility: visibility,
                identitySources: { snapshot.sourceRefs(for: $0) },
                onContinueWatching: { account, _ in fetched[account]?.fulfill() }
            )
            await fulfillment(of: Array(fetched.values), timeout: 1)
            let displayed = result.continueWatching.filter {
                guard let account = $0.sourceAccountID, let parent = $0.seriesID else { return false }
                return shows[account] == parent
            }
            XCTAssertEqual(displayed.count, native.count, "\(key): peer successor must not replace missing native membership")
            XCTAssertTrue(displayed.allSatisfy { $0.sourceAccountID == key })
            XCTAssertEqual(Set(displayed.map(\.id)), Set(native.map(\.id)), "\(key): display exact native episodes")
            for item in displayed {
                let expected = try XCTUnwrap(native.first { $0.id == item.id })
                XCTAssertEqual(item.resumePosition ?? 0, expected.resumePosition ?? 0, accuracy: 1)
            }
            print("Mixed fixture live series origin=\(key) nativeEpisodes=\(native.count) displayedEpisodes=\(displayed.count)")
        }
        XCTAssertGreaterThan(nativeChoices.count, 1, "The fixture must exercise actual competing episodes, not five identical feeds.")
        XCTAssertTrue(hadEmptyFeed, "At least one source must omit this series while peers offer it.")
    }

    @MainActor
    private func verifyMixedHistory(_ transport: MediaShareTransportKind, removalOrigin: ProviderKind? = nil) async throws {
        let variable = "PLOZZ_LIVE_MIXED_HISTORY_BROKER"
        let mirrorRemoval = removalOrigin != nil
        let kinds: [ProviderKind] = [.plex, .jellyfin, .emby, .silo, .mediaShare]
        var sources: [ResolvedAccount] = []
        var copies: [MediaItem] = []
        let profile = Profile(name: "Internal history test")
        for kind in kinds {
            let provider: any MediaProvider
            let copy: MediaItem
            if kind == .mediaShare {
                let fixture = try await liveHistoryShareFixture(transport, broker: variable)
                let reopen = try await openHistoryShare(fixture, kind: transport, paths: [fixture.movie])
                provider = try reopen()
                let libraries = try await provider.libraries()
                let library = try XCTUnwrap(libraries.first { $0.kind == .movie })
                let page = try await provider.items(in: library.id, kind: .movie, page: .init(limit: 2))
                guard page.items.count == 1, let movie = page.items.first else { throw InvalidConfiguration() }
                copy = try await provider.item(id: movie.id)
            } else {
                let config = try await configuration(kind, variable: variable)
                guard !mirrorRemoval || config.brokerRestoresHistory == true else {
                    throw XCTSkip("Cross-server dismissals require a broker that restores native history and visibility.")
                }
                let itemID = try XCTUnwrap(config.matchedMovieID)
                provider = try managedHistoryProvider(config, kind: kind, profile: profile)
                copy = try await provider.item(id: itemID)
                guard copy.id == itemID else { throw InvalidConfiguration() }
            }
            guard provider.kind == kind, copy.kind == .movie, !copy.isPlayed, (copy.resumePosition ?? 0) == 0 else {
                XCTFail("\(kind.rawValue): expected an explicitly authorized unwatched fixture with no saved position")
                return
            }
            sources.append(.init(account: .init(id: kind.rawValue, from: provider.session), provider: provider))
            copies.append(copy.taggingSource(kind.rawValue))
        }

        let info = sources.sourceServerInfo()
        let index = IdentityIndex()
        for (source, copy) in zip(sources, copies) {
            await index.ingest([copy], accountID: source.account.id, serverInfo: info[source.account.id])
        }
        let snapshot = await index.snapshot()
        let providers = Dictionary(uniqueKeysWithValues: sources.map { ($0.account.id, $0.provider) })
        let ids = SourceAllowlist(Dictionary(uniqueKeysWithValues: zip(kinds.map(\.rawValue), copies.map(\.id))))
        defer { withExtendedLifetime(ids) {} }
        for copy in copies {
            let targets = WatchMutationFactory.targets(for: copy, primaryAccountID: nil, additionalSources: snapshot.sourceRefs(for: copy))
            guard targets.count == kinds.count, targets.allSatisfy({ ids.ids[$0.accountID] == $0.itemID }) else {
                XCTFail("\(copy.sourceAccountID ?? "unknown"): real catalog identity matched \(targets.count) of five copies; no writes permitted")
                return
            }
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: profile.id))
        defer { defaults.removePersistentDomain(forName: profile.id) }
        let household = WatchMutationServerScope(profile: profile, accounts: sources.map(\.account))
        let applier = AppShellWatchMutationApplier(
            validateServerScope: { scope in
                let expected = try household.selectingAccounts(Set(scope.accounts.map(\.accountID)))
                guard scope == expected else { throw InvalidConfiguration() }
            },
            resolveProvider: { providers[$0] }, applyTrakt: { _ in throw InvalidConfiguration() },
            applySimkl: { _ in throw InvalidConfiguration() }, applyAniList: { _ in throw InvalidConfiguration() },
            applyMAL: { _ in throw InvalidConfiguration() }, allAccountIDs: { Array(providers.keys) },
            indexedSources: { snapshot.sources(forIdentities: $0, kind: $1, anchorTitle: $2, anchorYear: $3, rejectedSourceIDs: $4) },
            indexedAccountIDs: { snapshot.indexedAccountIDs }
        )
        let outbox = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: applier)
        addTeardownBlock {
            for kind in kinds where kind != .mediaShare {
                let key = kind.rawValue
                let provider = try XCTUnwrap(providers[key]), id = try XCTUnwrap(ids.ids[key])
                do {
                    let before = try await provider.item(id: id)
                    guard before.isPlayed || (before.resumePosition ?? 0) != 0 else { continue }
                    let writer = try XCTUnwrap(provider as? any ResumeStateWriting)
                    let watched = try XCTUnwrap(provider as? any WatchStateProviding)
                    try await watched.setPlayed(false, itemID: id)
                    try await writer.setResumePosition(0, itemID: id, capturedAt: .now)
                    let restored = try await self.readPosition(0, itemID: id, provider: provider)
                    XCTAssertEqual(restored.resumePosition ?? 0, 0, accuracy: 0.1, "\(key): restore")
                    XCTAssertFalse(restored.isPlayed, "\(key): restore")
                } catch { XCTFail("\(key): fixture restoration failed: \(type(of: error))") }
            }
        }
        var expected = Array(repeating: 0.0, count: kinds.count)
        let mirror = ContinueWatchingRemovalSync(defaults: defaults)
        func reconcile(_ enabled: Bool, _ previews: [String: [MediaItem]], using mirrorOutbox: WatchStateReconciler) async {
            let handler = MediaItemActionCoordinator(providerResolver: { providers[$0 ?? ""] }, primaryAccountID: { nil },
                crossServerWatchSyncEnabled: { enabled }, scopedHistoryOutbox: { $0 == profile.id ? (household, mirrorOutbox) : nil },
                enqueueWatchMutation: { _ in XCTFail("Unscoped write") })
            await mirror.reconcile(previews: previews, accounts: sources, namespace: profile.id,
                                   identitySources: { snapshot.sourceRefs(for: $0) }, handler: handler, isCurrent: { true })
        }
        enum Step { case originOnly, syncSubset, syncAll, clearOrigin }
        for (n, kind) in kinds.enumerated() where removalOrigin == nil || removalOrigin == kind {
            let key = kind.rawValue
            let copy = copies[n]
            let mirrorOutbox = WatchStateReconciler(store: InMemoryWatchMutationStore(),
                                                   applier: DismissalAllowlist(ids: ids.ids, origin: key, base: applier))
            let steps: [Step] = mirrorRemoval ? [.syncAll, .clearOrigin] : [.originOnly, .syncSubset, .syncAll, .clearOrigin]
            for step in steps {
                let sync = step == .syncSubset || step == .syncAll
                // Leave one or more matching copies outside the viewer's scope. Keep all
                // five in the index so scope enforcement, not a missing match, protects them.
                let count = step == .syncSubset ? 2 + n % 3 : kinds.count
                let active = Set((0..<count).map { kinds[(n + $0) % kinds.count].rawValue })
                let scope = try household.selectingAccounts(active)
                let offset = step == .syncSubset ? 10 : (step == .syncAll ? 20 : 0)
                let seconds = step == .clearOrigin ? 0 : 180.0 + Double(40 * n + offset)
                let intent: WatchMutation?
                if step == .clearOrigin {
                    intent = WatchMutationFactory.playedToggle(item: copy, played: false, primaryAccountID: key, crossServerSync: false)
                } else {
                    intent = WatchMutationFactory.playbackStop(item: copy, position: seconds, watchedPercent: 10,
                        primaryAccountID: key, crossServerSync: sync)
                    ContinueWatchingOrigin.record(copy, viewer: .init(account: sources[n].account, profile: profile),
                                                  namespace: profile.id, defaults: defaults)
                }
                let mutation = try XCTUnwrap(intent).bindingServerScope(scope).requiringAuthorization(owner: ids, sourcePrecondition: { allowed, provider, target in
                    guard active.contains(target.accountID), provider.kind.rawValue == target.accountID,
                          allowed.ids[target.accountID] == target.itemID
                    else { throw InvalidConfiguration() }
                }, validator: { _ in true })
                let accepted = await outbox.enqueue(mutation)
                guard accepted else { XCTFail("Outbox rejected \(key)"); return }
                await outbox.drain()
                let pending = await outbox.pendingCount
                guard pending == 0 else {
                    let rows = await outbox.snapshot().pending
                    XCTFail("\(key) sync=\(sync): pending destinations \(rows.flatMap { $0.targets.map(\.accountID) }), expansion=\(rows.contains { $0.expansionPending })")
                    return
                }
                for i in kinds.indices where i == n || (sync && active.contains(kinds[i].rawValue)) {
                    expected[i] = seconds
                }
                var feeds: [MediaItem] = []
                for (i, source) in sources.enumerated() {
                    let peer = source.account.id
                    let item = try await readPosition(expected[i], itemID: copies[i].id, provider: source.provider)
                    guard !item.isPlayed, abs((item.resumePosition ?? 0) - expected[i]) < 0.1 else {
                        XCTFail("\(key) → \(peer), sync=\(sync): expected \(expected[i])s, got \(item.resumePosition ?? 0)s")
                        return
                    }
                    let rows = try await source.provider.homeContinueWatching(limit: 100, inLibraries: nil, separateNextUp: false)
                    if let row = rows.first(where: { $0.id == copies[i].id }) { feeds.append(row.taggingSource(peer)) }
                }
                let ownerRow = feeds.first { $0.sourceAccountID == key }
                if mirrorRemoval, step == .syncAll {
                    try await reconcile(true, [key: [XCTUnwrap(ownerRow)]], using: mirrorOutbox)
                }
                // Put peers first; an equal offset after sync must not conceal wrong source selection.
                let peers = feeds.filter { $0.sourceAccountID != key }
                if step == .clearOrigin {
                    XCTAssertNil(ownerRow?.sourceAccountID, "\(key): reset must clear native movie membership")
                    XCTAssertEqual(peers.count, 4, "All four peers must still present the movie after an origin-only reset")
                    if mirrorRemoval {
                        for enabled in [false, true] {
                            await reconcile(enabled, [key: []], using: mirrorOutbox)
                            for (i, source) in sources.enumerated() {
                                let rows = try await source.provider.homeContinueWatching(limit: 100, inLibraries: nil, separateNextUp: false)
                                XCTAssertEqual(rows.contains { $0.id == copies[i].id }, i != n && !enabled,
                                               "\(source.provider.kind.rawValue): native membership with sync \(enabled)")
                                let detail = try await source.provider.item(id: copies[i].id)
                                XCTAssertFalse(detail.isPlayed)
                            }
                            let pending = await mirrorOutbox.pendingCount
                            XCTAssertEqual(pending, 0)
                        }
                    }
                } else {
                    XCTAssertEqual(ownerRow?.resumePosition ?? 0, seconds, accuracy: 1, "\(key): native Home offset")
                }
                for mask in 1..<(1 << sources.count) where mask & (1 << n) != 0 {
                    let visible = sources.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element)
                    let visibleIDs = Set(visible.map(\.account.id))
                    let origin = ContinueWatchingOrigin(namespace: profile.id, accounts: visible, defaults: defaults)
                    func merged(_ rows: [MediaItem]) -> [MediaItem] {
                        HomeAggregator.mergedHistory(rows, origin: origin, serverInfo: { info[$0] },
                            identitySources: { snapshot.sourceRefs(for: $0).filter { visibleIDs.contains($0.accountID) } })
                    }
                    let visiblePeers = peers.filter { visibleIDs.contains($0.sourceAccountID ?? "") }
                    let displayed = merged(visiblePeers + [ownerRow].compactMap { $0 })
                    XCTAssertEqual(displayed.map(\.id), [ownerRow?.id].compactMap { $0 }, "\(key): match native Home membership")
                    XCTAssertEqual(displayed.first?.sourceAccountID, ownerRow?.sourceAccountID)
                    XCTAssertEqual(displayed.first?.resumePosition, ownerRow?.resumePosition)
                }
                print("Mixed fixture share=\(transport.rawValue) origin=\(key) step=\(step) active=\(count) savedCopies=5 nativeOriginPresent=\(ownerRow != nil) homeConfigurations=16")
            }
        }
    }

    /// The broker pins internal identities, snapshots complete native UserData
    /// for all three episode copies and restores it even if XCTest fails or exits.
    func testRealMatchedEpisodeProgressSyncAndBriefEmbyNextUp() async throws {
        let variable = "PLOZZ_LIVE_CROSS_SERVER_BROKER"
        let embyConfig = try await configuration(.emby, variable: variable)
        let jellyfinConfig = try await configuration(.jellyfin, variable: variable)
        let embySession = session(embyConfig, kind: .emby)
        let jellyfinSession = session(jellyfinConfig, kind: .jellyfin)
        guard embyConfig.brokerRestoresHistory == true, jellyfinConfig.brokerRestoresHistory == true,
              embyConfig.baseURL != jellyfinConfig.baseURL,
              let embyID = embyConfig.matchedEpisodeID, let priorID = embyConfig.precedingEpisodeID,
              let jellyfinID = jellyfinConfig.matchedEpisodeID, priorID != embyID else {
            throw InvalidConfiguration()
        }
        func emby() -> JellyfinProvider { .init(session: embySession, accountID: "emby") }
        func jellyfin() -> JellyfinProvider { .init(session: jellyfinSession, accountID: "jellyfin") }
        let origin = try await emby().item(id: embyID)
        let prior = try await emby().item(id: priorID)
        let peer = try await jellyfin().item(id: jellyfinID)
        guard origin.kind == .episode, prior.kind == .episode, peer.kind == .episode,
              !origin.isPlayed, !peer.isPlayed,
              let season = origin.seasonNumber, season == prior.seasonNumber, season == peer.seasonNumber,
              let ep = origin.episodeNumber, ep == peer.episodeNumber, prior.episodeNumber == ep - 1,
              let series = origin.seriesID, series == prior.seriesID, let peerSeries = peer.seriesID,
              Self.sharesCatalogID(origin, peer), (origin.runtime ?? 0) > 600, (peer.runtime ?? 0) > 600 else {
            throw InvalidConfiguration()
        }
        let originShow = try await emby().item(id: series)
        let peerShow = try await jellyfin().item(id: peerSeries)
        guard Self.sharesCatalogID(originShow, peerShow) else { throw InvalidConfiguration() }

        let allowlist = SourceAllowlist(["emby": embyID, "jellyfin": jellyfinID])
        defer { withExtendedLifetime(allowlist) {} }
        let providers: [String: any MediaProvider] = ["emby": emby(), "jellyfin": jellyfin()]
        let accounts = [
            ResolvedAccount(account: .init(id: "emby", from: embySession), provider: emby()),
            ResolvedAccount(account: .init(id: "jellyfin", from: jellyfinSession), provider: jellyfin())
        ]
        let serverInfo = accounts.sourceServerInfo()
        let index = IdentityIndex()
        await index.ingest([originShow], accountID: "emby", serverInfo: serverInfo["emby"])
        await index.ingest([peerShow], accountID: "jellyfin", serverInfo: serverInfo["jellyfin"])
        let snapshot = await index.snapshot()
        let profile = Profile(name: "Internal protocol test")
        let defaultsName = "live-cross-server-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let applier = AppShellWatchMutationApplier(
            resolveProvider: { providers[$0] },
            applyTrakt: { _ in throw InvalidConfiguration() }, applySimkl: { _ in throw InvalidConfiguration() },
            applyAniList: { _ in throw InvalidConfiguration() }, applyMAL: { _ in throw InvalidConfiguration() },
            allAccountIDs: { Array(providers.keys) }
        )
        let outbox = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: applier)
        func stop(_ item: MediaItem, account: String, seconds: Double, sync: Bool) async throws {
            let mutation = try XCTUnwrap(WatchMutationFactory.playbackStop(
                item: item.taggingSource(account), position: seconds, watchedPercent: seconds / (item.runtime ?? 1) * 100,
                primaryAccountID: account, crossServerSync: sync
            )).requiringAuthorization(owner: allowlist, sourcePrecondition: { allowed, provider, target in
                guard allowed.ids[target.accountID] == target.itemID,
                      provider.kind.rawValue == target.accountID else { throw InvalidConfiguration() }
            }, validator: { _ in true })
            let accepted = await outbox.enqueue(mutation)
            XCTAssertTrue(accepted)
            await outbox.drain()
            let pending = await outbox.pendingCount
            XCTAssertEqual(pending, 0, "A queued retry isn't successful cross-server delivery.")
        }
        func checkPositions(_ e: Double, _ j: Double) async throws {
            let a = try await readPosition(e, itemID: embyID, provider: emby())
            let b = try await readPosition(j, itemID: jellyfinID, provider: jellyfin())
            XCTAssertEqual(a.resumePosition ?? 0, e, accuracy: 0.1, "Emby readback")
            XCTAssertEqual(b.resumePosition ?? 0, j, accuracy: 0.1, "Jellyfin readback")
            XCTAssertFalse(a.isPlayed)
            XCTAssertFalse(b.isPlayed)
        }
        func embyHomeEpisode() async throws -> MediaItem? {
            let rows = try await emby().homeContinueWatching(limit: 100, inLibraries: nil, separateNextUp: false)
            return HomeViewModel.reconcileContinueWatching(rows, pending: []).first {
                $0.id == embyID && !$0.isPlayed
            }
        }
        func checkCombinedHome(origin accountID: String, embyOffset: Double, jellyfinOffset: Double) async throws {
            var rows: [String: MediaItem] = [:]
            for entry in accounts {
                let id = entry.account.id
                let feed = try await entry.provider.homeContinueWatching(limit: 100, inLibraries: nil, separateNextUp: false)
                let row = try XCTUnwrap(feed.first { $0.id == allowlist.ids[id] }, "\(id) must supply its real history row.")
                XCTAssertEqual(row.resumePosition ?? 0, id == "emby" ? embyOffset : jellyfinOffset, accuracy: 0.1)
                rows[id] = row.taggingSource(id)
            }
            let otherID = accountID == "emby" ? "jellyfin" : "emby"
            let other = try XCTUnwrap(rows[otherID])
            let actual = try XCTUnwrap(rows[accountID])
            let selectedAccount = try XCTUnwrap(accounts.first { $0.account.id == accountID })
            let stopped = accountID == "emby" ? origin : peer
            ContinueWatchingOrigin.record(
                stopped.taggingSource(accountID), viewer: .init(account: selectedAccount.account, profile: profile),
                namespace: profile.id, defaults: defaults
            )
            let merged = HomeAggregator.mergedHistory(
                [other, actual], origin: .init(namespace: profile.id, accounts: accounts, defaults: defaults),
                serverInfo: { serverInfo[$0] }, identitySources: { snapshot.sourceRefs(for: $0) }
            )
            XCTAssertEqual(merged.count, 1, "The same episode on both real servers must yield one card.")
            let card = try XCTUnwrap(merged.first)
            XCTAssertTrue(card.sourceAccountID == accountID && card.id == actual.id,
                          "The server where playback stopped, not the peer listed first, owns this card.")
            XCTAssertEqual(card.resumePosition ?? 0, accountID == "emby" ? embyOffset : jellyfinOffset, accuracy: 0.1)
        }

        if !prior.isPlayed { try await emby().setPlayed(true, itemID: priorID) }
        try await emby().setResumePosition(0, itemID: embyID)
        let completed = try await emby().item(id: priorID)
        let suggested = try await embyHomeEpisode()
        guard completed.isPlayed, suggested != nil else {
            XCTFail("Expected the real Emby successor to be on Home before the brief stop.")
            return
        }

        // A nonzero, different peer position makes an accidental cross-write observable.
        try await jellyfin().setResumePosition(91, itemID: jellyfinID)
        try await checkPositions(0, 91)
        try await stop(origin, account: "emby", seconds: 5, sync: false)
        try await checkPositions(5, 91)
        let afterBriefStop = try await embyHomeEpisode()
        let card = try XCTUnwrap(afterBriefStop, "A five-second stop must not hide this real server-selected episode.")
        XCTAssertEqual(card.resumePosition ?? 0, 5, accuracy: 0.1, "The Home card must retain Emby's actual offset.")
        try await checkCombinedHome(origin: "emby", embyOffset: 5, jellyfinOffset: 91)
        try await stop(origin, account: "emby", seconds: 125, sync: true)
        try await checkPositions(125, 125)
        try await stop(peer, account: "jellyfin", seconds: 155, sync: false)
        try await checkPositions(125, 155)
        try await checkCombinedHome(origin: "jellyfin", embyOffset: 125, jellyfinOffset: 155)
        try await stop(peer, account: "jellyfin", seconds: 185, sync: true)
        try await checkPositions(185, 185)
    }

    private static func sharesCatalogID(_ lhs: MediaItem, _ rhs: MediaItem) -> Bool {
        lhs.providerIDs.contains { key, value in
            !value.isEmpty && ["imdb", "tmdb", "tvdb"].contains(key.lowercased())
                && rhs.providerIDs.contains { $0.key.caseInsensitiveCompare(key) == .orderedSame && $0.value == value }
        }
    }

    @MainActor
    func testRealHomeRowDismissals() async throws {
        for kind in [ProviderKind.plex, .emby, .jellyfin, .silo] {
            let config = try await configuration(kind, variable: "PLOZZ_LIVE_DISMISSAL_BROKER")
            let ids = try XCTUnwrap(config.dismissalIDs)
            guard !ids.isEmpty else { throw InvalidConfiguration() }
            let session = session(config, kind: kind)
            let backing = InMemorySecureStore()
            let accounts = AccountStore(secureStore: backing)
            try accounts.add(Account(id: "test-origin", from: session), token: config.token)
            let account = try XCTUnwrap(accounts.loadAccounts().first)
            let context = ProviderResolutionContext(
                session: session, accountID: account.id, credentialRevision: account.credentialRevision,
                localMediaContext: .init(accountID: account.id, profileID: UUID().uuidString,
                                         profileNamespace: nil, serverUserID: config.userID)
            )
            func reopen() throws -> any MediaProvider {
                try ManagedProviderRegistry.make(siloCredentials: accounts, durableStore: DurableLocalStateStore(secureStore: backing))
                    .provider(for: context)
            }
            func rows(_ provider: any MediaProvider) async throws -> [MediaItem] {
                var cards = try await provider.homeContinueWatching(limit: 200, inLibraries: nil, separateNextUp: false)
                cards += try await provider.homeContinueWatching(limit: 200, inLibraries: nil, separateNextUp: true)
                for section in try await provider.serverHomeLayout()?.sections ?? []
                    where section.kind.isWatchHistory {
                    cards += try await provider.serverHomeItems(section: section, limit: 200, excludingLibraryIDs: [])
                }
                for library in try await provider.libraries() where library.kind == .series {
                    cards += try await provider.homeNextUp(libraryID: library.id, limit: 200)
                }
                return cards.map { $0.taggingSource(account.id) }
            }
            let provider = try reopen()
            let before = try await rows(provider)
            let displayed = Set(before.map(\.id))
            guard Set(ids) == displayed, ids.count == displayed.count else {
                XCTFail("\(kind.rawValue): expected an explicit allowlist for all \(displayed.count) distinct displayed titles; got \(ids.count)")
                return
            }
            try await Self.dismissDisplayed(before, ids: ids, provider: provider, accountID: account.id)
            let fresh = try reopen()
            let remaining = Set(try await rows(fresh).map(\.id))
            XCTAssertTrue(remaining.isDisjoint(with: ids), kind.rawValue)
            for id in ids {
                let original = try XCTUnwrap(before.first { $0.id == id })
                let actual = try await fresh.item(id: id)
                XCTAssertEqual(actual.isPlayed, original.isPlayed, kind.rawValue)
            }
            print("Live \(kind.rawValue): menu checked on \(displayed.count) titles; dismissed \(ids.count) through the outbox and refetched.")
        }
    }

    @MainActor
    static func dismissDisplayed(
        _ cards: [MediaItem], ids: [String], provider: any MediaProvider, accountID: String
    ) async throws {
        let applier = AppShellWatchMutationApplier(
            resolveProvider: { $0 == accountID ? provider : nil },
            applyTrakt: { _ in throw InvalidConfiguration() }, applySimkl: { _ in throw InvalidConfiguration() },
            applyAniList: { _ in throw InvalidConfiguration() }, applyMAL: { _ in throw InvalidConfiguration() }
        )
        let outbox = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: applier)
        var queued: [WatchMutation] = []
        let menu = MediaItemActionCoordinator(
            providerResolver: { $0 == accountID ? provider : nil },
            providerCapabilityResolver: { $0 == accountID ? (provider is any WatchStateProviding, false, false) : nil },
            primaryAccountID: { accountID },
            crossServerWatchSyncEnabled: { false }, enqueueWatchMutation: { queued.append($0) }
        )
        let row = MediaItemActionContext(isWatchHistoryRow: true)
        for card in cards {
            XCTAssertTrue(menu.actions(for: card, context: row).contains(.removeFromContinueWatching))
        }
        for id in ids {
            let card = try XCTUnwrap(cards.first { $0.id == id })
            menu.perform(.removeFromContinueWatching, on: card, context: row)
            try await outbox.enqueue(XCTUnwrap(queued.popLast()))
        }
        await outbox.drain()
        let pending = await outbox.pendingCount
        XCTAssertEqual(pending, 0)
    }

    private func verify(_ kind: ProviderKind) async throws {
        let fixture = try await provider(kind)
        let provider = fixture.provider
        let writer = try XCTUnwrap(provider as? any ResumeStateWriting)
        let watched = try XCTUnwrap(provider as? any WatchStateProviding)
        let libraries = try await provider.libraries()
        let library = try XCTUnwrap(libraries.first { $0.kind == .movie && !$0.isMusic })
        let candidates = try await provider.items(in: library.id, kind: .movie, page: .init(limit: 20)).items
        let movie = try XCTUnwrap(candidates.first {
            $0.kind == .movie && !$0.isTrailer && ($0.runtime ?? 0) >= 1_200
        }, "The approved test library must expose a long movie in the bounded sample.")
        let baseline = try await provider.item(id: movie.id)
        do {
            try await watched.setPlayed(false, itemID: movie.id)
            for position in [2.0, 59, 60, 61, 90] {
                let mutation = try XCTUnwrap(WatchMutationFactory.playbackStop(
                    item: movie, position: position, watchedPercent: position / (movie.runtime ?? 1) * 100,
                    primaryAccountID: "test-origin"
                ))
                XCTAssertEqual(mutation.targets.map(\.itemID), [movie.id])
                try await writer.setResumePosition(
                    try XCTUnwrap(mutation.resumePosition), itemID: movie.id, capturedAt: mutation.capturedAt
                )
                // This Plex server drops stopped offsets <=60 seconds. Its
                // persisted feed is authoritative; client curation cannot add them.
                let expectedPosition = kind == .plex && position <= 60 ? 0 : position
                let persisted = try await readPosition(expectedPosition, itemID: movie.id, provider: provider)
                XCTAssertEqual(persisted.resumePosition ?? 0, expectedPosition, accuracy: 0.1)
                if expectedPosition > 0 {
                    XCTAssertEqual(ContinueWatchingPolicy.admits(persisted), position >= 60)
                }
                let feed = try await provider.continueWatching(limit: 100)
                let curated = HomeViewModel.reconcileContinueWatching(feed, pending: [])
                let serverSelected = feed.contains { $0.id == movie.id }
                XCTAssertEqual(curated.contains { $0.id == movie.id }, serverSelected,
                               "Home must honor the real server's selected movie even below the local threshold.")
                if position >= 60 && expectedPosition > 0 {
                    XCTAssertTrue(serverSelected, "Eligible saved progress must reach the actual provider Home feed.")
                }
            }
            try await verifyTrailer(
                candidates: [movie] + candidates.filter { $0.id != movie.id },
                fixture: fixture, writer: writer, watched: watched
            )
            try await restore(baseline, writer: writer, watched: watched)
        } catch {
            try await restore(baseline, writer: writer, watched: watched)
            throw error
        }
        print("Live \(kind.rawValue): checked 2/59/60/61/90-second writes and actual Home-feed admission; original watched/resume state restored.")
        if kind == .plex {
            print("Live plex limitation: this server discards stopped resume offsets <=60 seconds, independently of Plozz's adaptive Home threshold.")
        }
    }

    private func readPosition(
        _ position: TimeInterval, itemID: String, provider: any MediaProvider
    ) async throws -> MediaItem {
        let deadline = ContinuousClock.now + .seconds(5)
        while true {
            let item = try await provider.item(id: itemID)
            if abs((item.resumePosition ?? 0) - position) <= 1 || ContinuousClock.now >= deadline { return item }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @MainActor
    private func verifyUnwatchedReset(_ kind: ProviderKind) async throws {
        let fixture = try await provider(kind)
        let provider = fixture.provider
        let writer = try XCTUnwrap(provider as? any ResumeStateWriting)
        let watched = try XCTUnwrap(provider as? any WatchStateProviding)
        let libraries = try await provider.libraries()
        for itemKind in [MediaItemKind.movie, .episode] {
            let libraryKind: MediaItemKind = itemKind == .movie ? .movie : .series
            let library = try XCTUnwrap(libraries.first { $0.kind == libraryKind && !$0.isMusic })
            let candidates: [MediaItem]
            if itemKind == .episode, !fixture.resetEpisodeIDs.isEmpty {
                var episodes: [MediaItem] = []
                for id in fixture.resetEpisodeIDs.prefix(2) {
                    let episode = try await provider.item(id: id)
                    XCTAssertEqual(episode.kind, .episode)
                    episodes.append(episode)
                }
                candidates = episodes
            } else {
                candidates = try await resetCandidates(provider, libraryID: library.id, kind: itemKind)
            }
            let selected = try XCTUnwrap(candidates.first, "A bounded sample must contain the requested fixture.")
            let control = try XCTUnwrap(candidates.dropFirst().first, "A second item verifies reset isolation.")
            let baseline = try await provider.item(id: selected.id)
            let controlBefore = try await provider.item(id: control.id)
            do {
                for previouslyWatched in [false, true] {
                    let failuresBefore = testRun?.failureCount
                    try await watched.setPlayed(previouslyWatched, itemID: selected.id)
                    let marked = try await provider.item(id: selected.id)
                    XCTAssertEqual(marked.isPlayed, previouslyWatched)
                    try await writer.setResumePosition(120, itemID: selected.id, capturedAt: Date())
                    var started = try await readPosition(120, itemID: selected.id, provider: provider)
                    XCTAssertEqual(started.resumePosition ?? 0, 120, accuracy: 1)
                    started.sourceAccountID = "test-origin"
                    let backend = InMemorySecureStore()
                    let profileID = UUID().uuidString
                    let store = try DurableWatchMutationStore(
                        store: DurableLocalStateStore(secureStore: backend), profileID: profileID
                    )
                    let applier = AppShellWatchMutationApplier(
                        resolveProvider: { $0 == "test-origin" ? provider : nil },
                        applyTrakt: { _ in throw InvalidConfiguration() },
                        applySimkl: { _ in throw InvalidConfiguration() },
                        applyAniList: { _ in throw InvalidConfiguration() },
                        applyMAL: { _ in throw InvalidConfiguration() },
                        allAccountIDs: { ["test-origin"] }
                    )
                    let outbox = WatchStateReconciler(store: store, applier: applier)
                    let home = resetHome(provider, pending: { await outbox.snapshot().pending })
                    await home.load()
                    XCTAssertTrue(home.state.value?.continueWatching.contains {
                        $0.id == selected.id && ($0.resumePosition ?? 0) > 0
                    } == true, "The seeded item must be on the actual Home row before resetting it.")
                    var queued: [WatchMutation] = []
                    let coordinator = MediaItemActionCoordinator(
                        providerResolver: { $0 == "test-origin" ? provider : nil },
                        providerCapabilityResolver: { accountID in
                            guard accountID == "test-origin" else { return nil }
                            return (provider is any WatchStateProviding, provider is any WatchlistProviding, false)
                        },
                        primaryAccountID: { "test-origin" },
                        crossServerWatchSyncEnabled: { false },
                        enqueueWatchMutation: { queued.append($0) }
                    )
                    let menu = coordinator.actions(for: started, context: .none)
                    XCTAssertTrue(menu.contains(.markWatched))
                    XCTAssertTrue(menu.contains(.markUnwatched))
                    XCTAssertTrue(menu.contains(.removeFromContinueWatching))
                    let observer = NotificationCenter.default.addObserver(
                        forName: .mediaItemDidMutate, object: nil, queue: .main
                    ) { note in
                        MainActor.assumeIsolated {
                            if let mutation = MediaItemMutation.from(note) {
                                home.applyWatchedState(mutation)
                            }
                        }
                    }
                    coordinator.perform(.markUnwatched, on: started, context: .none)
                    NotificationCenter.default.removeObserver(observer)
                    XCTAssertFalse(home.state.value?.continueWatching.contains { $0.id == selected.id } == true)
                    let mutation = try XCTUnwrap(queued.first)
                    XCTAssertEqual(queued.count, 1)
                    XCTAssertEqual(mutation.targets.map(\.id), ["test-origin:\(selected.id)"])
                    XCTAssertTrue(mutation.clearResume)
                    XCTAssertNil(mutation.trakt)
                    let enqueued = await outbox.enqueue(mutation)
                    XCTAssertTrue(enqueued)

                    let restoredStore = try DurableWatchMutationStore(
                        store: DurableLocalStateStore(secureStore: backend), profileID: profileID
                    )
                    let restored = WatchStateReconciler(store: restoredStore, applier: applier)
                    let pendingHome = resetHome(provider, pending: { await restored.snapshot().pending })
                    await pendingHome.load()
                    let persistedPending = await restored.snapshot().pending
                    if let stale = pendingHome.state.value?.continueWatching.first(where: { $0.id == selected.id }) {
                        print("Live \(kind.rawValue): pending=\(persistedPending.count), accountMatches=\(stale.sourceAccountID == "test-origin"), serverTimeAhead=\(stale.lastPlayedAt?.timeIntervalSince(mutation.capturedAt) ?? 0).")
                    }
                    XCTAssertFalse(pendingHome.state.value?.continueWatching.contains {
                        $0.id == selected.id && ($0.resumePosition ?? 0) > 0
                    } == true, "A recreated outbox must suppress the real server's still-stale progress.")
                    await restored.drain()
                    let remaining = await restored.snapshot().pending
                    XCTAssertTrue(remaining.isEmpty, "Both real server writes must finish, not merely queue.")

                    let fresh = try await self.provider(kind)
                    let persisted = try await readPosition(0, itemID: selected.id, provider: fresh.raw)
                    XCTAssertFalse(persisted.isPlayed)
                    XCTAssertEqual(persisted.resumePosition ?? 0, 0, accuracy: 0.1)
                    let reopenedHome = resetHome(fresh.provider)
                    await reopenedHome.load()
                    XCTAssertFalse(reopenedHome.state.value?.continueWatching.contains {
                        $0.id == selected.id && ($0.resumePosition ?? 0) > 0
                    } == true, "Fresh server data must not restore the old progress after reopening Home.")
                    let controlAfter = try await fresh.raw.item(id: control.id)
                    XCTAssertEqual(controlAfter.isPlayed, controlBefore.isPlayed)
                    XCTAssertEqual(controlAfter.resumePosition, controlBefore.resumePosition)
                    if testRun?.failureCount == failuresBefore {
                        print("Live \(kind.rawValue) \(itemKind.rawValue), previouslyWatched=\(previouslyWatched): menu, immediate Home removal, durable replay, server reset, fresh Home and other-item isolation verified.")
                    }
                }
                try await restore(baseline, writer: writer, watched: watched)
            } catch {
                try await restore(baseline, writer: writer, watched: watched)
                throw error
            }
        }
    }

    private func resetCandidates(
        _ provider: any MediaProvider, libraryID: String, kind: MediaItemKind
    ) async throws -> [MediaItem] {
        if kind == .movie {
            return try await provider.items(in: libraryID, kind: .movie, page: .init(limit: 20))
                .items.filter { $0.kind == .movie && !$0.isExtra && ($0.runtime ?? 0) >= 600 }
        }
        let shows = try await provider.items(in: libraryID, kind: .series, page: .init(limit: 3)).items
        for show in shows.prefix(3) {
            let seasons = try await provider.children(of: show.id).filter { $0.kind == .season }
            for season in seasons.prefix(2) {
                let episodes = try await provider.children(of: season.id).prefix(20).filter {
                    $0.kind == .episode && !$0.isExtra && ($0.runtime ?? 0) >= 600
                }
                if episodes.count >= 2 { return episodes }
            }
        }
        return []
    }

    @MainActor
    private func resetHome(
        _ provider: any MediaProvider,
        pending: @escaping @Sendable () async -> [WatchMutation] = { [] }
    ) -> HomeViewModel {
        HomeViewModel(
            accounts: [.init(account: .init(id: "test-origin", from: provider.session), provider: provider)],
            profileNamespace: "live-reset-\(UUID().uuidString)",
            layoutStore: InMemoryHomeLayoutStore(), contentStore: InMemoryHomeContentStore(),
            currentVisibility: { .init(mergeLibrariesOnHome: true) },
            pendingWatchMutations: pending
        )
    }

    private func verifyTrailer(
        candidates: [MediaItem], fixture: Fixture,
        writer: any ResumeStateWriting, watched: any WatchStateProviding
    ) async throws {
        let provider = fixture.provider
        var selected: (parent: MediaItem, trailer: MediaItem)?
        for parent in candidates.prefix(5) {
            let trailers = try await provider.trailers(for: parent.id)
            if let trailer = trailers.filter({ !$0.isYouTubeTrailer && ($0.runtime ?? 0) > 20 })
                .min(by: { ($0.runtime ?? 0) < ($1.runtime ?? 0) }) {
                selected = (parent, trailer)
                break
            }
        }
        guard let (parent, trailer) = selected else {
            print("Live \(provider.kind.rawValue): no provider trailer over 20 seconds in five sampled titles; trailer server writes not exercised.")
            return
        }
        XCTAssertTrue(trailer.isTrailer)
        XCTAssertNotEqual(trailer.id, parent.id)
        let baseline = try await fixture.raw.item(id: trailer.id)
        let rawWriter = try XCTUnwrap(fixture.raw as? any ResumeStateWriting)
        let rawWatched = try XCTUnwrap(fixture.raw as? any WatchStateProviding)
        let parentBefore = try await provider.item(id: parent.id)
        do {
            let position = 15.0
            let mutation = try XCTUnwrap(WatchMutationFactory.playbackStop(
                item: trailer, position: position, watchedPercent: position / (trailer.runtime ?? 1) * 100,
                primaryAccountID: "test-origin", reportTraktProgress: true
            ))
            XCTAssertEqual(mutation.targets.map(\.itemID), [trailer.id])
            XCTAssertNil(mutation.traktProgress)
            XCTAssertFalse(mutation.expansionPending)
            try await writer.setResumePosition(
                try XCTUnwrap(mutation.resumePosition), itemID: trailer.id, capturedAt: mutation.capturedAt
            )
            let persisted = try await readPosition(position, itemID: trailer.id, provider: provider)
            XCTAssertEqual(persisted.resumePosition ?? 0, position, accuracy: 0.1)
            XCTAssertTrue(persisted.isTrailer, "A fresh provider lookup must retain trailer classification.")
            XCTAssertFalse(ContinueWatchingPolicy.admits(persisted))
            if let rebuild = fixture.rebuild {
                let raw = try await fixture.raw.item(id: trailer.id)
                XCTAssertNotEqual(raw.resumePosition, position, "This fixture must exercise the actual Plex omission.")
                let restored = try await rebuild().item(id: trailer.id)
                XCTAssertEqual(restored.resumePosition, position)
                let listed = try await rebuild().trailers(for: parent.id)
                XCTAssertEqual(listed.first { $0.id == trailer.id }?.resumePosition, position)
                print("Live plex: short trailer offset survived provider/store reconstruction despite missing native offset.")
            }
            let parentAfter = try await provider.item(id: parent.id)
            XCTAssertEqual(parentAfter.resumePosition, parentBefore.resumePosition)
            XCTAssertEqual(parentAfter.isPlayed, parentBefore.isPlayed)
            let feed = try await provider.continueWatching(limit: 100)
            XCTAssertFalse(ContinueWatchingPolicy.default.curated(feed).contains { $0.id == trailer.id })
            try await restore(baseline, writer: rawWriter, watched: rawWatched)
        } catch {
            try await restore(baseline, writer: rawWriter, watched: rawWatched)
            throw error
        }
        print("Live \(provider.kind.rawValue): checked trailer-only progress, parent isolation and Home exclusion.")
    }

    private func restore(
        _ item: MediaItem, writer: any ResumeStateWriting, watched: any WatchStateProviding
    ) async throws {
        try await watched.setPlayed(item.isPlayed, itemID: item.id)
        try await writer.setResumePosition(
            item.resumePosition ?? 0, itemID: item.id, capturedAt: item.lastPlayedAt ?? Date()
        )
    }
}
