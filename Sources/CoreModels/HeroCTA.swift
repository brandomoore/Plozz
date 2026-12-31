import Foundation

public enum HeroCTA: Equatable, Sendable {
    case play
    case request
    case downloading(progress: Double)
    case requested
    case awaitingApproval
    case awaitingRelease
    case unavailable

    public var requestStatusTitle: LocalizedStringResource {
        switch self {
        case .awaitingApproval: "Requested · Awaiting Approval"
        case .awaitingRelease: "Requested · Unreleased"
        default: "Requested"
        }
    }

    public var requestStatusSystemImage: String {
        self == .awaitingRelease ? "calendar" : "clock"
    }
}

public struct MediaOwnershipPresentation: Equatable, Sendable {
    public let canPlay: Bool
    public let showsProviderManagement: Bool
    public let showsPlaybackDetails: Bool

    public init(hasValidatedPlayableSource: Bool) {
        canPlay = hasValidatedPlayableSource
        showsProviderManagement = hasValidatedPlayableSource
        showsPlaybackDetails = hasValidatedPlayableSource
    }
}

public extension MediaItem {
    var startsWatching: Bool {
        kind == .episode
            && (seasonNumber ?? 0) > 0
            && episodeNumber == 1
            && locallyValidatedPlayableSource
            && !isUpcomingUnaired
            && !isPlayed
            && !hasBeenPlayed
            && (resumePosition ?? 0) == 0
            && (playedPercentage ?? 0) == 0
    }

    var playActionTitle: LocalizedStringResource {
        if let source = externalSourceVersion {
            return source.externalLink?.actionTitle ?? LocalizedStringResource("Open Link", comment: "Open an imported external title link whose destination has not loaded yet.")
        }
        return startsWatching
            ? LocalizedStringResource("Start watching", comment: "Play an unstarted first episode. The season and episode numbers follow this label.")
            : "Play"
    }

    func heroCTA(
        seerConnected: Bool, now: Date = Date(), calendar: Calendar = .current
    ) -> HeroCTA {
        Self.heroCTA(
            availability: availability,
            downloadProgress: downloadProgress,
            hasValidatedPlayableSource: hasPlayableLibraryTarget(),
            seerConnected: seerConnected,
            releaseDate: releaseDate,
            hasDownloadActivity: hasRequestDownloadActivity == true,
            now: now, calendar: calendar
        )
    }

    var isNotInLibraryDiscovery: Bool {
        availability?.reportsLibraryCopy == false
    }

    package var needsRequestLibraryVerification: Bool {
        !locallyValidatedPlayableSource && (kind == .movie || kind == .series)
            && (availability?.isRequestable == false || !discoverySources.isEmpty)
    }

    var isUpcomingUnaired: Bool { scheduledAirDate != nil }

    func hasPlayableLibraryTarget(additionalSources: [MediaSourceRef] = []) -> Bool {
        if locallyValidatedPlayableSource { return true }
        // An index hint cannot override a discovery item’s failed library check for the
        // active profile.
        guard discoverySources.isEmpty, !needsRequestLibraryVerification else { return false }
        return additionalSources.contains {
            $0.kind == nil || $0.kind == kind
        }
    }

    func ownershipPresentation(
        additionalSources: [MediaSourceRef] = []
    ) -> MediaOwnershipPresentation {
        MediaOwnershipPresentation(
            hasValidatedPlayableSource: hasPlayableLibraryTarget(
                additionalSources: additionalSources
            )
        )
    }

    static func heroCTA(
        availability: MediaAvailabilityStatus?,
        requestOverride: MediaAvailabilityStatus? = nil,
        downloadProgress: Double?,
        hasValidatedPlayableSource: Bool,
        seerConnected: Bool,
        releaseDate: Date? = nil,
        hasDownloadActivity: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> HeroCTA {
        if hasValidatedPlayableSource { return .play }
        guard seerConnected else { return .unavailable }
        let status = availability?.isRequestable == false ? availability : requestOverride ?? availability
        switch status {
        case .pending:
            if let downloadProgress { return .downloading(progress: downloadProgress) }
            return availability == .pending && !hasDownloadActivity ? .awaitingApproval : .requested
        case .processing:
            if let downloadProgress {
                return .downloading(progress: downloadProgress)
            }
            if !hasDownloadActivity,
               SeasonEpisodeAvailability.scheduled(
                   airDate: releaseDate, now: now, calendar: calendar
               ) == .unaired {
                return .awaitingRelease
            }
            return .requested
        case .available, .partiallyAvailable:
            return .unavailable
        case .none, .unknown, .deleted:
            return .request
        }
    }
}
