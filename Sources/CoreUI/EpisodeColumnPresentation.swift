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

    public static let hiddenOverviewLabel = "Overview hidden to avoid spoilers"

    public let titleLine: Text
    private let titleLinePlain: String
    public let metadataText: String?
    public let progress: Double?
    public let isWatched: Bool
    public let artworkTreatment: ArtworkTreatment
    public let overviewTreatment: OverviewTreatment
    public let visibleOverview: String?
    public let accessibilityLabel: String
    public let isUpcoming: Bool

    public init(item: MediaItem, spoilerSettings: SpoilerSettings) {
        isUpcoming = item.isUpcomingUnaired
        let hidesText = spoilerSettings.shouldHideText(for: item)
        let trimmedOverview = Self.compactOverview(item.overview)

        if hidesText {
            titleLine = Text(spoilerSettings.maskedTitle(for: item))
            if let number = item.episodeNumber {
                titleLinePlain = "Episode \(number)"
            } else {
                titleLinePlain = "Episode"
            }
        } else {
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let plain: String
            if let number = item.episodeNumber {
                plain = title.isEmpty ? "Episode \(number)" : "E\(number) · \(title)"
            } else {
                plain = title.isEmpty ? "Episode" : title
            }
            titleLinePlain = plain
            titleLine = Text(verbatim: plain)
        }

        if let runtime = item.cardRuntimeText?
            .trimmingCharacters(in: .whitespacesAndNewlines),
                  !runtime.isEmpty {
            metadataText = item.cardRuntimeIsRemaining ? "\(runtime) left" : runtime
        } else {
            metadataText = nil
        }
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

        var accessibilityParts = [titleLinePlain]
        if let metadataText { accessibilityParts.append(metadataText) }
        if let progress {
            accessibilityParts.append("\(Int((progress * 100).rounded())) percent watched")
        } else if isWatched {
            accessibilityParts.append("Watched")
        } else {
            accessibilityParts.append("Unwatched")
        }
        switch overviewTreatment {
        case .visible:
            if let visibleOverview { accessibilityParts.append(visibleOverview) }
        case .blurred, .placeholder:
            accessibilityParts.append(Self.hiddenOverviewLabel)
        case .missing:
            break
        }
        accessibilityLabel = accessibilityParts.joined(separator: ", ")
    }

    public var debugDescription: String {   // l10n:content — debug description
        "EpisodeColumnPresentation(titleLine: \(titleLinePlain.debugDescription), metadataText: \(metadataText.debugDescription), progress: \(progress.debugDescription), isWatched: \(isWatched), artworkTreatment: \(artworkTreatment), overviewTreatment: \(overviewTreatment), visibleOverview: \(visibleOverview.debugDescription), accessibilityLabel: \(accessibilityLabel.debugDescription))"
    }

    static func compactOverview(_ overview: String?) -> String? {
        overview?.split(whereSeparator: \.isWhitespace).joined(separator: " ").nonEmpty
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
