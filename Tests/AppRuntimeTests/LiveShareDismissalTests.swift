import CoreModels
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

    private struct Fixture: Decodable {
        let baseURL: URL
        let username: String?
        let password: String?
        let exportPath: String?
        let hostKeySHA256: Data?
        let movie: String
        let previousEpisode: String
        let nextEpisode: String
    }

    private struct InvalidFixture: Error {}

    private func fixture(_ kind: MediaShareTransportKind) async throws -> Fixture {
        guard let value = ProcessInfo.processInfo.environment["PLOZZ_SHARE_DISMISSAL_BROKER"] else {
            throw XCTSkip("Requires approved internal share fixtures.")
        }
        guard let url = URL(string: value), url.scheme == "http", url.host == "127.0.0.1",
              url.port != nil, url.path.count > 1, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { throw InvalidFixture() }
        let (data, response) = try await URLSession.shared.data(for: URLRequest(
            url: url.appendingPathComponent(kind.rawValue.lowercased()), timeoutInterval: 10
        ))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw InvalidFixture() }
        let fixture = try JSONDecoder().decode(Fixture.self, from: data)
        guard MediaShareTransportKind(mediaShareScheme: fixture.baseURL.scheme) == kind,
              fixture.baseURL.host != nil, fixture.baseURL.user == nil, fixture.baseURL.password == nil,
              fixture.baseURL.query == nil, fixture.baseURL.fragment == nil else { throw InvalidFixture() }
        return fixture
    }

    @MainActor
    private func verify(_ kind: MediaShareTransportKind) async throws {
        let fixture = try await fixture(kind)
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
        let paths = [fixture.movie, fixture.previousEpisode, fixture.nextEpisode]
        var entries: [RemoteFileEntry] = []
        for path in paths {
            let entry = try await transport.fileSystem.stat(relativePath: path)
            guard entry.relativePath == path, entry.kind == .file, (entry.size ?? 0) > 0 else { throw InvalidFixture() }
            entries.append(entry)
        }
        let assets = entries.map { ShareScanner.asset(relPath: $0.relativePath, entry: $0) }
        guard assets[0].kind == .movie, assets[1].kind == .episode, assets[2].kind == .episode,
              assets[1].seriesKey != nil, assets[1].seriesKey == assets[2].seriesKey,
              assets[1].season == assets[2].season, let previous = assets[1].episode,
              assets[2].episode == previous + 1 else { throw InvalidFixture() }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(accountID, isDirectory: true)
        let catalog = ShareCatalogStore(accountKey: accountID, directory: dir)
        addTeardownBlock {
            guard await catalog.prepareForSuspension(revision: .max) else {
                XCTFail("Could not close the temporary catalog"); return
            }
            try FileManager.default.removeItem(at: dir)
        }
        await catalog.upsert(assets, scanID: 1)
        let context = LocalMediaContext(accountID: account.id, profileID: UUID().uuidString, profileNamespace: nil)
        func reopen() throws -> ShareProvider {
            ShareProvider(session: session, localMediaContext: context, durableLocalStateStore: try .init(secureStore: backing),
                          credentialRevision: account.credentialRevision, sessionFactory: factory, catalogStore: catalog)
        }
        let provider = try reopen()
        let movieID = ShareCatalogID.file(fixture.movie)
        let previousID = ShareCatalogID.file(fixture.previousEpisode)
        let nextID = ShareCatalogID.file(fixture.nextEpisode)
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
        try await LiveWatchProgressTests.dismissDisplayed(
            (combined + resumes + upNext).map { $0.taggingSource(account.id) },
            ids: [movie.id, nextID], provider: provider, accountID: account.id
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
        for entry in entries {
            let reread = try await transport.fileSystem.stat(relativePath: entry.relativePath)
            XCTAssertEqual(reread.size, entry.size)
            XCTAssertEqual(reread.modifiedAt, entry.modifiedAt)
        }
    }
}
