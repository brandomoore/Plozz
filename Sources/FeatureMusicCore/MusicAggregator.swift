import Foundation
import Observation
import CoreModels
import CoreNetworking

public struct ResolvedMusicAccount: Sendable {
    public let accountID: String
    public let provider: any MusicProvider
    public let libraryIDs: [String]?

    public init(accountID: String, provider: any MusicProvider, libraryIDs: [String]? = nil) {
        self.accountID = accountID
        self.provider = provider
        self.libraryIDs = libraryIDs
    }
}

public struct MusicContext: Sendable {
    public let accounts: [ResolvedAccount]
    public let landingCacheKey: String
    public let visibleLibraryIDs: [String: [String]]?

    public init(accounts: [ResolvedAccount], visibleLibraryIDs: [String: [String]]? = nil,
                profileID: String = ProfileStore.defaultProfileID) {
        self.accounts = accounts
        self.visibleLibraryIDs = visibleLibraryIDs
        let scopes = accounts.map { account in
            let libraries = visibleLibraryIDs?[account.account.id]
            return Self.frame([Self.viewerKey(account), libraries.map { Self.frame(["selected"] + $0.sorted()) } ?? "all"])
        }
        landingCacheKey = Self.frame([profileID] + scopes)
    }

    public static func viewerKey(_ account: ResolvedAccount) -> String {
        frame([account.account.id, account.account.server.identityKey, account.credentialRevision.rawValue.uuidString,
               account.provider.session.userID] + (account.plexHomeUserID.map { [$0] } ?? []))
    }

    private static func frame(_ parts: [String]) -> String {
        parts.map { "\($0.utf8.count):\($0)" }.joined()
    }

    public var musicAccounts: [ResolvedMusicAccount] {
        accounts.compactMap { resolved in
            (resolved.provider as? MusicProvider).map {
                ResolvedMusicAccount(
                    accountID: resolved.account.id,
                    provider: $0,
                    libraryIDs: visibleLibraryIDs?[resolved.account.id]
                )
            }
        }
    }

    public func provider(for accountID: String?) -> (any MusicProvider)? {
        if let accountID,
           let match = accounts.first(where: { $0.account.id == accountID }),
           let music = match.provider as? MusicProvider {
            return music
        }
        return musicAccounts.first?.provider
    }
}

@MainActor
@Observable
public final class MusicAvailabilityModel {
    public private(set) var detectedAccounts: [ResolvedAccount] = []
    public private(set) var visibleLibraryIDs: [String: [String]] = [:]
    public private(set) var hasMusic = false
    public private(set) var didProbe = false

    /// A pending probe can still describe the outgoing viewer. Never use that viewer's provider
    /// for the incoming profile.
    public func currentDetectedAccounts(in accounts: [ResolvedAccount]) -> [ResolvedAccount] {
        let detected = Set(detectedAccounts.map(MusicContext.viewerKey))
        return accounts.filter { detected.contains(MusicContext.viewerKey($0)) }
    }

    public func searchContext(accounts: [ResolvedAccount], profileID: String, visibility: HomeLibraryVisibility) -> MusicContext {
        let current = currentDetectedAccounts(in: accounts).filter { $0.provider is MusicSearchProvider }
        let enabled = Self.resolve(accounts: current, rawLibraries: visibleLibraryIDs, visibility: visibility)
        return MusicContext(accounts: enabled.detected, visibleLibraryIDs: enabled.visible, profileID: profileID)
    }

    private let store: MusicAvailabilityStoring
    @ObservationIgnored private var probeRevision = 0

    public init(store: MusicAvailabilityStoring = MusicAvailabilityStore()) {
        self.store = store
        // Adding a tab after the first render can reset sibling tabs' SwiftUI state, losing
        // Home navigation and restarting its network requests.
        hasMusic = !store.load().isEmpty
    }

    public func seedFromCache(accounts: [ResolvedAccount], visibility: HomeLibraryVisibility) {
        let stored = store.load()
        apply(accounts: accounts, rawLibraries: stored, visibility: visibility)
    }

    public func probe(accounts: [ResolvedAccount], visibility: HomeLibraryVisibility) async {
        await probe(accounts: accounts, visibility: visibility, retryDelays: [.seconds(2), .seconds(8)])
    }

    package func probe(accounts: [ResolvedAccount], visibility: HomeLibraryVisibility, retryDelays: [Duration]) async {
        probeRevision += 1
        let revision = probeRevision
        let eligible = accounts.filter { $0.provider is MusicProvider }
        let accountIDs = Set(eligible.map(\.account.id))
        var rawMap = store.load().filter { accountIDs.contains($0.key) }
        apply(accounts: accounts, rawLibraries: rawMap, visibility: visibility)
        var pending = eligible

        for attempt in 0...retryDelays.count {
            if attempt > 0 {
                do { try await Task.sleep(for: retryDelays[attempt - 1]) }
                catch { return }
            }
            guard !Task.isCancelled, revision == probeRevision else { return }
            let fetched = await withTaskGroup(of: (String, [String]?, Bool).self) { group in
                for account in pending {
                    guard let music = account.provider as? MusicProvider else { continue }
                    group.addTask {
                        do {
                            return (account.account.id, try await music.musicLibraries().map(\.id), false)
                        } catch {
                            if !Task.isCancelled {
                                PlozzLog.discovery.error("Music library probe failed for account \(account.account.id); retaining cached availability")
                            }
                            let retry: Bool
                            switch error {
                            case AppError.serverUnreachable, AppError.invalidResponse, is URLError:
                                retry = !Task.isCancelled
                            default:
                                retry = false
                            }
                            return (account.account.id, nil, retry)
                        }
                    }
                }
                var results: [(String, [String]?, Bool)] = []
                for await result in group { results.append(result) }
                return results
            }
            guard !Task.isCancelled, revision == probeRevision else { return }
            var failed = Set<String>()
            for (id, libraries, retry) in fetched {
                if let libraries {
                    rawMap[id] = libraries.isEmpty ? nil : libraries
                } else if retry {
                    failed.insert(id)
                }
            }
            store.save(rawMap)
            didProbe = true
            apply(accounts: accounts, rawLibraries: rawMap, visibility: visibility)
            pending = pending.filter { failed.contains($0.account.id) }
            if pending.isEmpty { return }
        }
    }

    private func apply(accounts: [ResolvedAccount], rawLibraries: [String: [String]], visibility: HomeLibraryVisibility) {
        let resolved = Self.resolve(accounts: accounts, rawLibraries: rawLibraries, visibility: visibility)
        let changed = resolved.visible != visibleLibraryIDs
            || resolved.detected.map(\.account) != detectedAccounts.map(\.account)
            || resolved.detected.map(MusicContext.viewerKey) != detectedAccounts.map(MusicContext.viewerKey)
        if changed {
            detectedAccounts = resolved.detected
            visibleLibraryIDs = resolved.visible
        }
        if hasMusic != !resolved.detected.isEmpty { hasMusic = !resolved.detected.isEmpty }
    }

    /// Hiding a library from Home doesn't disable it in Music. Only app-wide exclusions apply
    /// here.
    private static func resolve(
        accounts: [ResolvedAccount],
        rawLibraries: [String: [String]],
        visibility: HomeLibraryVisibility
    ) -> (detected: [ResolvedAccount], visible: [String: [String]]) {
        var detected: [ResolvedAccount] = []
        var visible: [String: [String]] = [:]
        for account in accounts where account.provider is MusicProvider {
            guard let raw = rawLibraries[account.account.id], !raw.isEmpty else { continue }
            let visibleLibs = raw.filter { visibility.isEnabled("\(account.account.id):\($0)") }
            guard !visibleLibs.isEmpty else { continue }
            detected.append(account)
            visible[account.account.id] = visibleLibs
        }
        return (detected, visible)
    }
}
