import CoreModels
import Foundation
import MetadataKit

public enum SeriesEpisodeEntry {
    public static func parent(for child: MediaItem, originAccountID: String? = nil) -> MediaItem? {
        guard child.kind == .episode || child.kind == .season, !child.isNotInLibraryDiscovery,
              let seriesID = child.seriesID, !seriesID.isEmpty, seriesID != child.id else { return nil }
        return seriesSeed(from: child, seriesID: seriesID, sourceAccountID: child.sourceAccountID ?? originAccountID)
    }

    /// A parent-page seed must never relabel episode/season prose or scores as
    /// series metadata. Keep only known parent artwork and source-scoped prose.
    public static func seriesSeed(
        from child: MediaItem, seriesID: String, sourceAccountID: String?
    ) -> MediaItem {
        var series = MediaItem(
            id: seriesID, title: child.parentTitle ?? "", kind: .series,
            sourceAccountID: sourceAccountID
        )
        if child.kind == .season { series.seasonID = child.id }
        if child.seriesID == seriesID, child.sourceAccountID == sourceAccountID {
            series.providerIDs = MetadataQuery.parentSeriesIDs(in: child.providerIDs)
        }
        if let synopsis = child.seriesSynopsis,
           synopsis.matches(child), synopsis.seriesID == seriesID,
           synopsis.sourceAccountID == sourceAccountID {
            series.overview = synopsis.overview
            series.taglines = synopsis.tagline.map { [$0] } ?? []
        }
        series.posterURL = child.libraryArtworkURL(child.seriesPosterURL)
        series.backdropURL = child.libraryArtworkURL(child.fallbackArtworkURL)
        series.logoURL = child.libraryArtworkURL(child.logoURL)
        series.artworkSelections = [
            ArtworkSelection(placement: .detailBackdrop, references: child.seriesArtworkReferences()),
            ArtworkSelection(
                placement: .logo, references: child.libraryArtworkReferences(child.artworkReferences(for: .logo))
            )
        ]
        series.artworkSourceAccountIDsByURL = child.artworkSourceAccountIDsByURL
        series.artworkMetadataSourcesByURL = child.artworkMetadataSourcesByURL
        series.allowsTitleBasedMetadataMatching = child.allowsTitleBasedMetadataMatching
            && !series.title.isEmpty
        return series
    }
}
