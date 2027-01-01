import AppIntents
import CoreModels

@MainActor
private func submitVideoAction(_ name: String, action: MediaDeepLink.VideoAction) async throws {
    #if os(macOS)
    try await MediaVoice.perform { try $0.openSpokenVideo(name, action: action) }
    #else
    try VideoActionInbox.shared.submit(name, action: action)
    #endif
}

struct PlayPlozzVideoIntent: PlayVideoIntent {
    #if os(macOS)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    #endif
    static let title: LocalizedStringResource = "Play a Title in Plozz"
    static let supportedCategories: [VideoCategory] = [.movies, .tv]
    @Parameter(title: "Title") var term: String

    @MainActor func perform() async throws -> some IntentResult {
        try await submitVideoAction(term, action: .play)
        return .result()
    }
}

struct PlayPlozzTrailerIntent: AppIntent {
    #if os(macOS)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    #endif
    static let title: LocalizedStringResource = "Play a Trailer"
    static let openAppWhenRun = true
    @Parameter(title: "Title") var titleName: String

    @MainActor func perform() async throws -> some IntentResult {
        try await submitVideoAction(titleName, action: .trailer)
        return .result()
    }
}

struct AddToPlozzWatchlistIntent: AppIntent {
    #if os(macOS)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    #endif
    static let title: LocalizedStringResource = "Add to Plozz Watchlist"
    static let openAppWhenRun = true
    @Parameter(title: "Title") var titleName: String

    @MainActor func perform() async throws -> some IntentResult {
        try await submitVideoAction(titleName, action: .addToWatchlist)
        return .result()
    }
}

struct RemoveFromPlozzWatchlistIntent: AppIntent {
    #if os(macOS)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    #endif
    static let title: LocalizedStringResource = "Remove from Plozz Watchlist"
    static let openAppWhenRun = true
    @Parameter(title: "Title") var titleName: String

    @MainActor func perform() async throws -> some IntentResult {
        try await submitVideoAction(titleName, action: .removeFromWatchlist)
        return .result()
    }
}

struct PlozzVideoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        #if os(tvOS)
        AppShortcut(
            intent: WatchLiveTVChannelIntent(),
            phrases: [
                "Watch \(\.$channel) in \(.applicationName)",
                "Watch \(\.$channel) on \(.applicationName)",
                "Play \(\.$channel) in \(.applicationName)",
                "Put on \(\.$channel) in \(.applicationName)",
                "Tune \(.applicationName) to \(\.$channel)"
            ],
            shortTitle: "Watch Channel",
            systemImageName: "tv"
        )
        AppShortcut(
            intent: OpenLiveTVSmartGuideIntent(),
            phrases: [
                "Show \(\.$target) in \(.applicationName)",
                "Open \(\.$target) in \(.applicationName)",
                "Load \(\.$target) in \(.applicationName)"
            ],
            shortTitle: "Open Smart Guide",
            systemImageName: "line.3.horizontal.decrease.circle"
        )
        AppShortcut(
            intent: SearchLiveTVIntent(),
            phrases: [
                "Search Live TV in \(.applicationName)",
                "Find something to watch in \(.applicationName)",
                "Find something to watch \(\.$when) in \(.applicationName)",
                "Search \(.applicationName) for what's on \(\.$when)",
                "What's on \(\.$when) in \(.applicationName)"
            ],
            shortTitle: "Search Live TV",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: ShowMyLiveTVChannelsIntent(),
            phrases: [
                "Show my channels in \(.applicationName)",
                "Open Live TV in \(.applicationName)",
                "Open the guide in \(.applicationName)"
            ],
            shortTitle: "My Channels",
            systemImageName: "list.bullet.rectangle"
        )
        #endif
        AppShortcut(intent: PlayPlozzVideoIntent(), phrases: ["Play a title in \(.applicationName)"],
                    shortTitle: "Play a Title", systemImageName: "play.fill")
        AppShortcut(intent: PlayPlozzTrailerIntent(), phrases: ["Play a trailer in \(.applicationName)"],
                    shortTitle: "Play a Trailer", systemImageName: "film")
        AppShortcut(intent: AddToPlozzWatchlistIntent(), phrases: ["Add to my \(.applicationName) watchlist"],
                    shortTitle: "Add to Watchlist", systemImageName: "bookmark")
        #if !os(tvOS)
        AppShortcut(intent: RemoveFromPlozzWatchlistIntent(), phrases: ["Remove from my \(.applicationName) watchlist"],
                    shortTitle: "Remove from Watchlist", systemImageName: "bookmark.slash")
        #endif
        #if !os(iOS) || DEBUG || PLOZZ_MUSIC_INTENTS
        AppShortcut(intent: PlayPlozzMusic(), phrases: ["Play music in \(.applicationName)",
                                                        "Play \(\.$kind) in \(.applicationName)"],
                    shortTitle: "Play Music", systemImageName: "music.note")
        #endif
        AppShortcut(intent: ControlPlozzPlayback(), phrases: ["\(\.$command) in \(.applicationName)",
                                                               "Control playback in \(.applicationName)"],
                    shortTitle: "Control Playback", systemImageName: "playpause.fill")
        #if !os(tvOS)
        AppShortcut(intent: TunePlozzChannel(), phrases: ["Watch live TV in \(.applicationName)",
                                                          "Play a channel in \(.applicationName)"],
                    shortTitle: "Watch Live TV", systemImageName: "tv")
        #endif
        #if os(tvOS)
        AppShortcut(intent: SearchPlozzIntent(), phrases: ["Search \(.applicationName)", "Find a title in \(.applicationName)"],
                    shortTitle: "Search Plozz", systemImageName: "magnifyingglass")
        #else
        AppShortcut(intent: SearchPlozz(), phrases: ["Search \(.applicationName)", "Find a title in \(.applicationName)"],
                    shortTitle: "Search Plozz", systemImageName: "magnifyingglass")
        AppShortcut(intent: SeekPlozz(), phrases: ["Seek in \(.applicationName)"],
                    shortTitle: "Seek", systemImageName: "forward.end")
        AppShortcut(intent: SetPlozzVolume(), phrases: ["Set volume in \(.applicationName)"],
                    shortTitle: "Set Volume", systemImageName: "speaker.wave.2")
        #endif
    }
}
