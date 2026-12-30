import Foundation
import SwiftUI
import CoreModels

public struct EpisodeColumnPresentation: Equatable, Sendable, CustomDebugStringConvertible {
    public enum ArtworkTreatment: Equatable, Sendable {
        case visible
        case blurred
        case placeholder

        init(item: MediaItem, spoilerSettings: SpoilerSettings) {
            guard !item.isUpcomingUnaired, spoilerSettings.shouldHideThumbnail(for: item) else {
                self = .visible
                return
            }
            self = spoilerSettings.mode == .blur ? .blurred : .placeholder
        }
    }

    public enum OverviewTreatment: Equatable, Sendable {
        case visible
        case blurred
        case placeholder
        case missing
    }

    /// VoiceOver gets one joined label, so each part resolves in the profile's language here.
    private static func spoken(_ copy: LocalizedStringResource, _ locale: Locale) -> String {
        var copy = copy
        copy.locale = locale
        return String(localized: copy)  // l10n:content — resolved in the viewer's locale
    }

    static func hiddenOverviewLabel(locale: Locale) -> String {  // l10n:content — joins localized parts
        "\(spoken("Overview", locale)): \(spoken("Hidden", locale)) (\(spoken("Spoiler Protection", locale)))"
    }

    public let titleLine: Text
    private let episodeLabel: LocalizedStringResource
    private let visibleTitle: String?
    private let runtime: String?
    private let isRemaining: Bool
    public var metadataText: String? { metadataText(locale: .current) }
    public let progress: Double?
    public let isWatched: Bool
    public let artworkTreatment: ArtworkTreatment
    public let overviewTreatment: OverviewTreatment
    public let visibleOverview: String?
    public var accessibilityLabel: String { accessibilityLabel(locale: .current) }
    public let isUpcoming: Bool

    public init(item: MediaItem, spoilerSettings: SpoilerSettings) {
        isUpcoming = item.isUpcomingUnaired
        let hidesText = spoilerSettings.shouldHideText(for: item)
        let trimmedOverview = Self.compactOverview(item.overview)

        episodeLabel = spoilerSettings.maskedTitle(for: item)
        visibleTitle = hidesText ? nil : item.title.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        if let visibleTitle {
            titleLine = Text(verbatim: item.episodeNumber.map { "E\($0) · \(visibleTitle)" } ?? visibleTitle)
        } else {
            titleLine = Text(episodeLabel)
        }

        runtime = item.cardRuntimeText?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        isRemaining = item.cardRuntimeIsRemaining
        progress = item.resumeProgressFraction
        isWatched = item.isPlayed && progress == nil

        artworkTreatment = .init(item: item, spoilerSettings: spoilerSettings)

        if let trimmedOverview {
            if hidesText {
                overviewTreatment = spoilerSettings.mode == .blur ? .blurred : .placeholder
                visibleOverview = nil
            } else {
                overviewTreatment = .visible
                visibleOverview = trimmedOverview
            }
        } else {
            overviewTreatment = .missing
            visibleOverview = nil
        }
    }

    private func metadataText(locale: Locale) -> String? {  // l10n:content — localized by spoken
        guard let runtime, isRemaining else { return runtime }
        return Self.spoken("\(runtime) left", locale)
    }

    func accessibilityLabel(locale: Locale) -> String {  // l10n:content — localized by spoken
        var accessibilityParts = [Self.spoken(episodeLabel, locale)]
        if let visibleTitle { accessibilityParts.append(visibleTitle) }
        if let metadataText = metadataText(locale: locale) { accessibilityParts.append(metadataText) }
        if let progress {
            let percent = progress.formatted(.percent.precision(.fractionLength(0)).locale(locale))
            accessibilityParts.append(Self.spoken("\(percent) watched", locale))
        } else {
            accessibilityParts.append(Self.spoken(isWatched ? "Watched" : "Unwatched", locale))
        }
        switch overviewTreatment {
        case .visible:
            if let visibleOverview { accessibilityParts.append(visibleOverview) }
        case .blurred, .placeholder:
            accessibilityParts.append(Self.hiddenOverviewLabel(locale: locale))
        case .missing:
            break
        }
        return accessibilityParts.joined(separator: ", ")
    }

    public var debugDescription: String {   // l10n:content — debug description
        "EpisodeColumnPresentation(visibleTitle: \(visibleTitle.debugDescription), metadataText: \(metadataText.debugDescription), progress: \(progress.debugDescription), isWatched: \(isWatched), artworkTreatment: \(artworkTreatment), overviewTreatment: \(overviewTreatment), visibleOverview: \(visibleOverview.debugDescription), accessibilityLabel: \(accessibilityLabel.debugDescription))"
    }

    static func compactOverview(_ overview: String?) -> String? {
        overview?.split(whereSeparator: \.isWhitespace).joined(separator: " ").nonEmpty
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
