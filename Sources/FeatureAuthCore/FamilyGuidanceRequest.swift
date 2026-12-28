import CoreModels
import CoreNetworking

/// The host supplies its active viewer and credential checks. A mapped Home
/// user must never fall through to the library owner's credential.
@MainActor
package enum FamilyGuidanceRequest {
    package static func load(
        _ item: MediaItem, from provider: (any MediaProvider)?, homeUser: Bool,
        discoverToken: () -> String? = { nil },
        recoverToken: () async throws -> String? = { nil },
        isCurrent: (any MediaProvider) -> Bool
    ) async throws -> FamilyGuidanceAvailability {
        guard item.sourceAccountID != nil, let provider else {
            PlozzLog.app.error("Family guidance requested without an active source account")
            HandoffDiagnostics.emit("guidance REJECTED reason=inactive-source")
            throw AppError.unauthorized
        }
        guard let source = provider as? any FamilyGuidanceProviding else { return .unavailable }
        try Task.checkCancellation()
        var cloudToken = discoverToken()
        if provider.kind == .plex, homeUser, cloudToken == nil {
            PlozzLog.app.info("Family guidance is recovering the Plex Home account credential")
            HandoffDiagnostics.emit("guidance RECOVERING reason=missing-home-credential")
            cloudToken = try await recoverToken()
            guard cloudToken != nil else {
                PlozzLog.app.error("Family guidance could not recover the Plex Home account credential")
                HandoffDiagnostics.emit("guidance REJECTED reason=missing-home-credential")
                throw AppError.unauthorized
            }
        }
        try Task.checkCancellation()
        guard isCurrent(provider) else { throw CancellationError() }
        HandoffDiagnostics.emit("guidance REQUEST provider=\(provider.kind) homeUser=\(homeUser)")
        let result = try await source.familyGuidance(for: item, accountToken: cloudToken)
        try Task.checkCancellation()
        guard isCurrent(provider), discoverToken() == cloudToken else { throw CancellationError() }
        return result
    }
}
