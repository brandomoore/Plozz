import AppKit
import CoreModels
import FeatureAuthCore
import FeatureSyncSetup
@testable import CoreNetworking
import SwiftUI
import Vision
import XCTest
@testable import AppShellMac

@MainActor
final class MacSupportSettingsTests: XCTestCase {
    private struct Reading: Equatable {
        let locale: Locale
        let direction: LayoutDirection
        let model: ObjectIdentifier?
    }

    private struct LanguageProbe: View {
        @Environment(\.locale) private var locale
        @Environment(\.layoutDirection) private var direction
        @Environment(AppLanguageSettingsModel.self) private var model: AppLanguageSettingsModel?
        let report: (Reading) -> Void

        var body: some View {
            let reading = Reading(locale: locale, direction: direction, model: model.map(ObjectIdentifier.init))
            Text(AppLanguage.systemOptionTitle)
                .onChange(of: reading, initial: true) { _, value in report(value) }
        }
    }

    func testLiveLanguageChangeMirrorsBothScenesAndSystemRestoresInheritedValues() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "second", defaults: defaults)
        let model = viewer.appLanguage
        let inherited = Locale(identifier: "en-GB")
        var readings: [Int: Reading] = [:]
        let windows = (0..<2).map { index in
            let window = offscreenWindow(size: CGSize(width: 400, height: 180))
            window.contentView = NSHostingView(rootView: VStack {
                if index == 1 { MacLanguagePicker(model: model) }
                LanguageProbe { readings[index] = $0 }
            }
            .macAppLanguage(model)
            .environment(\.locale, inherited)
            .environment(\.layoutDirection, .leftToRight))
            window.orderBack(nil)
            return window
        }
        defer { windows.forEach { $0.close() } }

        for language in [AppLanguage.system, .explicit("ar"), .explicit("fr"), .system] {
            model.language = language
            let expected = Reading(locale: language.locale ?? inherited,
                                   direction: language == .explicit("ar") ? .rightToLeft : .leftToRight,
                                   model: ObjectIdentifier(model))
            let deadline = ContinuousClock.now + .seconds(5)
            while readings[0] != expected || readings[1] != expected {
                guard ContinuousClock.now < deadline else {
                    return XCTFail("Expected both windows to receive \(expected), observed \(readings)")
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(AppLanguageSettingsStore(defaults: defaults, namespace: "second").load(), language)
            XCTAssertEqual(AppLanguageSettingsStore(defaults: defaults).load(), .system)
        }
    }

    func testCopyUsesOnlyThePreviewedPrivacyFilteredSnapshot() throws {
        let entry = PlozzLog.LogEntry(id: UUID(), date: Date(), level: .error, category: "private-category",
                                      message: "private-server.example.invalid/private-title")
        let version = AppVersionIdentity(infoDictionary: [
            "CFBundleShortVersionString": "2.1", "CFBundleVersion": "45", "PlozzDevelopmentFeature": "private-label"
        ])
        let report = MacLocalDiagnostics(version: version, entries: [entry])
        XCTAssertTrue(report.hasActivity)
        XCTAssertTrue(report.text.contains("2.1 (45)"))
        XCTAssertTrue(report.text.contains("category=other level=error"))
        XCTAssertFalse(report.text.contains("private"))
        XCTAssertFalse(report.text.contains(entry.id.uuidString))
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        XCTAssertTrue(report.copy(to: clipboard))
        XCTAssertEqual(clipboard.string(forType: .string), report.text)
        XCTAssertNil(MacSupportSettings.reportURL.query)
        let feedback = try XCTUnwrap(MacSupportSettings.feedbackURL)
        XCTAssertEqual(URLComponents(url: feedback, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name), ["subject"])
    }

    func testAppreciationCardDismissesWithoutOpeningAndStarsOnlyOnRequest() async throws {
        var dismissed = 0
        var opened: [URL] = []
        let host = NSHostingView(rootView: MacAppreciationCard { dismissed += 1 }
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.openURL, OpenURLAction { url in
                opened.append(url)
                return .handled
            }))
        let window = offscreenWindow(size: .init(width: 440, height: 200))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        _ = try await renderedPoint("Enjoying Plozz", in: host, capture: "Mac-Appreciation")
        try click(window, at: try await renderedPoint("Dismiss", in: host))
        XCTAssertEqual(dismissed, 1)
        XCTAssertTrue(opened.isEmpty)
        try click(window, at: try await renderedPoint("Star on GitHub", in: host))
        XCTAssertEqual(dismissed, 2)
        XCTAssertEqual(opened, [AppLinks.repository])
    }

    func testHelpAndAboutStayReachableWithoutScrolling() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let catalog = MacSettingsCatalog(session: session)
        let index = SettingsSearchIndex(entries: catalog.entries, locale: .init(identifier: "en"))
        XCTAssertEqual(index.results(for: "Report code").first?.id, "send-diagnostics")
        XCTAssertFalse(session.diagnosticSharing.isEnabled)
        let host = NSHostingView(rootView: MacPlaybackSettings(session: session, page: .appearance)
            .defaultAppStorage(defaults).environment(\.locale, Locale(identifier: "en_US"))
            .environment(\._accessibilityReduceMotion, true))
        let window = offscreenWindow(size: .init(width: 800, height: 580))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try click(window, at: try await renderedPoint("Help & Diagnostics", in: host))
        _ = try await renderedPoint("Send Diagnostics", in: host, capture: "Mac-Help")
        try click(window, at: try await renderedPoint("About", in: host))
        _ = try await renderedPoint("Attributions", in: host, capture: "Mac-About")
        XCTAssertFalse(session.diagnosticSharing.isEnabled)
    }

    func testReturningParticipantCanDeclineBothKindsOfSharing() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CrashReportingSettingsStore(defaults: defaults)
        store.save(.init(isEnabled: true, consentVersion: 1))
        let session = try startupSession(defaults)
        var presented = true
        var backgroundClicks = 0
        let host = NSHostingView(rootView: Button("Background") { backgroundClicks += 1 }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .macDiagnosticConsent(session, isPresented: Binding(get: { presented }, set: { presented = $0 }))
            .environment(\.locale, Locale(identifier: "en_US")))
        let window = offscreenWindow(size: .init(width: 760, height: 400))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        _ = try await renderedPoint("Help improve Plozz", in: host, capture: "Mac-Returning-Consent")
        _ = try await renderedPoint("Sure", in: host)
        try click(window, at: try await renderedPoint("Background", in: host))
        XCTAssertEqual(backgroundClicks, 0)
        XCTAssertTrue(presented)
        XCTAssertTrue(session.diagnosticSharing.diagnosticsHaveChanged)
        try click(window, at: try await renderedPoint("No Thanks", in: host))
        XCTAssertFalse(presented)
        XCTAssertFalse(session.diagnosticSharing.needsConsent)
        XCTAssertFalse(store.load().authorizesSharing)
    }

    func testManualReportRequiresConsentAndReturnsACopyableReference() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = try startupSession(defaults)
        let reference = DiagnosticReference()
        var submitted: [String] = []
        let host = NSHostingView(rootView: Form {
            MacDiagnosticSubmission(session: session, configured: true, consent: .constant(false)) { note in
                submitted.append(note)
                return .sent(reference)
            }
        }.formStyle(.grouped).environment(\.locale, Locale(identifier: "en_US")))
        let window = keyboardFixtureWindow(size: .init(width: 550, height: 440))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        window.makeKey()
        defer { window.close() }
        try click(window, at: try await renderedPoint("What went wrong", in: host))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("  Opening video skipped  ", replacementRange: editor.selectedRange())
        let send = try await renderedPoint("Send", in: host)
        try click(window, at: send)
        XCTAssertTrue(submitted.isEmpty)
        session.diagnosticSharing.isEnabled = true
        _ = try await renderedPoint("Opening video skipped", in: host)
        XCTAssertTrue(submitted.isEmpty)
        try click(window, at: try await renderedPoint("Send", in: host))
        _ = try await renderedPoint("Copy code", in: host, capture: "Mac-Report-Code")
        XCTAssertEqual(submitted, ["Opening video skipped"])
        XCTAssertTrue(reference.issueDraftURL.absoluteString.contains("report-code=\(reference.code)"))
    }

    func testAttributionsSearchOpensAboutAndAllNoticesCanScrollToTheLastLicense() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let catalog = MacSettingsCatalog(session: session)
        XCTAssertEqual(catalog.pages["attributions"], .about)
        XCTAssertTrue(catalog.entries.contains { $0.id == "attributions" })
        let host = NSHostingView(rootView: MacAttributions().environment(\.locale, Locale(identifier: "fr_FR")))
        let window = offscreenWindow(size: .init(width: 570, height: 470))
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func scrollView(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap(scrollView).first
        }
        func verify(_ phrase: String, name: String) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            repeat {
                await Task.yield()
                let frame = try renderedShelf(host)
                let scan = VNRecognizeTextRequest()
                scan.recognitionLanguages = ["en-US"]
                try VNImageRequestHandler(cgImage: XCTUnwrap(frame.cgImage)).perform([scan])
                let words = scan.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ") ?? ""
                if words.contains(phrase) {
                    let image = XCTAttachment(data: try XCTUnwrap(frame.representation(using: .png, properties: [:])),
                                              uniformTypeIdentifier: "public.png")
                    image.name = name
                    image.lifetime = .keepAlways
                    add(image)
                    return
                }
            } while ContinuousClock.now < deadline
            XCTFail("Missing attribution: \(phrase)")
        }
        try await verify("free and open source", name: "Attributions-First")
        let scroll = try XCTUnwrap(scrollView(host))
        let document = try XCTUnwrap(scroll.documentView)
        let clip = scroll.contentView
        clip.scroll(to: .init(x: 0, y: document.isFlipped ? document.bounds.maxY - clip.bounds.height : 0))
        scroll.reflectScrolledClipView(clip)
        try await verify("SIL Open Font License", name: "Attributions-Last")
    }
}

@MainActor
extension XCTestCase {
    func startupNotes(_ defaults: UserDefaults, current: String = "release/003") throws -> ReleaseNotesModel {
        let catalog = try ReleaseNotesCatalog(releases: [
            .init(id: "release/004", version: "1.3.0", build: 4, releasedAt: "2026-01-04",
                  sections: [.init(category: .new, items: [.init(text: "Future desktop", platforms: [.macOS])])]),
            .init(id: "release/003", version: "1.2.0", build: 3, releasedAt: "2026-01-03",
                  sections: [.init(category: .updated, items: [
                    .init(text: "Desktop controls", platforms: [.macOS]),
                    .init(text: "Mobile controls", platforms: [.iOS]), .init(text: "Paired update")
                  ])]),
            .init(id: "release/002", version: "1.1.0", build: 2, releasedAt: "2026-01-02",
                  sections: [.init(category: .fixed, items: [.init(text: "TV controls", platforms: [.tvOS])])]),
            .init(id: "release/001", version: "1.0.0", build: 1, releasedAt: "2026-01-01",
                  sections: [.init(category: .new, items: [.init(text: "First desktop", platforms: [.macOS])])])
        ])
        return ReleaseNotesModel(catalog: catalog, currentReleaseID: current, store: ReleaseNotesStore(defaults: defaults))
    }
}

extension MacSupportSettingsTests {
    private func startupSession(_ defaults: UserDefaults) throws -> MacSession {
        let session = MacSession(defaults: defaults, initialVolume: 0, liveTVStorage: InMemorySecureStore())
        session.releaseNotes = try startupNotes(defaults)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        if session.cloud.needsChoice { session.cloud.setEnabled(false) }
        return session
    }

    func testStartupNotesWaitForSetupAndShowOnlyUnseenMacChangesUntilDismissed() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ReleaseNotesStore(defaults: defaults)
        store.saveLastSeenReleaseID("release/001")
        let session = try startupSession(defaults)
        let viewer = try XCTUnwrap(session.viewer)
        let window = offscreenWindow(size: .init(width: 760, height: 480))
        window.contentView = NSHostingView(rootView: MacRootView(session: session))
        window.orderBack(nil)
        defer { window.close() }
        try session.moveSetup(viewer, to: .theme)
        try session.moveSetup(viewer, to: .lockOffer)
        XCTAssertFalse(session.canPresentReleaseNotes)
        XCTAssertFalse(session.releaseNotes.hasPendingStartupNotes)
        XCTAssertNil(window.attachedSheet)
        session.busy = true
        try session.moveSetup(viewer, to: nil)
        XCTAssertFalse(session.canPresentReleaseNotes)
        XCTAssertEqual(store.loadLastSeenReleaseID(), "release/001")
        session.receiveURL(try XCTUnwrap(URL(string: SyncSetupSourceInvite().encoded())))
        defer { session.setupInvitations.cancel() }
        session.busy = false
        try await waitForSheet(window, open: true)
        let invitation = try XCTUnwrap(window.attachedSheet)
        XCTAssertNotNil(session.setupInvitations.active)
        XCTAssertFalse(session.releaseNotes.hasPendingStartupNotes)
        session.setupInvitations.cancel()
        let deadline = ContinuousClock.now + .seconds(5)
        while window.attachedSheet === invitation, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await waitForSheet(window, open: true)
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertFalse(sheet === invitation)
        let content = try XCTUnwrap(sheet.contentView)
        _ = try await renderedPoint("Desktop controls", in: content, capture: "Mac startup notes")
        XCTAssertEqual(session.releaseNotes.pendingVersionGroups.flatMap(\.sections).flatMap(\.items).map(\.text),
                       ["Desktop controls"])
        XCTAssertEqual(store.loadLastSeenReleaseID(), "release/001")
        session.busy = true
        try await waitForSheet(window, open: false)
        XCTAssertTrue(session.releaseNotes.hasPendingStartupNotes)
        XCTAssertEqual(store.loadLastSeenReleaseID(), "release/001")
        session.busy = false
        try await waitForSheet(window, open: true)
        let resumed = try XCTUnwrap(window.attachedSheet)
        let done = try await renderedPoint("Done", in: XCTUnwrap(resumed.contentView))
        try click(resumed, at: done)
        try await waitForSheet(window, open: false)
        XCTAssertEqual(store.loadLastSeenReleaseID(), "release/003")
        let reopened = try startupNotes(defaults)
        reopened.prepareForStartup()
        XCTAssertFalse(reopened.hasPendingStartupNotes)
        XCTAssertTrue(reopened.showsOnStartup)
    }

    func testStartupOptOutRequiresConfirmationAndCanBeReenabledWithoutBacklog() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ReleaseNotesStore(defaults: defaults)
        store.saveLastSeenReleaseID("release/001")
        let session = try startupSession(defaults)
        let viewer = try XCTUnwrap(session.viewer)
        try session.moveSetup(viewer, to: .lockOffer)
        try session.moveSetup(viewer, to: nil)
        let window = offscreenWindow(size: .init(width: 800, height: 760))
        window.contentView = NSHostingView(rootView: MacRootView(session: session).environment(\.accessibilityEnabled, true))
        window.orderFront(nil)
        defer { window.close() }
        try await waitForSheet(window, open: true)
        let sheet = try XCTUnwrap(window.attachedSheet)
        let content = try XCTUnwrap(sheet.contentView)
        func disableButton(_ node: Any, depth: Int = 0) -> AnyObject? {
            guard depth < 16 else { return nil }
            let element = node as AnyObject
            if element.accessibilityRole?() == .button,
               (element.accessibilityLabel?() ?? element.accessibilityTitle?()) == "Don’t Show Again" { return element }
            for child in element.accessibilityChildren?() ?? [] {
                if let found = disableButton(child, depth: depth + 1) { return found }
            }
            return nil
        }
        for confirm in [false, true] {
            _ = try await renderedPoint("Show Again", in: content)
            XCTAssertTrue(try XCTUnwrap(disableButton(sheet)).accessibilityPerformPress?() == true)
            try await waitForSheet(sheet, open: true)
            let alert = try XCTUnwrap(sheet.attachedSheet)
            if confirm {
                _ = try XCTUnwrap(disableButton(alert)).accessibilityPerformPress?()
            } else {
                alert.cancelOperation(nil)
                try await waitForSheet(sheet, open: false)
                XCTAssertTrue(store.loadShowsOnStartup())
                XCTAssertTrue(session.releaseNotes.hasPendingStartupNotes)
                XCTAssertEqual(store.loadLastSeenReleaseID(), "release/001")
            }
        }
        try await waitForSheet(window, open: false)
        XCTAssertFalse(store.loadShowsOnStartup())
        XCTAssertEqual(store.loadLastSeenReleaseID(), "release/003")
        let update = try startupNotes(defaults, current: "release/004")
        update.prepareForStartup()
        XCTAssertFalse(update.hasPendingStartupNotes)
        XCTAssertEqual(store.loadLastSeenReleaseID(), "release/004")
        let catalog = MacSettingsCatalog(session: session)
        XCTAssertEqual(catalog.pages["release-notes-startup"], .about)
        XCTAssertTrue(catalog.entries.contains { $0.id == "release-notes-startup" })
        let settings = NSHostingView(rootView: MacAboutSettings(notes: update)
            .formStyle(.grouped).environment(session).environment(\.locale, Locale(identifier: "en_US")))
        window.contentView = settings
        let history = try await renderedPoint("Release Notes", in: settings)
        try click(window, at: history)
        try await waitForSheet(window, open: true)
        let historySheet = try XCTUnwrap(window.attachedSheet)
        let archive = try XCTUnwrap(historySheet.contentView)
        _ = try await renderedPoint("First desktop", in: archive)
        let done = try await renderedPoint("Done", in: archive)
        try click(historySheet, at: done)
        try await waitForSheet(window, open: false)
        XCTAssertFalse(store.loadShowsOnStartup())
        XCTAssertEqual(store.loadLastSeenReleaseID(), "release/004")
        let toggle = try await renderedPoint("Show release notes on startup", in: settings)
        try click(window, at: toggle)
        XCTAssertTrue(store.loadShowsOnStartup())
        let reopened = try startupNotes(defaults, current: "release/004")
        reopened.prepareForStartup()
        XCTAssertFalse(reopened.hasPendingStartupNotes)
    }

    func testStartupBaselineAndNonMacUpdatesAdvanceSilently() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ReleaseNotesStore(defaults: defaults)
        for release in ["release/001", "release/002"] {
            let model = try startupNotes(defaults, current: release)
            model.prepareForStartup()
            XCTAssertFalse(model.hasPendingStartupNotes)
            XCTAssertEqual(store.loadLastSeenReleaseID(), release)
        }
        let preview = try startupNotes(defaults, current: "")
        preview.prepareForStartup()
        XCTAssertFalse(preview.hasPendingStartupNotes)
        XCTAssertEqual(store.loadLastSeenReleaseID(), "release/002")
    }

    func testReleaseArchiveUsesBundledNotesAndKeepsPlatformSpecificChangesSeparate() async throws {
        let bundled = try await MacReleaseArchive.load(catalog: ReleaseNotesCatalog.load())
        XCTAssertFalse(bundled.mobile.isEmpty)
        XCTAssertFalse(bundled.television.isEmpty)
        let catalog = try ReleaseNotesCatalog(releases: [
            ReleaseNotesRelease(id: "release/001", version: "1.0.0", build: 1, releasedAt: "2026-01-01",
                                sections: [.init(category: .new, items: [
                                    .init(text: "Both"),
                                    .init(text: "Desktop", platforms: [.macOS]),
                                    .init(text: "Mobile", platforms: [.iOS]),
                                    .init(text: "TV", platforms: [.tvOS])
                                ])])
        ])
        let archive = MacReleaseArchive(catalog: catalog)
        XCTAssertEqual(archive.mac.first?.sections.first?.items.map(\.text), ["Desktop"])
        XCTAssertEqual(archive.mobile.first?.sections.first?.items.map(\.text), ["Both", "Mobile"])
        XCTAssertEqual(archive.television.first?.sections.first?.items.map(\.text), ["Both", "TV"])
    }
}
