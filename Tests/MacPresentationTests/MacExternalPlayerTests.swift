import CoreModels
import FeatureAuthCore
import XCTest
@testable import AppShellMac

@MainActor
final class MacExternalPlayerTests: XCTestCase {
    private let application = URL(fileURLWithPath: "/Applications/Fixture.app")

    private func fixture(_ kind: ProviderKind = .jellyfin) throws -> (MacLibrary, ExternalPlayerSettingsModel, PlaybackRequest, URL) {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "viewer", defaults: defaults)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "server", name: "Server", baseURL: try XCTUnwrap(URL(string: "https://server.invalid")),
                                 provider: kind)
        let login = UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(login).account
        let library = try MacLibrary(account: account, store: store, http: StubHTTPClient(),
                                     profileID: viewer.profileID, viewer: viewer)
        let item = MediaItem(id: "film", title: "Film", kind: .movie, sourceAccountID: account.id)
        let locator = try AuthenticatedHTTPPlaybackLocator(
            provider: kind, accountID: account.id, credentialRevision: account.credentialRevision,
            itemID: item.id, mediaSourceID: "version", deliveryMode: .directFile,
            resource: AuthenticatedHTTPResource(pathBase: .configuredBaseURL, path: "videos/film.mkv")
        )
        let request = PlaybackRequest(item: item, playbackSource: .authenticatedHTTP(locator), startPosition: 82.9,
                                      sourceProvider: kind, sourceFileName: "Film & extras.mkv")
        let url = try XCTUnwrap(URL(string: "https://server.invalid/videos/film.mkv?version=1&value=a+b%26c"))
        return (library, ExternalPlayerSettingsModel(defaults: defaults), request, url)
    }

    func testInfuseReceivesNegotiatedURLAndResumeWithoutRegisteringACallback() async throws {
        for kind in [ProviderKind.jellyfin, .emby, .plex] {
            let (library, model, request, url) = try fixture(kind)
            defer { library.deactivate() }
            library.playback.settings.externalPlayer.player = .infuse
            var opened: URL?
            let launched = try await MacExternalPlayer.launch(
                item: request.item, request: request, url: url, library: library, model: model,
                applicationURL: { $0.player == .infuse ? self.application : nil },
                open: { link, app in
                    XCTAssertEqual(app, self.application)
                    opened = link
                }, isCurrent: { true }
            )
            XCTAssertTrue(launched)
            let link = try XCTUnwrap(opened)
            XCTAssertEqual(link.scheme, "infuse")
            let query = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(query.first { $0.name == "url" }?.value, url.absoluteString)
            XCTAssertEqual(query.first { $0.name == "position" }?.value, "82")
            XCTAssertEqual(query.first { $0.name == "filename" }?.value, "Film & extras.mkv")
            XCTAssertFalse(query.contains { $0.name.hasPrefix("x-") })
        }
    }

    func testOnePlayOverrideTargetsDesktopVLCWithoutChangingTheDefault() async throws {
        let (library, model, request, url) = try fixture()
        defer { library.deactivate() }
        model.settings.player = .infuse
        let launched = try await MacExternalPlayer.launch(
            item: request.item.requestingExternalPlayer(.vlc), request: request, url: url, library: library, model: model,
            applicationURL: { $0.player == .vlc ? self.application : nil },
            open: { link, app in
                XCTAssertEqual(link, url)
                XCTAssertEqual(app, self.application)
            }, isCurrent: { true }
        )
        XCTAssertTrue(launched)
        XCTAssertEqual(model.settings.player, .infuse)
    }

    func testCustomPlayWithUsesOneEncodedValueWithoutCallbacksOrChangingTheDefault() async throws {
        let (library, model, request, url) = try fixture(.plex)
        defer { library.deactivate() }
        let template = "fixture-player://play?source={url}&mode=video"
        model.settings = .init(player: .builtIn, customURLTemplate: template)
        var opened: URL?
        let launched = try await MacExternalPlayer.launch(
            item: request.item.requestingExternalPlayer(.custom), request: request, url: url, library: library, model: model,
            applicationURL: { choice in
                XCTAssertEqual(choice.player, .custom)
                XCTAssertEqual(MacExternalPlayer.customSchemeURL(choice.customURLTemplate)?.absoluteString, "fixture-player://")
                return self.application
            },
            open: { link, app in
                XCTAssertEqual(app, self.application)
                opened = link
            }, isCurrent: { true }
        )
        XCTAssertTrue(launched)
        let link = try XCTUnwrap(opened)
        XCTAssertEqual(link.scheme, "fixture-player")
        XCTAssertFalse(link.absoluteString.contains("+"))
        let query = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(query, [.init(name: "source", value: url.absoluteString), .init(name: "mode", value: "video")])
        XCTAssertEqual(model.settings.player, .builtIn)
        XCTAssertEqual(model.settings.customURLTemplate, template)
    }

    func testCustomTemplateRejectsInvalidLinksAndFallsBackIfItsHandlerDisappears() async throws {
        let (library, model, request, url) = try fixture(.emby)
        defer { library.deactivate() }
        let template = "fixture-player://play?source={url}"
        for invalid in ["https://example.invalid/?url={url}", "plozz://play/{url}", template + "&again={url}"] {
            model.settings = .init(player: .custom, customURLTemplate: invalid)
            let launched = try await MacExternalPlayer.launch(
                item: request.item, request: request, url: url, library: library, model: model,
                applicationURL: { _ in XCTFail("Invalid template reached app lookup"); return nil },
                open: { _, _ in XCTFail("Invalid URL opened") }, isCurrent: { true }
            )
            XCTAssertFalse(launched)
        }
        model.settings = .init(player: .custom, customURLTemplate: template)
        XCTAssertEqual(MacExternalPlayer.playWithOptions(model.settings, applicationURL: { _ in nil }), [.builtIn])
        var attempts = 0
        for installed in [false, true] {
            let launched = try await MacExternalPlayer.launch(
                item: request.item, request: request, url: url, library: library, model: model,
                applicationURL: { _ in installed ? self.application : nil },
                open: { _, _ in attempts += 1; throw ExternalPlayerError.unavailable }, isCurrent: { true }
            )
            XCTAssertFalse(launched)
            XCTAssertEqual(model.settings, .init(player: .custom, customURLTemplate: template))
        }
        XCTAssertEqual(attempts, 1)
    }

    func testOnlyDirectManagedVideoFromTheSelectedAccountCanLeavePlozz() throws {
        let (library, _, request, url) = try fixture()
        defer { library.deactivate() }
        var anotherLogin = library.account
        anotherLogin.credentialRevision = CredentialRevision()
        XCTAssertFalse(MacExternalPlayer.supports(request.item, request: request, account: anotherLogin))
        var wrongAccount = request.item
        wrongAccount.sourceAccountID = "other"
        XCTAssertFalse(MacExternalPlayer.supports(wrongAccount, request: request, account: library.account))
        let unsupported: [(inout PlaybackRequest) -> Void] = [
            { $0.isTranscoding = true },
            { $0.deliveryMode = .remux },
            { $0.externalAudioURL = url },
            { $0.item.isTrailer = true },
            { $0.item.locallyValidatedPlayableSource = false },
            { $0.suppressOrdinaryWatchReporting = true },
            { $0.streamingOptions = .init(quality: .hd720) },
            { $0.playbackSource = nil; $0.streamURL = url }
        ]
        for update in unsupported {
            var candidate = request
            update(&candidate)
            XCTAssertFalse(MacExternalPlayer.supports(request.item, request: candidate, account: library.account))
        }
    }

    func testUnsafeLinksAndFailedOpensFallBackWithoutLaunchingAnotherApplication() async throws {
        let (library, model, request, url) = try fixture()
        defer { library.deactivate() }
        model.settings.player = .vlc
        var opens = 0
        for candidate in [URL(fileURLWithPath: "/private/video"), try XCTUnwrap(URL(string: "http://127.0.0.1/video")), url] {
            let launched = try await MacExternalPlayer.launch(
                item: request.item, request: request, url: candidate, library: library, model: model,
                applicationURL: { _ in self.application },
                open: { link, _ in
                    opens += 1
                    XCTAssertEqual(link, url)
                    throw ExternalPlayerError.unavailable
                }, isCurrent: { true }
            )
            XCTAssertFalse(launched)
        }
        XCTAssertEqual(opens, 1)
    }

    func testViewerChangeDuringFailedOpenCancelsInsteadOfStartingBuiltInPlayback() async throws {
        let (library, model, request, url) = try fixture()
        defer { library.deactivate() }
        for player in [ExternalPlayer.infuse, .custom] {
            model.settings = .init(player: player, customURLTemplate: "fixture-player://play?source={url}")
            var current = true
            do {
                _ = try await MacExternalPlayer.launch(
                    item: request.item, request: request, url: url, library: library, model: model,
                    applicationURL: { _ in self.application },
                    open: { _, _ in
                        current = false
                        throw ExternalPlayerError.unavailable
                    }, isCurrent: { current }
                )
                XCTFail("An obsolete request must not start another player.")
            } catch is CancellationError {}
        }
    }
}
