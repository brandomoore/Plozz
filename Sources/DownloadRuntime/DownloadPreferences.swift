#if os(iOS) || os(macOS)
import CoreNetworking
import Foundation
import MediaDownloads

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
