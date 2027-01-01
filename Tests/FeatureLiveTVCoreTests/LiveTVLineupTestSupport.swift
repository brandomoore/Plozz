@testable import FeatureLiveTVCore

extension LiveTVLineup {
    /// A lineup narrowed to three countries, for tests of what a lineup leaves out.
    static let canadaUSAndUK = LiveTVLineup(placeIDs: ["CA", "US", "GB"])
}

extension LiveTVLineupState {
    /// A state whose applied lineup is `LiveTVLineup.canadaUSAndUK`.
    @MainActor
    static func canadaUSAndUK(store: (any LiveTVLineupStoring)? = nil) -> LiveTVLineupState {
        let state = LiveTVLineupState(store: store)
        ["CA", "US", "GB"].forEach(state.togglePlace)
        state.apply()
        return state
    }
}
