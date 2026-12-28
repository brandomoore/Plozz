#if os(iOS) && DEBUG
@testable import AppRuntime
import CoreModels
import CoreNetworking
import CoreSecureStore
import CoreUI
@testable import FeatureLiveTV
import FeatureLiveTVCore
import Foundation
import ProviderIPTV
import SwiftUI
import Synchronization
import UIKit
import XCTest

/// A hosted guide component workload, not app-navigation or physical-device first-pixel timing.
@MainActor
final class LiveTVGuideFirstVisibleTests: XCTestCase {
    func testPerformanceFirstVisibleLargeAccountGuide() async throws {
        try PerformanceProbe.requireEnabled()
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 3_600) * 3_600)
        let bodies = GuideVisibleFixture.bodies(now: now)
        try await PerformanceProbe.measure(self, scenario: "guide-first-visible-mobile") {
            var fixture = try await GuideVisibleFixture.make(bodies: bodies, now: now)
            do {
                let result = try await self.measure(fixture)
                await fixture.close()
                return result
            } catch {
                await fixture.close()
                throw error
            }
        }
    }

    private func measure(_ fixture: GuideVisibleFixture) async throws -> [String: Int] {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        XCTAssertEqual(scene.activationState, .foregroundActive)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        var result = ["channels": 28_000, "sources": 2, "xmltvProgrammes": 111_992]
        var loads: [Task<Void, Never>] = []
        defer { loads.forEach { $0.cancel() } }

        for opening in ["cold", "warm"] {
            let (model, imports) = fixture.makeModels()
            let host = UIHostingController(rootView:
                PreviewGuideFixture(model: model, imports: imports, now: fixture.now)
                    .background(Color.black)
                    .environment(\.themePalette, .dark)
                    .environment(\.scenePhase, .active)
                    .preferredColorScheme(.dark)
            )
            fixture.trace.begin()
            window.rootViewController = host
            window.makeKeyAndVisible()
            loads.append(Task { await imports.reload(into: model, forceServerRefresh: false) })
            let first = try await visible(
                source: 0, model: model, imports: imports, fixture: fixture, window: window, phase: opening
            )
            result.merge(first.mapKeys { "\(opening)\($0)" }, uniquingKeysWith: { _, new in new })
            XCTAssertEqual(model.channels.count, 28_000, "Both real saved account catalogues must be admitted.")
            if opening == "cold" {
                fixture.trace.begin()
                model.configuredSourceID = "source-1"
                let switched = try await visible(
                    source: 1, model: model, imports: imports, fixture: fixture, window: window, phase: "switch"
                )
                result.merge(switched.mapKeys { "switch\($0)" }, uniquingKeysWith: { _, new in new })
            }
            window.rootViewController = nil
            loads.forEach { $0.cancel() }
            // Cancellation releases this component's wait, not the held server response.
            for load in loads { await load.value }
            loads.removeAll()
        }
        return result
    }

    private func visible(
        source: Int, model: LiveTVPrototypeModel, imports: LiveTVPrototypeImportModel,
        fixture: GuideVisibleFixture, window: UIWindow, phase: String
    ) async throws -> [String: Int] {
        let title = GuideVisibleFixture.title(source: source, channel: 1, slot: 0)
        let deadline = ContinuousClock.now.advanced(by: .seconds(45))
        var found: (UILabel, UIKitGuideTileButton, LiveTVPrototypeProgram, CGRect)?
        var channelID: String?
        while ContinuousClock.now < deadline {
            if channelID == nil {
                channelID = imports.serverChannelReferences.first {
                    $0.value.sourceID == "source-\(source)" && $0.value.channelID == "live:1"
                }?.key
            }
            if let channelID, let program = model.currentProgram(for: channelID), program.title == title {
                fixture.trace.mark(source, "Model")
                for label in labels(window) where label.text?.hasPrefix("Source \(source) News ") == true {
                    guard let tile = ancestor(of: label, as: UIKitGuideTileButton.self),
                          imports.serverChannelReferences[tile.target.channelID]?.sourceID == "source-\(source)",
                          let visibleProgram = model.currentProgram(for: tile.target.channelID),
                          case .program(_, let programID, _) = tile.target, programID == visibleProgram.id,
                          label.text == visibleProgram.title,
                          let clipped = visibleBounds(label, in: window),
                          fixture.trace.nativePending(source) > 0 else { continue }
                    let text = label.convert(label.textRect(forBounds: label.bounds, limitedToNumberOfLines: label.numberOfLines),
                                             to: window)
                    let visibleText = clipped.intersection(text)
                    guard visibleText.height >= text.height - 1,
                          visibleText.width >= min(120, text.width),
                          visibleText.minX <= text.minX + 1 else { continue }
                    found = (label, tile, visibleProgram, visibleText)
                    break
                }
            }
            if found != nil { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        if found == nil {
            let candidates = labels(window).filter { $0.text?.hasPrefix("Source ") == true }.prefix(24).map {
                "\($0.text ?? "") frame=\($0.convert($0.bounds, to: window)) clipped=\(String(describing: visibleBounds($0, in: window)))"
            }
            attach(
                evidence: """
                phase=\(phase) timedOut=true channels=\(model.channels.count) selectedSource=\(String(describing: model.configuredSourceID))
                nativePending=\(fixture.trace.nativePending(source)) nativeCompleted=\(fixture.trace.nativeCompleted(source))
                stages=\(fixture.trace.snapshot(source))
                \(candidates.joined(separator: "\n"))
                """,
                window: window, phase: "\(phase)-timeout"
            )
        }
        let (label, tile, program, clipped) = try XCTUnwrap(found, "\(phase): bounded programme was not visible without interaction")
        fixture.trace.mark(source, "Visible")
        XCTAssertGreaterThan(program.end.timeIntervalSince(program.start), 0)
        XCTAssertLessThanOrEqual(program.end.timeIntervalSince(program.start), 4 * 3_600)
        XCTAssertEqual(imports.serverGuideState(channelID: program.channelID, from: fixture.now,
                                                to: fixture.now.addingTimeInterval(6 * 3_600)), .loading)
        XCTAssertFalse(fixture.gate.isReleased)
        XCTAssertGreaterThan(fixture.trace.nativePending(source), 0, "A real native HTTP request must still be held.")
        XCTAssertEqual(fixture.trace.nativeCompleted(source), 0)
        let stages = try fixture.trace.stages(source)
        XCTAssertLessThanOrEqual(stages["IndexUs"]!, stages["PreviewUs"]!)
        XCTAssertLessThanOrEqual(stages["PreviewUs"]!, stages["ModelUs"]!)
        XCTAssertLessThanOrEqual(stages["ModelUs"]!, stages["VisibleUs"]!)
        let evidence = """
        phase=\(phase) channel=\(program.channelID) programme=\(program.id) text=\(label.text ?? "")
        window=\(window.bounds) label=\(label.convert(label.bounds, to: window))
        tile=\(tile.convert(tile.bounds, to: window)) visibleText=\(clipped)
        nativePending=\(fixture.trace.nativePending(source)) nativeCompleted=\(fixture.trace.nativeCompleted(source))
        \(stages.sorted { $0.key < $1.key })
        """
        print("GUIDE_FIRST_VISIBLE \(evidence.replacingOccurrences(of: "\n", with: " "))")
        attach(evidence: evidence, window: window, phase: phase)
        return stages
    }

    private func attach(evidence: String, window: UIWindow, phase: String) {
        let text = XCTAttachment(string: evidence)
        text.name = "guide-first-visible-\(phase)-bounds"
        text.lifetime = .keepAlways
        add(text)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { context in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let screenshot = XCTAttachment(image: image)
        screenshot.name = "guide-first-visible-\(phase)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func labels(_ view: UIView) -> [UILabel] {
        (view as? UILabel).map { [$0] } ?? view.subviews.flatMap(labels)
    }

    private func ancestor<T: UIView>(of view: UIView, as type: T.Type) -> T? {
        if let match = view as? T { return match }
        return view.superview.flatMap { ancestor(of: $0, as: type) }
    }

    private func visibleBounds(_ view: UIView, in window: UIWindow) -> CGRect? {
        guard view.window === window, !view.bounds.isEmpty else { return nil }
        var bounds = view.convert(view.bounds, to: window).intersection(window.bounds)
        var current: UIView? = view
        while let node = current {
            guard !node.isHidden, node.alpha > 0.01 else { return nil }
            if node.clipsToBounds { bounds = bounds.intersection(node.convert(node.bounds, to: window)) }
            current = node.superview
        }
        return bounds.isNull || bounds.isEmpty ? nil : bounds
    }
}

private extension Dictionary where Key == String, Value == Int {
    func mapKeys(_ transform: (String) -> String) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: map { (transform($0.key), $0.value) })
    }
}

private final class GuideVisibleTrace: Sendable {
    private struct State {
        var origin = DispatchTime.now().uptimeNanoseconds
        var times: [String: Int] = [:]
        var pending: [Int: Int] = [:]
        var completed: [Int: Int] = [:]
    }
    private let state = Mutex(State())
    func begin() { state.withLock { $0.origin = DispatchTime.now().uptimeNanoseconds; $0.times = [:] } }
    func mark(_ source: Int, _ stage: String) {
        state.withLock {
            let key = "\(source)-\(stage)Us"
            if $0.times[key] == nil { $0.times[key] = Int((DispatchTime.now().uptimeNanoseconds - $0.origin) / 1_000) }
        }
    }
    func nativeStarted(_ source: Int) { state.withLock { $0.pending[source, default: 0] += 1 } }
    func nativeFinished(_ source: Int, completed: Bool) {
        state.withLock {
            $0.pending[source, default: 0] -= 1
            if completed { $0.completed[source, default: 0] += 1 }
        }
    }
    func nativePending(_ source: Int) -> Int { state.withLock { $0.pending[source, default: 0] } }
    func nativeCompleted(_ source: Int) -> Int { state.withLock { $0.completed[source, default: 0] } }
    func snapshot(_ source: Int) -> [String: Int] {
        state.withLock { $0.times.filter { $0.key.hasPrefix("\(source)-") } }
    }
    func stages(_ source: Int) throws -> [String: Int] {
        try state.withLock { value in
            try Dictionary(uniqueKeysWithValues: ["Provider", "Index", "Preview", "Published", "Model", "Visible"].map {
                let key = "\($0)Us"
                return (key, try XCTUnwrap(value.times["\(source)-\(key)"], "Missing \(key) for source \(source)"))
            })
        }
    }
}

private final class GuideNativeGate: Sendable {
    private struct State {
        var released = false
        var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    }
    private let state = Mutex(State())
    var isReleased: Bool { state.withLock { $0.released } }
    func wait() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                state.withLock {
                    if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                    else if $0.released { continuation.resume() }
                    else { $0.waiters[id] = continuation }
                }
            }
        } onCancel: {
            self.state.withLock { $0.waiters.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }
    func release() {
        let waiters = state.withLock {
            $0.released = true
            defer { $0.waiters.removeAll() }
            return Array($0.waiters.values)
        }
        for waiter in waiters { waiter.resume() }
    }
}

@MainActor
private struct GuideVisibleFixture {
    let root: URL
    let now: Date
    let server: IPTVTestHTTPServer
    var providers: [GuideMeasuredProvider]
    let gate: GuideNativeGate
    let trace: GuideVisibleTrace
    let lifecycle: ApplicationStorageLifecycle

    static func title(source: Int, channel: Int, slot: Int) -> String {
        "Source \(source) News \(String(format: "%05d", channel)) Hour \(slot)"
    }

    static func bodies(now: Date) -> [String: Data] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss Z"
        let times = (0...4).map { formatter.string(from: now.addingTimeInterval(Double($0 * 4) * 3_600)) }
        var result: [String: Data] = [:]
        for source in 0..<2 {
            let lineup = (1...14_000).map { channel in
                """
                {"num":\(channel),"stream_id":\(channel),"name":"Station \(String(format: "%05d", channel))",\
                "epg_channel_id":"s\(source)-\(channel)","category_id":"\(channel % 12)","stream_type":"live"}
                """
            }.joined(separator: ",")
            result["\(source)-lineup"] = Data("[\(lineup)]".utf8)
            var xml = "<tv>"
            for channel in 1...14_000 where channel != 2 {
                xml += "<channel id=\"s\(source)-\(channel)\"><display-name>Station \(channel)</display-name></channel>"
                for slot in 0..<4 {
                    xml += """
                    <programme channel="s\(source)-\(channel)" start="\(times[slot])" stop="\(times[slot + 1])">\
                    <title>\(title(source: source, channel: channel, slot: slot))</title>\
                    <desc>Deterministic regional news and features.</desc><category>News</category></programme>
                    """
                }
            }
            result["\(source)-xml"] = Data((xml + "</tv>").utf8)
        }
        return result
    }

    static func make(bodies: [String: Data], now: Date) async throws -> Self {
        let root = URL.documentsDirectory.appendingPathComponent("guide-first-visible-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let gate = GuideNativeGate(), trace = GuideVisibleTrace()
        let server = try IPTVTestHTTPServer(beforeResponse: { request in
            if request.contains("action=get_simple_data_table") || request.contains("action=get_short_epg") {
                let source = request.contains("/source-1/") ? 1 : 0
                trace.nativeStarted(source)
                do {
                    try await gate.wait()
                    trace.nativeFinished(source, completed: true)
                } catch {
                    trace.nativeFinished(source, completed: false)
                    throw error
                }
            }
        }) { request in
            let source = request.contains("/source-1/") ? 1 : 0
            if request.contains("/xmltv.php") {
                return .init(data: bodies["\(source)-xml"]!, headers: ["Cache-Control": "max-age=3600"])
            }
            if request.contains("action=get_live_streams") {
                return .init(data: bodies["\(source)-lineup"]!)
            }
            if request.contains("action=get_live_categories") {
                let categories = (0..<12).map { "{\"category_id\":\"\($0)\",\"category_name\":\"Category \($0)\"}" }
                return .init(data: Data("[\(categories.joined(separator: ","))]".utf8))
            }
            if request.contains("action=get_simple_data_table") || request.contains("action=get_short_epg") {
                return .init(data: Data(#"{"epg_listings":[]}"#.utf8))
            }
            if request.contains("action=") { return .init(data: Data("[]".utf8)) }
            return .init(data: Data(#"{"user_info":{"auth":1,"status":"Active"},"server_info":{"timezone":"UTC"}}"#.utf8))
        }
        let lifecycle = ApplicationStorageLifecycle()
        var providers: [GuideMeasuredProvider] = []
        do {
            let base = try await server.start()
            for source in 0..<2 {
                let directory = root.appendingPathComponent("source-\(source)", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let credential = try IPTVCredential(mode: .xtream, address: base.appendingPathComponent("source-\(source)"),
                                                    username: "fixture", password: "fixture")
                let session = try await IPTVProvider.signIn(credential: credential, name: "Source \(source)",
                    deviceID: "guide-fixture", cacheDirectory: directory, configuration: .ephemeral)
                let cache = LiveTVIndexedCache(url: directory.appendingPathComponent("guide.sqlite"),
                    namespace: "source-\(source)", authorizationScope: "fixture", secureStore: GuideFixtureSecrets(),
                    storageLifecycle: lifecycle)
                let index = GuideMeasuredIndex(base: IPTVAccountGuideIndex(
                    index: LiveTVGuideIndex(cache: cache, preferredLanguage: nil), settings: .init(namespace: nil)),
                    source: source, trace: trace)
                let provider = try IPTVProvider(context: .init(session: session, accountID: "account-\(source)",
                    credentialRevision: .init(), localMediaContext: .init(accountID: "account-\(source)",
                    profileID: "guide-fixture", profileNamespace: nil)),
                    cacheDirectory: directory, configuration: .ephemeral, guideIndex: index)
                providers.append(GuideMeasuredProvider(base: provider, source: source, trace: trace))
            }
            return Self(root: root, now: now, server: server, providers: providers, gate: gate, trace: trace,
                        lifecycle: lifecycle)
        } catch {
            gate.release()
            for provider in providers { await provider.base.teardown() }
            await server.stop()
            await lifecycle.setApplicationActive(false, revision: 1)
            // Preserve a failed setup until its providers have released their catalogue connections.
            print("GUIDE_FIXTURE_RETAINED \(root.lastPathComponent)")
            throw error
        }
    }

    func makeModels() -> (LiveTVPrototypeModel, LiveTVPrototypeImportModel) {
        let sources = (0..<2).map { LiveTVServerSource(id: "source-\($0)", name: "Source \($0)", accountID: "account-\($0)") }
        let providers = providers
        let imports = LiveTVPrototypeImportModel(configuration: .init(servers: sources),
            serverProviderResolver: { accountID in
                guard let index = sources.firstIndex(where: { $0.accountID == accountID }) else { return nil }
                return LiveTVAuthorizedServerProvider(accountID: accountID, authorizationID: "guide-fixture",
                                                       kind: .iptv, provider: providers[index])
            }, guideClock: { now })
        let model = LiveTVPrototypeModel(now: now, scenario: .noGuide, channels: [])
        model.configuredSourceID = "source-0"
        return (model, imports)
    }

    mutating func close() async {
        let released = providers.map { GuideWeakProvider($0.base) }
        gate.release()
        for provider in providers { await provider.base.teardown() }
        await server.stop()
        await lifecycle.setApplicationActive(false, revision: 1)
        providers.removeAll()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while released.contains(where: { $0.value != nil }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        guard released.allSatisfy({ $0.value == nil }) else {
            XCTFail("Owned guide providers did not release; preserving \(root.lastPathComponent)")
            return
        }
        do { try FileManager.default.removeItem(at: root) }
        catch { XCTFail("Could not remove owned guide fixture: \(error)") }
    }
}

@MainActor
private final class GuideWeakProvider {
    weak var value: IPTVProvider?
    init(_ value: IPTVProvider) { self.value = value }
}

private struct GuideMeasuredProvider: ServerLiveTVProviding {
    let base: IPTVProvider
    let source: Int
    let trace: GuideVisibleTrace
    var usesPerChannelLiveTVGuide: Bool { base.usesPerChannelLiveTVGuide }
    func liveTVAvailability() async throws -> ServerLiveTVAvailability { try await base.liveTVAvailability() }
    func refreshLiveTVAvailability() async throws -> ServerLiveTVAvailability { try await base.refreshLiveTVAvailability() }
    func completeLiveTVGuideDiscovery() async throws -> Bool? { try await base.completeLiveTVGuideDiscovery() }
    func cachedLiveTVCatalog() async throws -> ServerLiveTVCatalogSnapshot? { try await base.cachedLiveTVCatalog() }
    func liveTVChannels() async throws -> [ServerLiveTVChannel] { try await base.liveTVChannels() }
    func liveTVGuide(channelIDs: [String], from: Date, to: Date) async throws -> [ServerLiveTVProgramme] {
        try await liveTVGuide(channelIDs: channelIDs, from: from, to: to, onPreview: nil)
    }
    func liveTVGuide(
        channelIDs: [String], from: Date, to: Date, onPreview: ServerLiveTVGuidePreview?
    ) async throws -> [ServerLiveTVProgramme] {
        trace.mark(source, "Provider")
        return try await base.liveTVGuide(channelIDs: channelIDs, from: from, to: to) { rows in
            trace.mark(source, "Preview")
            try await onPreview?(rows)
            trace.mark(source, "Published")
        }
    }
    func openLiveTVChannel(id: String) async throws -> any LiveTVStreamLease {
        XCTFail("Guide benchmark must not open playback.")
        throw ServerLiveTVError.unsupportedPlaybackMode
    }
}

private struct GuideMeasuredIndex: IPTVGuideIndexLoading {
    let base: IPTVAccountGuideIndex
    let source: Int
    let trace: GuideVisibleTrace
    var updateInterval: TimeInterval? { base.updateInterval }
    func programmes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date, trustsGuideIDs: Bool,
        catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> [ServerLiveTVProgramme] {
        let rows = try await base.programmes(url: url, channels: channels, from: from, to: to,
                                             trustsGuideIDs: trustsGuideIDs, catalog: catalog, download: download)
        if !rows.isEmpty { trace.mark(source, "Index") }
        return rows
    }
    func programmes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date, trustsGuideIDs: Bool,
        catalogRevision: String?, pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> [ServerLiveTVProgramme] {
        let rows = try await base.programmes(url: url, channels: channels, from: from, to: to,
            trustsGuideIDs: trustsGuideIDs, catalogRevision: catalogRevision, pinnedCatalog: pinnedCatalog, download: download)
        if !rows.isEmpty { trace.mark(source, "Index") }
        return rows
    }
    func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date, trustsGuideIDs: Bool,
        catalogRevision: String?, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]? {
        let rows = try await base.cachedProgrammes(url: url, channels: channels, from: from, to: to,
            trustsGuideIDs: trustsGuideIDs, catalogRevision: catalogRevision, catalog: catalog)
        if rows?.isEmpty == false { trace.mark(source, "Index") }
        return rows
    }
    func cachedProgrammes(
        url: URL, channels: [IPTVProvider.IPTVGuideChannel], from: Date, to: Date, trustsGuideIDs: Bool,
        catalogRevision: String?, pinnedCatalog: @escaping @Sendable () throws -> [IPTVProvider.IPTVGuideChannel]
    ) async throws -> [ServerLiveTVProgramme]? {
        let rows = try await base.cachedProgrammes(url: url, channels: channels, from: from, to: to,
            trustsGuideIDs: trustsGuideIDs, catalogRevision: catalogRevision, pinnedCatalog: pinnedCatalog)
        if rows?.isEmpty == false { trace.mark(source, "Index") }
        return rows
    }
    func updateSaved(
        url: URL, catalog: @escaping @Sendable () async throws -> [IPTVProvider.IPTVGuideChannel],
        download: @escaping @Sendable (XMLTVGuideCacheMetadata?) async throws -> XMLTVGuideResponse
    ) async throws -> Date? {
        try await base.updateSaved(url: url, catalog: catalog, download: download)
    }
    func invalidate() async { await base.invalidate() }
    func cancel() async { await base.cancel() }
}

private final class GuideFixtureSecrets: SecureStoring, Sendable {
    private let values = Mutex<[String: String]>([:])
    func string(for key: String) -> String? { values.withLock { $0[key] } }
    func readString(for key: String) throws -> String? { string(for: key) }
    func setString(_ value: String, for key: String) throws { values.withLock { $0[key] = value } }
    func removeValue(for key: String) throws { values.withLock { $0[key] = nil } }
}
#endif
