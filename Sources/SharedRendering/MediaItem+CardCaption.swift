#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public extension MediaItem {
    /// Roles that commonly carry title text. This protects automatic logo overlays
    /// from duplicate titles without overriding an explicit row-logo choice.
    var titleBearingArtwork: Set<ArtworkReference> {
        var titled = Set<ArtworkReference>()
        if let seriesPosterURL { titled.insert(.remote(seriesPosterURL)) }
        if kind != .episode, let posterURL { titled.insert(.remote(posterURL)) }
        for selection in artworkSelections where [.seriesPoster, .poster, .landscapeCard].contains(selection.placement) {
            titled.formUnion(selection.references)
        }
        return titled
    }

    func posterCaptionText(spoilerSettings: SpoilerSettings) -> Text {
        if kind == .episode, let parentTitle, !parentTitle.isEmpty {
            return Text(verbatim: parentTitle)
        }
        if spoilerSettings.shouldHideText(for: self) {
            return Text(spoilerSettings.maskedTitle(for: self))
        }
        return Text(verbatim: title)
    }

    /// For cards with the series as their heading. Don't repeat the episode's
    /// name when it's already the heading, or expose it when spoilers are hidden.
    func episodeCaptionDetail(spoilers: SpoilerSettings) -> String? {  // l10n:content — provider episode title and formatted season/episode code
        guard kind == .episode else { return nil }
        let code = seasonEpisodeLabel
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoilers.shouldHideText(for: self), let parentTitle, !parentTitle.isEmpty,
              !name.isEmpty, name != parentTitle, name != code else { return code }
        return [code, name].compactMap { $0 }.joined(separator: " · ")
    }

    /// Shared provider metadata for SwiftUI cards and native library cells.
    func posterCaptionSubtitle(showsSubtitle: Bool = true, showsRuntime: Bool = true, // l10n:content — joins provider metadata and locale-resolved remaining time for native captions
                               continueWatchingSpoilers: SpoilerSettings? = nil, locale: Locale = .current) -> String? {
        var parts: [String] = []
        if showsSubtitle, let spoilers = continueWatchingSpoilers, seasonEpisodeLabel != nil,
           let episode = episodeCaptionDetail(spoilers: spoilers) {
            parts.append(episode)
        } else if showsSubtitle, let subtitle = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !subtitle.isEmpty {
            parts.append(subtitle)
        }
        if showsRuntime, let runtime = cardRuntimeText?.trimmingCharacters(in: .whitespacesAndNewlines), !runtime.isEmpty {
            let remaining = LocalizedStringResource("\(runtime) left", locale: locale)
            parts.append(cardRuntimeIsRemaining ? String(localized: remaining) : runtime) // l10n:content — final card caption/accessibility string in the view's locale
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
#endif
