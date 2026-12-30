import Foundation

public enum DetailOpeningSelection {
    public static func openingSeasonID(
        children: [MediaItem],
        resumeSeasonID: String?
    ) -> String? {
        let seasonIDs = children.filter { $0.kind == .season }.map(\.id)
        guard !seasonIDs.isEmpty else { return nil }
        if let resumeSeasonID, seasonIDs.contains(resumeSeasonID) {
            return resumeSeasonID
        }
        return seasonIDs.first
    }
}
