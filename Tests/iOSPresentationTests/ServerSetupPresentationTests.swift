#if os(iOS)
import CoreModels
import CoreUI
import FeatureAuth
@testable import CloudSyncRuntime
@testable import FeatureSettings
@testable import FeatureSyncSetup
import Network
import dnssd
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import AppShelliOS

@MainActor
final class ServerSetupPresentationTests: XCTestCase {
    func testReceivingSetupCannotBypassLockedProfileWithoutLocalAccounts() throws {
        let suite = "LockedReceiver.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = PlozziOSAppModel(
            appAdmissionStore: AppAdmissionStore(defaults: defaults),
            accountStore: AccountStore(secureStore: InMemorySecureStore()),
            profileStore: ProfileStore(defaults: defaults)
        )
        let generation = app.profiles.selectionGeneration
        var owner = app.profiles.activeProfile
        owner.lock = try XCTUnwrap(ProfileLock.make(pin: "1234", iterations: 10))
        app.profiles.update(owner)
        let config = SyncSetupCoordinator().exportSnapshot(accounts: [], profiles: [Profile(name: "Guest")])
        let transfer = SyncSetupService.ReceivedSetup(
            config: config, secrets: nil,
            application: SyncSetupCoordinator().apply(snapshot: config, existingAuthorizations: [:], thisDeviceID: "target")
        )
        XCTAssertFalse(app.canEnterApp)
        XCTAssertTrue(app.activeProfileNeedsUnlock)
        XCTAssertThrowsError(try app.applyReceivedSetup(transfer, generation: generation)) {
            XCTAssertEqual($0 as? AppError, .accessRestricted)
        }
        XCTAssertEqual(app.profiles.profiles, [owner])
        XCTAssertFalse(app.profiles.firstRunProfileSetupComplete)
    }

    func testSingleProfileCloudRestoreSkipsProfileConfirmationOnNextLaunch() async throws {
        let suite = "RestoredMobileSetup.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ProfileStore(defaults: defaults)
        let profiles = ProfilesModel(store: store)
        let accounts = AccountStore(secureStore: InMemorySecureStore())
        let account = Account(id: "server", server: MediaServer(
            id: "server", name: "Server", baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")), provider: .jellyfin
        ), userID: "viewer", userName: "Viewer", deviceID: "fixture")
        try accounts.add(account, token: "fixture")
        profiles.setActiveAccountIDs([account.id], for: profiles.activeProfileID)
        let restoration = InitialSetupRestoration(flag: SyncSetupFeatureFlag(defaults: defaults))
        let confirmed = await restoration.confirmRestoredSetup(profiles) { $0 == profiles.activeProfileID }
        XCTAssertTrue(confirmed)
        let relaunched = PlozziOSAppModel(accountStore: accounts, profileStore: store)
        XCTAssertTrue(relaunched.canEnterApp)
        XCTAssertNil(relaunched.pendingFirstRunStep)
    }

    func testPairingOnlyImportsPreferencesForTransferredProfilesAfterSignInSucceeds() throws {
        let suite = "PairedPreferences.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        let owner = profiles.activeProfile
        profiles.markFirstRunProfileSetupComplete()
        let local = profiles.add(name: "Local")
        let guest = Profile(name: "Guest")
        let key = "com.plozz.playback.speed"
        defaults.set(1.25, forKey: key)
        let blob = try PropertyListSerialization.data(fromPropertyList: [1.5], format: .binary, options: 0)
        let server = MediaServer(id: "server", name: "Server", baseURL: try XCTUnwrap(URL(string: "https://fixture.invalid")),
                                 provider: .jellyfin)
        let account = Account(id: "account", server: server, userID: "viewer", userName: "Viewer", deviceID: "source")
        let coordinator = SyncSetupCoordinator()
        let snapshot = coordinator.exportSnapshot(
            accounts: [account], profiles: [owner, guest],
            profileSettings: [owner, local, guest].map { ProfileSettingsSnapshot(profileID: $0.id, entries: [key: blob]) }
        )
        let origin = LocalAuthorization.origin(of: server.baseURL)
        let application = coordinator.apply(snapshot: snapshot, existingAuthorizations: [:], thisDeviceID: "target")
            .markingAuthorized([account.id], deviceID: "target", origins: [account.id: [origin]])
        let transfer = SyncSetupService.ReceivedSetup(
            config: snapshot, secrets: SyncSecretsBundle(accounts: [
                AccountSecret(accountID: account.id, provider: .jellyfin, token: "fixture",
                              deviceID: account.deviceID, trustedOrigin: origin)
            ]), application: application
        )
        let failed = try transfer.install(in: store, profiles: profiles, defaults: defaults) { throw AppError.invalidResponse }
        XCTAssertTrue(failed.outcome.isTotalCredentialFailure)
        XCTAssertFalse(profiles.profiles.contains { $0.id == guest.id })
        XCTAssertEqual(defaults.double(forKey: key), 1.25)
        let received = try transfer.install(in: store, profiles: profiles, defaults: defaults) {}
        XCTAssertEqual(received.outcome.addedCredentialed, 1)
        XCTAssertEqual(received.imported.map(\.id), [guest.id])
        XCTAssertEqual(defaults.double(forKey: key), 1.25)
        XCTAssertNil(defaults.object(forKey: SettingsKey.scoped(key, namespace: local.id)))
        XCTAssertEqual(defaults.double(forKey: SettingsKey.scoped(key, namespace: guest.id)), 1.5)
    }

    func testPlexSettingsRecoveryRequiresFailedLocalRouteAndDistinguishesTimeout() async throws {
        let local = try XCTUnwrap(URL(string: "https://192-168-1-2.fixture.plex.direct:32400"))
        let relay = try XCTUnwrap(URL(string: "https://relay.example"))
        var server = MediaServer(id: "plex", name: "Plex", baseURL: relay, provider: .plex)
        XCTAssertTrue(PlexLocalNetworkCheck.endpoints(server: server, failure: .serverUnreachable).isEmpty)
        server.connectionURLs = [relay, local, local]
        for failure: AppError? in [nil, .unauthorized, .cancelled, .invalidResponse] {
            XCTAssertTrue(PlexLocalNetworkCheck.endpoints(server: server, failure: failure).isEmpty)
        }
        XCTAssertEqual(PlexLocalNetworkCheck.endpoints(server: server, failure: .serverUnreachable),
                       [.hostPort(host: "192.168.1.2", port: 32400)])
        XCTAssertEqual(PlexLocalNetworkCheck.classify(error: .posix(.ENETDOWN), reason: .localNetworkDenied), .denied)
        XCTAssertEqual(PlexLocalNetworkCheck.classify(error: .posix(.ETIMEDOUT), reason: nil), .timedOut)
        XCTAssertEqual(PlexLocalNetworkCheck.classify(error: .posix(.ECONNREFUSED), reason: nil), .other)
        let reachable = NWEndpoint.hostPort(host: "192.168.1.2", port: 32400)
        let alternative = await PlexLocalNetworkCheck.guidance(for: [.hostPort(host: "172.17.0.2", port: 32400), reachable]) {
            $0 == reachable ? .reachable : .timedOut
        }
        XCTAssertEqual(alternative, .other, "Don't ask for permission when a local connection succeeded.")

        for result: PlexLocalNetworkCheck.Result in [.denied, .timedOut, .other] {
            let recovery = PlozziOSPlexNetworkRecovery(server: server, failure: .serverUnreachable) {}
                .environment(\.plexLocalNetworkProbe, { _ in result })
            let image = try await render(VStack { Text("Server unavailable"); recovery }.padding(),
                                         size: .init(width: 390, height: 844), light: true)
            let text = try recognize(image).joined(separator: " ")
            XCTAssertTrue(text.contains("Server unavailable"), text)
            XCTAssertEqual(text.contains("Open Settings"), result != .other, text)
            XCTAssertEqual(text.contains("Turn on Local Network"), result == .denied, text)
            XCTAssertEqual(text.contains("If you"), result == .timedOut, text)
        }
    }

    func testNearbySetupDenialIsReplacedByActualRetryError() async throws {
        XCTAssertTrue(BonjourPairingError.isLocalNetworkDenial(.dns(Int32(kDNSServiceErr_PolicyDenied))))
        XCTAssertFalse(BonjourPairingError.isLocalNetworkDenial(.posix(.ETIMEDOUT)))
        let suite = "LocalNetworkSetup.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = SyncSetupService(flag: SyncSetupFeatureFlag(defaults: defaults),
            beaconStore: InMemoryPresenceBeaconStore(), rendezvousStore: InMemoryPairingRendezvousStore(),
            deviceID: { "receiver" }, deviceName: { "receiver" }, isConfigured: { false },
            configProvider: { .init(accounts: [], profiles: []) })
        var error = BonjourPairingError.localNetworkDenied
        let model = SyncSetupPairingModel(service: service, makeHostLink: { _ in FailingHost(error: error) })
        await model.startReceiving(sourceInvite: SyncSetupSourceInvite())
        XCTAssertEqual(model.phase, .localNetworkDenied)
        error = .timedOut
        await model.startReceiving()
        XCTAssertEqual(model.phase, .failed("Setup timed out. Keep Plozz open on both devices and try again."))
        await model.startReceiving(sourceInvite: SyncSetupSourceInvite(now: .distantPast))
        XCTAssertEqual(model.phase, .failed("This setup code expired. Scan a new code on your Apple TV."))
    }

    func testSettingsReturnRetriesOnlyTheRequestedTripOnce() {
        var trip = LocalNetworkSettingsTrip.idle
        XCTAssertFalse(trip.returned(in: .background))
        XCTAssertFalse(trip.returned(in: .active))
        trip = .opening
        XCTAssertFalse(trip.returned(in: .inactive))
        XCTAssertTrue(trip.returned(in: .active))
        trip = .opening
        XCTAssertFalse(trip.returned(in: .background))
        XCTAssertFalse(trip.returned(in: .inactive))
        XCTAssertTrue(trip.returned(in: .active))
        XCTAssertFalse(trip.returned(in: .background))
        XCTAssertFalse(trip.returned(in: .active))
    }

    private final class FailingHost: PairingLinkHosting {
        let error: BonjourPairingError
        init(error: BonjourPairingError) { self.error = error }
        func awaitConnection() async throws -> any PairingLink { throw error }
    }

    func testNewProfileOpensOnProviderChoicesAndChoosesLibrariesOnlyAfterConnecting() async throws {
        let suite = "PhoneProfileSource.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let profileStore = ProfileStore(defaults: defaults)
        profileStore.setFirstRunProfileSetupComplete(true)
        let accounts = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "media", name: "Media", baseURL: URL(string: "https://media.invalid")!, provider: .jellyfin)
        let account = Account(server: server, userID: "existing", userName: "Existing", deviceID: "fixture")
        try accounts.add(account, token: "fixture")
        let app = PlozziOSAppModel(appAdmissionStore: AppAdmissionStore(defaults: defaults),
                                   accountStore: accounts, profileStore: profileStore)
        app.saveProfile(.init(id: nil, name: "New viewer", avatarSymbol: "person", colorIndex: 0))
        for _ in 0..<200 where app.profileOnboardingStep == nil { await Task.yield() }
        XCTAssertEqual(app.profileOnboardingStep, .source)
        let viewer = app.profiles.activeProfileID
        let image = try await render(PlozziOSProfileOnboardingCover(appModel: app).environment(\.themePalette, .dark),
                                     size: CGSize(width: 390, height: 844), light: false)
        let text = try recognize(image).joined(separator: " ")
        XCTAssertTrue(text.contains("Jellyfin") && text.contains("Plex"), text)
        XCTAssertFalse(text.contains("No sources") || text.contains("Saved for") || text.contains("Not Now"), text)
        app.skipProfileSource(generation: app.profiles.selectionGeneration)
        XCTAssertEqual(app.profileOnboardingStep, .source)
        app.beginManagedServerPresentation()
        XCTAssertTrue(app.connectedSetupAccounts.isEmpty)
        XCTAssertTrue(app.persist([account.session(token: "fixture")]))
        app.finishManagedServerPresentation()
        for _ in 0..<200 where app.pendingLibrarySelection == nil { await Task.yield() }
        XCTAssertEqual(app.pendingLibrarySelection?.accountIDs, [account.id])
        let generation = app.profiles.selectionGeneration
        app.settings.homeVisibility.setEnabled(false, for: "media:movies")
        app.goBackInProfileSetup(from: .source, generation: generation)
        XCTAssertNil(app.pendingLibrarySelection)
        XCTAssertEqual(app.connectedSetupAccounts.map(\.id), [account.id])
        app.goBackInProfileSetup(from: .source, generation: generation)
        XCTAssertEqual(app.profileOnboardingStep, .details)
        app.saveSetupDetails(.init(id: viewer, name: "Renamed", avatarSymbol: "moon.fill", colorIndex: 2),
                             generation: generation, continuing: true)
        XCTAssertEqual(app.profiles.activeProfile.name, "Renamed")
        XCTAssertEqual(app.profileOnboardingStep, .source)
        app.revisitProfileLibraries(generation: generation)
        XCTAssertEqual(app.profileOnboardingStep, .libraries)
        XCTAssertFalse(app.settings.homeVisibility.isEnabled("media:movies"))
        app.advanceProfileOnboarding()
        XCTAssertEqual(app.profileOnboardingStep, .seerr)
        XCTAssertEqual(app.profiles.storedActiveAccountIDs(for: viewer), [account.id])
        XCTAssertFalse(app.profiles.activeProfile.needsSetup)
    }

    func testSourcesShowOnlyTheViewersConnectionsBeforeAddAndUseTheWebsiteLogo() async throws {
        let artwork = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor(red: 0, green: 1, blue: 0.25, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        let data = try XCTUnwrap(artwork.pngData())
        let server = try IPTVTestHTTPServer { request in
            XCTAssertTrue(request.hasPrefix("GET /favicon.ico "))
            XCTAssertFalse(request.lowercased().contains("authorization:"))
            XCTAssertFalse(request.lowercased().contains("cookie:"))
            return .init(data: data, headers: ["Content-Type": "image/png"])
        }
        do {
            let origin = try await server.start()
            let suite = "SourcePresentation.\(UUID())"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let accounts = AccountStore(secureStore: InMemorySecureStore())
            let profileStore = ProfileStore(defaults: defaults)
            profileStore.setFirstRunProfileSetupComplete(true)
            try accounts.add(Account(
                id: "fixture", server: .init(id: "fixture", name: "Example source",
                baseURL: origin.appendingPathComponent("playlist.m3u"), provider: .iptv),
                userID: "viewer", userName: "Viewer", deviceID: "fixture"
            ), token: "fixture")
            try accounts.add(Account(
                id: "other", server: .init(id: "other", name: "Private playlist", baseURL: origin, provider: .iptv),
                userID: "other", userName: "IPTV", deviceID: "fixture"
            ), token: "fixture")
            accounts.setActiveAccountIDs(["fixture"])
            let app = PlozziOSAppModel(
                appAdmissionStore: AppAdmissionStore(defaults: defaults),
                accountStore: accounts, profileStore: profileStore
            )
            XCTAssertTrue(app.isActiveProfileAuthorized)
            for width in [CGFloat(390), 834] {
                let image = try await render(
                    NavigationStack {
                        PlozziOSServersSettingsView(appModel: app, onAddServer: {})
                    }.environment(\.themePalette, .dark),
                    size: .init(width: width, height: 1024), light: false
                ) { _ in
                    try await Task.sleep(for: .milliseconds(500))
                }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["en-US"]
                try VNImageRequestHandler(cgImage: image).perform([request])
                attach(image, name: "Personal-sources-website-logo-\(width)")
                let recognized = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                let add = try XCTUnwrap(request.results?.first {
                    $0.topCandidates(1).first?.string == "Add Source"
                }, "\(recognized)")
                let source = try XCTUnwrap(request.results?.first {
                    $0.topCandidates(1).first?.string.localizedCaseInsensitiveContains("Example source") == true
                }, "\(recognized)")
                XCTAssertGreaterThan(source.boundingBox.minY, add.boundingBox.maxY)
                XCTAssertFalse(recognized.contains { $0.contains("Private playlist") })
                let bytes = try rgba(image)
                let logoPixels = stride(from: 0, to: bytes.count, by: 4).filter {
                    bytes[$0] < 20 && bytes[$0 + 1] > 230 && bytes[$0 + 2] < 100
                }.count
                XCTAssertGreaterThan(logoPixels, 100, "Use the site's actual artwork, not the generic IPTV mark")
            }
            let requests = await server.requestCount
            XCTAssertGreaterThan(requests, 0)
            await server.stop()
        } catch {
            await server.stop()
            throw error
        }
    }

    func testLiveFormatMenuAppearsForXtreamButNotAPlaylistOnTheSameHost() async throws {
        let suite = "SourceFormats.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let profileStore = ProfileStore(defaults: defaults)
        profileStore.setFirstRunProfileSetupComplete(true)
        let origin = try XCTUnwrap(URL(string: "https://provider.test"))
        let sources = [(UUID().uuidString, IPTVCredential.Mode.xtream), (UUID().uuidString, .playlist)]
        for (id, mode) in sources {
            let credential = try IPTVCredential(mode: mode, address: origin, username: "viewer", password: "fixture")
            try store.add(Account(id: id, server: .init(id: id, name: "Test source",
                                  baseURL: origin, provider: .iptv),
                                  userID: "viewer", userName: "Viewer", deviceID: "test"), token: try credential.encoded())
        }
        store.setActiveAccountIDs(sources.map(\.0))
        let app = PlozziOSAppModel(appAdmissionStore: AppAdmissionStore(defaults: defaults),
                                   accountStore: store, profileStore: profileStore)
        XCTAssertTrue(app.isActiveProfileAuthorized)
        var scope = app.sourceSettingsScope(onAdd: {}, onAddUser: { _ in })
        scope.reloadLibraries = {}
        for (id, mode) in sources {
            let image = try await render(
                NavigationStack {
                    ProfileSourceDetail(profileID: app.profiles.activeProfileID, accountID: id,
                                        scope: { scope }, isAuthorized: { app.isActiveProfileAuthorized }) { EmptyView() }
                }.environment(app.profiles), size: CGSize(width: 440, height: 900), light: false
            )
            let text = try recognize(image)
            XCTAssertTrue(text.contains("Rename source"), "\(text)")
            XCTAssertEqual(text.contains("Live stream format"), mode == .xtream, "\(text)")
            let showsTransportStream = text.contains { $0.split(separator: " ").first == "MPEG-TS" }
            XCTAssertEqual(showsTransportStream, mode == .xtream, "\(text)")
        }
    }

    func testUnavailableWebsiteLogoKeepsTheSharedProviderFallback() async throws {
        for status in [404, 200] {
            let server = try IPTVTestHTTPServer { _ in
                .init(data: Data("not an image".utf8), status: status)
            }
            do {
                let origin = try await server.start()
                var images: [CGImage] = []
                for url in [Optional(origin), nil] {
                    images.append(try await render(
                        ProviderBrandMark(provider: .iptv, size: 48, siteURL: url)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(.black),
                        size: .init(width: 160, height: 240), light: false
                    ) { _ in
                        try await Task.sleep(for: .milliseconds(500))
                    })
                }
                let actual = try rgba(images[0])
                let expected = try rgba(images[1])
                func coralPixels(_ bytes: [UInt8]) -> Int {
                    stride(from: 0, to: bytes.count, by: 4).filter {
                        bytes[$0] > 160 && bytes[$0 + 1] < 140 && bytes[$0 + 2] < 140
                    }.count
                }
                XCTAssertGreaterThan(coralPixels(expected), 100)
                XCTAssertEqual(coralPixels(actual), coralPixels(expected),
                               "Missing or invalid website artwork must retain the shared IPTV mark")
                let requests = await server.requestCount
                XCTAssertGreaterThan(requests, 0)
                await server.stop()
            } catch {
                await server.stop()
                throw error
            }
        }
    }

    func testClassicHomeEmptyStatesRenderBlueMascotInBothAppearances() async throws {
        XCTAssertNotNil(UIImage(named: "PlozzLogo"))
        for size in [CGSize(width: 390, height: 844), CGSize(width: 768, height: 1024)] {
            for hasAccounts in [false, true] {
                for light in [false, true] {
                    let image = try await render(
                        PlozziOSHomeEmptyState(
                            hasAccounts: hasAccounts, onAddSource: {},
                            onReceiveSetup: hasAccounts ? nil : {}
                        )
                        .background(light ? ThemePalette.light.backgroundBase : ThemePalette.dark.backgroundBase)
                        .environment(\.plozzBrand, .classic)
                        .environment(\.themePalette, light ? ThemePalette.light : .dark),
                        size: size, light: light
                    )
                    let pixels = try rgba(image)
                    let bluePixels = stride(from: 0, to: pixels.count, by: 4).filter {
                        Int(pixels[$0 + 2]) > Int(pixels[$0]) + 30
                            && Int(pixels[$0 + 1]) > Int(pixels[$0]) + 20
                    }.count
                    XCTAssertGreaterThan(bluePixels, 100, "The blue mascot must render, not a missing or monochrome image")
                    attach(image, name: "Home-mascot-\(hasAccounts)-\(size.width)-\(light ? "light" : "dark")")
                }
            }
        }
    }

    func testHomeEmptyStatesKeepActionsReadableAtLargeTextAndNarrowWidths() async throws {
        for (size, typeSize, light) in [
            (CGSize(width: 320, height: 568), DynamicTypeSize.accessibility5, false),
            (.init(width: 844, height: 390), .accessibility3, true),
            (.init(width: 375, height: 1024), .accessibility3, false),
            (.init(width: 768, height: 1024), .large, true)
        ] {
            for hasAccounts in [false, true] {
                let image = try await render(
                    PlozziOSHomeEmptyState(
                        hasAccounts: hasAccounts, onAddSource: {},
                        onReceiveSetup: hasAccounts ? nil : {}
                    )
                    .background(light ? ThemePalette.light.backgroundBase : ThemePalette.dark.backgroundBase)
                    .environment(\.themePalette, light ? ThemePalette.light : .dark)
                    .environment(\.dynamicTypeSize, typeSize),
                    size: size, light: light
                ) { window in
                    let scroll = try XCTUnwrap(self.scrollViews(in: window).first)
                    XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
                    try await self.scrollToBottom(scroll, in: window)
                }
                let text = try recognize(image).joined(separator: " ")
                XCTAssertTrue(text.contains(hasAccounts ? "Add Source" : "Another Device"), text)
                attach(image, name: "Home-empty-\(hasAccounts)-\(size)-\(typeSize)")
            }
        }
    }

    func testCodeSurfaceMatchesSettingsAcrossThemesAndTransparencyModes() async throws {
        for (name, palette) in [("dark", ThemePalette.dark), ("black", .pureBlack), ("light", .light)] {
            for (gradient, reduced) in [(true, false), (false, false), (true, true)] {
                var images: [CGImage] = []
                for variant in 0..<3 {
                    let image = try await render(
                        Group {
                            if variant == 1 {
                                ConnectionCodeView("      ")
                                    .hidden()
                                    .settingsGroupSurface(cornerRadius: PlozzTheme.Metrics.Radius.panel)
                            } else if variant == 2 {
                                ConnectionCodeView("      ").hidden()
                            } else {
                                ConnectionCodeView("      ")
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(red: 0.18, green: 0.20, blue: 0.22))
                        .ignoresSafeArea()
                        .environment(\.themePalette, palette)
                        .environment(\.gradientBackgroundsEnabled, gradient)
                        .environment(\.plozzReduceTransparency, reduced),
                        size: .init(width: 320, height: 240), light: palette.isLight
                    )
                    images.append(image)
                }
                let actual = try rgba(images[0])
                let expected = try rgba(images[1])
                let backdrop = try rgba(images[2])
                let center = ((images[0].height / 2) * images[0].width + images[0].width / 2) * 4
                XCTAssertTrue((0..<3).contains {
                    abs(Int(actual[center + $0]) - Int(backdrop[center + $0])) > 2
                }, "The sampled pixel must be inside the code surface, not the page backdrop")
                for channel in 0..<3 {
                    XCTAssertLessThanOrEqual(
                        abs(Int(actual[center + channel]) - Int(expected[center + channel])), 2,
                        "\(name), gradient=\(gradient), reduced=\(reduced): code must match the shared surface"
                    )
                }
            }
        }
    }

    func testMobileLinkCodesRemainReadableAcrossWidthsAndTextSizes() async throws {
        for (size, typeSize, light) in [
            (CGSize(width: 320, height: 568), DynamicTypeSize.large, false),
            (.init(width: 320, height: 568), .accessibility5, true),
            (.init(width: 844, height: 390), .accessibility3, false),
            (.init(width: 768, height: 1024), .large, true)
        ] {
            for code in ["654321", "ABCD"] {
                let image = try await render(
                    ScrollView {
                        ServerConnectionCode(
                            code: code, expiresAt: .now.addingTimeInterval(120), lifetime: 120
                        )
                        .padding(.horizontal, 20)
                    }
                    .environment(\.themePalette, light ? ThemePalette.light : .dark)
                    .environment(\.dynamicTypeSize, typeSize),
                    size: size, light: light
                ) { window in
                    let scroll = try XCTUnwrap(self.scrollViews(in: window).first)
                    XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
                }
                let text = try recognize(image).joined().replacingOccurrences(of: " ", with: "")
                XCTAssertTrue(text.contains(code), "Every code character must remain readable: \(text)")
                attach(image, name: "Refined-code-\(code)-\(size)-\(typeSize)")
            }
        }
    }

    func testOnboardingActionsRemainReadableWhenDisabledInEveryTheme() async throws {
        for (name, palette) in [("dark", ThemePalette.dark), ("black", .pureBlack), ("light", .light)] {
            let image = try await render(
                VStack(spacing: 28) {
                    Button {} label: { Text("Continue").plozzPageActionLabel() }
                        .plozzPageActionButton()
                    Button {} label: { Text("Sign In").plozzPageActionLabel() }
                        .plozzPageActionButton()
                        .disabled(true)
                    Button {} label: { Text("Cancel").plozzPageActionLabel() }
                        .plozzPageActionButton(role: .secondary)
                }
                .controlSize(.large)
                .settingsPageSurface(horizontalInset: 20)
                .environment(\.themePalette, palette),
                size: .init(width: 390, height: 330), light: palette.isLight
            )
            let text = try recognize(image).joined(separator: " ")
            for label in ["Continue", "Sign In", "Cancel"] {
                XCTAssertTrue(text.contains(label), "\(name) must keep \(label) readable: \(text)")
            }
            attach(image, name: "Onboarding action states - \(name)")
        }
    }

    func testMobileOnboardingLargeTextAndLandscapeRemainScrollable() async throws {
        for (size, typeSize, light) in [
            (CGSize(width: 320, height: 568), DynamicTypeSize.accessibility5, false),
            (.init(width: 844, height: 390), .accessibility3, true),
            (.init(width: 375, height: 1024), .accessibility3, false),
            (.init(width: 1024, height: 768), .large, true)
        ] {
            for page in ["chooser", "password", "quick", "plex", "plex-servers", "silo", "iptv"] {
                let image = try await render(
                    MobileServerOnboardingFixture(page: page)
                        .environment(\.themePalette, light ? ThemePalette.light : .dark)
                        .environment(\.dynamicTypeSize, typeSize),
                    size: size, light: light
                ) { window in
                    try await Task.sleep(for: .milliseconds(500))
                    let scroll = try XCTUnwrap(self.scrollViews(in: window).first)
                    XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1,
                                             "\(page) must not scroll horizontally at \(size)")
                    self.attach(try self.capture(window), name: "Onboarding-\(page)-top-\(size)-\(typeSize)")
                    try await self.scrollToBottom(scroll, in: window)
                }
                let text = try recognize(image).joined(separator: " ")
                let expected = ["chooser": "IPTV", "password": "Quick Connect",
                                "quick": "Password", "plex": "approval", "plex-servers": "Continue",
                                "silo": "Cancel", "iptv": "Cancel"][page]!
                XCTAssertTrue(text.contains(expected), "\(page) at \(size): \(text)")
                attach(image, name: "Onboarding-\(page)-bottom-\(size)-\(typeSize)")
            }
        }
    }

    func testAccountRecoveryKeepsCancelReachableWithLargeTextOnSmallScreens() async throws {
        for size in [CGSize(width: 320, height: 568), CGSize(width: 568, height: 320)] {
            let image = try await render(
                PlexAccountRecoveryView(
                    name: "Viewer", message: AppError.unauthorized.userMessage, signIn: nil,
                    onSignIn: {}, onRetry: {}, onCancel: {}, onCancelSignIn: {}
                )
                .environment(\.dynamicTypeSize, .accessibility5),
                size: size, light: false
            ) { window in
                let scroll = try XCTUnwrap(self.scrollViews(in: window).first)
                XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
                try await self.scrollToBottom(scroll, in: window)
            }
            let text = try recognize(image).joined(separator: " ")
            XCTAssertTrue(text.contains("Cancel"), "Recovery must keep a visible way back: \(text)")
            attach(image, name: "Large-text account recovery \(size)")
        }
    }

    func testCompleteCodeFitsNarrowPhoneAtLargestTextSize() async throws {
        for palette in [ThemePalette.dark, .light] {
            let image = try await render(
                ConnectionCodeView("123 456")
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.backgroundBase)
                    .environment(\.themePalette, palette)
                    .environment(\.dynamicTypeSize, .accessibility5),
                size: .init(width: 320, height: 240), light: palette.isLight
            )
            let text = try recognize(image).joined()
            XCTAssertEqual(text.filter(\.isNumber), "123456", "Every code digit must fit: \(text)")
            attach(image, name: "Largest text code light \(palette.isLight)")
        }
    }

    func testMatchingCodesRemainReadableOnCompactAndLargeTextLayouts() async throws {
        for (size, typeSize) in [
            (CGSize(width: 320, height: 568), DynamicTypeSize.large),
            (.init(width: 844, height: 390), .accessibility3),
            (.init(width: 320, height: 568), .accessibility5),
            (.init(width: 768, height: 1024), .large)
        ] {
            for sending in [false, true] {
                let image = try await render(
                    ScrollView {
                        SetupCodeComparisonView(code: "123 456", onResult: sending ? { _ in } : nil)
                            .padding(24)
                    }
                    .environment(\.themePalette, sending ? ThemePalette.light : .dark)
                    .environment(\.dynamicTypeSize, typeSize),
                    size: size, light: sending
                ) { window in
                    let scroll = try XCTUnwrap(self.scrollViews(in: window).first)
                    XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
                    try await self.scrollToBottom(scroll, in: window)
                }
                let text = try recognize(image).joined(separator: " ")
                XCTAssertTrue(text.contains(sending ? "different" : "Confirm"), text)
                XCTAssertFalse(text.contains("…"), text)
                attach(image, name: "Shared matching code \(sending) \(size) \(typeSize)")
            }
        }
    }

    func testSentSetupKeepsDoneVisibleAndAllProfilesReachable() async throws {
        let url = try XCTUnwrap(URL(string: "https://fixture.example.test"))
        let accounts = (0..<25).map { index in
            Account(
                id: "account-\(index)",
                server: MediaServer(
                    id: "server-\(index)", name: "Server \(index) with a long library name",
                    baseURL: url, provider: index.isMultiple(of: 2) ? .plex : .jellyfin
                ),
                userID: "viewer", userName: "Viewer", deviceID: "fixture"
            )
        }
        let profiles = (0..<40).map { Profile(id: "profile-\($0)", name: "Viewer \($0)") }
        for (size, typeSize) in [
            (CGSize(width: 320, height: 568), DynamicTypeSize.large),
            (.init(width: 844, height: 390), .accessibility5),
            (.init(width: 768, height: 1024), .large)
        ] {
            let image = try await render(
                SyncSetupSentSuccessView(accounts: accounts, profiles: profiles, onDone: {})
                    .environment(\.themePalette, ThemePalette.dark)
                    .environment(\.dynamicTypeSize, typeSize),
                size: size, light: false
            ) { window in
                let scroll = try XCTUnwrap(self.scrollViews(in: window).first)
                XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
                XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
                let start = try self.capture(window)
                XCTAssertTrue(try self.recognize(start).contains("Done"))
                self.attach(start, name: "Sent setup top \(size) \(typeSize)")
                try await self.scrollToBottom(scroll, in: window)
            }
            let text = try recognize(image).joined(separator: " ")
            XCTAssertTrue(text.contains("Done"), text)
            XCTAssertTrue(text.contains("39"), text)
            XCTAssertFalse(text.contains("…"), text)
            attach(image, name: "Sent setup bottom \(size) \(typeSize)")
        }
    }

    func testManualReceiverShowsTheSendRouteWithoutPromisingAnOffer() async throws {
        let app = PlozziOSAppModel()
        let image = try await render(
            PlozziOSSyncSetupReceiveView(appModel: app, onClose: {})
                .environment(\.themePalette, ThemePalette.dark),
            size: CGSize(width: 393, height: 852), light: false, exercise: tapReceiveCancel
        )
        let text = try recognize(image).joined(separator: " ")
        XCTAssertTrue(text.contains("Sync & Transfer"), text)
        XCTAssertTrue(text.contains("Send Setup"), text)
        XCTAssertFalse(text.contains("automatically"), text)
    }

    func testTVSourceLinkOpensReceivingInstructionsOnPhoneAndPad() async throws {
        let app = PlozziOSAppModel()
        let invite = SyncSetupSourceInvite()
        XCTAssertTrue(app.handleIncomingURL(try XCTUnwrap(URL(string: invite.encoded()))))
        XCTAssertEqual(app.pendingPairingInvite, invite.encoded())
        XCTAssertFalse(app.handleIncomingURL(try XCTUnwrap(URL(string: "https://example.com/pair#invalid"))))
        XCTAssertEqual(app.pendingPairingInvite, invite.encoded())
        defer { app.pendingPairingInvite = nil }
        for size in [CGSize(width: 320, height: 568), CGSize(width: 768, height: 1024)] {
            var cancelled = false
            let image = try await render(
                PlozziOSSyncSetupReceiveView(appModel: app, sourceInvite: invite, onClose: { cancelled = true })
                    .environment(\.themePalette, ThemePalette.dark),
                size: size, light: false, exercise: tapReceiveCancel
            )
            let text = try recognize(image).joined(separator: " ")
            XCTAssertTrue(text.contains("Check your Apple TV"), text)
            XCTAssertTrue(text.contains("matching code"), text)
            XCTAssertTrue(cancelled)
            XCTAssertFalse(text.contains("Scan this QR"), text)
            attach(image, name: "TV source scan \(size)")
        }
    }

    func testExpiredTVSourceLinkAsksForANewScanWithoutOfferingBrokenRetry() async throws {
        let app = PlozziOSAppModel()
        let invite = SyncSetupSourceInvite(now: Date().addingTimeInterval(-300))
        var cancelled = false
        let image = try await render(
            PlozziOSSyncSetupReceiveView(appModel: app, sourceInvite: invite, onClose: { cancelled = true })
                .environment(\.themePalette, ThemePalette.light),
            size: .init(width: 390, height: 844), light: true, exercise: tapReceiveCancel
        )
        let text = try recognize(image).joined(separator: " ")
        XCTAssertTrue(text.contains("expired"), text)
        XCTAssertTrue(text.contains("Scan a new code"), text)
        XCTAssertTrue(cancelled)
        XCTAssertFalse(text.contains("Try Again"), text)
        attach(image, name: "Expired TV source scan")
    }

    private func tapReceiveCancel(in window: UIWindow) throws {
        func bar(in view: UIView) -> UINavigationBar? {
            (view as? UINavigationBar) ?? view.subviews.lazy.compactMap { bar(in: $0) }.first
        }
        let item = try XCTUnwrap(bar(in: window)?.topItem)
        let leading = (item.leftBarButtonItems ?? []) + item.leadingItemGroups.flatMap(\.barButtonItems)
        let button = try XCTUnwrap(leading.first)
        if let action = button.primaryAction {
            UIButton(primaryAction: action).sendActions(for: .primaryActionTriggered)
        } else {
            let action = try XCTUnwrap(button.action)
            XCTAssertTrue(UIApplication.shared.sendAction(action, to: button.target, from: button, for: nil))
        }
    }

    func testReceivedSetupKeepsContinueVisibleWithManyServersAndProfiles() async throws {
        let accounts = (0..<25).flatMap { server in
            (0..<3).map { user in
                SyncedAccountDescriptor(
                    id: "server-\(server)-user-\(user)", provider: .jellyfin,
                    serverID: "server-\(server)",
                    serverName: String(format: "Server %02d with a long household library name", server),
                    userID: "user-\(user)", userName: "Household viewer number \(user)",
                    candidateBaseURLs: [URL(string: "https://fixture.example.test")!],
                    originDeviceName: "Test TV", originDeviceKind: "tv"
                )
            }
        }
        let profiles = (0..<40).map {
            Profile(id: "profile-\($0)", name: $0 == 39 ? "Last Profile" : "A household profile with a long name \($0)")
        }
        let cases: [(CGSize, DynamicTypeSize, LayoutDirection)] = [
            (.init(width: 320, height: 568), .large, .leftToRight),
            (.init(width: 390, height: 844), .large, .leftToRight),
            (.init(width: 430, height: 932), .large, .leftToRight),
            (.init(width: 844, height: 390), .large, .leftToRight),
            (.init(width: 768, height: 1024), .large, .leftToRight),
            (.init(width: 320, height: 568), .accessibility3, .leftToRight),
            (.init(width: 844, height: 390), .accessibility5, .leftToRight),
            (.init(width: 320, height: 568), .large, .rightToLeft)
        ]
        for (size, typeSize, direction) in cases {
            let summary = PlozziOSSyncSetupSummary(
                serverGroups: SyncedServerAccountGroup.groups(from: accounts),
                pendingIDs: [accounts[0].id], profiles: profiles, onContinue: {}
            )
            let image = try await render(
                NavigationStack {
                    summary
                        .navigationTitle("Set Up This Device")
                        .navigationBarTitleDisplayMode(.inline)
                }
                .environment(\.themePalette, ThemePalette.dark)
                .environment(\.dynamicTypeSize, typeSize)
                .environment(\.layoutDirection, direction),
                size: size, light: false
            ) { window in
                let scroll = try XCTUnwrap(self.scrollViews(in: window).first)
                XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
                XCTAssertLessThanOrEqual(scroll.contentSize.width, scroll.bounds.width + 1)
                let start = try self.capture(window)
                let button = try self.continueFrame(in: start, size: size)
                XCTAssertTrue(window.bounds.inset(by: window.safeAreaInsets).contains(button))
                XCTAssertNotNil(window.hitTest(CGPoint(x: button.midX, y: button.midY), with: nil))
                self.attach(start, name: "Large setup top \(size) \(typeSize) \(direction)")
                try await self.scrollToBottom(scroll, in: window)
                let bottom = try self.capture(window)
                let metrics = XCTAttachment(string: """
                    size=\(size), type=\(typeSize), content=\(scroll.contentSize), bounds=\(scroll.bounds),
                    inset=\(scroll.adjustedContentInset), offset=\(scroll.contentOffset),
                    windowFrame=\(scroll.convert(scroll.bounds, to: window))
                    """)
                metrics.name = "Summary scroll metrics \(size) \(typeSize)"
                metrics.lifetime = .keepAlways
                self.add(metrics)
                let buttonAfterScrolling = try self.continueFrame(in: bottom, size: size)
                XCTAssertEqual(buttonAfterScrolling.midY, button.midY, accuracy: 3)
                let text = try self.recognize(bottom).joined(separator: " ")
                XCTAssertTrue(text.contains("Sync & Transfer"), "The final help text must be reachable: \(text)")
                XCTAssertFalse(text.contains("…"), "Content must wrap rather than truncate: \(text)")
            }
            attach(image, name: "Large setup bottom \(size) \(typeSize) \(direction)")
        }
    }

    func testEmptyAndSmallReceivedSetupsKeepThePrimaryActionReachable() async throws {
        for count in [0, 1] {
            let profiles = (0..<count).map { Profile(id: "profile-\($0)", name: "Viewer") }
            let image = try await render(
                NavigationStack {
                    PlozziOSSyncSetupSummary(
                        serverGroups: [], pendingIDs: [], profiles: profiles, onContinue: {}
                    )
                    .navigationTitle("Set Up This Device")
                    .navigationBarTitleDisplayMode(.inline)
                }.environment(\.themePalette, ThemePalette.light),
                size: .init(width: 320, height: 568), light: true
            )
            let text = try recognize(image).joined(separator: " ")
            XCTAssertTrue(text.contains("Start Watching"), text)
            XCTAssertTrue(text.contains("all set"), text)
            attach(image, name: "Small setup - \(count) profiles")
        }
    }

    private func scrollViews(in view: UIView) -> [UIScrollView] {
        (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
    }

    private func scrollToBottom(_ scroll: UIScrollView, in window: UIWindow) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        var settled = 0
        func bottom() -> CGFloat {
            max(-scroll.adjustedContentInset.top,
                scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        }
        while settled < 2, ContinuousClock.now < deadline {
            scroll.setContentOffset(CGPoint(x: 0, y: bottom()), animated: false)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            settled = abs(scroll.contentOffset.y - bottom()) < 1 ? settled + 1 : 0
        }
        XCTAssertEqual(scroll.contentOffset.y, bottom(), accuracy: 1, "The final content must actually be reached.")
    }

    private func capture(_ window: UIWindow) throws -> CGImage {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        return try XCTUnwrap(image.cgImage)
    }

    private func continueFrame(in image: CGImage, size: CGSize) throws -> CGRect {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let result = try XCTUnwrap(request.results?.first { $0.topCandidates(1).first?.string == "Continue" },
                                  "Continue must be visibly rendered without scrolling.")
        let rect = result.boundingBox
        return CGRect(x: rect.minX * size.width, y: (1 - rect.maxY) * size.height,
                      width: rect.width * size.width, height: rect.height * size.height)
    }

    func testTransferButtonRemainsReadableWithSettingsForegroundInEveryTheme() async throws {
        let descriptor = SyncedAccountDescriptor(
            id: "share", provider: .mediaShare, serverID: "files",
            serverName: "Documents (WebDAV)", userID: "viewer", userName: "Viewer",
            candidateBaseURLs: [URL(string: "https://files.example.test/Documents")!],
            originDeviceName: "Test TV", originDeviceKind: "tv"
        )
        for (name, palette) in [("dark", ThemePalette.dark), ("black", .pureBlack), ("light", .light)] {
            let image = try await render(
                SyncedServerSetupPrompt(
                    descriptor: descriptor, palette: palette,
                    onSignIn: {}, onUseOtherDevice: {}, onNotNow: {}
                )
                .foregroundStyle(palette.primaryText)
                .environment(\.themePalette, palette)
                .background(palette.cardSurface),
                size: CGSize(width: 390, height: 430), light: palette.isLight
            )
            let text = try recognize(image).joined(separator: " ")
            XCTAssertTrue(text.contains("Auto Sign In"), "\(name): \(text)")
            XCTAssertTrue(text.contains("Sign In Manually"), "\(name): \(text)")
            XCTAssertTrue(text.contains("Not Now"), "\(name): \(text)")
            attach(image, name: "Server setup - \(name)")
        }
    }

    func testProviderPickerNeverUsesIntrinsicLogoSizeInNativeForm() async throws {
        for provider in [ProviderKind.jellyfin, .emby, .plex, .silo] {
            let image = try await render(
                Form {
                    Section { ManagedProviderPicker(provider: .constant(provider)) }
                }
                .environment(\.themePalette, ThemePalette.dark),
                size: CGSize(width: 390, height: 500), light: false
            )
            let text = try recognize(image).joined(separator: " ")
            XCTAssertTrue(text.contains("Provider"), text)
            XCTAssertTrue(text.contains(provider.displayName), text)
            let pixels = try rgba(image)
            var coloredRows: [Int] = []
            for y in 0..<image.height {
                for x in 0..<image.width {
                    let i = (y * image.width + x) * 4
                    let channels = [Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2])]
                    if channels.max()! - channels.min()! > 70 {
                        coloredRows.append(y)
                        break
                    }
                }
            }
            let first = try XCTUnwrap(coloredRows.first, "The provider logo must remain visible.")
            let last = try XCTUnwrap(coloredRows.last)
            let heightInPoints = CGFloat(last - first + 1) / (CGFloat(image.width) / 390)
            XCTAssertLessThanOrEqual(heightInPoints, 26, "\(provider): oversized provider logo")
            XCTAssertGreaterThan(heightInPoints, 4)
            attach(image, name: "Provider picker - \(provider.rawValue)")
        }
    }

    func testWebDAVCutoutHasNoRectangularPixelsOutsideItsCircle() throws {
        let renderer = ImageRenderer(content:
            ProviderBrandMark(provider: .mediaShare, size: 76, mediaShareTransport: .webDAV)
        )
        renderer.scale = 3
        renderer.isOpaque = false
        let image = try XCTUnwrap(renderer.cgImage)
        let pixels = try rgba(image)
        let center = Double(image.width) / 2
        var leakedPixels = 0
        for y in 0..<image.height {
            for x in 0..<image.width {
                let distance = hypot(Double(x) + 0.5 - center, Double(y) + 0.5 - center)
                if distance > center + 2, pixels[(y * image.width + x) * 4 + 3] > 2 {
                    leakedPixels += 1
                }
            }
        }
        XCTAssertEqual(leakedPixels, 0, "The cutout must not draw a rectangle beyond the circular badge.")
    }

    func testSiloBadgeBackgroundMatchesTheOtherProvidersEmphasis() throws {
        let providers: [ProviderKind] = [.jellyfin, .plex, .emby, .mediaShare, .silo]
        for palette in [ThemePalette.dark, .pureBlack] {
            var luminances: [ProviderKind: Double] = [:]
            for provider in providers {
                let renderer = ImageRenderer(content:
                    ProviderBrandMark(provider: provider, size: 76)
                        .background(palette.cardSurface)
                )
                renderer.scale = 3
                let image = try XCTUnwrap(renderer.cgImage)
                let bytes = try rgba(image)
                let index = ((image.height / 10) * image.width + image.width / 2) * 4
                let components = (0..<3).map { channel -> Double in
                    let value = Double(bytes[index + channel]) / 255
                    return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
                }
                luminances[provider] = components[0] * 0.2126
                    + components[1] * 0.7152 + components[2] * 0.0722
            }
            let silo = try XCTUnwrap(luminances[.silo])
            let peers = providers.filter { $0 != .silo }.compactMap { luminances[$0] }
            XCTAssertLessThanOrEqual(silo, try XCTUnwrap(peers.max()) + 0.02)
            XCTAssertGreaterThanOrEqual(silo, max(0, try XCTUnwrap(peers.min()) - 0.02))
            let strip = ImageRenderer(content:
                HStack(spacing: 16) {
                    ForEach(providers, id: \.self) { provider in
                        ProviderBrandMark(provider: provider, size: 56)
                    }
                }
                .padding(16)
                .background(palette.cardSurface)
            )
            strip.scale = 3
            attach(try XCTUnwrap(strip.cgImage), name: "Provider background comparison")
        }
    }

    private func render<Content: View>(
        _ content: Content, size: CGSize, light: Bool,
        exercise: ((UIWindow) async throws -> Void)? = nil
    ) async throws -> CGImage {
        let deadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let host = UIHostingController(rootView: content.environment(\.locale, Locale(identifier: "en_US")))
        host.overrideUserInterfaceStyle = light ? .light : .dark
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        try await exercise?(window)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        return try XCTUnwrap(image.cgImage)
    }

    private func recognize(_ image: CGImage) throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }

    private func rgba(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    private func attach(_ image: CGImage, name: String) {
        let attachment = XCTAttachment(image: UIImage(cgImage: image))
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
