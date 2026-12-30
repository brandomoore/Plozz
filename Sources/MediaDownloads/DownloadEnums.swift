import CoreModels
import Foundation

public enum DownloadSourceKind: String, Codable, Sendable, Hashable {
    case directShare
    case managedHTTP
}

public enum DownloadQuality: Codable, Sendable, Hashable {
    case original
    case constrained(DownloadRenditionConstraint)

    public static let hd1080 = DownloadQuality.constrained(
        .init(maximumHeight: 1_080, maximumVideoBitrateBps: 20_000_000)
    )
    public static let hd720 = DownloadQuality.constrained(
        .init(maximumHeight: 720, maximumVideoBitrateBps: 4_000_000)
    )
    public static let sd480 = DownloadQuality.constrained(
        .init(maximumHeight: 480, maximumVideoBitrateBps: 1_500_000)
    )

    private enum CodingKeys: String, CodingKey {
        case kind
        case constraint
    }

    private enum Kind: String, Codable {
        case original
        case constrained
    }

    public init(from decoder: any Decoder) throws {
        if let legacy = try? decoder.singleValueContainer().decode(String.self) {
            self = legacy == "dataSaver" ? .sd480 : .original
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .original:
            self = .original
        case .constrained:
            self = .constrained(
                try container.decode(
                    DownloadRenditionConstraint.self,
                    forKey: .constraint
                )
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .original:
            try container.encode(Kind.original, forKey: .kind)
        case .constrained(let constraint):
            try container.encode(Kind.constrained, forKey: .kind)
            try container.encode(constraint, forKey: .constraint)
        }
    }
}

public struct DownloadRenditionConstraint: Codable, Sendable, Hashable {
    public var maximumHeight: Int
    public var maximumVideoBitrateBps: Int

    public init(maximumHeight: Int, maximumVideoBitrateBps: Int) {
        self.maximumHeight = max(144, maximumHeight)
        self.maximumVideoBitrateBps = max(500_000, maximumVideoBitrateBps)
    }
}

public enum DownloadPauseReason: String, Codable, Sendable, Hashable {
    case manual
    case networkPolicy
    case speedLimitPolicy
    case inactiveProfile
    case backgroundPolicy
    case directShareBackground
}

public enum DownloadBatchKind: String, Codable, Sendable, Hashable {
    case season
    case show
}

public enum DownloadStatus: String, Codable, Sendable, Hashable {
    case queued
    case preparing
    case downloading
    case paused
    case failed
    case completed

    public var isActive: Bool {
        switch self {
        case .queued, .preparing, .downloading: return true
        case .paused, .failed, .completed: return false
        }
    }
}
