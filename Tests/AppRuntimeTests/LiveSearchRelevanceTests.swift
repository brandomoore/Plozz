import CoreModels
import CoreNetworking
import FeatureSearchCore
import Foundation
import XCTest
@testable import SeerService

extension LiveHomeContentTests {
    func liveBrokerData(_ key: String, path: String) async throws -> Data {
        guard let address = ProcessInfo.processInfo.environment[key] else {
            throw XCTSkip("Set \(key) for dedicated internal accounts.")
        }
        guard let broker = URL(string: address), broker.scheme == "http", broker.host == "127.0.0.1",
              broker.port != nil, broker.user == nil, broker.password == nil, broker.query == nil,
              broker.fragment == nil, broker.pathComponents.count == 2 else { throw AppError.invalidResponse }
        let http = SeerAuthentication.makeHTTPClient()
        var exchange = Endpoint(path: broker.path + "/" + path, redirectPolicy: .doNotFollow)
        exchange.redactsURLForLogging = true
        return try await http.send(exchange, baseURL: broker.deletingLastPathComponent()).0
    }

    @MainActor
    func testLiveSurnameSearchWithSeerrAndVideoServers() async throws {
        let key = "PLOZZ_LIVE_DISCOVER_BROKER"
        let data = try await liveBrokerData(key, path: "seerr")
        struct Viewer: Decodable { let baseURL: URL; let userID: Int; let cookie: String; let permissions: Int }
        let viewer = try JSONDecoder().decode(Viewer.self, from: data)
        guard viewer.userID > 1, viewer.permissions & 2 == 0 else { throw AppError.unauthorized }
        let session = SeerSessionCredential(cookie: viewer.cookie, userID: viewer.userID, name: "Test viewer",
                                            permissions: viewer.permissions, expiresAt: Date().addingTimeInterval(600))
        let profile = Profile(id: "measurement", name: "Internal")
        let service = SeerService(connectionStore: InMemorySeerConnectionStore())
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile], current: { profile })
        try service.saveAccount(.init(baseURL: viewer.baseURL, credential: .session(session),
                                      user: SeerUser(id: viewer.userID, name: "Test viewer")),
                                expectedProfileID: profile.id, expectedRevision: service.connectionRevision)
        var accounts: [ResolvedAccount] = []
        for kind in [ProviderKind.plex, .emby, .jellyfin, .silo] {
            let provider = try await provider(kind, brokerKey: key)
            accounts.append(.init(account: .init(id: "live-\(kind.rawValue)", from: provider.session), provider: provider))
        }
        let query = "Chalamet"
        let catalog = try await service.searchWithPeople(query)
        let actor = try XCTUnwrap(catalog.people.first { $0.name == "Timothée Chalamet" })
        let credits = Set(try XCTUnwrap(catalog.knownForByPerson[actor.id]))
        let creditIDs = Set(catalog.items.filter { credits.contains($0.id) }.compactMap { $0.providerID(.tmdb) })
        XCTAssertFalse(creditIDs.isEmpty)
        for selection in accounts.map({ [$0] }) + [accounts, []] {
            let model = SearchViewModel(accounts: selection, debounceMilliseconds: 0,
                                        seerSearch: { _ in catalog })
            model.query = query
            await model.search()
            let sections = try XCTUnwrap(model.state.value)
            let top = SearchSection.results(in: sections, scope: .topResults)
            let media = SearchSection.results(in: sections, scope: .movies)
            func credited(_ item: MediaItem) -> Bool {
                item.people.contains { $0.name == actor.name } || item.providerID(.tmdb).map(creditIDs.contains) == true
            }
            let firstCredit = top.firstIndex(where: credited)
            let firstOwned = top.firstIndex { $0.hasPlayableLibraryTarget() && credited($0) }
            let available = media.contains { $0.hasPlayableLibraryTarget() && credited($0) }
            let kinds = selection.map(\.provider.kind.rawValue).joined(separator: "+")
            let firstIsKnownFor = top.first?.providerID(.tmdb).map(creditIDs.contains) == true
            let firstExact = top.first.map(LibrarySearchQuery(query).matchesWholeDisplayTitle) ?? false
            print("SurnameLive providers=\(kinds) firstActorCredit=\(firstCredit.map { $0 + 1 } ?? 0) firstOwnedActorCredit=\(firstOwned.map { $0 + 1 } ?? 0) ownedPresent=\(available) firstKnownFor=\(firstIsKnownFor) firstExact=\(firstExact)")
            XCTAssertEqual(firstCredit, 0, "\(kinds): catalog title mentions must not bury the actor's work")
            if !selection.isEmpty {
                XCTAssertTrue(available, "\(kinds): the test library must contain a credited movie")
                XCTAssertEqual(firstOwned, 0, "\(kinds): start with an owned credit")
            }
            XCTAssertTrue(sections.contains { $0.kind == .castAndCrew && $0.people.contains { $0.person.name == actor.name } })
            XCTAssertTrue(media.contains { $0.title.localizedCaseInsensitiveContains(query) && !credited($0) },
                          "Searching by surname must still make literal movie matches accessible")
        }
        let connected = SearchViewModel(accounts: accounts, debounceMilliseconds: 0,
                                       seerSearch: { try await service.searchWithPeople($0) })
        for term in [query, "I Blame Chalamet"] {
            connected.query = term
            await connected.search()
            let top = try XCTUnwrap(connected.state.value?.first?.items.first)
            if term == query {
                XCTAssertTrue(top.hasPlayableLibraryTarget())
                XCTAssertTrue(top.people.contains { $0.name == actor.name } || top.providerID(.tmdb).map(creditIDs.contains) == true)
            } else {
                XCTAssertTrue(LibrarySearchQuery(term).matchesWholeDisplayTitle(top))
            }
        }
    }
}
