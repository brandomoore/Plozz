import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

extension LiveTVModel {
    func toggleFavoriteWithFeedback(_ id: String, feedback: TouchFeedback = .shared) {
        let wasFavorite = favoriteIDs.contains(id)
        toggleFavorite(id)
        if favoriteIDs.contains(id) != wasFavorite {
            feedback.emit(.confirmation)
        }
    }
}
