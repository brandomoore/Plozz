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
        var newMonth: Bool?
    }

    enum DeliveryOutcome: Sendable {
        case succeeded
        case retryableFailure
        case uncertain
    }

    private struct Ledger: Codable {
        let week: Int
        let platform: String
        var counts: [String: Int]
        var sent: [String: Int]
        var announced: Bool
        var lastFlushedAt: TimeInterval?

        init(
            week: Int,
            platform: String,
            counts: [String: Int] = [:],
            sent: [String: Int] = [:],
            announced: Bool = false,
            lastFlushedAt: TimeInterval? = nil
        ) {
            self.week = week
            self.platform = platform
            self.counts = counts
            self.sent = sent
            self.announced = announced
            self.lastFlushedAt = lastFlushedAt
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            week = try container.decode(Int.self, forKey: .week)
            platform = try container.decode(String.self, forKey: .platform)
            counts = try container.decode([String: Int].self, forKey: .counts)
            sent = try container.decodeIfPresent([String: Int].self, forKey: .sent) ?? [:]
            announced = try container.decodeIfPresent(Bool.self, forKey: .announced) ?? false
            lastFlushedAt = try container.decodeIfPresent(TimeInterval.self, forKey: .lastFlushedAt)
        }
    }

    private struct Delta: Codable {
        let week: Int
        let platform: String
        let first: Bool
        let adopted: [String]
        let counts: [String: Int]
        let newMonth: Bool
    }

    public static let shared = CommunityInsights(
        defaults: .standard,
        ready: Bundle.main.object(forInfoDictionaryKey: "PlozzInsightsPolicyReady") as? Bool == true,
        deliver: CommunityInsights.submit
    )
    private let defaults: UserDefaults
    private let ready: Bool
    private let deliver: (Data, @escaping @MainActor (DeliveryOutcome) -> Void) -> URLSessionDataTask?
    private let observeLifecycle: Bool
    private static let key = "community.weekly"
    private static let monthKey = "community.month"
    private static let minFlushInterval: TimeInterval = 12 * 3600
    private var upload: URLSessionDataTask?
    private var inFlight = false
    private var observers: [NSObjectProtocol] = []
    private var active = false

    public func setActive(_ enabled: Bool) {
        if enabled {
            guard !active else { return }
            active = true
            if observeLifecycle {
                installObservers()
                enterForeground()
            } else {
                flush()
            }
        } else {
            active = false
            removeObservers()
            upload?.cancel()
            upload = nil
            inFlight = false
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
        deliver: @escaping (Data, @escaping @MainActor (DeliveryOutcome) -> Void) -> URLSessionDataTask?
    ) {
        self.defaults = defaults
        self.ready = ready
        self.observeLifecycle = observeLifecycle
        self.deliver = deliver
    }

    private func installObservers() {
        let center = NotificationCenter.default
        #if canImport(UIKit)
        let foreground = UIApplication.didBecomeActiveNotification
        let background = UIApplication.didEnterBackgroundNotification
        #elseif canImport(AppKit)
        let foreground = NSApplication.didBecomeActiveNotification
        let background = NSApplication.willResignActiveNotification
        #endif
        #if canImport(UIKit) || canImport(AppKit)
        observers = [
            center.addObserver(forName: foreground, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.enterForeground() }
            },
            center.addObserver(forName: background, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.open()
                    self?.flush()
                }
            },
        ]
        #endif
    }

    private func enterForeground() {
        flush()
        #if canImport(UIKit)
        guard UIApplication.shared.applicationState != .background else { return }
        #endif
        if !inFlight { open() }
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
        guard let ledger = pending else { return nil }
        let batch = Batch(
            week: ledger.week, platform: ledger.platform, counts: ledger.counts, newMonth: isNewMonth(Date())
        )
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
        Self.clear(defaults)
    }

    private static func clear(_ defaults: UserDefaults) {
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: monthKey)
    }

    static func revoke(in defaults: UserDefaults) {
        if defaults === UserDefaults.standard { shared.revoke() }
        else { clear(defaults) }
    }

    private func weekNumber(for now: Date) -> Int {
        Int(floor((now.timeIntervalSince1970 - 345600) / 604800))
    }

    private func monthNumber(for now: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month], from: now)
        return (parts.year ?? 0) * 12 + (parts.month ?? 0)
    }

    private func isNewMonth(_ now: Date) -> Bool {
        defaults.integer(forKey: Self.monthKey) != monthNumber(for: now)
    }

    /// Marks this installation active for the week, even if no feature is used.
    func open(now: Date = Date()) {
        _ = currentLedger(now: now)
    }

    private func currentLedger(now: Date) -> Ledger? {
        guard authorized else { return nil }
        let week = weekNumber(for: now)
        let previous = pending
        if let previous, previous.week >= week { return previous.week == week ? previous : nil }
        let ledger = Ledger(week: week, platform: platform)
        save(ledger)
        if let previous, previous.week == week - 1, !inFlight {
            sendDelta(from: previous, clearAfterSend: false, now: now)
        }
        return ledger
    }

    public func record(_ metric: Metric, now: Date = Date()) {
        guard var ledger = currentLedger(now: now) else { return }
        ledger.counts[metric.rawValue] = min(20, ledger.counts[metric.rawValue, default: 0] + 1)
        save(ledger)
    }

    public func flush(now: Date = Date()) {
        guard authorized, !inFlight, let ledger = pending else { return }
        let week = weekNumber(for: now)
        if ledger.week < week - 1 {
            defaults.removeObject(forKey: Self.key)
            return
        }
        guard ledger.week == week || ledger.week == week - 1 else { return }
        if ledger.week == week && ledger.announced && !isNewMonth(now),
           let last = ledger.lastFlushedAt,
           now.timeIntervalSince1970 - last < Self.minFlushInterval {
            return
        }
        sendDelta(from: ledger, clearAfterSend: ledger.week == week - 1, now: now)
    }

    private func sendDelta(from ledger: Ledger, clearAfterSend: Bool, now: Date) {
        var delta: [String: Int] = [:]
        var adopted: [String] = []
        for (key, total) in ledger.counts {
            let previous = ledger.sent[key, default: 0]
            let diff = total - previous
            guard diff > 0 else { continue }
            delta[key] = diff
            if previous == 0 { adopted.append(key) }
        }
        let newMonth = ledger.week == weekNumber(for: now) && isNewMonth(now)
        guard !delta.isEmpty || !ledger.announced || newMonth, authorized else {
            if clearAfterSend { defaults.removeObject(forKey: Self.key) }
            return
        }
        adopted.sort()
        let payload = Delta(
            week: ledger.week,
            platform: ledger.platform,
            first: !ledger.announced,
            adopted: adopted,
            counts: delta,
            newMonth: newMonth
        )
        let sentSnapshot = ledger.counts
        let flushedWeek = ledger.week
        let data: Data
        do {
            data = try JSONEncoder().encode(payload)
        } catch {
            Logger().error("Community Insights encoding failed")
            return
        }
        inFlight = true
        upload = deliver(data) { [weak self] outcome in
            guard let self else { return }
            self.inFlight = false
            self.upload = nil
            guard self.authorized, outcome != .retryableFailure else { return }
            if newMonth { self.defaults.set(self.monthNumber(for: now), forKey: Self.monthKey) }
            if clearAfterSend {
                if self.pending?.week == flushedWeek { self.defaults.removeObject(forKey: Self.key) }
                return
            }
            guard var current = self.pending, current.week == flushedWeek else { return }
            for (key, value) in sentSnapshot {
                current.sent[key] = max(current.sent[key, default: 0], value)
            }
            current.announced = true
            if !delta.isEmpty { current.lastFlushedAt = now.timeIntervalSince1970 }
            self.save(current)
        }
    }

    private func save(_ ledger: Ledger) {
        do {
            defaults.set(try JSONEncoder().encode(ledger), forKey: Self.key)
        } catch {
            Logger().error("Community Insights encoding failed")
        }
    }

    private static func submit(
        _ data: Data,
        completion: @escaping @MainActor (DeliveryOutcome) -> Void
    ) -> URLSessionDataTask? {
        var request = URLRequest(url: AppLinks.communitySubmission, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        #if canImport(UIKit)
        var taskID: UIBackgroundTaskIdentifier = .invalid
        var activeUpload: URLSessionDataTask?
        taskID = UIApplication.shared.beginBackgroundTask(withName: "CommunityInsights") {
            MainActor.assumeIsolated {
                activeUpload?.cancel()
                if taskID != .invalid {
                    UIApplication.shared.endBackgroundTask(taskID)
                    taskID = .invalid
                }
            }
        }
        #endif
        let upload = session.dataTask(with: request) { _, response, error in
            let outcome: DeliveryOutcome
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 204 {
                    outcome = .succeeded
                } else if (400..<500).contains(http.statusCode) || http.statusCode == 503 {
                    outcome = .retryableFailure
                } else {
                    outcome = .uncertain
                }
            } else if let urlError = error as? URLError {
                switch urlError.code {
                case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
                     .dnsLookupFailed, .cancelled, .dataNotAllowed, .internationalRoamingOff:
                    outcome = .retryableFailure
                default:
                    outcome = .uncertain
                }
            } else {
                outcome = .uncertain
            }
            if outcome != .succeeded && (error as? URLError)?.code != .cancelled {
                Logger().error("Community Insights weekly delivery failed")
            }
            Task { @MainActor in
                completion(outcome)
                #if canImport(UIKit)
                if taskID != .invalid {
                    UIApplication.shared.endBackgroundTask(taskID)
                    taskID = .invalid
                }
                #endif
            }
        }
        #if canImport(UIKit)
        activeUpload = upload
        #endif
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
