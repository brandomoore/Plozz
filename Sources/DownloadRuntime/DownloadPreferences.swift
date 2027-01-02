#if os(iOS) || os(macOS)
import CoreModels
import CoreNetworking
import Foundation
import MediaDownloads

extension DownloadQuality {
    package static let presets: [Self] = [.original, .hd1080, .hd720, .sd480]

    package var menuTitle: LocalizedStringResource {
        switch self {
        case .original: return "Original quality"
        case .hd1080: return "1080p • 20 Mbps"
        case .hd720: return "720p • 4 Mbps"
        case .sd480: return "480p • 1.5 Mbps"
        case .constrained(let cap):
            let megabits = Double(cap.maximumVideoBitrateBps) / 1_000_000
            return "Custom • \(cap.maximumHeight)p • \(megabits.formatted(.number.precision(.fractionLength(1)))) Mbps"
        }
    }
}

package enum DownloadRemovalCopy {
    package static let selectionMessage: LocalizedStringResource = "This removes the selected downloads from this device."

    package static func confirmSelection(_ count: Int) -> LocalizedStringResource {
        "Remove \(count) Downloads"
    }
}

public struct DownloadPreferences: Codable, Sendable, Equatable {
    public var asksBeforeDownloading: Bool
    public var notifiesOnStandaloneCompletion: Bool
    public var notifiesOnBatchCompletion: Bool
    public var notifiesOnFailure: Bool

    public init(asksBeforeDownloading: Bool, notifiesOnStandaloneCompletion: Bool,
                notifiesOnBatchCompletion: Bool, notifiesOnFailure: Bool) {
        self.asksBeforeDownloading = asksBeforeDownloading
        self.notifiesOnStandaloneCompletion = notifiesOnStandaloneCompletion
        self.notifiesOnBatchCompletion = notifiesOnBatchCompletion
        self.notifiesOnFailure = notifiesOnFailure
    }

    public static let `default` = DownloadPreferences(
        asksBeforeDownloading: true,
        notifiesOnStandaloneCompletion: true,
        notifiesOnBatchCompletion: true,
        notifiesOnFailure: false
    )

    public var notificationsEnabled: Bool {
        notifiesOnStandaloneCompletion || notifiesOnBatchCompletion || notifiesOnFailure
    }

    public func allows(_ kind: DownloadNotification.Kind) -> Bool {
        switch kind {
        case .completed: notifiesOnStandaloneCompletion
        case .batchCompleted: notifiesOnBatchCompletion
        case .failed: notifiesOnFailure
        }
    }

    public static func load(key: String, defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key) else { return .default }
        do {
            return try JSONDecoder().decode(Self.self, from: data)
        } catch {
            PlozzLog.app.error("Download notification preferences could not be decoded; notifications remain disabled")
            return Self(
                asksBeforeDownloading: true, notifiesOnStandaloneCompletion: false,
                notifiesOnBatchCompletion: false, notifiesOnFailure: false
            )
        }
    }

    public static func insights(
        profileID: String, defaults: UserDefaults = .standard
    ) -> [CommunityInsightsSetting] {
        let preferences = load(key: "downloads.preferences.\(profileID)", defaults: defaults)
        let policy = defaults.data(forKey: "downloads.policy.\(profileID)")
            .flatMap { try? JSONDecoder().decode(DownloadNetworkPolicy.self, from: $0) } ?? .default
        let devices: CommunityInsightsSetting.Devices = [.mobile, .mac]
        let qualities: KeyValuePairs<String, DownloadQuality> = [
            "original": .original, "hd1080": .hd1080, "hd720": .hd720, "sd480": .sd480,
        ]
        return [
            .changed("downloads-cellular", policy.allowsExpensiveNetwork, on: devices),
            .changed("downloads-low-data", !policy.pausesOnConstrainedNetwork, on: devices),
            .changed("downloads-speed", policy.maximumBytesPerSecond != nil, on: devices),
            .changed("downloads-background", policy.cappedBackgroundBehavior != .pause, on: .mobile),
            .choice("downloads-quality", qualities.first { $0.value == policy.quality }?.key ?? "custom",
                    of: qualities.map(\.key) + ["custom"], on: devices),
            .changed("downloads-confirm", !preferences.asksBeforeDownloading, on: devices),
            .changed("downloads-notify-one", !preferences.notifiesOnStandaloneCompletion, on: devices),
            .changed("downloads-notify-batch", !preferences.notifiesOnBatchCompletion, on: devices),
            .changed("downloads-notify-failure", preferences.notifiesOnFailure, on: devices),
        ]
    }
}
#endif
