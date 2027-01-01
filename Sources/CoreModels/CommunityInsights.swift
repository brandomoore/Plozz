import Foundation
import OSLog
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
public final class CommunityInsights {
    public enum Metric: String, CaseIterable, Codable, Sendable {
        case open
        case video, music, downloads, live, trackers, dual, direct, transcode, hevc, h264
        case plex, jellyfin, emby, silo, subsonic, mediaShare, iptv
        case smb, webDAV, nfs, sftp, ftp
        case navPinned, navSidebar, navTopBar
        case themeSystem, themeLight, themeDark, themeBlack
        case heroCarousel, heroFollowsFocus, heroShowcase, heroOff
        case cardsFramed, cardsBorderless
        case livePreviewBehind, livePreviewCorner, livePreviewOff
        case iconDefault, iconPlozzy, iconClassic
        case circadian, spoilers, themeMusic
    }

    private struct Period: Codable {
        var start: Int
        var seen: Set<Metric> = []
        var sent: Set<Metric> = []

        var unsent: [String] { seen.subtracting(sent).map(\.rawValue).sorted() }

        mutating func roll(to current: Int) {
            if start != current { self = Period(start: current) }
        }

        mutating func markSent(_ other: Period) {
            if start == other.start { sent.formUnion(other.seen) }
        }
    }

    private struct Ledger: Codable {
        let platform: String
        var week: Period
        var month: Period
    }

    struct Report: Codable, Equatable {
        let platform: String
        let week: Int
        let weekly: [String]
        let month: Int
        let monthly: [String]
    }

    enum DeliveryOutcome: Sendable {
        case succeeded
        case retryableFailure
        case uncertain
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
    private static let key = "community.active"
    private static let legacyKey = "community.weekly"
    private var activeProfile: (() -> (defaults: UserDefaults, namespace: String?)?)?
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
                MainActor.assumeIsolated { self?.leave() }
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

    private func stored(now: Date) -> Ledger? {
        guard authorized else { return nil }
        if let data = defaults.data(forKey: Self.key) {
            guard let ledger = try? JSONDecoder().decode(Ledger.self, from: data),
                  ledger.platform == platform else { return nil }
            return ledger
        }
        return migratedFromUseCounts(now: now)
    }

    private func migratedFromUseCounts(now: Date) -> Ledger? {
        struct Legacy: Decodable {
            let week: Int
            let platform: String
            let counts: [String: Int]
            let sent: [String: Int]?
            let announced: Bool?
        }
        guard let data = defaults.data(forKey: Self.legacyKey),
              let legacy = try? JSONDecoder().decode(Legacy.self, from: data),
              legacy.platform == platform else { return nil }
        var week = Period(start: legacy.week)
        week.seen = Set(legacy.counts.keys.compactMap(Metric.init)).union([.open])
        week.sent = Set((legacy.sent ?? [:]).keys.compactMap(Metric.init))
        if legacy.announced == true { week.sent.insert(.open) }
        return Ledger(platform: platform, week: week, month: Period(start: Self.month(of: now)))
    }

    public var preview: String? {
        guard let ledger = stored(now: Date()) else { return nil }
        let report = Report(
            platform: ledger.platform,
            week: ledger.week.start, weekly: ledger.week.seen.map(\.rawValue).sorted(),
            month: ledger.month.start, monthly: ledger.month.seen.map(\.rawValue).sorted()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            return String(decoding: try encoder.encode(report), as: UTF8.self)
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
        defaults.removeObject(forKey: legacyKey)
    }

    static func revoke(in defaults: UserDefaults) {
        if defaults === UserDefaults.standard { shared.revoke() }
        else { clear(defaults) }
    }

    private static func week(of date: Date) -> Int {
        Int(floor((date.timeIntervalSince1970 - 345600) / 604800))
    }

    private static func month(of date: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month], from: date)
        return (parts.year ?? 0) * 12 + (parts.month ?? 1) - 1
    }

    /// The active profile's settings are read on leaving Plozz, since opening it can show the profile picker.
    public func observeSettings(of profile: @escaping () -> (defaults: UserDefaults, namespace: String?)?) {
        activeProfile = profile
    }

    func open(now: Date = Date()) {
        record([.open], now: now)
    }

    func leave(now: Date = Date()) {
        record([.open], now: now)
        if let profile = activeProfile?() {
            let watchedLive = stored(now: now)?.week.seen.contains(.live) == true
            record(settings(in: profile, watchedLive: watchedLive), now: now)
        }
        #if canImport(UIKit)
        if observeLifecycle { record([Self.icon(named: UIApplication.shared.alternateIconName)], now: now) }
        #endif
        flush(now: now)
    }

    static func icon(named name: String?) -> Metric {
        switch name.flatMap(PlozzLogoChoice.init(rawValue:)) ?? .standard {
        case .standard: .iconDefault
        case .mascot: .iconPlozzy
        case .classic: .iconClassic
        }
    }

    private func settings(
        in profile: (defaults: UserDefaults, namespace: String?), watchedLive: Bool
    ) -> [Metric] {
        let (defaults, namespace) = profile
        var metrics: [Metric] = []
        #if os(tvOS)
        switch NavigationStyleSettingsStore(defaults: defaults, namespace: namespace).load() {
        case .rail: metrics.append(.navPinned)
        case .sidebar: metrics.append(.navSidebar)
        case .tabBar: metrics.append(.navTopBar)
        }
        #endif
        switch ThemeSettingsStore(defaults: defaults, namespace: namespace).load() {
        case .system: metrics.append(.themeSystem)
        case .light: metrics.append(.themeLight)
        case .dark: metrics.append(.themeDark)
        case .pureBlack: metrics.append(.themeBlack)
        }
        let hero = HeroSettingsStore(defaults: defaults, namespace: namespace).load()
        switch hero.style {
        case .followsFocus: metrics.append(.heroFollowsFocus)
        case _ where !hero.isActive: metrics.append(.heroOff)
        case .carousel: metrics.append(.heroCarousel)
        case .heroShowcase: metrics.append(.heroShowcase)
        }
        switch CardStyleSettingsStore(defaults: defaults, namespace: namespace).load() {
        case .framed: metrics.append(.cardsFramed)
        case .borderless: metrics.append(.cardsBorderless)
        }
        let live = LiveTVViewSettingsStore(defaults: defaults, namespace: namespace).load()
        if watchedLive && live.hasChosenAutoPreview {
            switch live.previewStyle {
            case .behindGuide: metrics.append(.livePreviewBehind)
            case .topRight: metrics.append(.livePreviewCorner)
            case .off: metrics.append(.livePreviewOff)
            }
        }
        if NightShiftSettingsStore(defaults: defaults, namespace: namespace).load().isEnabled { metrics.append(.circadian) }
        if SpoilerSettingsStore(defaults: defaults, namespace: namespace).load().isEnabled { metrics.append(.spoilers) }
        if ThemeMusicSettingsStore(defaults: defaults, namespace: namespace).load().isEnabled { metrics.append(.themeMusic) }
        return metrics
    }

    public func record(_ metric: Metric, now: Date = Date()) {
        record([.open, metric], now: now)
    }

    private func record(_ metrics: [Metric], now: Date) {
        guard authorized else { return }
        let week = Self.week(of: now)
        let month = Self.month(of: now)
        let previous = stored(now: now)
        var ledger = previous
            ?? Ledger(platform: platform, week: Period(start: week), month: Period(start: month))
        guard ledger.week.start <= week, ledger.month.start <= month else { return }
        ledger.week.roll(to: week)
        ledger.month.roll(to: month)
        ledger.week.seen.formUnion(metrics)
        ledger.month.seen.formUnion(metrics)
        save(ledger)
        if let previous, previous.week.start != week || previous.month.start != month {
            send(previous, now: now)
        }
    }

    public func flush(now: Date = Date()) {
        if let ledger = stored(now: now) { send(ledger, now: now) }
    }

    private func send(_ ledger: Ledger, now: Date) {
        guard authorized, !inFlight else { return }
        let weekly = ledger.week.start >= Self.week(of: now) - 1 ? ledger.week.unsent : []
        let monthly = ledger.month.start >= Self.month(of: now) - 1 ? ledger.month.unsent : []
        guard !weekly.isEmpty || !monthly.isEmpty else { return }
        let data: Data
        do {
            data = try JSONEncoder().encode(Report(
                platform: ledger.platform, week: ledger.week.start, weekly: weekly,
                month: ledger.month.start, monthly: monthly
            ))
        } catch {
            Logger().error("Community Insights encoding failed")
            return
        }
        inFlight = true
        upload = deliver(data) { [weak self] outcome in
            guard let self else { return }
            self.inFlight = false
            self.upload = nil
            guard outcome != .retryableFailure, var current = self.stored(now: now) else { return }
            current.week.markSent(ledger.week)
            current.month.markSent(ledger.month)
            self.save(current)
        }
    }

    private func save(_ ledger: Ledger) {
        do {
            defaults.set(try JSONEncoder().encode(ledger), forKey: Self.key)
            defaults.removeObject(forKey: Self.legacyKey)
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
                Logger().error("Community Insights delivery failed")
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
