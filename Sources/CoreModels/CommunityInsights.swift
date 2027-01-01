import Foundation
import OSLog
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
public final class CommunityInsights {
    public enum Metric: String, CaseIterable, Sendable {
        case video, music, downloads, live, trackers, dual, direct, transcode, hevc, h264
        case plex, jellyfin, emby, silo, subsonic, mediaShare, iptv
        case smb, webDAV, nfs, sftp, ftp
    }

    struct Batch: Codable {
        let week: Int
        let platform: String
        var counts: [String: Int]
    }

    private struct Ledger: Codable {
        let week: Int
        let platform: String
        var counts: [String: Int]
        var sent: [String: Int]
        var announced: Bool

        init(week: Int, platform: String, counts: [String: Int] = [:], sent: [String: Int] = [:], announced: Bool = false) {
            self.week = week
            self.platform = platform
            self.counts = counts
            self.sent = sent
            self.announced = announced
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            week = try container.decode(Int.self, forKey: .week)
            platform = try container.decode(String.self, forKey: .platform)
            counts = try container.decode([String: Int].self, forKey: .counts)
            sent = try container.decodeIfPresent([String: Int].self, forKey: .sent) ?? [:]
            announced = try container.decodeIfPresent(Bool.self, forKey: .announced) ?? false
        }
    }

    private struct Delta: Codable {
        let week: Int
        let platform: String
        let first: Bool
        let adopted: [String]
        let counts: [String: Int]
    }

    public static let shared = CommunityInsights(
        defaults: .standard,
        ready: Bundle.main.object(forInfoDictionaryKey: "PlozzInsightsPolicyReady") as? Bool == true,
        deliver: CommunityInsights.submit
    )
    private let defaults: UserDefaults
    private let ready: Bool
    private let deliver: (Data) -> URLSessionDataTask?
    private let observeLifecycle: Bool
    private static let key = "community.weekly"
    private var upload: URLSessionDataTask?
    private var observers: [NSObjectProtocol] = []
    private var active = false

    public func setActive(_ enabled: Bool) {
        active = enabled
        if enabled {
            if observeLifecycle && observers.isEmpty { installObservers() }
            flush()
        } else {
            removeObservers()
            upload?.cancel()
            upload = nil
        }
    }

    private var authorized: Bool {
        guard ready && active else { return false }
        return CrashReportingSettingsStore(defaults: defaults).load().authorizesSharing
    }

    init(
        defaults: UserDefaults,
        ready: Bool,
        observeLifecycle: Bool = true,
        deliver: @escaping (Data) -> URLSessionDataTask?
    ) {
        self.defaults = defaults
        self.ready = ready
        self.observeLifecycle = observeLifecycle
        self.deliver = deliver
    }

    private func installObservers() {
        let center = NotificationCenter.default
        let names: [Notification.Name]
        #if canImport(UIKit)
        names = [UIApplication.didEnterBackgroundNotification]
        #elseif canImport(AppKit)
        names = [NSApplication.willResignActiveNotification, NSApplication.willTerminateNotification]
        #else
        names = []
        #endif
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.flush() }
            }
        }
    }

    private func removeObservers() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    private var platform: String {
        #if os(macOS)
        "mac"
        #elseif os(tvOS)
        "tv"
        #elseif os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        #else
        "unsupported"
        #endif
    }

    private var pending: Ledger? {
        guard authorized, let data = defaults.data(forKey: Self.key),
              let ledger = try? JSONDecoder().decode(Ledger.self, from: data),
              ledger.platform == platform,
              ledger.counts.allSatisfy({ Metric(rawValue: $0.key) != nil && (1...20).contains($0.value) }),
              ledger.sent.allSatisfy({ Metric(rawValue: $0.key) != nil && (1...20).contains($0.value) })
        else { return nil }
        return ledger
    }

    public var preview: String? {
        guard let ledger = pending, !ledger.counts.isEmpty else { return nil }
        let batch = Batch(week: ledger.week, platform: ledger.platform, counts: ledger.counts)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            return String(decoding: try encoder.encode(batch), as: UTF8.self)
        } catch {
            Logger().error("Community Insights preview encoding failed")
            return nil
        }
    }

    public func revoke() {
        setActive(false)
        defaults.removeObject(forKey: Self.key)
    }

    static func revoke(in defaults: UserDefaults) {
        if defaults === UserDefaults.standard { shared.revoke() }
        else { defaults.removeObject(forKey: key) }
    }

    private func weekNumber(for now: Date) -> Int {
        Int(floor((now.timeIntervalSince1970 - 345600) / 604800))
    }

    public func record(_ metric: Metric, now: Date = Date()) {
        guard authorized else { return }
        let week = weekNumber(for: now)
        var ledger = pending ?? Ledger(week: week, platform: platform)
        guard ledger.week <= week else { return }
        if ledger.week != week {
            if ledger.week == week - 1 { sendDelta(from: &ledger) }
            ledger = Ledger(week: week, platform: platform)
        }
        ledger.counts[metric.rawValue] = min(20, ledger.counts[metric.rawValue, default: 0] + 1)
        save(ledger)
    }

    public func flush(now: Date = Date()) {
        guard authorized, var ledger = pending else { return }
        let week = weekNumber(for: now)
        guard ledger.week == week || ledger.week == week - 1 else {
            if ledger.week < week - 1 { defaults.removeObject(forKey: Self.key) }
            return
        }
        sendDelta(from: &ledger)
        if ledger.week == week {
            save(ledger)
        } else {
            defaults.removeObject(forKey: Self.key)
        }
    }

    private func sendDelta(from ledger: inout Ledger) {
        var delta: [String: Int] = [:]
        var adopted: [String] = []
        for (key, total) in ledger.counts {
            let previous = ledger.sent[key, default: 0]
            let diff = total - previous
            guard diff > 0 else { continue }
            delta[key] = diff
            if previous == 0 { adopted.append(key) }
        }
        guard !delta.isEmpty, authorized else { return }
        adopted.sort()
        let payload = Delta(
            week: ledger.week,
            platform: ledger.platform,
            first: !ledger.announced,
            adopted: adopted,
            counts: delta
        )
        ledger.sent = ledger.counts
        ledger.announced = true
        do {
            upload = deliver(try JSONEncoder().encode(payload))
        } catch {
            Logger().error("Community Insights encoding failed")
        }
    }

    private func save(_ ledger: Ledger) {
        do {
            defaults.set(try JSONEncoder().encode(ledger), forKey: Self.key)
        } catch {
            Logger().error("Community Insights encoding failed")
        }
    }

    private static func submit(_ data: Data) -> URLSessionDataTask? {
        var request = URLRequest(url: AppLinks.communitySubmission, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        let upload = session.dataTask(with: request) { _, response, error in
            if (response as? HTTPURLResponse)?.statusCode != 204 && (error as? URLError)?.code != .cancelled {
                Logger().error("Community Insights weekly delivery failed")
            }
        }
        upload.resume()
        session.finishTasksAndInvalidate()
        return upload
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    public func source(provider: (any MediaProvider)?, fallback: ProviderKind? = nil) {
        guard authorized else { return }
        let kind = provider?.kind ?? fallback
        let transport = kind == .mediaShare
            ? MediaShareTransportKind(mediaShareScheme: provider?.session.server.baseURL.scheme) : nil
        source(kind, transport: transport)
    }

    public func source(_ kind: ProviderKind?, transport: MediaShareTransportKind? = nil) {
        if let kind, let metric = Metric(rawValue: kind.rawValue) { record(metric) }
        if kind == .mediaShare, let transport, let metric = Metric(rawValue: transport.rawValue) {
            record(metric)
        }
    }

    public func playback(_ request: PlaybackRequest, provider: (any MediaProvider)?) {
        record(.video)
        source(provider: provider, fallback: request.sourceProvider)
        switch request.deliveryMode {
        case .directPlay, .plozzigen: record(.direct)
        case .transcode: record(.transcode)
        default: break
        }

        switch request.sourceMetadata?.video?.codec?.lowercased() {
        case "hevc", "h265", "hvc1", "hev1": record(.hevc)
        case "h264", "avc", "avc1": record(.h264)
        default: break
        }
    }
}
