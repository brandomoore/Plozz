import Foundation
import OSLog
#if os(iOS)
import UIKit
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

    public static let shared = CommunityInsights(
        defaults: .standard,
        ready: Bundle.main.object(forInfoDictionaryKey: "PlozzInsightsPolicyReady") as? Bool == true,
        deliver: CommunityInsights.submit
    )
    private let defaults: UserDefaults
    private let ready: Bool
    private let deliver: (Data) -> URLSessionDataTask?
    private static let key = "community.weekly"
    private var upload: URLSessionDataTask?
    private var active = false

    public func setActive(_ enabled: Bool) {
        active = enabled
        if !enabled {
            upload?.cancel()
            upload = nil
        }
    }

    private var authorized: Bool {
        guard ready && active else { return false }
        return CrashReportingSettingsStore(defaults: defaults).load().authorizesSharing
    }

    init(defaults: UserDefaults, ready: Bool, deliver: @escaping (Data) -> URLSessionDataTask?) {
        self.defaults = defaults
        self.ready = ready
        self.deliver = deliver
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

    private var pending: Batch? {
        guard authorized, let data = defaults.data(forKey: Self.key),
              let batch = try? JSONDecoder().decode(Batch.self, from: data),
              batch.platform == platform,
              batch.counts.allSatisfy({ Metric(rawValue: $0.key) != nil && (1...20).contains($0.value) })
        else { return nil }
        return batch
    }

    public var preview: String? {
        guard let batch = pending else { return nil }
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

    public func record(_ metric: Metric, now: Date = Date()) {
        guard authorized else { return }
        let week = Int(floor((now.timeIntervalSince1970 - 345600) / 604800))
        var batch = pending ?? Batch(week: week, platform: platform, counts: [:])
        guard batch.week <= week else { return }
        let previous = batch
        if batch.week != week { batch = Batch(week: week, platform: platform, counts: [:]) }
        batch.counts[metric.rawValue] = min(20, batch.counts[metric.rawValue, default: 0] + 1)
        do {
            defaults.set(try JSONEncoder().encode(batch), forKey: Self.key)
            if previous.week == week - 1 && authorized {
                upload = deliver(try JSONEncoder().encode(previous))
            }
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
