import CoreModels
import CoreNetworking
import Foundation
import MediaTransportCore

/// Picks the picture that stands for a folder itself rather than for one of the
/// titles or seasons inside it.
enum ShareFolderCoverPolicy {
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
    private struct Cover {
        let locator: NetworkFileLocator
        let revision: String
        let reusable: Bool
    }

    private struct Answer {
        /// How often the listing ran to an answer or an error.
        var attempts = 0
        /// Every picture of the folder, best first, so that moving on needs no
        /// listing. Nil until a listing succeeded.
        var covers: [Cover]?
        var lastUse = 0
    }

    private let accountID: String
    private let credentialRevision: CredentialRevision
    private let store: ShareCatalogStore
    private let sessionFactory: ShareTransportSessionFactory
    private let answerLimit: Int
    private let listing = ConcurrencyLimiter(limit: 1)
    private var browser: ShareTransportBrowser?
    private var requests = 0
    private var isClosed = false
    /// By reference, not by folder: a tile saved before a relaunch has another
    /// reference than the one that replaces it. Keep only the most recent answers.
    private var answers: [NetworkArtworkReference: Answer] = [:]
    private var uses = 0
    /// Files that turned out not to be pictures.
    private var rejected: Set<String> = []

    init(
        accountID: String,
        credentialRevision: CredentialRevision,
        store: ShareCatalogStore,
        sessionFactory: @escaping ShareTransportSessionFactory,
        answerLimit: Int = 1_000
    ) {
        self.accountID = accountID
        self.credentialRevision = credentialRevision
        self.store = store
        self.sessionFactory = sessionFactory
        self.answerLimit = answerLimit
    }

    func close() async {
        isClosed = true
        await closeSession()
    }

    /// The answer `prepare` found. Never lists.
    private func firstCover(for reference: NetworkArtworkReference) -> Cover? {
        markUsed(reference)
        return answers[reference]?.covers?.first { !rejected.contains($0.revision) }
    }

    func locator(for reference: NetworkArtworkReference) -> NetworkFileLocator? {
        firstCover(for: reference)?.locator
    }

    func cacheRevision(for reference: NetworkArtworkReference) -> String? {
        guard let cover = firstCover(for: reference), cover.reusable else { return nil }
        return cover.revision
    }

    func prepare(_ reference: NetworkArtworkReference) async {
        // Read before the wait below, in which another request may finish the listing.
        let attempt = answers[reference]?.attempts ?? 0
        markUsed(reference)
        guard answers[reference]?.covers == nil,
              let folder = await store.unlistedCoverFolder(for: reference) else { return }
        requests += 1
        _ = await listing.runUnlessCancelled {
            await self.settle(reference, folder: folder, attempt: attempt)
        }
        requests -= 1
        if requests == 0 { await closeSession() }
    }

    /// Passes over exactly the file that failed, however late the news comes.
    func reject(_ locator: NetworkFileLocator, for reference: NetworkArtworkReference, permanent: Bool) {
        guard let cover = answers[reference]?.covers?.first(where: { $0.locator == locator }) else { return }
        if permanent {
            if rejected.count >= answerLimit { rejected.removeAll(keepingCapacity: true) }
            rejected.insert(cover.revision)
        }
        answers[reference]?.covers?.removeAll { $0.locator == locator }
    }

    private func settle(_ reference: NetworkArtworkReference, folder: String, attempt: Int) async {
        // A tile asks for its preview and its full size. The one that waited takes
        // the other's outcome, so a share that times out does so once per folder.
        guard !isClosed, answers[reference]?.covers == nil,
              answers[reference]?.attempts ?? 0 == attempt else { return }
        let browser = browser ?? ShareTransportBrowser(role: .metadata, sessionFactory: sessionFactory)
        self.browser = browser
        let entries: [RemoteFileEntry]
        do {
            entries = try await browser.listDirectory(folder)
        } catch {
            // An abandoned listing says nothing about the folder: leave it open.
            guard !Task.isCancelled else { return }
            keep(Answer(attempts: attempt + 1), for: reference)
            PlozzLog.networking.error(
                "share.folder-cover listing unavailable: \(SharePlaybackSourceService.diagnosticErrorCode(error))"
            )
            return
        }
        let covers = ShareFolderCoverPolicy.covers(
            in: ShareArtworkInventoryPolicy.candidates(entries: entries, parentDir: folder)
        ).compactMap { file -> Cover? in
            guard let locator = ShareLocalArtworkProbeWorker.makeLocator(
                relPath: file.relPath, size: file.size, modifiedAt: file.modifiedAt,
                stableFileID: file.stableFileID, strongETag: file.strongETag,
                accountID: accountID, credentialRevision: credentialRevision
            ) else { return nil }
            let version = ShareSidecarFingerprintPolicy.evaluate(
                strongETag: file.strongETag, changeToken: file.changeToken,
                stableFileID: file.stableFileID, modifiedAt: file.modifiedAt, size: file.size
            )
            let revision = store.opaqueArtworkRevision(
                accountID: accountID, path: file.relPath, fingerprint: version.fingerprint
            )
            return Cover(locator: locator, revision: revision, reusable: !version.scanGenerationBound)
        }
        keep(Answer(attempts: attempt + 1, covers: covers), for: reference)
    }

    private func keep(_ answer: Answer, for reference: NetworkArtworkReference) {
        answers[reference] = answer
        markUsed(reference)
        while answers.count > answerLimit,
              let oldest = answers.min(by: { $0.value.lastUse < $1.value.lastUse })?.key {
            answers[oldest] = nil
        }
    }

    private func markUsed(_ reference: NetworkArtworkReference) {
        uses += 1
        answers[reference]?.lastUse = uses
    }

    private func closeSession() async {
        let idle = browser
        browser = nil
        await idle?.close()
    }
}
