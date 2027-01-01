import CoreModels
import AppRuntime
import CoreSecureStore
import CoreUI
import FeatureAuthCore
import FeatureLiveTV
import FeatureLiveTVCore
import Observation
import SwiftUI
import UIKit
import Vision
import XCTest
#if os(tvOS)
@testable import AppShell
#else
@testable import AppShelliOS
#endif

@MainActor
final class IPTVLibrarySelectionHostedTests: XCTestCase {
    func testLiveTVEnrollsIPTVWhenProfileAuthorizationReturns() async throws {
        try await exerciseLiveTVAuthorizationRecovery(interruptEnrollment: false)
    }

    func testLiveTVRestartsEnrollmentInterruptedByProfileAuthorization() async throws {
        try await exerciseLiveTVAuthorizationRecovery(interruptEnrollment: true)
    }

    func testLiveTVRestoresSavedIPTVWhenProfileAuthorizationReturns() async throws {
        try await exerciseLiveTVAuthorizationRecovery(interruptEnrollment: false, restoringSavedSource: true)
    }

    private func exerciseLiveTVAuthorizationRecovery(
        interruptEnrollment: Bool, restoringSavedSource: Bool = false
    ) async throws {
        let suite = "IPTVAuthorizationRecovery.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let profile = Profile(id: suite, name: "IPTV viewer")
        let store = LiveTVSourcesStore(secureStore: InMemorySecureStore(), namespace: suite)
        if restoringSavedSource {
            try store.save(.init(servers: [.init(id: "saved", name: "Saved IPTV", accountID: "iptv")]))
        }
        let saved = try store.load()
        let provider = HostedIPTVSourceProvider(channelCount: 1)
        let admission = LiveTVCatalogAdmission(isAuthorized: interruptEnrollment)
        let resolver: LiveTVServerProviderResolver = { id in
            guard admission.isAuthorized, id == "iptv" else { return nil }
            return .init(accountID: id, authorizationID: "fixture", kind: .iptv, provider: provider)
        }
        let imports = LiveTVImportModel(
            configuration: .empty, loader: HostedIPTVSourceLoader(), serverProviderResolver: resolver
        )
        let controller = UIHostingController(rootView:
            LiveTVView(
                preferencesStore: LiveTVPreferencesStore(defaults: defaults, namespace: suite),
                sourceStore: store,
                serverProviderResolver: resolver,
                isProfileAuthorized: { admission.isAuthorized },
                serverChoices: [.init(id: "iptv", name: "Saved IPTV", userName: "IPTV", kind: .iptv)],
                serverAuthorizationID: "fixture",
                allowsPlayback: false,
                importModel: imports,
                profileID: profile.id,
                preferencesNamespace: suite,
                sourceApprovalContext: {
                    .init(profile: profile, parentalPIN: nil, activeAccountIDs: ["iptv"])
                }
            ) { _ in Color.black }
                .environment(\.themePalette, ThemePalette.dark)
                .environment(\.scenePhase, .active)
        )
        let sceneDeadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < sceneDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        addTeardownBlock { await provider.release() }
        if interruptEnrollment {
            let deadline = ContinuousClock.now + .seconds(5)
            while !(await provider.requested), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let requested = await provider.requested
            XCTAssertTrue(requested)
            admission.isAuthorized = false
        }
        try await Task.sleep(for: .milliseconds(150))
        await provider.release()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(try store.load(), saved, "A blocked profile must not enroll or remove sources.")
        if !interruptEnrollment {
            let requested = await provider.requested
            XCTAssertFalse(requested, "Enrollment must wait for profile authorization.")
        }

        admission.isAuthorized = true
        let deadline = ContinuousClock.now + .seconds(5)
        while imports.serverSources.first?.channelCount != 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(try store.load().servers.map(\.accountID), ["iptv"],
                       "Returning from setup must enroll the saved account without reopening Live TV.")
        XCTAssertEqual(imports.serverSources.first?.channelCount, 1)
        XCTAssertNil(imports.serverSources.first?.failure)
    }

    #if os(tvOS)
    func testTVGuideProgressClearsSetupActionAndRemainsBesideThePlaylist() async throws {
        let suite = "TVGuideSetup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let libraryGate = LibrarySelectionGate()
        let guideGate = GuideSelectionGate()
        let provider = GuideSelectionProvider(libraryGate: libraryGate, guideGate: guideGate)
        let registry = ProviderRegistry()
        registry.register(.iptv) { _ in provider }
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        profiles.markFirstRunProfileSetupComplete()
        let state = AppState(
            accountStore: AccountStore(secureStore: InMemorySecureStore()),
            registry: registry, profilesModel: profiles,
            appAdmissionStore: AppAdmissionStore(defaults: defaults)
        )
        state.bootstrap()
        XCTAssertTrue(state.didAuthenticate(provider.session))
        let accountID = try XCTUnwrap(state.pendingLibrarySelectionAccountIDs.first)
        addTeardownBlock {
            await libraryGate.release()
            await guideGate.release()
        }
        defer { state.guidePreparation.cancel(accountID: accountID) }
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await guideGate.requested), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let requested = await guideGate.requested
        XCTAssertTrue(requested)
        await guideGate.emit(.init(stage: .downloading, completed: 23_600_000, total: 206_700_000))

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let host = UIHostingController(rootView: AnyView(
            SelectLibrariesView(appState: state)
                .environment(\.themePalette, .dark)
                .environment(\.colorScheme, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
        ))
        host.overrideUserInterfaceStyle = .dark
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }

        func capture(_ name: String, isolateDownloadDetail: Bool = false) async throws -> [VNRecognizedTextObservation] {
            try await Task.sleep(for: .milliseconds(350))
            window.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
            var results = request.results ?? []
            if isolateDownloadDetail,
               let title = results.first(where: { $0.topCandidates(1).first?.string == "Downloading guide" }) {
                request.regionOfInterest = CGRect(
                    x: title.boundingBox.minX, y: 0,
                    width: 1 - title.boundingBox.minX, height: title.boundingBox.minY
                )
                try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
                results.removeAll { $0.topCandidates(1).first?.string.contains("MB") == true }
                results += (request.results ?? []).filter { $0.topCandidates(1).first?.string.contains("MB") == true }
            }
            return results
        }

        for action in ["Choose later", "Continue"] {
            if action == "Continue" { await libraryGate.release() }
            let actionDeadline = ContinuousClock.now + .seconds(5)
            var text: [VNRecognizedTextObservation]
            var actionLabel: VNRecognizedTextObservation?
            repeat {
                text = try await capture("tv-guide-setup-\(action)", isolateDownloadDetail: true)
                actionLabel = text.first { $0.topCandidates(1).first?.string == action }
            } while actionLabel == nil && ContinuousClock.now < actionDeadline
            let labels = text.compactMap { $0.topCandidates(1).first?.string }
            let button = try XCTUnwrap(actionLabel, "\(labels)")
            let progress = try XCTUnwrap(text.first {
                $0.topCandidates(1).first?.string.contains("MB") == true
            }, "\(labels)")
            let detail = try XCTUnwrap(progress.topCandidates(1).first)
            let unitRange = try XCTUnwrap(detail.string.range(of: "MB", options: .backwards))
            let detailBounds = try XCTUnwrap(detail.boundingBox(for: unitRange)).boundingBox
            XCTAssertTrue(labels.contains("Downloading guide"), "\(labels)")
            XCTAssertGreaterThan(
                (detailBounds.minY - button.boundingBox.maxY) * window.bounds.height, 24,
                "The download detail must remain above the setup action: \(labels); \(detailBounds); \(button.boundingBox)"
            )
            let focusedItem = try XCTUnwrap(UIFocusSystem.focusSystem(for: window)?.focusedItem)
            let focusedFrame = try XCTUnwrap(NavigationRowFocusRequester.frame(of: focusedItem, relativeTo: window))
            let buttonCenter = CGPoint(
                x: button.boundingBox.midX * window.bounds.width,
                y: (1 - button.boundingBox.midY) * window.bounds.height
            )
            XCTAssertTrue(focusedFrame.contains(buttonCenter), "The setup action must retain native focus.")
        }
        state.confirmLibrarySelection()
        XCTAssertEqual(state.state, .ready)
        XCTAssertEqual(state.guidePreparation.statuses[accountID]?.phase, .loading)

        let store = LiveTVSourcesStore(secureStore: InMemorySecureStore(), namespace: suite)
        try store.save(.init(servers: [.init(id: "playlist", name: "Live channels", accountID: accountID)]))
        host.rootView = AnyView(
            NavigationStack {
                ScrollView {
                    LiveTVSourcesView(
                        store: store, presentation: .settingsPane,
                        serverChoices: [.init(id: accountID, name: "Live channels", userName: "IPTV", kind: .iptv)]
                    )
                    .padding(32)
                }
            }
            .environment(profiles)
            .environment(state.guidePreparation)
            .environment(\.themePalette, .dark)
            .environment(\.colorScheme, .dark)
            .environment(\.locale, Locale(identifier: "en_US"))
        )
        let sources = try await capture("tv-guide-source-progress")
        let sourceLabels = sources.compactMap { $0.topCandidates(1).first?.string }
        XCTAssertTrue(sourceLabels.contains("Downloading guide"), "\(sourceLabels)")
        XCTAssertTrue(sourceLabels.contains { $0.contains("Live channels") }, "\(sourceLabels)")
        await guideGate.release()
        let completionDeadline = ContinuousClock.now + .seconds(5)
        while state.guidePreparation.statuses[accountID]?.phase == .loading,
              ContinuousClock.now < completionDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(state.guidePreparation.statuses[accountID]?.phase, .loaded)
        let finished = try await capture("tv-guide-source-completed")
        XCTAssertTrue(finished.contains { $0.topCandidates(1).first?.string.contains("Guide ready") == true })
    }

    func testAccountSetupKeepsTheSourcesNavigationMounted() async throws {
        let suite = "IPTVSetupNavigationHostedTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let provider = LiveOnlySelectionProvider()
        let registry = ProviderRegistry()
        registry.register(.iptv) { _ in provider }
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        profiles.markFirstRunProfileSetupComplete()
        let store = AccountStore(secureStore: InMemorySecureStore())
        try store.add(
            Account(id: Account.stableID(for: provider.session), from: provider.session),
            token: provider.session.accessToken
        )
        let state = AppState(
            accountStore: store, registry: registry, profilesModel: profiles,
            appAdmissionStore: AppAdmissionStore(defaults: defaults)
        )
        state.bootstrap()
        var mounts = 0
        let controller = UIHostingController(rootView:
            ReturningSourcesNavigationFixture(state: state, didMount: { mounts += 1 })
                .environment(profiles).environment(\.themePalette, ThemePalette.dark)
        )
        let sceneDeadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < sceneDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let mountDeadline = ContinuousClock.now + .seconds(5)
        while mounts == 0, ContinuousClock.now < mountDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(mounts, 1)
        state.addAccount(provider: .iptv)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(state.presentsAccountSetupOverApp)
        state.cancelAuthentication()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(state.state, .ready)
        XCTAssertEqual(mounts, 1)

        state.addAccount(provider: .iptv)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(state.didAuthenticate(provider.session, activateIPTVAccount: true))
        let completionDeadline = ContinuousClock.now + .seconds(5)
        while state.state != .ready, ContinuousClock.now < completionDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(state.state, .ready)
        XCTAssertEqual(mounts, 1, "Account setup must not replace the originating navigation tree.")
    }
    #endif

    func testEnrolledPlaylistAppearsOnTheAlreadyOpenSourcesScreen() async throws {
        try await assertPlaylistAppears(channelCount: 1)
    }

    func testEmptyEventPlaylistAppearsOnTheAlreadyOpenSourcesScreen() async throws {
        try await assertPlaylistAppears(channelCount: 0)
    }

    private func assertPlaylistAppears(channelCount: Int) async throws {
        let suite = "IPTVSourcesHostedTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            if FileManager.default.fileExists(atPath: directory.path) {
                do { try FileManager.default.removeItem(at: directory) }
                catch { XCTFail("Could not remove the owned Sources test cache.") }
            }
        }
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        let profile = profiles.activeProfile
        let secure = InMemorySecureStore()
        let store = LiveTVSourcesStore(secureStore: secure)
        let provider = HostedIPTVSourceProvider(channelCount: channelCount)
        let choices = [LiveTVServerChoice(id: "iptv", name: "Recovered playlist", userName: "IPTV", kind: .iptv)]
        let runtime = LiveTVSourcesRuntime(
            profileID: profile.id, store: store,
            approvals: LiveTVSourceApprovalStore(defaults: defaults, profileID: profile.id, namespace: nil),
            cache: LiveTVIndexedCache(
                url: directory.appendingPathComponent("catalog.sqlite"),
                namespace: profile.id, authorizationScope: "iptv-profile-v1", secureStore: secure
            ),
            loader: HostedIPTVSourceLoader(),
            preferencesStore: LiveTVPreferencesStore(defaults: defaults),
            scanCoordinator: LiveTVChannelScanCoordinator(
                store: LiveTVChannelHealthStore(directory: directory, defaults: defaults, namespace: profile.id)
            ),
            context: { .init(profile: profile, parentalPIN: nil, activeAccountIDs: ["iptv"]) },
            accountAuthorizationID: { "fixture" },
            serverProviderResolver: { id in
                .init(accountID: id, authorizationID: "fixture", kind: .iptv, provider: provider)
            },
            serverChoices: { choices }
        )
        runtime.activate()
        defer { runtime.invalidate() }
        let controller = UIHostingController(rootView:
            NavigationStack {
                ScrollView {
                    LiveTVSourcesView(
                        store: store, catalog: runtime.catalog, presentation: .settingsPane, serverChoices: choices
                    )
                    .padding(32)
                }
            }.environment(profiles).environment(\.themePalette, ThemePalette.dark)
        )
        let deadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let enrollmentDeadline = ContinuousClock.now + .seconds(5)
        while !(await provider.requested), ContinuousClock.now < enrollmentDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(try store.load().servers.isEmpty)
        await provider.release()
        let displayDeadline = ContinuousClock.now + .seconds(5)
        var text = ""
        while ContinuousClock.now < displayDeadline {
            try await Task.sleep(for: .milliseconds(100))
            window.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
            text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            if text.localizedCaseInsensitiveContains("Recovered playlist") { break }
        }
        XCTAssertEqual(try store.load().servers.map(\.accountID), ["iptv"])
        XCTAssertTrue(text.localizedCaseInsensitiveContains("Recovered playlist"), text)
    }

    func testChannelsOnlyPlaylistContinuesWithoutAnEmptyLibraryScreen() async throws {
        let suite = "IPTVLibrarySelectionHostedTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let gate = LibrarySelectionGate()
        addTeardownBlock { await gate.release() }
        let provider = LiveOnlySelectionProvider(gate: gate)
        let account = Account(id: Account.stableID(for: provider.session), from: provider.session)
        let controller: UIViewController
        let completed: () -> Bool
        #if os(tvOS)
        let registry = ProviderRegistry()
        registry.register(.iptv) { _ in provider }
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        profiles.markFirstRunProfileSetupComplete()
        let state = AppState(
            accountStore: AccountStore(secureStore: InMemorySecureStore()),
            registry: registry, profilesModel: profiles,
            appAdmissionStore: AppAdmissionStore(defaults: defaults)
        )
        state.bootstrap()
        XCTAssertTrue(state.didAuthenticate(provider.session))
        XCTAssertEqual(state.pendingLibrarySelectionAccountIDs, [account.id])
        controller = UIHostingController(rootView:
            SelectLibrariesView(appState: state)
                .background { SettingsPageBackground() }
                .environment(\.themePalette, ThemePalette.dark)
                .environment(\.gradientBackgroundsEnabled, true)
        )
        completed = { state.state == .ready && state.pendingLibrarySelectionAccountIDs.isEmpty }
        #else
        let profileStore = ProfileStore(defaults: defaults)
        profileStore.setFirstRunProfileSetupComplete(true)
        let app = PlozziOSAppModel(
            appAdmissionStore: AppAdmissionStore(defaults: defaults),
            accountStore: AccountStore(secureStore: InMemorySecureStore()),
            profileStore: profileStore
        )
        app.accountsProviders.registry.register(.iptv) { _ in provider }
        XCTAssertTrue(app.persist([provider.session]))
        let selectionDeadline = ContinuousClock.now + .seconds(5)
        while app.pendingLibrarySelection == nil, ContinuousClock.now < selectionDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(app.pendingLibrarySelection?.accountIDs, [account.id])
        controller = UIHostingController(rootView:
            PlozziOSLibrarySelectionView(
                appModel: app, accountIDs: [account.id]
            ).environment(\.themePalette, ThemePalette.dark)
                .environment(\.gradientBackgroundsEnabled, true)
        )
        completed = { app.pendingLibrarySelection == nil }
        #endif
        controller.overrideUserInterfaceStyle = .dark
        let sceneDeadline = ContinuousClock.now + .seconds(5)
        while !UIApplication.shared.connectedScenes.contains(where: { $0.activationState == .foregroundActive }),
              ContinuousClock.now < sceneDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let requestDeadline = ContinuousClock.now + .seconds(5)
        while !(await gate.requested), ContinuousClock.now < requestDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(200))
        window.layoutIfNeeded()
        #if os(iOS)
        func containsClippingList(_ view: UIView) -> Bool {
            view is UICollectionView || view is UITableView || view.subviews.contains(where: containsClippingList)
        }
        XCTAssertFalse(containsClippingList(controller.view),
                       "The discovery card must not inherit a Form row's different corner mask.")
        #endif
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "library-selection-gradient"
        attachment.lifetime = .keepAlways
        add(attachment)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        XCTAssertTrue(text.contains("Finding your libraries"), text)
        XCTAssertTrue(text.contains("Choose later"), text)
        await gate.release()
        let deadline = ContinuousClock.now + .seconds(5)
        while !completed(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(completed(), "A successful channels-only playlist must not require an empty library selection.")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(completed(), "Replacing the loading surface must not restart library discovery.")
    }
}

#if os(tvOS)
private struct ReturningSourcesNavigationFixture: View {
    let state: AppState
    let didMount: () -> Void
    @State private var path = ["Live TV", "Sources"]

    var body: some View {
        Group {
            if state.rootPresentationState == .ready {
                NavigationStack(path: $path) {
                    Text("Settings")
                        .navigationDestination(for: String.self) { Text($0) }
                }
                .onAppear(perform: didMount)
            }
        }
        .modifier(AccountSetupOverlay(appState: state, deviceColorScheme: .dark))
    }
}
#endif

private actor HostedIPTVSourceProvider: ServerLiveTVProviding {
    let channelCount: Int
    private(set) var requested = false
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(channelCount: Int) { self.channelCount = channelCount }

    func liveTVAvailability() async throws -> ServerLiveTVAvailability {
        requested = true
        if !released { await withCheckedContinuation { continuation = $0 } }
        return .init(status: channelCount > 0 ? .available : .noChannels, channelCount: channelCount)
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }

    func liveTVChannels() async throws -> [ServerLiveTVChannel] {
        (0..<channelCount).map { .init(id: "channel-\($0)", name: "IPTV channel \($0)") }
    }
    func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] { [] }
    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease { throw ServerLiveTVError.tunerUnavailable }
}

@MainActor @Observable
private final class LiveTVCatalogAdmission {
    var isAuthorized: Bool
    init(isAuthorized: Bool) { self.isAuthorized = isAuthorized }
}

private struct HostedIPTVSourceLoader: LiveTVSourceLoading {
    func loadPlaylist(from url: URL) async throws -> LiveTVPlaylistImport {
        XCTFail("Sources restoration must not download a playlist.")
        throw LiveTVSourceImportError.invalidResponse
    }
    func loadGuide(from url: URL, channels: [LiveTVChannel], now: Date) async throws -> LiveTVGuideImport {
        XCTFail("Sources restoration must not download a guide.")
        throw LiveTVSourceImportError.invalidResponse
    }
}

private struct LiveOnlySelectionProvider: MediaProvider {
    let gate: LibrarySelectionGate?

    init(gate: LibrarySelectionGate? = nil) { self.gate = gate }

    let kind: ProviderKind = .iptv
    let session = UserSession(
        server: MediaServer(id: "playlist", name: "Live channels",
                            baseURL: URL(string: "https://playlist.example.test")!, provider: .iptv),
        userID: "viewer", userName: "IPTV", deviceID: "fixture", accessToken: "fixture"
    )

    func libraries() async throws -> [MediaLibrary] {
        await gate?.wait()
        return []
    }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        .init(items: [], startIndex: 0, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}

private actor LibrarySelectionGate {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var released = false
    private(set) var requested = false

    func wait() async {
        requested = true
        guard !released else { return }
        await withCheckedContinuation { continuations.append($0) }
    }

    func release() {
        released = true
        continuations.forEach { $0.resume() }
        continuations.removeAll()
    }
}

#if os(tvOS)
private struct GuideSelectionProvider: MediaProvider, ServerLiveTVProviding {
    let libraryGate: LibrarySelectionGate
    let guideGate: GuideSelectionGate
    private let base = LiveOnlySelectionProvider()
    var kind: ProviderKind { base.kind }
    var session: UserSession { base.session }

    func libraries() async throws -> [MediaLibrary] {
        await libraryGate.wait()
        return []
    }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func item(id: String) async throws -> MediaItem { throw AppError.notFound }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        .init(items: [], startIndex: 0, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
    func liveTVAvailability() async throws -> ServerLiveTVAvailability {
        .init(status: .available, channelCount: 1, supportsGuide: true)
    }
    func liveTVChannels() async throws -> [ServerLiveTVChannel] { [.init(id: "one", name: "One")] }
    func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] {
        await guideGate.wait()
        return [.init(id: "show", channelID: "one", title: "Show", startDate: from, endDate: to)]
    }
    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease {
        throw ServerLiveTVError.unsupportedAPI
    }
}

private actor GuideSelectionGate {
    private(set) var requested = false
    private var released = false
    private var pending: CheckedContinuation<Void, Never>?
    private var report: ServerLiveTVGuideProgress.Handler?

    func wait() async {
        report = ServerLiveTVGuideProgress.report
        requested = true
        if !released { await withCheckedContinuation { pending = $0 } }
    }

    func emit(_ progress: ServerLiveTVGuideProgress) { report?(progress) }

    func release() {
        released = true
        pending?.resume()
        pending = nil
    }
}
#endif
