import Foundation

public struct DownloadNetworkConditions: Sendable, Equatable {
    public var isSatisfied: Bool
    public var isExpensive: Bool
    public var isConstrained: Bool

    public init(isSatisfied: Bool, isExpensive: Bool, isConstrained: Bool) {
        self.isSatisfied = isSatisfied
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }

    public static let unknownSatisfied = DownloadNetworkConditions(
        isSatisfied: true, isExpensive: false, isConstrained: false
    )
    public static let unsatisfied = DownloadNetworkConditions(
        isSatisfied: false, isExpensive: false, isConstrained: false
    )
}

public struct DownloadNetworkPolicy: Sendable, Equatable, Codable {
    public var allowsExpensiveNetwork: Bool
    public var pausesOnConstrainedNetwork: Bool
    public var quality: DownloadQuality
    public var storageBudgetBytes: Int64?
    public var maxConcurrentDownloads: Int
    public var maximumBytesPerSecond: Int64?
    public var cappedBackgroundBehavior: CappedDownloadBackgroundBehavior

    public init(
        allowsExpensiveNetwork: Bool = false,
        pausesOnConstrainedNetwork: Bool = true,
        quality: DownloadQuality = .original,
        storageBudgetBytes: Int64? = nil,
        maxConcurrentDownloads: Int = 1,
        maximumBytesPerSecond: Int64? = nil,
        cappedBackgroundBehavior: CappedDownloadBackgroundBehavior = .pause
    ) {
        self.allowsExpensiveNetwork = allowsExpensiveNetwork
        self.pausesOnConstrainedNetwork = pausesOnConstrainedNetwork
        self.quality = quality
        self.storageBudgetBytes = storageBudgetBytes
        self.maxConcurrentDownloads = max(1, maxConcurrentDownloads)
        self.maximumBytesPerSecond = maximumBytesPerSecond.flatMap {
            $0 > 0 ? $0 : nil
        }
        self.cappedBackgroundBehavior = cappedBackgroundBehavior
    }

    public static let `default` = DownloadNetworkPolicy()

    public func allows(_ conditions: DownloadNetworkConditions) -> Bool {
        guard conditions.isSatisfied else { return false }
        if conditions.isExpensive, !allowsExpensiveNetwork { return false }
        if conditions.isConstrained, pausesOnConstrainedNetwork { return false }
        return true
    }

    private enum CodingKeys: String, CodingKey {
        case allowsExpensiveNetwork
        case pausesOnConstrainedNetwork
        case quality
        case storageBudgetBytes
        case maxConcurrentDownloads
        case maximumBytesPerSecond
        case cappedBackgroundBehavior
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            allowsExpensiveNetwork: try container.decodeIfPresent(
                Bool.self,
                forKey: .allowsExpensiveNetwork
            ) ?? false,
            pausesOnConstrainedNetwork: try container.decodeIfPresent(
                Bool.self,
                forKey: .pausesOnConstrainedNetwork
            ) ?? true,
            quality: try container.decodeIfPresent(
                DownloadQuality.self,
                forKey: .quality
            ) ?? .original,
            storageBudgetBytes: try container.decodeIfPresent(
                Int64.self,
                forKey: .storageBudgetBytes
            ),
            maxConcurrentDownloads: try container.decodeIfPresent(
                Int.self,
                forKey: .maxConcurrentDownloads
            ) ?? 1,
            maximumBytesPerSecond: try container.decodeIfPresent(
                Int64.self,
                forKey: .maximumBytesPerSecond
            ),
            cappedBackgroundBehavior: try container.decodeIfPresent(
                CappedDownloadBackgroundBehavior.self,
                forKey: .cappedBackgroundBehavior
            ) ?? .pause
        )
    }
}

public enum CappedDownloadBackgroundBehavior: String, Codable, Sendable, Hashable {
    case pause
    case continueAtFullSpeed
}

public protocol DownloadNetworkObserving: Sendable {
    func currentConditions() async -> DownloadNetworkConditions
    func updates() -> AsyncStream<DownloadNetworkConditions>
}

public extension DownloadNetworkObserving {
    func updates() -> AsyncStream<DownloadNetworkConditions> {
        AsyncStream { $0.finish() }
    }
}

public struct StaticDownloadNetworkObserver: DownloadNetworkObserving {
    private let conditions: DownloadNetworkConditions
    public init(_ conditions: DownloadNetworkConditions = .unknownSatisfied) {
        self.conditions = conditions
    }
    public func currentConditions() async -> DownloadNetworkConditions { conditions }
}
