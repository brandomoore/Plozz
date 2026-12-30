import Foundation

public struct LiveChannelProgramInfo: Equatable, Sendable {
    public let title: String // l10n:content — guide-supplied programme title
    public let subtitle: String? // l10n:content — guide-supplied episode line
    public let description: String? // l10n:content — guide-supplied synopsis
    public let start: Date
    public let end: Date
    public let artworkURL: URL?

    public init(
        title: String, subtitle: String? = nil, description: String? = nil,
        start: Date, end: Date, artworkURL: URL? = nil
    ) {
        self.title = title
        self.subtitle = subtitle.flatMap { $0.isEmpty ? nil : $0 }
        self.description = description.flatMap { $0.isEmpty ? nil : $0 }
        self.start = start
        self.end = end
        self.artworkURL = artworkURL
    }

    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }

    public func progress(at date: Date) -> Double {
        guard duration > 0 else { return date < start ? 0 : 1 }
        return min(max(date.timeIntervalSince(start) / duration, 0), 1)
    }

    public var summary: String? { // l10n:content — joins guide-supplied text
        switch (subtitle, description) {
        case let (subtitle?, description?): "\(subtitle) – \(description)"
        case let (subtitle?, nil): subtitle
        case let (nil, description?): description
        case (nil, nil): nil
        }
    }
}

public struct LiveChannelOnNowItem: Identifiable, Equatable, Sendable {
    public let channelID: String
    public let channelName: String // l10n:content — provider-supplied channel name
    public let number: Int?
    public let logoURL: URL?
    public let plozzChannelID: String?
    public let plozzChannelMood: LibraryChannelArtworkMood?
    public let program: LiveChannelProgramInfo?

    public var id: String { channelID }

    public init(
        channelID: String, channelName: String, number: Int? = nil, logoURL: URL?,
        plozzChannelID: String? = nil, plozzChannelMood: LibraryChannelArtworkMood? = nil,
        program: LiveChannelProgramInfo?
    ) {
        self.channelID = channelID
        self.channelName = channelName
        self.number = number
        self.logoURL = logoURL
        self.plozzChannelID = plozzChannelID
        self.plozzChannelMood = plozzChannelMood
        self.program = program
    }
}

/// tvOS sends Guide as a user activity, not a button press. Without an NSUserActivityTypes entry,
/// it goes to the default guide app.
public enum LiveTVGuideButton {
    public static let activityType = "TVUserActivityTypeBrowsingChannelGuide"
    public static let pressed = Notification.Name("plozzLiveTVGuideButtonPressed")
}

public struct LiveChannelGuideEmbedding {
    public let back: @MainActor () -> Void
    public let didTune: @MainActor () -> Void
    public let focusesPlayingChannel: Bool

    public init(
        back: @escaping @MainActor () -> Void,
        didTune: @escaping @MainActor () -> Void,
        focusesPlayingChannel: Bool
    ) {
        self.back = back
        self.didTune = didTune
        self.focusesPlayingChannel = focusesPlayingChannel
    }
}
