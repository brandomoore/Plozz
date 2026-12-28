import CoreModels
import Foundation
import MetadataKit

@MainActor
public enum VideoIntentAction {
    public static func trailer(
        for item: MediaItem, provider: any MediaProvider, scope: LibraryMatchScope,
        policy: () -> TrailerSourcePolicy, isCurrent: () -> Bool
    ) async throws -> MediaItem {
        guard let owner = item.sourceAccountID, isCurrent(), policy().allowsServerTrailers else {
            throw AppError.accessRestricted
        }
        let extras = try await provider.trailers(for: item.id)
        try Task.checkCancellation()
        guard isCurrent(), policy().allowsServerTrailers else { throw AppError.accessRestricted }
        if let local = extras.first(where: {
            !$0.isYouTubeTrailer && $0.sourceAccountID.map { $0 == owner } != false &&
                $0.locallyValidatedPlayableSource && scope.allows(accountID: owner, libraryID: $0.libraryID ?? item.libraryID)
        }) {
            return local.markingAsTrailer().taggingSource(owner)
        }
        guard policy().allowsYouTube else { throw AppError.notFound }
        if let link = extras.first(where: { $0.youTubeTrailerWatchURL != nil }) { return link }
        let metadata = await DetailMetadataResolver.household.trailers(for: item)
        try Task.checkCancellation()
        guard isCurrent(), policy().allowsYouTube else { throw AppError.accessRestricted }
        guard let link = metadata.first(where: { $0.youTubeTrailerWatchURL != nil }) else { throw AppError.notFound }
        return link
    }

    public static func setWatchlist(_ adding: Bool, item: MediaItem, handler: (any MediaItemActionHandling)?) throws {
        guard let handler, handler.isDurableWatchlistPresentationReady(),
              let available = handler.watchlistAction(for: item, context: .none) else { throw AppError.accessRestricted }
        let desired: MediaItemAction = adding ? .addToWatchlist : .removeFromWatchlist
        // A repeated request already in the desired state must not toggle it back.
        if available == desired { handler.perform(desired, on: item, context: .none) }
    }
}
