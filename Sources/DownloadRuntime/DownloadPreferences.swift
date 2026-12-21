#if os(iOS) || os(macOS)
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
}
#endif
