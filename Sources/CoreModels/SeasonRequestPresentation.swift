import Foundation

/// Shared presentation for every season-request affordance.
public struct SeasonRequestPresentation: Equatable, Sendable {
    public let title: LocalizedStringResource
    public let systemImage: String
    public let detail: LocalizedStringResource?
    public let hasActiveRequests: Bool
    public let allActiveRequestsAwaitRelease: Bool
    public let allActiveRequestsAwaitApproval: Bool
    public let hasFailures: Bool
    public let allSeasonsAvailable: Bool
    public let requestAllTitle: LocalizedStringResource

    public init(
        availability: MediaRequestAvailability,
        isSubmitting: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        let seasons = availability.canonicalNumberedSeasons
        allSeasonsAvailable = !seasons.isEmpty && seasons.allSatisfy { $0.status == .available }
        let active = seasons.filter(\.isInFlight)
        let awaitingRelease = active.filter {
            availability.downloadProgress == nil && !availability.hasDownloadActivity
                && $0.isAwaitingRelease(now: now, calendar: calendar)
        }
        let failures = seasons.filter { $0.effectiveRequestStatus == .failed }
        let declined = seasons.filter { $0.effectiveRequestStatus == .declined }
        let requestableCount = seasons.filter(\.isMissingSeasonRequestable).count
        let activeCount = active.count
        let activeDetail = Self.detail(
            requested: activeCount - awaitingRelease.count,
            failures: failures.count, declined: declined.count,
            awaitingRelease: awaitingRelease.count
        )

        hasActiveRequests = activeCount > 0
        allActiveRequestsAwaitRelease = activeCount > 0 && awaitingRelease.count == activeCount
        allActiveRequestsAwaitApproval = !active.isEmpty && active.allSatisfy(\.isAwaitingApproval)
        hasFailures = !failures.isEmpty || !declined.isEmpty
        requestAllTitle = "Request All Missing (\(requestableCount))"

        if isSubmitting {
            title = "Requesting…"
            systemImage = "clock.arrow.circlepath"
            detail = activeDetail
        } else if seasons.isEmpty {
            title = "Seasons Unavailable"
            systemImage = "exclamationmark.circle"
            detail = nil
        } else if !failures.isEmpty {
            if failures.count == 1, let season = failures.first {
                title = "S\(season.number) Request Failed"
            } else {
                title = "\(failures.count) Season Requests Failed"
            }
            systemImage = "exclamationmark.triangle.fill"
            detail = activeDetail
        } else if !declined.isEmpty {
            if declined.count == 1, let season = declined.first {
                title = "S\(season.number) Request Declined"
            } else {
                title = "\(declined.count) Season Requests Declined"
            }
            systemImage = "exclamationmark.triangle.fill"
            detail = activeDetail
        } else if activeCount > 0 {
            // One request identifies its season; multiple requests summarize their count.
            if allActiveRequestsAwaitRelease {
                if activeCount == 1, let season = awaitingRelease.first {
                    title = "S\(season.number) Requested · Unreleased"
                } else {
                    title = "\(activeCount) Seasons Requested · Unreleased"
                }
                systemImage = "calendar"
            } else if allActiveRequestsAwaitApproval {
                if activeCount == 1, let season = active.first {
                    title = "S\(season.number) Requested · Awaiting Approval"
                } else {
                    title = "\(activeCount) Seasons Requested · Awaiting Approval"
                }
                systemImage = HeroCTA.awaitingApproval.requestStatusSystemImage
            } else {
                if activeCount == 1, let season = active.first {
                    title = "S\(season.number) Requested"
                } else {
                    title = "\(activeCount) Seasons Requested"
                }
                systemImage = HeroCTA.requested.requestStatusSystemImage
            }
            detail = !awaitingRelease.isEmpty && !allActiveRequestsAwaitRelease ? activeDetail : nil
        } else if requestableCount > 0 {
            title = "Request Seasons"
            systemImage = "plus.circle"
            detail = nil
        } else {
            title = "Season Requests"
            systemImage = allSeasonsAvailable
                ? "checkmark.circle"
                : "list.bullet"
            detail = nil
        }
    }

    private static func detail(
        requested: Int,
        failures: Int,
        declined: Int,
        awaitingRelease: Int = 0
    ) -> LocalizedStringResource? {
        let workflow = workflowDetail(
            requested: requested, failures: failures, declined: declined
        )
        guard awaitingRelease > 0 else { return workflow }
        if let workflow {
            return "\(workflow) · \(awaitingRelease) Unreleased"
        }
        return "\(awaitingRelease) Unreleased"
    }

    private static func workflowDetail(
        requested: Int,
        failures: Int,
        declined: Int
    ) -> LocalizedStringResource? {
        // Returning the switch directly keeps every branch visible to localization extraction.
        switch (requested, failures, declined) {
        case (0, 0, 0):
            nil
        case let (requested, 0, 0):
            "\(requested) Requested"
        case let (0, failures, 0):
            "\(failures) Failed"
        case let (0, 0, declined):
            "\(declined) Declined"
        case let (requested, failures, 0):
            "\(requested) Requested, \(failures) Failed"
        case let (requested, 0, declined):
            "\(requested) Requested, \(declined) Declined"
        case let (0, failures, declined):
            "\(failures) Failed, \(declined) Declined"
        case let (requested, failures, declined):
            "\(requested) Requested, \(failures) Failed, \(declined) Declined"
        }
    }
}
