import CoreModels
import CryptoKit
import FeatureAuthCore
import MediaTransportCore
@testable import AppRuntime
@testable import ProviderShare
import XCTest

/// Only file metadata comes from the live share. All history belongs to a fresh local profile.
final class LiveShareDismissalTests: XCTestCase {
    func testSMB() async throws { try await verify(.smb) }
    func testWebDAV() async throws { try await verify(.webDAV) }
    func testNFS() async throws { try await verify(.nfs) }
    func testSFTP() async throws { try await verify(.sftp) }
    func testFTP() async throws { try await verify(.ftp) }

    private struct InvalidFixture: Error {}

    @MainActor
    private func verify(_ kind: MediaShareTransportKind) async throws {
        let fixture = try await liveHistoryShareFixture(kind, broker: "PLOZZ_SHARE_DISMISSAL_BROKER")
        let previous = try XCTUnwrap(fixture.previousEpisode), next = try XCTUnwrap(fixture.nextEpisode)
        let reopen = try await openHistoryShare(fixture, kind: kind, paths: [fixture.movie, previous, next])
        let provider = try reopen()
        let movieID = ShareCatalogID.file(fixture.movie)
        let previousID = ShareCatalogID.file(previous)
        let nextID = ShareCatalogID.file(next)
        let prior = try await provider.item(id: previousID), following = try await provider.item(id: nextID)
        guard prior.kind == .episode, following.kind == .episode, prior.seriesID != nil,
              prior.seriesID == following.seriesID, prior.seasonNumber == following.seasonNumber,
              let number = prior.episodeNumber, following.episodeNumber == number + 1 else { throw InvalidFixture() }
        try await provider.setResumePosition(120, itemID: movieID, capturedAt: .now)
        try await provider.setPlayed(true, itemID: previousID)
        let combined = try await provider.homeContinueWatching(limit: 10, inLibraries: nil, separateNextUp: false)
        let resumes = try await provider.homeContinueWatching(limit: 10, inLibraries: nil, separateNextUp: true)
        let upNext = try await provider.homeNextUp(libraryID: ShareCatalogID.tvLibrary, limit: 10)
        let movie = try XCTUnwrap(resumes.first)
        guard resumes.count == 1, movie.kind == .movie, combined.count == 2,
              Set(combined.map(\.id)) == [movie.id, nextID],
              upNext.map(\.id) == [nextID], upNext[0].resumePosition == nil,
              !upNext[0].isPlayed, !movie.isPlayed, movie.resumePosition == 120 else { throw InvalidFixture() }
        let accountID = provider.session.server.id
        try await LiveWatchProgressTests.dismissDisplayed(
            (combined + resumes + upNext).map { $0.taggingSource(accountID) },
            ids: [movie.id, nextID], provider: provider, accountID: accountID
        )
        let fresh = try reopen()
        for separate in [false, true] {
            let cards = try await fresh.homeContinueWatching(limit: 10, inLibraries: nil, separateNextUp: separate)
            XCTAssertTrue(cards.isEmpty)
        }
        let remaining = try await fresh.homeNextUp(libraryID: ShareCatalogID.tvLibrary, limit: 10)
        XCTAssertTrue(remaining.isEmpty)
        let savedMovie = try await fresh.item(id: movie.id)
        XCTAssertEqual(savedMovie.resumePosition, 120)
        XCTAssertFalse(savedMovie.isPlayed)
        let successor = try await fresh.item(id: nextID)
        XCTAssertFalse(successor.isPlayed)
        XCTAssertNil(successor.resumePosition)
        let completed = try await fresh.item(id: previousID)
        XCTAssertTrue(completed.isPlayed)
    }
}

struct LiveHistoryShareFixture: Decodable {
    let baseURL: URL
    let username: String?
    let password: String?
    let exportPath: String?
    let hostKeySHA256: Data?
    let movie: String
    let verifiedMovieIMDbID: String?
    let verifiedSeriesIMDbID: String?
    let movieSize: Int64?
    let movieRangeHashes: [Data]?
    let previousEpisode: String?
    let nextEpisode: String?
}

extension XCTestCase {
    func liveHistoryShareFixture(_ kind: MediaShareTransportKind, broker: String) async throws -> LiveHistoryShareFixture {
        guard let value = ProcessInfo.processInfo.environment[broker] else {
            throw XCTSkip("Requires approved internal share fixtures.")
        }
        guard let url = URL(string: value), url.scheme == "http", url.host == "127.0.0.1",
              url.port != nil, url.path.count > 1, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { throw AppError.invalidResponse }
        let (data, response) = try await URLSession.shared.data(for: URLRequest(
            url: url.appendingPathComponent(kind.rawValue.lowercased()), timeoutInterval: 10
        ))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AppError.invalidResponse }
        return try JSONDecoder().decode(LiveHistoryShareFixture.self, from: data)
    }

    @MainActor
    func openHistoryShare(
        _ fixture: LiveHistoryShareFixture, kind: MediaShareTransportKind, paths: [String]
    ) async throws -> () throws -> ShareProvider {
        guard MediaShareTransportKind(mediaShareScheme: fixture.baseURL.scheme) == kind,
              fixture.baseURL.host != nil, fixture.baseURL.user == nil, fixture.baseURL.password == nil,
              fixture.baseURL.query == nil, fixture.baseURL.fragment == nil else { throw AppError.invalidResponse }
        let backing = InMemorySecureStore()
        let accounts = AccountStore(
            secureStore: backing, mediaCredentialVault: MediaCredentialVault(secureStore: backing),
            credentialJournal: try CredentialMutationJournal(store: .init(secureStore: backing))
        )
        let accountID = UUID().uuidString
        let session = UserSession(
            server: .init(id: accountID, name: "Share fixture", baseURL: fixture.baseURL, provider: .mediaShare),
            userID: "fixture", userName: fixture.username ?? "", deviceID: "fixture", accessToken: ""
        )
        let pin = try fixture.hostKeySHA256.map { try SHA256Fingerprint(bytes: $0) }
        try accounts.addMediaShare(Account(id: accountID, from: session), credential: .init(
            transport: kind, authentication: kind == .nfs ? .noCredentials : .password(
                username: try XCTUnwrap(fixture.username), password: try XCTUnwrap(fixture.password)
            ), trust: .init(sshHostKeySHA256: pin), transportRootPath: fixture.exportPath
        ))
        let account = try XCTUnwrap(accounts.loadAccounts().first)
        let factory = try MediaShareTransportComposition.make(accountStore: accounts).makeSessionFactory(
            server: session.server, accountID: account.id, credentialRevision: account.credentialRevision
        )
        let transport = try await factory(.scanner)
        addTeardownBlock { await transport.shutdown() }
        var entries: [RemoteFileEntry] = []
        for path in paths {
            let entry = try await transport.fileSystem.stat(relativePath: path)
            guard entry.relativePath == path, entry.kind == .file, (entry.size ?? 0) > 0 else { throw AppError.invalidResponse }
            entries.append(entry)
        }
        addTeardownBlock { [entries] in
            for entry in entries {
                let reread = try await transport.fileSystem.stat(relativePath: entry.relativePath)
                XCTAssertEqual(reread.size, entry.size)
                XCTAssertEqual(reread.modifiedAt, entry.modifiedAt)
            }
        }
        let assets = entries.map { ShareScanner.asset(relPath: $0.relativePath, entry: $0) }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(accountID, isDirectory: true)
        let catalog = ShareCatalogStore(accountKey: accountID, directory: dir)
        addTeardownBlock {
            guard await catalog.prepareForSuspension(revision: .max) else {
                XCTFail("Could not close the temporary catalog"); return
            }
            try FileManager.default.removeItem(at: dir)
        }
        await catalog.upsert(assets, scanID: 1)
        if let imdb = fixture.verifiedSeriesIMDbID {
            let series = Set(assets.compactMap(\.seriesKey))
            guard series.count == 1, let key = series.first else { throw AppError.invalidResponse }
            let saved = await catalog.saveEnrichment(itemID: ShareCatalogID.series(key),
                .init(providerIDs: ["imdb": imdb]), version: ShareEnricher.version)
            guard saved else { throw AppError.invalidResponse }
        }
        if let imdb = fixture.verifiedMovieIMDbID {
            // Fixture for an already metadata-matched share, not a test of external metadata lookup.
            // The broker verifies this file against the original carrying the IMDb ID before serving it.
            guard paths == [fixture.movie], assets.first?.kind == .movie,
                  let size = fixture.movieSize, size > 4096, let hashes = fixture.movieRangeHashes, hashes.count == 3 else {
                throw AppError.invalidResponse
            }
            let entry = try await transport.fileSystem.statForOpening(relativePath: fixture.movie)
            guard entry.size == size else { throw AppError.invalidResponse }
            let identity: RemoteFileIdentity
            if let etag = entry.strongETag { identity = try .init(kind: .strongETag, value: etag) }
            else { identity = try .init(kind: .modificationTime, modifiedAt: XCTUnwrap(entry.modifiedAt)) }
            let locator = try NetworkFileLocator(accountID: account.id, sourceID: account.id,
                credentialRevision: account.credentialRevision, relativePath: fixture.movie,
                representation: .init(size: size, identity: identity, consistency: .changeDetecting))
            let lease = try await transport.fileSystem.openSource(for: locator)
            defer { lease.close() }
            let cursor = try XCTUnwrap(lease.makeCursor())
            defer { cursor.close() }
            for (offset, hash) in zip([0, size / 2, size - 1024], hashes) {
                let part = try await cursor.read(at: offset, length: 1024)
                guard part.count == 1024, Data(SHA256.hash(data: part)) == hash else { throw AppError.invalidResponse }
            }
            let id = ShareCatalogID.file(fixture.movie)
            let saved = await catalog.saveEnrichment(itemID: id, .init(providerIDs: ["imdb": imdb]), version: ShareEnricher.version)
            guard saved else { throw AppError.invalidResponse }
        }
        let context = LocalMediaContext(accountID: account.id, profileID: UUID().uuidString, profileNamespace: nil)
        return {
            ShareProvider(session: session, localMediaContext: context, durableLocalStateStore: try .init(secureStore: backing),
                          credentialRevision: account.credentialRevision, sessionFactory: factory, catalogStore: catalog)
        }
    }
}
