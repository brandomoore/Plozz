import Foundation

public enum ContentRefreshSurfaceKind: String, Sendable, Equatable {
    case home
    case seriesDetail
    case episodeDetail
    case movieDetail
}

public enum ContentRefreshAction: String, Sendable, Equatable {
    case reloadHome
    case reloadSeriesContext
    case refreshWatchStateOnly
}

public enum ContentRefreshReason: Sendable, Hashable {
    case foreground(awayFor: TimeInterval)
    case surfaceReturn(after: TimeInterval)
    case manual

    public var diagnosticTrigger: String {
        switch self {
        case .foreground: "foreground"
        case .surfaceReturn: "surface-return"
        case .manual: "manual"
        }
    }
}

public struct ContentRefreshSurfaceID: Hashable, Sendable {
    public let kind: ContentRefreshSurfaceKind
    public let accountID: String?
    public let itemID: String?

    public init(
        kind: ContentRefreshSurfaceKind,
        accountID: String? = nil,
        itemID: String? = nil
    ) {
        self.kind = kind
        self.accountID = accountID
        self.itemID = itemID
    }
}

public struct ContentRefreshRequest: Hashable, Sendable {
    public let surface: ContentRefreshSurfaceID
    public let registrationID: UUID
    public let action: ContentRefreshAction
    public let reason: ContentRefreshReason
    public let generation: UInt64

    public init(
        surface: ContentRefreshSurfaceID,
        registrationID: UUID,
        action: ContentRefreshAction,
        reason: ContentRefreshReason,
        generation: UInt64
    ) {
        self.surface = surface
        self.registrationID = registrationID
        self.action = action
        self.reason = reason
        self.generation = generation
    }
}

public struct ContentRefreshRule: Sendable, Equatable {
    public let foregroundAfter: TimeInterval
    public let surfaceReturnAfter: TimeInterval
    public let action: ContentRefreshAction

    public init(
        foregroundAfter: TimeInterval,
        surfaceReturnAfter: TimeInterval,
        action: ContentRefreshAction
    ) {
        self.foregroundAfter = max(0, foregroundAfter)
        self.surfaceReturnAfter = max(0, surfaceReturnAfter)
        self.action = action
    }
}

public struct ContentRefreshProfile: Sendable, Equatable {
    public let home: ContentRefreshRule
    public let seriesDetail: ContentRefreshRule
    public let episodeDetail: ContentRefreshRule
    public let movieDetail: ContentRefreshRule

    public init(
        home: ContentRefreshRule,
        seriesDetail: ContentRefreshRule,
        episodeDetail: ContentRefreshRule,
        movieDetail: ContentRefreshRule
    ) {
        self.home = home
        self.seriesDetail = seriesDetail
        self.episodeDetail = episodeDetail
        self.movieDetail = movieDetail
    }

    public static let tvOS = ContentRefreshProfile(
        home: .init(
            foregroundAfter: 0,
            surfaceReturnAfter: 15,
            action: .reloadHome
        ),
        seriesDetail: .init(
            foregroundAfter: 300,
            surfaceReturnAfter: 300,
            action: .reloadSeriesContext
        ),
        episodeDetail: .init(
            foregroundAfter: 300,
            surfaceReturnAfter: 300,
            action: .refreshWatchStateOnly
        ),
        movieDetail: .init(
            foregroundAfter: 300,
            surfaceReturnAfter: 300,
            action: .refreshWatchStateOnly
        )
    )

    public static let iOS = ContentRefreshProfile.tvOS

    public func rule(for kind: ContentRefreshSurfaceKind) -> ContentRefreshRule {
        switch kind {
        case .home: home
        case .seriesDetail: seriesDetail
        case .episodeDetail: episodeDetail
        case .movieDetail: movieDetail
        }
    }
}
