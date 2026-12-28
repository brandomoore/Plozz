import XCTest

/// Opt-in local integration checks. The loopback helper reads the private registry
/// and approves Quick Connect without exposing credentials to XCTest or attachments.
@MainActor
final class LiveMobileServerOnboardingTests: XCTestCase {
    private struct Connection: Decodable {
        let baseURL: String
        let username: String
    }

    override func setUp() {
        continueAfterFailure = false
    }

    func testLiveEmbyConnectIssuesCodeBeforeChoosingServerAndBackKeepsLocalSignIn() throws {
        guard ProcessInfo.processInfo.environment["PLOZZ_LIVE_EMBY_CONNECT"] == "1" else {
            throw XCTSkip("Opt in to contacting Emby Connect.")
        }
        let app = launch()
        defer { app.terminate() }
        app.buttons["add-server-provider-emby"].tap()
        app.buttons["emby-connect-sign-in"].tap()
        let code = app.staticTexts["connection-code"]
        XCTAssertTrue(code.waitForExistence(timeout: 20))
        XCTAssertFalse(code.label.isEmpty)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.textFields["add-server-address"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["onboarding-completed"].exists)
    }

    func testApprovedEmbyConnectAddsExpectedServer() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["PLOZZ_LIVE_EMBY_CONNECT_APPROVAL"] == "1",
              let id = env["PLOZZ_LIVE_EMBY_DISCOVERY_ID"], !id.isEmpty,
              let user = env["PLOZZ_TEST_EMBY_USER"], !user.isEmpty else {
            throw XCTSkip("Requires an authorized linked test account to approve the simulator's code on Emby's site.")
        }
        let app = launch()
        defer { app.terminate() }
        app.buttons["add-server-provider-emby"].tap()
        app.buttons["emby-connect-sign-in"].tap()
        XCTAssertTrue(app.staticTexts["connection-code"].waitForExistence(timeout: 20))
        let server = app.buttons["emby-connect-server-\(id)"]
        XCTAssertTrue(server.waitForExistence(timeout: 180), "Awaiting approval from the linked test account.")
        server.tap()
        let completed = app.staticTexts["onboarding-completed"]
        XCTAssertTrue(completed.waitForExistence(timeout: 30))
        XCTAssertEqual(completed.label, "Added: emby:\(user)")
    }

    func testLiveEmbyDiscoveryOpensCredentialEntry() throws {
        guard let id = ProcessInfo.processInfo.environment["PLOZZ_LIVE_EMBY_DISCOVERY_ID"], !id.isEmpty else {
            throw XCTSkip("Set PLOZZ_LIVE_EMBY_DISCOVERY_ID to an advertised internal test server's public ID.")
        }
        let app = launch()
        defer { app.terminate() }
        app.buttons["add-server-provider-emby"].tap()
        let row = app.buttons["discovered-server-\(id)"]
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        row.tap()
        XCTAssertTrue(app.textFields["server-sign-in-username"].waitForExistence(timeout: 12))
    }

    func testLiveEmbyPasswordlessSignIn() async throws {
        let environment = ProcessInfo.processInfo.environment
        let connection: Connection
        if let address = environment["PLOZZ_TEST_EMBY_URL"], let user = environment["PLOZZ_TEST_EMBY_USER"] {
            connection = Connection(baseURL: address, username: user)
        } else {
            connection = try await self.connection("emby", helper: helperURL())
        }
        let app = launch()
        defer { app.terminate() }
        open("emby", connection: connection, app: app)
        let username = app.textFields["server-sign-in-username"]
        XCTAssertTrue(username.waitForExistence(timeout: 20))
        username.tap()
        username.typeText(connection.username)
        app.buttons["server-sign-in-submit"].tap()
        assertPersisted("emby", connection: connection, app: app)
    }

    func testLiveJellyfinQuickConnectSignIn() async throws {
        let helper = try helperURL()
        let connection = try await connection("jellyfin", helper: helper)
        let app = launch()
        defer { app.terminate() }
        open("jellyfin", connection: connection, app: app)
        let code = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "^[0-9]{6}$")).firstMatch
        XCTAssertTrue(code.waitForExistence(timeout: 20))
        var request = URLRequest(url: helper.appendingPathComponent("approve-jellyfin"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["code": code.label])
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "Live Quick Connect approval failed")
        assertPersisted("jellyfin", connection: connection, app: app)
    }

    private func helperURL() throws -> URL {
        guard let value = ProcessInfo.processInfo.environment["PLOZZ_ONBOARDING_LIVE_HELPER"],
              let url = URL(string: value), url.host == "127.0.0.1" else {
            throw XCTSkip("Set PLOZZ_ONBOARDING_LIVE_HELPER to an authorized local test helper.")
        }
        return url
    }

    private func connection(_ provider: String, helper: URL) async throws -> Connection {
        let (data, response) = try await URLSession.shared.data(
            from: helper.appendingPathComponent("connection/\(provider)")
        )
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(Connection.self, from: data)
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--onboarding-page=live"]
        app.launch()
        return app
    }

    private func open(_ provider: String, connection: Connection, app: XCUIApplication) {
        app.buttons["add-server-provider-\(provider)"].tap()
        let address = app.textFields["add-server-address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        address.tap()
        address.typeText(connection.baseURL + "\n")
    }

    private func assertPersisted(_ provider: String, connection: Connection, app: XCUIApplication) {
        let completed = app.staticTexts["onboarding-completed"]
        XCTAssertTrue(completed.waitForExistence(timeout: 30))
        XCTAssertEqual(completed.label, "Added: \(provider):\(connection.username)")
    }
}
