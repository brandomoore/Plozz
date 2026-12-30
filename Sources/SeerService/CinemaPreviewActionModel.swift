import CoreModels
import Foundation
import Observation

/// Actions address the advertised movie, never the player item or an inferred parent.
@MainActor @Observable
package final class CinemaPreviewActionModel {
    package struct RequestScope: Equatable {
        let revision: UUID
        let authorization: UInt64
        let identity: SeerRequestIdentity
        let confirmAdmin: Bool
    }

    package private(set) var item: MediaItem
    private let handler: any MediaItemActionHandling
    private let seer: SeerService?
    private let identitySources: @MainActor (MediaItem) -> [MediaSourceRef]
    private let multipleProfiles: @MainActor () -> Bool
    private let setInteracting: @MainActor (Bool) -> Void
    package let isCurrent: @MainActor () -> Bool

    private var verified: RequestScope?
    package private(set) var confirmation: RequestScope?
    package private(set) var submission: RequestScope?
    package private(set) var failure: LocalizedStringResource?
    package private(set) var availabilityFailed = false

    package init?(
        advertised: MediaItem, handler: any MediaItemActionHandling, seer: SeerService?,
        identitySources: @escaping @MainActor (MediaItem) -> [MediaSourceRef],
        multipleProfiles: @escaping @MainActor () -> Bool,
        isCurrent: @escaping @MainActor () -> Bool,
        setInteracting: @escaping @MainActor (Bool) -> Void
    ) {
        guard advertised.kind == .movie, !advertised.id.isEmpty,
              !advertised.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !advertised.isExtra, !advertised.isTrailer, !advertised.isYouTubeTrailer,
              !advertised.isPersonalVideo, !advertised.isUpcomingUnaired,
              !advertised.locallyValidatedPlayableSource || advertised.sourceAccountID?.isEmpty == false,
              advertised.sourceAccountID?.isEmpty == false || advertised.requestTMDbID != nil
                || MediaAliasEvidence(item: advertised)?.strong.isEmpty == false else { return nil }
        item = advertised
        self.handler = handler
        self.seer = seer
        self.identitySources = identitySources
        self.multipleProfiles = multipleProfiles
        self.isCurrent = isCurrent
        self.setInteracting = setInteracting
    }

    package var membershipRevision = 0

    package var watchlistAction: MediaItemAction? {
        guard isCurrent() else { return nil }
        _ = membershipRevision
        return handler.watchlistAction(for: item, context: .none)
    }

    package func performWatchlist(_ action: MediaItemAction) {
        guard action == .addToWatchlist || action == .removeFromWatchlist,
              watchlistAction == action else { return }
        handler.perform(action, on: item, context: .none)
    }

    package func apply(_ mutation: MediaItemMutation) {
        guard isCurrent(), let favorite = mutation.favorite, mutation.targets(item) else { return }
        item.isFavorite = favorite
    }

    package var requestScope: RequestScope? {
        guard let seer, isCurrent(), !item.locallyValidatedPlayableSource,
              item.heroCTA(seerConnected: seer.hasRequestDestination) == .request,
              seer.hasRequestIdentity(for: item),
              !seer.requestServers.isEmpty || !seer.requestIdentity.requiresRelink(to: seer.serverIdentity),
              TitleClassifier.isDiscoveryRouting(item, identitySources: identitySources(item))
        else { return nil }
        return RequestScope(
            revision: seer.connectionRevision, authorization: seer.requestAuthorizationGeneration,
            identity: seer.requestIdentity, confirmAdmin: multipleProfiles() && seer.needsAdminConfirmation
        )
    }

    package var canRequest: Bool { verified != nil && verified == requestScope }

    package var requestTitle: LocalizedStringResource {
        if let seer, seer.requestIdentity.userID != nil, let name = seer.requestAccountName {
            return "Request as \(name)"
        }
        return "Request"
    }

    package func refreshAvailability() async {
        let scope = requestScope
        if confirmation != nil, confirmation != scope { dismiss() }
        verified = nil
        availabilityFailed = false
        guard let seer, let scope, !Task.isCancelled else { return }
        let response = await seer.requestAvailability(for: item)
        guard !Task.isCancelled, scope == requestScope else { return }
        guard let availability = response else { availabilityFailed = true; return }
        guard MediaItem.heroCTA(
                availability: availability.status, downloadProgress: availability.downloadProgress,
                hasValidatedPlayableSource: false, seerConnected: true,
                releaseDate: item.releaseDate, hasDownloadActivity: availability.hasDownloadActivity
              ) == .request else { return }
        verified = scope
    }

    package func beginRequest() {
        guard !interacting, let verified, verified == requestScope else { return }
        setInteracting(true)
        if verified.confirmAdmin { confirmation = verified }
        else { submission = verified }
    }

    package func confirm() {
        guard let confirmation, confirmation == verified, confirmation == requestScope else {
            dismiss()
            return
        }
        submission = confirmation
        self.confirmation = nil
    }

    package var interacting: Bool { confirmation != nil || submission != nil || failure != nil }

    package func dismiss() {
        guard interacting else { return }
        confirmation = nil
        submission = nil
        failure = nil
        setInteracting(false)
    }

    /// The service owns destination, server and quality choices, plus permission checks.
    package func submit(_ scope: RequestScope) async -> LocalizedStringResource? {
        guard submission == scope else { return nil }
        defer { if submission == scope, failure == nil { dismiss() } }
        guard let seer, !Task.isCancelled, scope == requestScope, scope == verified else { return nil }
        let outcome = await seer.request(item, identity: scope.identity) { [weak self] in
            guard let self else { return false }
            return submission == scope && isCurrent() && scope.authorization == seer.requestAuthorizationGeneration
        }
        guard !Task.isCancelled, submission == scope, isCurrent(),
              scope.authorization == seer.requestAuthorizationGeneration else { return nil }
        // Remembering another destination can change the browsing connection.
        if case let .successElsewhere(message) = outcome { return message }
        switch outcome {
        case let .success(status):
            verified = nil
            if status == .available { return "Available" }
            if status == .partiallyAvailable { return "Partially Available" }
            return "Requested"
        case .successElsewhere, .failure(.cancelled):
            return nil
        case let .failure(reason):
            guard scope == requestScope else { return nil }
            if reason == .alreadyRequested { verified = nil }
            failure = reason.userMessage
            submission = nil
            return nil
        }
    }
}
