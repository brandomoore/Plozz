import Foundation

enum EnrichmentSaveFailurePoint: Sendable, Equatable {
    case afterDerivedCatalogMutations
}

enum CleanScanFailurePoint: Sendable, Equatable {
    case afterAssetDelete
    case afterMovieRegroup
    case afterOrphanMetadataCleanup
    case afterSidecarCleanup
    case afterAliasCleanup
    case afterAssociationRecompute
    case afterWinnerRematerialize
    case afterFilenameProjection
}
