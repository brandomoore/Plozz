import CoreModels
import CoreNetworking
import Foundation
import MediaTransportCore

/// Picks the picture that stands for a folder itself rather than for one of the
/// titles or seasons inside it.
enum ShareFolderCoverPolicy {
    /// Marks the artwork ID of a folder no scan has listed.
    static let unlistedIDPrefix = "folder-"

    static func covers(in candidates: [LocalArtworkCandidate]) -> [LocalArtworkCandidate] {
        let posters = candidates.filter {
            $0.facts.role == .poster && $0.facts.explicitMediaStem == nil && $0.facts.season == nil
        }
        let ranked = ShareArtworkRankingPolicy.ordered(posters.map {
            ShareArtworkRankedCandidate(relPath: $0.relPath, rank: ShareArtworkAssociationPolicy.baseRank($0))
        }, placement: .poster)
        return ranked.compactMap { cover in posters.first { $0.relPath == cover.relPath } }
    }
}

/// Finds the cover of a folder no scan has listed. The listing happens when a
/// tile loads its image, so opening a folder never lists the folders inside it.
actor ShareFolderCoverResolver {
    /// One version of a file. A locator lacks the change token, which can be all
    /// that differs after a repair.
    private struct Version: Hashable {
        let relPath: String
        let fingerprint: String
    }

    private let accountID: String
    private let credentialRevision: CredentialRevision
    private let store: ShareCatalogStore
    private let sessionFactory: ShareTransportSessionFactory
    private let listing = ConcurrencyLimiter(limit: 1)
    private var browser: ShareTransportBrowser?
    private var requests = 0
    private var isClosed = false
    /// How often each reference's listing ran to an answer or an error. A tile saved
    /// before a relaunch has another reference than the one that replaces it.
    private var attempts: [NetworkArtworkReference: Int] = [:]
    /// Every picture of a folder, best first, so that moving on needs no listing.
    private var settled: [NetworkArtworkReference: [(locator: NetworkFileLocator, version: Version)]] = [:]
    /// Files that turned out not to be pictures.
    private var rejected: Set<Version> = []

    init(
        accountID: String,
        credentialRevision: CredentialRevision,
        store: ShareCatalogStore,
        sessionFactory: @escaping ShareTransportSessionFactory
    ) {
        self.accountID = accountID
        self.credentialRevision = credentialRevision
        self.store = store
        self.sessionFactory = sessionFactory
    }

    func close() async {
        isClosed = true
        await closeSession()
    }

    /// The answer `prepare` found. Never lists.
    func locator(for reference: NetworkArtworkReference) -> NetworkFileLocator? {
        settled[reference]?.first { !rejected.contains($0.version) }?.locator
    }

    func prepare(_ reference: NetworkArtworkReference) async {
        // Read before the wait below, in which another request may finish the listing.
        let attempt = attempts[reference, default: 0]
        guard settled[reference] == nil,
              let folder = await store.unlistedCoverFolder(for: reference) else { return }
        requests += 1
        _ = await listing.runUnlessCancelled {
            await self.settle(reference, folder: folder, attempt: attempt)
        }
        requests -= 1
        if requests == 0 { await closeSession() }
    }

    /// Passes over exactly the file that failed, however late the news comes.
    func reject(_ locator: NetworkFileLocator, for reference: NetworkArtworkReference) {
        guard let cover = settled[reference]?.first(where: { $0.locator == locator }) else { return }
        rejected.insert(cover.version)
    }

    private func settle(_ reference: NetworkArtworkReference, folder: String, attempt: Int) async {
        // A tile asks for its preview and its full size. The one that waited takes
        // the other's outcome, so a share that times out does so once per folder.
        guard !isClosed, attempts[reference, default: 0] == attempt else { return }
        let browser = browser ?? ShareTransportBrowser(role: .metadata, sessionFactory: sessionFactory)
        self.browser = browser
        let entries: [RemoteFileEntry]
        do {
            entries = try await browser.listDirectory(folder)
        } catch {
            // An abandoned listing says nothing about the folder: leave it open.
            guard !Task.isCancelled else { return }
            attempts[reference] = attempt + 1
            PlozzLog.networking.error(
                "share.folder-cover listing unavailable: \(SharePlaybackSourceService.diagnosticErrorCode(error))"
            )
            return
        }
        attempts[reference] = attempt + 1
        settled[reference] = ShareFolderCoverPolicy.covers(
            in: ShareArtworkInventoryPolicy.candidates(entries: entries, parentDir: folder)
        ).compactMap { file -> (locator: NetworkFileLocator, version: Version)? in
            guard let locator = ShareLocalArtworkProbeWorker.makeLocator(
                relPath: file.relPath, size: file.size, modifiedAt: file.modifiedAt,
                stableFileID: file.stableFileID, strongETag: file.strongETag,
                accountID: accountID, credentialRevision: credentialRevision
            ) else { return nil }
            return (locator, Version(relPath: file.relPath, fingerprint: ShareSidecarFingerprintPolicy.evaluate(
                strongETag: file.strongETag, changeToken: file.changeToken,
                stableFileID: file.stableFileID, modifiedAt: file.modifiedAt, size: file.size
            ).fingerprint))
        }
    }

    private func closeSession() async {
        let idle = browser
        browser = nil
        await idle?.close()
    }
}
