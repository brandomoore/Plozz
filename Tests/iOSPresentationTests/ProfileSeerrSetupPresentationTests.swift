#if os(iOS)
import CoreModels
import CoreNetworking
import CoreUI
import SeerService
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import FeatureSettings

@MainActor
final class ProfileSeerrSetupPresentationTests: XCTestCase {
    func testConnectedSetupKeepsPageGuttersAndOnlyShowsSavedAccounts() async throws {
        for size in [CGSize(width: 390, height: 844), CGSize(width: 320, height: 568),
                     CGSize(width: 768, height: 1024), CGSize(width: 844, height: 390)] {
            try await render(size: size) { window, scroll, _ in
                let image = try self.capture(window)
                self.attach(image, name: "Seerr connected \(Int(size.width))x\(Int(size.height))")
                let text = try self.recognize(image, size: size)
                let title = try XCTUnwrap(text.first { $0.text.localizedCaseInsensitiveContains("Seerr") })
                XCTAssertTrue(text.contains { $0.text == "Home" })
                XCTAssertGreaterThanOrEqual(title.frame.minX, 20)
                XCTAssertLessThanOrEqual(title.frame.maxX, size.width - 23)
                XCTAssertFalse(title.text.contains("—"))
                XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
                XCTAssertTrue(text.contains { $0.text.contains("Alex") })
                let account = try XCTUnwrap(text.first { $0.text.contains("Alex") })
                try self.assertPanelGutters(image, rowY: account.frame.midY)
                XCTAssertFalse(text.contains { $0.text == "Sam" })
                XCTAssertFalse(text.contains { $0.text.contains("Choose whose") })
                XCTAssertFalse(text.contains { ["Add account", "Movie server", "Movie quality", "TV quality"].contains($0.text) })
                try await self.scrollToBottom(scroll, window: window)
                let bottom = try self.capture(window)
                self.attach(bottom, name: "Seerr actions \(Int(size.width))x\(Int(size.height))")
                let bottomText = try self.recognize(bottom, size: size)
                XCTAssertTrue(bottomText.contains { $0.text == "Continue" })
                for line in bottomText {
                    XCTAssertGreaterThanOrEqual(line.frame.minX, 20, line.text)
                    XCTAssertLessThanOrEqual(line.frame.maxX, size.width - 23, line.text)
                }
            }
        }
    }

    func testLongNamesAndAccessibilityTextStayScrollableWithoutHorizontalOverflow() async throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            try await render(
                size: .init(width: 390, height: 844), typeSize: .accessibility3,
                direction: direction, longNames: true
            ) { window, scroll, _ in
                XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
                XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
                self.attach(try self.capture(window), name: "Seerr large text top \(direction)")
                try await self.scrollToBottom(scroll, window: window)
                let image = try self.capture(window)
                self.attach(image, name: "Seerr large text actions \(direction)")
                let text = try self.recognize(image, size: window.bounds.size)
                XCTAssertTrue(text.contains { $0.text == "Continue" })
                XCTAssertFalse(text.contains { $0.text.contains("…") })
                for line in text {
                    XCTAssertGreaterThanOrEqual(line.frame.minX, 23, line.text)
                    XCTAssertLessThanOrEqual(line.frame.maxX, 367, line.text)
                }
            }
        }
    }

    func testDisconnectedAndFailedConnectionsKeepAnExplicitRecoveryPath() async throws {
        for state in [SeerrSetupHTTP.State.unconfigured, .differentProfile, .failed] {
            try await render(size: .init(width: 390, height: 844), state: state) { window, scroll, _ in
                let image = try self.capture(window)
                self.attach(image, name: "Seerr \(state)")
                let text = try self.recognize(image, size: window.bounds.size)
                let expected: String
                switch state {
                case .unconfigured: expected = "Set up manually"
                case .differentProfile: expected = "Switch to this profile"
                case .failed: expected = "Try again"
                case .connected: expected = "Alex"
                }
                XCTAssertTrue(text.contains { $0.text.localizedCaseInsensitiveContains(expected) })
                XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
                for line in text {
                    XCTAssertGreaterThanOrEqual(line.frame.minX, 23, line.text)
                    XCTAssertLessThanOrEqual(line.frame.maxX, 367, line.text)
                }
            }
        }
    }

    private func addSecondAccount(_ service: SeerService) async throws {
        let url = try XCTUnwrap(service.profileConnections.selected?.baseURL)
        let account = try await service.authentication(url).password(username: "Passwordless", password: "", local: false)
        try service.saveAccount(account, expectedProfileID: XCTUnwrap(service.activeProfileID),
                                expectedRevision: service.connectionRevision)
    }

    func testRequestAccountChoiceCanPresentAboveAnExistingDetailSheet() async throws {
        for (language, style) in [("en", UIModalPresentationStyle.automatic), ("fr", .automatic), ("en", .fullScreen)] {
            let locale = Locale(identifier: language)
            try await render(size: .init(width: 390, height: 844), locale: locale) { window, _, service in
                let root = try XCTUnwrap(window.rootViewController)
                let trigger = RequestTrigger()
                let sheet = UIHostingController(rootView: Group {
                    if style == .fullScreen {
                        Color.black
                            .overlay(alignment: .topTrailing) { self.requestButton(service, trigger: trigger) }
                            .seerRequestDestination(service)
                    } else {
                        Text("Title details")
                    }
                }.environment(\.locale, locale))
                sheet.modalPresentationStyle = style
                root.present(sheet, animated: false)
                defer { sheet.dismiss(animated: false) }
                try await Task.sleep(for: .milliseconds(150))
                try await self.addSecondAccount(service)
                let request: Task<SeerRequestOutcome, Never>
                if style == .fullScreen {
                    try XCTUnwrap(trigger.press)()
                    request = try XCTUnwrap(trigger.request)
                } else {
                    request = Task { await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie)) }
                }
                defer { request.cancel(); service.chooseDestination(nil) }
                let deadline = ContinuousClock.now + .seconds(3)
                while sheet.presentedViewController == nil, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
                let host = try XCTUnwrap(sheet.presentedViewController as? UIHostingController<SeerChoicePopover>,
                                          "Request choice must appear above the detail sheet or full-screen player")
                if style == .fullScreen {
                    let source = try XCTUnwrap(host.popoverPresentationController?.sourceView)
                    XCTAssertTrue(source.isDescendant(of: sheet.view))
                    XCTAssertEqual(source.bounds.size, CGSize(width: 160, height: 48))
                }
                let choice = host.rootView.step
                XCTAssertEqual(String(localized: choice.heading), String(localized: LocalizedStringResource("Request as", locale: locale)))
                if language == "fr" { XCTAssertNotEqual(String(localized: choice.heading), "Request as") }
                XCTAssertEqual(choice.options.count, 2)
                XCTAssertTrue(choice.options.first?.label.contains("Alex") == true)
                service.chooseDestination(nil)
                let outcome = await request.value
                XCTAssertEqual(outcome, .failure(.cancelled))
            }
        }
    }

    func testQualityPickerFollowsAccountChoiceWithOnlyProfileNames() async throws {
        let trigger = RequestTrigger()
        try await render(size: .init(width: 390, height: 844), trigger: trigger) { window, _, service in
            let root = try XCTUnwrap(window.rootViewController)
            let accountID = try XCTUnwrap(service.profileConnections.defaultID)
            try await self.addSecondAccount(service)
            try XCTUnwrap(trigger.press)()
            let request = try XCTUnwrap(trigger.request)
            defer { request.cancel(); service.chooseDestination(nil) }
            let deadline = ContinuousClock.now + .seconds(5)
            while root.presentedViewController == nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let account = try XCTUnwrap(root.presentedViewController as? UIHostingController<SeerChoicePopover>)
            XCTAssertEqual(String(localized: account.rootView.step.heading), "Request as")
            if !UIAccessibility.isReduceMotionEnabled {
                XCTAssertTrue(account.transitionCoordinator?.isAnimated == true)
            }
            let source = try XCTUnwrap(account.popoverPresentationController?.sourceView)
            XCTAssertEqual(source.bounds.width, 160, accuracy: 1)
            XCTAssertEqual(source.bounds.height, 48, accuracy: 1)
            XCTAssertLessThan(source.convert(source.bounds, to: window).midY, window.bounds.midY)
            @MainActor func advance(_ id: UUID) async throws -> SeerChoiceStep {
                let previous = account.rootView.step.id
                service.chooseDestination(id)
                while account.rootView.step.id == previous, ContinuousClock.now < deadline {
                    XCTAssertTrue(root.presentedViewController === account)
                    XCTAssertFalse(account.isBeingDismissed)
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTAssertNotEqual(previous, account.rootView.step.id)
                XCTAssertTrue(root.presentedViewController === account)
                XCTAssertTrue(account.popoverPresentationController?.sourceView === source)
                return account.rootView.step
            }
            let introduction = try await advance(accountID)
            XCTAssertEqual(String(localized: introduction.heading), "How should the server and quality be selected for movies?")
            XCTAssertEqual(introduction.options.map(\.label), ["Ask every time", "Use Seerr default", "Choose a default"])
            let server = try await advance(XCTUnwrap(service.pendingIntroduction?.ask))
            XCTAssertEqual(String(localized: server.heading), "Choose a server")
            XCTAssertEqual(server.options.map(\.label), ["Main", "Archive"])
            let quality = try await advance(XCTUnwrap(server.options.first?.id))
            XCTAssertEqual(String(localized: quality.heading), "Request quality")
            XCTAssertNil(quality.detail)
            XCTAssertEqual(quality.options.map(\.label), ["720p", "1080p"])
            try await Task.sleep(for: .milliseconds(450))
            let image = try self.capture(window)
            self.attach(image, name: "Seerr quality step")
            let visible = try self.recognize(image, size: window.bounds.size).map(\.text).joined(separator: " ")
            XCTAssertTrue(visible.contains("720p") && visible.contains("1080p"), visible)
            XCTAssertFalse(visible.contains("Cancel"), visible)
            service.chooseDestination(nil)
            let outcome = await request.value
            XCTAssertEqual(outcome, .failure(.cancelled))
        }
    }

    func testPreparedRequestPreferencesAppearOnFirstSettingsFrame() async throws {
        try await render(size: .init(width: 390, height: 844)) { window, _, service in
            await service.prepareRequestSettings()
            let host = UIHostingController(rootView: SeerConnectionsView(seer: service)
                .environment(\.locale, Locale(identifier: "en"))
                .environment(\.themePalette, .dark)
                .environment(\.colorScheme, .dark)
                .tint(ThemePalette.dark.primaryText))
            window.rootViewController = host
            window.layoutIfNeeded()
            let image = try self.capture(window)
            self.attach(image, name: "Seerr settings first frame")
            let visible = try self.recognize(image, size: window.bounds.size).map(\.text).joined(separator: " ")
            XCTAssertTrue(visible.contains("Movie server") && visible.contains("Movie quality"), visible)
        }
    }

    private final class RequestTrigger {
        var press: (() -> Void)?
        var request: Task<SeerRequestOutcome, Never>?
    }

    private func requestButton(_ service: SeerService, trigger: RequestTrigger) -> some View {
        MediaRequestButton(isSubmitting: false) {
            trigger.request = Task {
                await service.request(MediaItem(id: "seer:movie:17", title: "Fixture", kind: .movie))
            }
        } label: { _ in
            Text("Request").frame(width: 160, height: 48)
        }
        .buttonStyle(TriggerStyle(trigger: trigger))
    }

    private struct TriggerStyle: PrimitiveButtonStyle {
        let trigger: RequestTrigger

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onAppear { trigger.press = { configuration.trigger() } }
                .onDisappear { trigger.press = nil }
        }
    }

    func testDiscoveryPreselectsTheAccountWithoutMovingControlsOrOpeningAForm() async throws {
        var scans = 0
        var continuation: AsyncStream<DiscoveredSeerServer>.Continuation?
        let discovered = URL(string: "https://nearby.example")!
        try await render(size: .init(width: 390, height: 844), state: .unconfigured, configure: { service in
            service.discoverServers = { _ in
                scans += 1
                return AsyncStream { continuation = $0 }
            }
            service.loginOptions = {
                [.init(id: "alex", name: "Alex", mediaServerType: 2, authenticate: { _ in throw AppError.unauthorized })]
            }
        }) { window, _, service in
            defer { continuation?.finish() }
            XCTAssertEqual(scans, 1)
            XCTAssertNotNil(UIImage(named: "SeerrIcon"), "The shared server logo must be bundled on iOS too")
            let before = try self.recognize(self.capture(window), size: window.bounds.size)
            self.attach(try self.capture(window), name: "Seerr detecting server")
            let continueBefore = try XCTUnwrap(before.first { $0.text == "Continue" })
            XCTAssertEqual(self.activityIndicators(in: window).filter(\.isAnimating).count, 1)
            XCTAssertFalse(before.contains { $0.text.contains("Checking sign-in options") })
            XCTAssertFalse(before.contains { $0.text.localizedCaseInsensitiveContains("Detected") })
            XCTAssertTrue(before.contains { $0.text == "Set up manually" })
            continuation?.yield(.init(baseURL: discovered, version: "1"))
            try await Task.sleep(for: .milliseconds(150))
            window.layoutIfNeeded()
            let text = try self.recognize(self.capture(window), size: window.bounds.size)
            self.attach(try self.capture(window), name: "Seerr suggested account")
            let continueAfter = try XCTUnwrap(text.first { $0.text == "Continue as Alex" },
                                            "A usable server must be ready while the remaining scan is still suspended")
            XCTAssertEqual(continueBefore.frame.minY, continueAfter.frame.minY, accuracy: 2)
            XCTAssertTrue(text.contains { $0.text.contains("nearby.example") })
            XCTAssertTrue(text.contains { $0.text.localizedCaseInsensitiveCompare("Detected server") == .orderedSame })
            XCTAssertGreaterThanOrEqual(text.filter { $0.text == "Seerr" }.count, 2,
                                       "The detected server must retain the shared named server row")
            XCTAssertTrue(self.textFields(in: window).isEmpty)
            XCTAssertEqual(self.activityIndicators(in: window).filter(\.isAnimating).count, 0)
            XCTAssertNil(service.profileConnections.setupServer)
            XCTAssertFalse(text.contains { $0.text.contains("Find on local network") })
            XCTAssertTrue(text.contains { $0.text == "Set up manually" })
            XCTAssertFalse(service.isConfigured, "Finding a server must not authenticate or save an account")
        }
    }

    func testLateDiscoveryCannotReplaceTypedAddressOrCrossProfiles() async throws {
        for switchProfile in [false, true] {
            var continuation: AsyncStream<DiscoveredSeerServer>.Continuation?
            try await render(size: .init(width: 390, height: 844), state: .unconfigured, manualForm: true, configure: { service in
                service.discoverServers = { _ in
                    AsyncStream { continuation = $0 }
                }
            }) { window, _, service in
                defer { continuation?.finish() }
                let field = try XCTUnwrap(self.textFields(in: window).first)
                if switchProfile {
                    let other = Profile(id: "replacement", name: "Replacement")
                    service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [other], current: { other })
                } else {
                    field.text = "https://typed.example"
                    field.sendActions(for: .editingChanged)
                }
                try await Task.sleep(for: .milliseconds(50))
                continuation?.yield(.init(baseURL: URL(string: "https://late.example")!, version: "1"))
                continuation?.finish()
                try await Task.sleep(for: .milliseconds(100))
                if !switchProfile { XCTAssertEqual(field.text, "https://typed.example") }
                let text = try self.recognize(self.capture(window), size: window.bounds.size)
                XCTAssertFalse(text.contains { $0.text.contains("late.example") })
                XCTAssertFalse(service.isConfigured)
            }
        }
    }

    func testDiscoveryChoicesUseNamedRowsSeparateFromManualEntry() async throws {
        let candidates = [URL(string: "http://192.168.1.9:5055")!, URL(string: "http://192.168.1.10:5055")!]
        for count in 1...candidates.count {
            let urls = Array(candidates.prefix(count))
            try await render(size: .init(width: 768, height: 1024), state: .unconfigured, manualForm: true, configure: { service in
                service.discoverServers = { _ in
                    AsyncStream {
                        for url in urls { $0.yield(.init(baseURL: url, version: "3.5.2")) }
                        $0.finish()
                    }
                }
            }) { window, scroll, service in
                let deadline = ContinuousClock.now + .seconds(3)
                while (service.setupDiscovery.isSearching || service.setupDiscovery.servers.count != count),
                      ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTAssertEqual(service.setupDiscovery.servers.count, count)
                XCTAssertFalse(service.setupDiscovery.isSearching)
                try await Task.sleep(for: .milliseconds(50))
                window.layoutIfNeeded()
                let text = try self.recognize(self.capture(window), size: window.bounds.size)
                let addresses = text.filter { line in urls.contains { line.text.contains($0.host!) } }
                XCTAssertEqual(addresses.count, count)
                let title = count == 1 ? "Detected server" : "Detected servers"
                XCTAssertTrue(text.contains { $0.text.localizedCaseInsensitiveCompare(title) == .orderedSame })
                XCTAssertGreaterThanOrEqual(text.filter { $0.text == "Seerr" }.count, count + 1)
                let entry = try XCTUnwrap(self.textFields(in: window).first)
                let entryFrame = entry.convert(entry.bounds, to: window)
                XCTAssertTrue(addresses.allSatisfy { $0.frame.maxY < entryFrame.minY },
                              "Discovered servers belong above the separate manual address field")
                XCTAssertTrue(text.contains { $0.text.localizedCaseInsensitiveCompare("Scan Again") == .orderedSame },
                              text.map(\.text).joined(separator: " | "))
                XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
                XCTAssertFalse(service.isConfigured)
            }
        }
    }

    func testPluginSuggestionPreselectsWithoutAuthenticatingOrOpeningAForm() async throws {
        try await render(size: .init(width: 390, height: 844), state: .unconfigured, configure: { service in
            service.suggestedAddresses = { [URL(string: "https://suggested.example")!] }
            service.discoverServers = { _ in
                XCTFail("A supplied address should not start a subnet scan")
                return AsyncStream { $0.finish() }
            }
            service.loginOptions = {
                [.init(id: "alex", name: "Alex", mediaServerType: 2, authenticate: { _ in throw AppError.unauthorized })]
            }
            service.prepareSetup()
            let deadline = ContinuousClock.now + .seconds(3)
            while service.setupDiscovery.isSearching, ContinuousClock.now < deadline { await Task.yield() }
            XCTAssertNotNil(service.setupDiscovery.selected, "Prepare before the Seerr page mounts")
            service.suggestedAddresses = { XCTFail("Page entry must reuse preparation"); return [] }
            service.discoveryMethods = { _ in XCTFail("Page entry must reuse capabilities"); throw AppError.invalidResponse }
        }) { window, _, service in
            let text = try self.recognize(self.capture(window), size: window.bounds.size)
            XCTAssertTrue(text.contains { $0.text.contains("suggested.example") })
            XCTAssertTrue(text.contains { $0.text == "Continue as Alex" })
            XCTAssertTrue(self.textFields(in: window).isEmpty)
            XCTAssertNil(service.profileConnections.setupServer)
            XCTAssertFalse(service.isConfigured)
        }
    }

    func testResumedSetupKeepsTheChosenPlexServerAndOffersItsAccount() async throws {
        let selected = URL(string: "https://plex.example.test:15056/seerr")!
        try await render(size: .init(width: 390, height: 844), state: .unconfigured, serverType: 1, configure: { service in
            try service.rememberSetupServer(selected, expectedProfileID: "fixture")
            service.suggestedAddresses = { XCTFail("Resume must not replace the chosen server"); return [] }
            service.discoverServers = { _ in XCTFail("Resume must not scan again"); return AsyncStream { $0.finish() } }
            let authentication = service.authentication
            service.authentication = { url in
                XCTAssertEqual(url, selected)
                return authentication(url)
            }
            service.loginOptions = {
                [.init(id: "alex", name: "Alex", mediaServerType: 1, authenticate: { _ in throw AppError.unauthorized })]
            }
        }) { window, _, service in
            let deadline = ContinuousClock.now + .seconds(3)
            while service.setupDiscovery.isSearching, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(service.setupDiscovery.selected?.baseURL, selected)
            try await Task.sleep(for: .milliseconds(50))
            window.layoutIfNeeded()
            self.attach(try self.capture(window), name: "Seerr resumed Plex account")
            let text = try self.recognize(self.capture(window), size: window.bounds.size).map(\.text)
            XCTAssertTrue(text.contains { $0.hasSuffix("Continue as Alex") }, text.joined(separator: " | "))
            XCTAssertTrue(text.contains { $0.localizedCaseInsensitiveCompare("Server") == .orderedSame })
            XCTAssertFalse(text.contains { $0.localizedCaseInsensitiveContains("Detected") })
            XCTAssertFalse(text.contains { $0.contains("Jellyfin") })
            XCTAssertFalse(service.isConfigured)
        }
    }

    private func textFields(in view: UIView) -> [UITextField] {
        ((view as? UITextField).map { [$0] } ?? []) + view.subviews.flatMap(textFields)
    }

    private func activityIndicators(in view: UIView) -> [UIActivityIndicatorView] {
        ((view as? UIActivityIndicatorView).map { [$0] } ?? []) + view.subviews.flatMap(activityIndicators)
    }

    func testIncompatibleServerDoesNotOfferTheExistingPlexAccount() async throws {
        try await render(size: .init(width: 390, height: 844), state: .unconfigured, serverType: 2, configure: { service in
            service.suggestedAddresses = { [URL(string: "https://jellyfin-seerr.example")!] }
            service.loginOptions = {
                [.init(id: "plex", name: "Alex", mediaServerType: 1, authenticate: { _ in
                    XCTFail("Detection must never authenticate"); throw AppError.unauthorized
                })]
            }
        }) { window, _, service in
            let text = try self.recognize(self.capture(window), size: window.bounds.size).map(\.text)
            XCTAssertFalse(text.contains("Continue as Alex"))
            XCTAssertTrue(text.contains("Sign in with Jellyfin"))
            XCTAssertFalse(text.contains { $0.contains("Choose a sign-in method") })
            XCTAssertTrue(text.contains("Set up manually"))
            XCTAssertTrue(self.textFields(in: window).isEmpty)
            XCTAssertFalse(service.isConfigured)
        }
    }

    func testEmbyUsernameCanBeSuggestedWithoutClaimingSessionReuse() async throws {
        try await render(size: .init(width: 390, height: 844), state: .unconfigured, serverType: 3, configure: { service in
            service.suggestedAddresses = { [URL(string: "https://emby-seerr.example")!] }
            service.embyUsernames = { ["Emby Alex"] }
        }) { window, _, service in
            let text = try self.recognize(self.capture(window), size: window.bounds.size).map(\.text)
            XCTAssertTrue(text.contains("Continue as Emby Alex"))
            XCTAssertTrue(text.contains("Set up manually"))
            XCTAssertTrue(self.textFields(in: window).isEmpty)
            XCTAssertTrue(service.loginOptions().isEmpty)
            XCTAssertFalse(service.isConfigured)
        }
    }

    func testContinuingWithExistingAccountSavesSettingsConnectionImmediately() async throws {
        var completed = 0
        try await render(
            size: .init(width: 390, height: 844), state: .unconfigured, manualForm: true,
            onConnected: { completed += 1 },
            configure: { service in
                let url = URL(string: "https://requests.example")!
                try service.rememberSetupServer(url, expectedProfileID: "fixture")
                let authentication = service.authentication(url)
                service.loginOptions = {
                    [.init(id: "alex", name: "Alex", mediaServerType: 2) { _ in
                        try await authentication.password(username: "Passwordless", password: "", local: false)
                    }]
                }
            }
        ) { window, _, service in
            XCTAssertTrue(service.profileConnections.connections.isEmpty)
            let address = try XCTUnwrap(self.textFields(in: window).first { $0.keyboardType == .URL })
            address.sendActions(for: .primaryActionTriggered)
            let deadline = ContinuousClock.now + .seconds(3)
            while completed == 0, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(completed, 1, "The first action must save and finish the account editor.")
            XCTAssertEqual(service.profileConnections.connections.count, 1)
            XCTAssertEqual(service.profileConnections.selected?.accountName, "Alex")
            XCTAssertEqual(service.activeProfileID, "fixture")
        }
    }

    func testPasswordlessMediaAccountCanSubmit() async throws {
        try await render(size: .init(width: 768, height: 1024), state: .unconfigured, serverType: 3, manualForm: true, configure: { service in
            try service.rememberSetupServer(URL(string: "https://suggested.example")!, expectedProfileID: "fixture")
        }) { window, _, _ in
            let fields = self.textFields(in: window)
            let username = try XCTUnwrap(fields.first { $0.textContentType == .username })
            let password = try XCTUnwrap(fields.first { $0.isSecureTextEntry })
            username.text = "Passwordless"
            username.sendActions(for: .editingChanged)
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertTrue(password.text?.isEmpty != false)
            password.sendActions(for: .primaryActionTriggered)
            try await Task.sleep(for: .milliseconds(150))
            let text = try self.recognize(self.capture(window), size: window.bounds.size).map(\.text)
            XCTAssertTrue(text.contains("Use this account"), "An empty media password must reach server authentication")
        }
    }

    func testSharedSignInInputsUsePlaceholdersAndComfortableInsets() async throws {
        for size in [CGSize(width: 390, height: 844), CGSize(width: 768, height: 1024)] {
            let metrics = SignInInputMetrics()
            try await render(size: size, state: .unconfigured, inputMetrics: metrics) { window, scroll, _ in
                let image = try self.capture(window)
                self.attach(image, name: "Shared sign-in fields \(Int(size.width))")
                let lines = try self.recognize(image, size: size)
                XCTAssertEqual(lines.filter { $0.text == "Email" }.count, 1)
                XCTAssertEqual(lines.filter { $0.text == "Password" }.count, 1)
                XCTAssertTrue(lines.contains { $0.text == "Movies" })
                XCTAssertFalse(lines.contains { $0.text == "Library name" },
                               "Filled settings inputs should not repeat the field name above the value")
                let fields = self.textFields(in: window)
                let email = try XCTUnwrap(fields.first { $0.textContentType == .emailAddress })
                let password = try XCTUnwrap(fields.first { $0.isSecureTextEntry })
                for (field, frame) in [(email, metrics.email), (password, metrics.password)] {
                    XCTAssertGreaterThanOrEqual(frame.height, 44)
                    let text = try XCTUnwrap(lines.first { $0.text == field.placeholder })
                    XCTAssertGreaterThanOrEqual(text.frame.minY - frame.minY, 8,
                                                "Text must not crowd the rounded row's top edge")
                    XCTAssertGreaterThanOrEqual(frame.maxY - text.frame.maxY, 8,
                                                "Text must not crowd the rounded row's bottom edge")
                }
                email.text = "alex@example.com"
                email.sendActions(for: .editingChanged)
                password.text = "fixture-password"
                password.sendActions(for: .editingChanged)
                try await Task.sleep(for: .milliseconds(50))
                XCTAssertEqual(email.text, "alex@example.com")
                XCTAssertEqual(password.text, "fixture-password")
                XCTAssertTrue(password.isSecureTextEntry)
                XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
            }
        }
    }

    func testSupportedSignInMethodsAreVisibleWithoutOpeningAMenu() async throws {
        for (serverType, expected) in [(1, "Use another Plex account"), (2, "Enter username and password"), (3, "Emby account")] {
            let size = serverType == 2 ? CGSize(width: 390, height: 844) : CGSize(width: 768, height: 1024)
            try await render(size: size, state: .unconfigured, serverType: serverType, manualForm: true, configure: { service in
                try service.rememberSetupServer(URL(string: "https://suggested.example")!, expectedProfileID: "fixture")
                service.loginOptions = {
                    guard serverType != 3 else { return [] }
                    return [.init(id: "alex", name: "Alex", mediaServerType: serverType, authenticate: { _ in throw AppError.unauthorized })]
                }
            }) { window, _, service in
                let lines = try self.recognize(self.capture(window), size: window.bounds.size)
                let text = lines.map(\.text)
                XCTAssertEqual(text.contains { $0.hasSuffix("Continue as Alex") }, serverType != 3)
                XCTAssertTrue(text.contains { $0.localizedCaseInsensitiveCompare(expected) == .orderedSame })
                XCTAssertTrue(text.contains("Seerr account"))
                XCTAssertTrue(text.contains("Use API key"))
                XCTAssertFalse(text.contains("Other sign-in options"))
                XCTAssertFalse(text.contains("Change"))
                XCTAssertTrue(text.contains { $0.localizedCaseInsensitiveCompare("Seerr server address") == .orderedSame })
                XCTAssertEqual(self.textFields(in: window).filter { $0.keyboardType == .URL }.count, 1)
                if serverType == 2 {
                    self.attach(try self.capture(window), name: "Seerr Jellyfin account options")
                    XCTAssertFalse(text.contains("Jellyfin"),
                                   "Provider identity uses a leading logo, not a heading or second text line")
                    let plainAction = try XCTUnwrap(lines.first { $0.text == "Seerr account" })
                    for title in ["Continue as Alex", "Enter username and password"] {
                        let action = try XCTUnwrap(lines.first { $0.text.hasSuffix(title) },
                                                  text.joined(separator: " | "))
                        // OCR can include the taller logo in the line's bounds.
                        XCTAssertLessThan(action.frame.height, plainAction.frame.height * 2,
                                          "Media-account actions should fit on one text line at the default phone size")
                    }
                }
                XCTAssertFalse(service.isConfigured)
            }
        }
    }

    func testOlderSeerrExplainsPasswordRequirementBeforeAccountSelection() async throws {
        for manualForm in [false, true] {
            try await render(size: .init(width: 390, height: 844), state: .unconfigured,
                             manualForm: manualForm, quickConnectAvailable: false, configure: { service in
                try service.rememberSetupServer(URL(string: "https://older.example")!, expectedProfileID: "fixture")
                service.loginOptions = {
                    [.init(id: "alex", name: "Alex", mediaServerType: 2, authenticate: { _ in
                        XCTFail("An older Seerr must not attempt account reuse")
                        throw AppError.unauthorized
                    })]
                }
            }) { window, _, service in
                let text = try self.recognize(self.capture(window), size: window.bounds.size).map(\.text)
                XCTAssertFalse(text.contains { $0.contains("Continue as") || $0.contains("Choose existing account") })
                XCTAssertTrue(text.joined(separator: " ").contains("Update Seerr for password-free sign-in."))
                if manualForm {
                    XCTAssertEqual(self.textFields(in: window).first { $0.textContentType == .username }?.text, "Alex")
                    XCTAssertNotNil(self.textFields(in: window).first { $0.isSecureTextEntry })
                } else {
                    XCTAssertTrue(text.contains { $0.hasSuffix("Sign in with Jellyfin") })
                }
                XCTAssertFalse(service.isConfigured)
                self.attach(try self.capture(window), name: "Older Seerr password requirement \(manualForm)")
            }
        }
    }

    func testEditingCheckedAddressClearsCredentialsAndRequiresANewCheck() async throws {
        let oldURL = URL(string: "https://old.example")!
        let newURL = URL(string: "https://new.example")!
        var checked: [URL] = []
        try await render(size: .init(width: 768, height: 1024), state: .unconfigured, serverType: 3, manualForm: true, configure: { service in
            try service.rememberSetupServer(oldURL, expectedProfileID: "fixture")
            let authentication = service.authentication
            service.authentication = { url in checked.append(url); return authentication(url) }
        }) { window, _, service in
            let fields = self.textFields(in: window)
            let address = try XCTUnwrap(fields.first { $0.keyboardType == .URL })
            let username = try XCTUnwrap(fields.first { $0.textContentType == .username })
            let password = try XCTUnwrap(fields.first { $0.isSecureTextEntry })
            username.text = "Previous user"
            username.sendActions(for: .editingChanged)
            password.text = "previous-fixture-password"
            password.sendActions(for: .editingChanged)
            XCTAssertEqual(checked, [oldURL])
            address.text = newURL.absoluteString
            address.sendActions(for: .editingChanged)
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(checked, [oldURL], "Editing alone must not send credentials or probe the new server")
            XCTAssertEqual(self.textFields(in: window).count, 1)
            let text = try self.recognize(self.capture(window), size: window.bounds.size).map(\.text)
            XCTAssertTrue(text.contains("Continue"))
            XCTAssertFalse(text.contains("Change"))
            address.sendActions(for: .primaryActionTriggered)
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(checked, [oldURL, newURL])
            let newFields = self.textFields(in: window)
            XCTAssertEqual(newFields.first { $0.textContentType == .username }?.text, "")
            XCTAssertEqual(newFields.first { $0.isSecureTextEntry }?.text, "")
            XCTAssertFalse(service.isConfigured)
        }
    }

    func testMultipleExistingAccountsShowAnExplicitProfileScopedChooser() async throws {
        for manualForm in [false, true] {
            var selected: String?
            try await render(size: .init(width: 768, height: 1024), state: .unconfigured, manualForm: manualForm, configure: { service in
                try service.rememberSetupServer(URL(string: "https://requests.example")!, expectedProfileID: "fixture")
                service.loginOptions = {
                    ["first", "second"].map { id in
                        .init(id: id, name: "Alex", mediaServerType: 2, serverName: "Server \(id)",
                              serverURL: URL(string: "https://\(id).example")!) { _ in
                            selected = id
                            throw AppError.unauthorized
                        }
                    }
                }
            }) { window, _, service in
                let text = try self.recognize(self.capture(window), size: window.bounds.size).map(\.text)
                XCTAssertTrue(text.contains { $0.hasSuffix("Choose existing account") }, text.joined(separator: " | "))
                XCTAssertFalse(text.contains { $0.hasSuffix("Continue as Alex") }, "Do not promote an arbitrary first account")
                XCTAssertNil(selected)
                guard manualForm else { return }
                let address = try XCTUnwrap(self.textFields(in: window).first { $0.keyboardType == .URL })
                address.sendActions(for: .primaryActionTriggered)
                try await Task.sleep(for: .milliseconds(500))
                XCTAssertNotNil(window.rootViewController?.presentedViewController)
                let choices = try self.recognize(self.capture(window), size: window.bounds.size).map(\.text)
                XCTAssertEqual(choices.filter { $0 == "Alex" }.count, 2)
                for id in ["first", "second"] {
                    XCTAssertTrue(choices.contains("Server \(id)"))
                    XCTAssertTrue(choices.contains { $0.contains("\(id).example") })
                }
                XCTAssertNil(selected, "Opening the chooser must not authenticate")
                self.attach(try self.capture(window), name: "Seerr existing account chooser \(manualForm)")
                let other = Profile(id: "replacement", name: "Replacement")
                service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [other], current: { other })
                let deadline = ContinuousClock.now + .seconds(3)
                while window.rootViewController?.presentedViewController != nil, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTAssertNil(window.rootViewController?.presentedViewController,
                             "A chooser from the previous profile must be dismissed")
                XCTAssertNil(selected)
                XCTAssertFalse(service.isConfigured)
            }
        }
    }

    func testMobilePlexSignInUsesBrowserInsteadOfScanningTheSameDevice() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for size in [CGSize(width: 390, height: 844), CGSize(width: 768, height: 1024)] {
            let signInURL = URL(string: "https://app.plex.tv/auth#fixture")!
            let opened = expectation(description: "Open Plex directly from the sign-in action")
            opened.assertForOverFulfill = true
            let previous = scene.windows.first(where: \.isKeyWindow)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
            let host = UIHostingController(rootView:
                SeerPlexSignInView(url: signInURL, onCancel: {})
                    .padding(24)
                    .environment(\.themePalette, ThemePalette.dark)
                    .environment(\.locale, Locale(identifier: "en"))
                    .environment(\.openURL, OpenURLAction { url in
                        XCTAssertEqual(url, signInURL)
                        opened.fulfill()
                        return .handled
                    })
            )
            host.overrideUserInterfaceStyle = .dark
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                window.rootViewController = nil
                previous?.makeKeyAndVisible()
            }
            try await Task.sleep(for: .milliseconds(150))
            window.layoutIfNeeded()
            let text = try recognize(capture(window), size: size).map(\.text)
            XCTAssertTrue(text.contains("Open Plex sign-in"))
            XCTAssertTrue(text.contains("Waiting for sign-in"))
            XCTAssertTrue(text.contains("Cancel"))
            XCTAssertFalse(text.contains { $0.localizedCaseInsensitiveContains("scan") })
            await fulfillment(of: [opened], timeout: 1)
        }
    }

    private func render(
        size: CGSize, typeSize: DynamicTypeSize = .large,
        direction: LayoutDirection = .leftToRight, longNames: Bool = false,
        state: SeerrSetupHTTP.State = .connected,
        serverType: Int = 2,
        manualForm: Bool = false,
        inputMetrics: SignInInputMetrics? = nil,
        quickConnectAvailable: Bool = true,
        locale: Locale = Locale(identifier: "en"),
        trigger: RequestTrigger? = nil,
        onConnected: @escaping () -> Void = {},
        configure: (SeerService) async throws -> Void = { _ in },
        inspect: (UIWindow, UIScrollView, SeerService) async throws -> Void
    ) async throws {
        let http = SeerrSetupHTTP(state: state, longNames: longNames, serverType: serverType,
                                 quickConnectAvailable: quickConnectAvailable)
        let store = InMemorySeerConnectionStore(connection: state == .unconfigured ? nil : .init(
            baseURL: URL(string: "https://fixture.invalid")!, apiKey: "fixture"
        ))
        let service = SeerService(connectionStore: store, http: http)
        service.discoverServers = { _ in AsyncStream { $0.finish() } }
        service.authentication = { SeerAuthentication(baseURL: $0, http: http) }
        service.discoveryMethods = { try await SeerAuthentication(baseURL: $0, http: http).setupMethods() }
        var profile = Profile(id: "fixture", name: longNames ? "A household profile with a very long name" : "Home")
        profile.seerrUserID = 2
        profile.seerrUserName = longNames ? "Alex with an exceptionally long household display name" : "Alex"
        profile.seerrServerIdentity = SeerServerIdentity(baseURL: URL(string: "https://fixture.invalid")!)
        let current = state == .differentProfile ? Profile(id: "other", name: "Other") : profile
        service.configureProfiles(store: InMemorySeerAccountConnectionStore(), profiles: [profile, current], current: { current })
        try await configure(service)
        let view = Group {
            if let inputMetrics {
                SignInInputsPreview(metrics: inputMetrics)
            } else if manualForm {
                ScrollView {
                    VStack(spacing: 24) {
                        Text(verbatim: "Seerr")
                        SeerSignInForm(seer: service, onConnected: onConnected)
                    }
                    .padding(24)
                }
            } else {
                ProfileSeerrSetupView(
                    seer: service,
                    profile: profile,
                    onSelect: { _ in }, onContinue: {}
                )
            }
        }
        .overlay(alignment: .topLeading) {
            if let trigger {
                requestButton(service, trigger: trigger)
            }
        }
        .seerRequestDestination(service)
        .environment(\.themePalette, ThemePalette.dark)
        .environment(\.dynamicTypeSize, typeSize)
        .environment(\.layoutDirection, direction)
        .environment(\.locale, locale)
        let deadline = ContinuousClock.now + .seconds(5)
        while UIApplication.shared.connectedScenes.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = .dark
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let ready = ContinuousClock.now + .seconds(5)
        let expectsProbe = state == .connected || state == .failed
        while !(await http.finished), expectsProbe, ContinuousClock.now < ready {
            try await Task.sleep(for: .milliseconds(20))
        }
        if expectsProbe { let finished = await http.finished; XCTAssertTrue(finished) }
        try await Task.sleep(for: .milliseconds(150))
        window.layoutIfNeeded()
        let scroll = try XCTUnwrap(scrollViews(in: host.view).first)
        try await inspect(window, scroll, service)
    }

    private func scrollViews(in view: UIView) -> [UIScrollView] {
        (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
    }

    private func scrollToBottom(_ scroll: UIScrollView, window: UIWindow) async throws {
        scroll.setContentOffset(CGPoint(x: 0, y: max(
            -scroll.adjustedContentInset.top,
            scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        )), animated: false)
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
    }

    private func capture(_ window: UIWindow) throws -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
    }

    private func assertPanelGutters(_ image: UIImage, rowY: CGFloat) throws {
        let cgImage = try XCTUnwrap(image.cgImage)
        XCTAssertEqual(cgImage.bitsPerPixel, 32)
        guard cgImage.bitsPerPixel == 32 else { return }
        let data = try XCTUnwrap(cgImage.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
        let scale = CGFloat(cgImage.width) / image.size.width
        let y = Int(rowY * scale)
        let expected = max(24, (image.size.width - 720) / 2)
        // Locate the real panel border, before any avatar/text. Native scroll
        // bounds stay edge-to-edge: SwiftUI applies these gutters to its content.
        for trailing in [false, true] {
            var strongest = (delta: 0, inset: CGFloat.zero)
            for distance in 1..<Int((expected + 8) * scale) {
                let x = trailing ? cgImage.width - distance : distance
                let offset = y * cgImage.bytesPerRow + x * 4
                let delta = (0..<3).reduce(0) {
                    $0 + abs(Int(bytes[offset + $1]) - Int(bytes[offset - 4 + $1]))
                }
                if delta > strongest.delta { strongest = (delta, CGFloat(distance) / scale) }
            }
            XCTAssertGreaterThan(strongest.delta, 20, "Expected a visible panel boundary")
            XCTAssertEqual(strongest.inset, expected, accuracy: 1)
        }
    }

    private func attach(_ image: UIImage, name: String) {
        if let directory = ProcessInfo.processInfo.environment["PLOZZ_SEERR_CAPTURE_DIR"] {
            do {
                let data = try XCTUnwrap(image.pngData())
                try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
            } catch { XCTFail("Could not save Seerr presentation evidence: \(error)") }
            return
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func recognize(_ image: UIImage, size: CGSize) throws -> [(text: String, frame: CGRect)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
        return (request.results ?? []).compactMap {
            guard let text = $0.topCandidates(1).first?.string else { return nil }
            let box = $0.boundingBox
            return (text, CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height,
                                 width: box.width * size.width, height: box.height * size.height))
        }
    }
}

@MainActor private final class SignInInputMetrics {
    var email: CGRect = .zero
    var password: CGRect = .zero
}

private struct SignInInputsPreview: View {
    let metrics: SignInInputMetrics
    @State private var email = ""
    @State private var password = ""
    @State private var libraryName = "Movies"

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                SettingsSectionGroup("Seerr account") {
                    SettingsInputRow("Email") {
                        TextField("Email", text: $email)
                            .textContentType(.emailAddress)
                            .keyboardType(.emailAddress)
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { metrics.email = $0 }
                    SettingsInputRow("Password") {
                        SecureField("Password", text: $password).textContentType(.password)
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { metrics.password = $0 }
                }
                .settingsSignInFields()
                SettingsSectionGroup {
                    SettingsInputRow("Library name") {
                        TextField("Library name", text: $libraryName)
                    }
                }
            }
            .padding(24)
        }
    }
}

private actor SeerrSetupHTTP: HTTPClient {
    enum State { case connected, unconfigured, differentProfile, failed }
    let state: State
    let longNames: Bool
    let serverType: Int
    let quickConnectAvailable: Bool
    private(set) var finished = false

    init(state: State, longNames: Bool, serverType: Int, quickConnectAvailable: Bool = true) {
        self.state = state
        self.longNames = longNames
        self.serverType = serverType
        self.quickConnectAvailable = quickConnectAvailable
    }

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let json: String
        if endpoint.path.hasSuffix("/quickconnect/check") {
            return (Data("{}".utf8), HTTPURLResponse(
                url: baseURL, statusCode: quickConnectAvailable ? 400 : 404,
                httpVersion: nil, headerFields: nil
            )!)
        } else if endpoint.path.hasSuffix("/settings/public") {
            json = #"{"initialized":true,"mediaServerType":\#(serverType),"mediaServerLogin":true,"localLogin":true}"#
        } else if endpoint.path.hasSuffix("/status") {
            json = #"{"version":"1.0"}"#
        } else if endpoint.path.hasSuffix("/auth/me") {
            finished = true
            if state == .failed { throw AppError.serverUnreachable }
            json = #"{"id":2,"displayName":"Alex","permissions":8224}"#
        } else if endpoint.path.hasSuffix("/service/radarr") {
            json = #"[{"id":0,"name":"Main","isDefault":true},{"id":1,"name":"Archive"}]"#
        } else if endpoint.path.hasSuffix("/service/sonarr") {
            json = "[]"
        } else if endpoint.path.hasSuffix("/service/radarr/0") {
            json = #"{"server":{"id":0,"activeProfileId":2},"profiles":[{"id":1,"name":"720p"},{"id":2,"name":"1080p"}]}"#
        } else if endpoint.path.hasSuffix("/auth/jellyfin") {
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(endpoint.body)) as? [String: String]
            XCTAssertEqual(body?["username"], "Passwordless")
            XCTAssertEqual(body?["password"], "")
            return (Data("{}".utf8), HTTPURLResponse(
                url: baseURL, statusCode: 200, httpVersion: nil,
                headerFields: ["Set-Cookie": "connect.sid=fixture; Path=/; HttpOnly"]
            )!)
        } else {
            throw AppError.invalidResponse
        }
        return (Data(json.utf8), HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
#endif
