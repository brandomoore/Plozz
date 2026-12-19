import AppKit
import CoreModels
import FeatureAuthCore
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

    func testAttributionsSearchOpensSupportAndAllNoticesCanScrollToTheLastLicense() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let catalog = MacSettingsCatalog(session: session)
        XCTAssertEqual(catalog.pages["attributions"], .support)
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

    func testReleaseArchiveUsesBundledNotesAndKeepsPlatformSpecificChangesSeparate() async throws {
        let bundled = try await MacReleaseArchive.load()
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
