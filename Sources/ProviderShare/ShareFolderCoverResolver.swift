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
    private let accountID: String
    private let credentialRevision: CredentialRevision
    private let store: ShareCatalogStore
    private let sessionFactory: ShareTransportSessionFactory
    private let listing = ConcurrencyLimiter(limit: 1)
    private var browser: ShareTransportBrowser?
    private var requests = 0
    private var isClosed = false
    /// How often each folder's listing ran to an answer or an error.
    private var attempts: [String: Int] = [:]
    private var settled: [String: (sourceRevision: String, locator: NetworkFileLocator?)] = [:]
    /// Files that turned out not to be pictures. A changed file has another locator.
    private var rejected: Set<NetworkFileLocator> = []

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
        isSettled(reference) ? settled[reference.catalogArtworkID]?.locator : nil
    }

    func prepare(_ reference: NetworkArtworkReference) async {
        guard !isSettled(reference),
              let folder = await store.unlistedCoverFolder(for: reference) else { return }
        let attempt = attempts[reference.catalogArtworkID, default: 0]
        requests += 1
        _ = await listing.runUnlessCancelled {
            await self.settle(reference, folder: folder, attempt: attempt)
        }
        requests -= 1
        if requests == 0 { await closeSession() }
    }

    func reject(_ reference: NetworkArtworkReference) {
        guard let locator = locator(for: reference) else { return }
        rejected.insert(locator)
        settled[reference.catalogArtworkID] = nil
    }

    private func isSettled(_ reference: NetworkArtworkReference) -> Bool {
        reference.credentialRevision == credentialRevision
            && settled[reference.catalogArtworkID]?.sourceRevision == reference.sourceRevision
    }

    private func settle(_ reference: NetworkArtworkReference, folder: String, attempt: Int) async {
        let id = reference.catalogArtworkID
        // A tile asks for its preview and its full size. The one that waited takes
        // the other's outcome, so a share that times out does so once per folder.
        guard !isClosed, attempts[id, default: 0] == attempt else { return }
        let browser = browser ?? ShareTransportBrowser(role: .metadata, sessionFactory: sessionFactory)
        self.browser = browser
        let entries: [RemoteFileEntry]
        do {
            entries = try await browser.listDirectory(folder)
        } catch {
            // An abandoned listing says nothing about the folder: leave it open.
            guard !Task.isCancelled else { return }
            attempts[id] = attempt + 1
            PlozzLog.networking.error(
                "share.folder-cover listing unavailable: \(SharePlaybackSourceService.diagnosticErrorCode(error))"
            )
            return
        }
        attempts[id] = attempt + 1
        let locator = ShareFolderCoverPolicy.covers(
            in: ShareArtworkInventoryPolicy.candidates(entries: entries, parentDir: folder)
        ).lazy.compactMap { [accountID, credentialRevision] in
            ShareLocalArtworkProbeWorker.makeLocator(
                relPath: $0.relPath, size: $0.size, modifiedAt: $0.modifiedAt,
                stableFileID: $0.stableFileID, strongETag: $0.strongETag,
                accountID: accountID, credentialRevision: credentialRevision
            )
        }.first { !self.rejected.contains($0) }
        settled[id] = (reference.sourceRevision, locator)
    }

    private func closeSession() async {
        let idle = browser
        browser = nil
        await idle?.close()
    }
}
