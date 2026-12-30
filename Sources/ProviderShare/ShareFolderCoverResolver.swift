import CoreModels
import CoreNetworking
import Foundation
import MediaTransportCore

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

actor ShareFolderCoverResolver {
    /// A repaired image can keep the same locator and differ only in its change token.
    private struct Cover {
        let locator: NetworkFileLocator
        let revision: String
        let reusable: Bool
    }

    private struct Answer {
        var attempts = 0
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
    private var answers: [NetworkArtworkReference: Answer] = [:]
    private var uses = 0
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

    func reject(_ locator: NetworkFileLocator, for reference: NetworkArtworkReference, permanent: Bool) {
        guard let cover = answers[reference]?.covers?.first(where: { $0.locator == locator }) else { return }
        if permanent {
            if rejected.count >= answerLimit { rejected.removeAll(keepingCapacity: true) }
            rejected.insert(cover.revision)
        }
        answers[reference]?.covers?.removeAll { $0.locator == locator }
    }

    private func settle(_ reference: NetworkArtworkReference, folder: String, attempt: Int) async {
        guard !isClosed, answers[reference]?.covers == nil,
              answers[reference]?.attempts ?? 0 == attempt else { return }
        let browser = browser ?? ShareTransportBrowser(role: .metadata, sessionFactory: sessionFactory)
        self.browser = browser
        let entries: [RemoteFileEntry]
        do {
            entries = try await browser.listDirectory(folder)
        } catch {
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
