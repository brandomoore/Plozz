import CoreModels
import Foundation
import XCTest
@testable import FeatureLiveTVCore

/// Opening Live TV publishes the saved lineup, then asks the provider for its lineup. An unchanged one (same committed
/// revision) is not read, mapped and published a second time; anything that would change the rows still is.
@MainActor
final class LiveTVUnchangedLineupTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let server = LiveTVServerSource(id: "server", name: "IPTV", accountID: "account")
    private var authorizationID = "profile-one"
    private var authorized = true

    private func imports(_ provider: RevisionProvider) -> LiveTVImportModel {
        LiveTVImportModel(
            configuration: .init(servers: [server]),
            serverProviderResolver: { [unowned self] account in
                authorized ? LiveTVAuthorizedServerProvider(
                    accountID: account, authorizationID: authorizationID, kind: .iptv, provider: provider,
                    viewerScopeID: "viewer") : nil
            })
    }

    /// Opened as Live TV opens: the saved lineup first, then the provider's.
    private func opened(_ provider: RevisionProvider) async -> (LiveTVImportModel, LiveTVModel) {
        let imports = imports(provider)
        let model = LiveTVModel(now: now, channels: [])
        await imports.restoreCachedServerCatalogs(into: model)
        await imports.reload(into: model, forceServerRefresh: false)
        return (imports, model)
    }

    func testUnchangedLineupIsNotReadAgain() async {
        let provider = RevisionProvider()
        let (imports, model) = await opened(provider)
        await imports.reload(into: model, forceServerRefresh: false)

        let reads = await provider.lineupReads
        XCTAssertEqual(reads, 0, "the saved lineup already published is the provider's")
        XCTAssertEqual(model.channels.map(\.name), ["One", "Two"], "rows are named without their region prefix")
        XCTAssertEqual(imports.serverSources.first?.phase, .loaded)
        XCTAssertEqual(imports.serverSources.first?.channelCount, 2)
    }

    func testLineupWithoutARevisionIsStillRead() async {
        let provider = RevisionProvider(revision: nil)
        _ = await opened(provider)
        let reads = await provider.lineupReads
        XCTAssertEqual(reads, 1)
    }

    func testChangedLineupForcedRefreshNewAuthorizationAndNewMyChannelsAreRead() async {
        let provider = RevisionProvider()
        let (imports, model) = await opened(provider)

        await provider.commit("two", names: ["CA: One", "CA: Three"])
        await imports.reload(into: model, forceServerRefresh: false)
        var reads = await provider.lineupReads
        XCTAssertEqual(reads, 1, "a new revision")
        XCTAssertEqual(model.channels.map(\.name), ["One", "Three"])

        await imports.reload(into: model, forceServerRefresh: true)
        reads = await provider.lineupReads
        XCTAssertEqual(reads, 2, "a forced refresh")

        authorizationID = "profile-two"
        await imports.reload(into: model, forceServerRefresh: false)
        reads = await provider.lineupReads
        XCTAssertEqual(reads, 3, "another authorization")

        imports.lineupState = .canadaUSAndUK()
        await imports.reload(into: model, forceServerRefresh: false)
        reads = await provider.lineupReads
        XCTAssertEqual(reads, 4, "My Channels changed")
        await imports.reload(into: model, forceServerRefresh: false)
        reads = await provider.lineupReads
        XCTAssertEqual(reads, 4)
    }

    func testCancelledOrUnauthorizedRevisionReadPublishesNothing() async {
        for boundary in ["cancelled", "unauthorized"] {
            authorized = true
            let provider = RevisionProvider()
            let (imports, model) = await opened(provider)
            await provider.commit("two", names: ["CA: Three"])
            let started = expectation(description: boundary)
            await provider.holdNextRevision(started)
            let reload = Task { await imports.reload(into: model, forceServerRefresh: false) }
            await fulfillment(of: [started], timeout: 5)
            if boundary == "cancelled" { reload.cancel() } else { authorized = false }
            await provider.release()
            _ = await reload.value
            let reads = await provider.lineupReads
            XCTAssertEqual(reads, 0, boundary)
            XCTAssertFalse(model.channels.contains { $0.name == "Three" }, boundary)
            if boundary == "unauthorized" { XCTAssertTrue(model.channels.isEmpty) }
        }
    }
}

private actor RevisionProvider: ServerLiveTVProviding {
    private var revision: String?
    private var names = ["CA: One", "DE: Two"]
    private(set) var lineupReads = 0
    private var held: XCTestExpectation?
    private var continuation: CheckedContinuation<Void, Never>?

    init(revision: String? = "one") { self.revision = revision }

    func commit(_ revision: String, names: [String]) {
        self.revision = revision
        self.names = names
    }

    func holdNextRevision(_ started: XCTestExpectation) { held = started }
    func release() {
        continuation?.resume()
        continuation = nil
    }

    private var channels: [ServerLiveTVChannel] {
        names.map { ServerLiveTVChannel(id: $0, name: $0) }
    }

    func liveTVLineupRevision() async throws -> String? {
        if let started = held {
            held = nil
            await withCheckedContinuation {
                continuation = $0
                started.fulfill()
            }
        }
        return revision
    }

    func liveTVAvailability() async throws -> ServerLiveTVAvailability {
        ServerLiveTVAvailability(status: .available, channelCount: names.count)
    }

    func liveTVChannels() async throws -> [ServerLiveTVChannel] {
        lineupReads += 1
        return channels
    }

    func cachedLiveTVCatalog() async throws -> ServerLiveTVCatalogSnapshot? {
        .init(channels: channels, supportsGuide: false)
    }

    func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] { [] }

    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease {
        throw ServerLiveTVError.unsupportedPlaybackMode
    }
}
