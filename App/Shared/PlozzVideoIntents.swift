import AppIntents
import CoreModels

struct PlayPlozzVideoIntent: PlayVideoIntent {
    static let title: LocalizedStringResource = "Play a Title in Plozz"
    static let supportedCategories: [VideoCategory] = [.movies, .tv]
    @Parameter(title: "Title") var term: String

    @MainActor func perform() async throws -> some IntentResult {
        try VideoActionInbox.shared.submit(term, action: .play)
        return .result()
    }
}

struct PlayPlozzTrailerIntent: AppIntent {
    static let title: LocalizedStringResource = "Play a Trailer"
    static let openAppWhenRun = true
    @Parameter(title: "Title") var titleName: String

    @MainActor func perform() async throws -> some IntentResult {
        try VideoActionInbox.shared.submit(titleName, action: .trailer)
        return .result()
    }
}

struct AddToPlozzWatchlistIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to Plozz Watchlist"
    static let openAppWhenRun = true
    @Parameter(title: "Title") var titleName: String

    @MainActor func perform() async throws -> some IntentResult {
        try VideoActionInbox.shared.submit(titleName, action: .addToWatchlist)
        return .result()
    }
}

struct RemoveFromPlozzWatchlistIntent: AppIntent {
    static let title: LocalizedStringResource = "Remove from Plozz Watchlist"
    static let openAppWhenRun = true
    @Parameter(title: "Title") var titleName: String

    @MainActor func perform() async throws -> some IntentResult {
        try VideoActionInbox.shared.submit(titleName, action: .removeFromWatchlist)
        return .result()
    }
}

struct PlozzVideoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayPlozzVideoIntent(), phrases: ["Play a title in \(.applicationName)"],
                    shortTitle: "Play a Title", systemImageName: "play.fill")
        AppShortcut(intent: PlayPlozzTrailerIntent(), phrases: ["Play a trailer in \(.applicationName)"],
                    shortTitle: "Play a Trailer", systemImageName: "film")
        AppShortcut(intent: AddToPlozzWatchlistIntent(), phrases: ["Add to my \(.applicationName) watchlist"],
                    shortTitle: "Add to Watchlist", systemImageName: "bookmark")
        AppShortcut(intent: RemoveFromPlozzWatchlistIntent(), phrases: ["Remove from my \(.applicationName) watchlist"],
                    shortTitle: "Remove from Watchlist", systemImageName: "bookmark.slash")
    }
}
