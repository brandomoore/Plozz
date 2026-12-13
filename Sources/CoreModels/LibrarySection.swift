import Foundation

/// One horizontal row within a single library's unmerged Home section — e.g.
/// "Recently Added in Movies", "Continue Watching in TV", or a Plex discovery hub
/// like "More in Drama" / "Because you watched…".
///
/// Provider-agnostic and SwiftUI-free so it can be produced by any `MediaProvider`
/// (Plex maps its native `/hubs/sections/{id}` hubs onto these; the Home
/// aggregator synthesises the uniform base rows for every provider from the
/// existing scoped feeds). The Home view renders each as a normal media row.
public struct LibrarySection: Identifiable, Equatable, Sendable {
    /// The poster aspect the row renders with. Mirrors the Home feature's own
    /// row style but stays in `CoreModels` so the provider layer can pick a style
    /// without importing the UI layer.
    public enum Style: String, Equatable, Sendable {
        /// Portrait posters — movies, series, most discovery hubs.
        case poster
        /// Wide landscape stills — resume/continue-watching rows.
        case landscape

        public func forMediaGroup(_ items: [MediaItem]) -> Self {
            !items.isEmpty && items.allSatisfy(\.isPersonalVideo) ? .landscape : self
        }
    }

    /// Stable, unique-within-a-library identity for the row. Global rows use a
    /// fixed token (e.g. `"recentlyAdded"`), Plex hubs use their `hubIdentifier`.
    /// The Home view composes this with the owning library key to form a
    /// screen-unique SwiftUI id, so two libraries can both have a "recentlyAdded"
    /// row without colliding.
    public let id: String

    public var isWatchHistory: Bool { ServerHomeSection.Kind(rawValue: id)?.isWatchHistory == true }

    /// Provider content or a locale-independent fallback. Views prefer the resource when present.
    public let title: String  // l10n:content — provider heading or stable fallback, not localized presentation
    public let localizedTitle: LocalizedStringResource?
    public let localizedTitleSuffix: String?  // l10n:content — server-name qualification

    /// Poster vs landscape presentation.
    public var style: Style

    /// The cards to render. Never empty for a section the aggregator keeps — empty
    /// sections are dropped upstream so the view never renders a headed-but-blank
    /// row.
    public var items: [MediaItem]

    /// Home eligibility is distinct from the richer library Recommended screen.
    /// Nil retains the provider's legacy behavior.
    public var isHomeDefault: Bool?
    public var isLegacyHomeDefault: Bool?
    /// Opaque provider identity for this exact shelf, separate from its arranger slot.
    /// Recommendations without one are fixed snapshots, not extendable prefixes.
    public var browseID: String?
    public var hasMore: Bool

    public init(
        id: String, title: String,  // l10n:content — provider heading or stable fallback
        localizedTitle: LocalizedStringResource? = nil,
        localizedTitleSuffix: String? = nil, style: Style = .poster, items: [MediaItem] = [],
        isHomeDefault: Bool? = nil, isLegacyHomeDefault: Bool? = nil, browseID: String? = nil,
        hasMore: Bool = false
    ) {
        self.id = id
        self.title = title
        self.localizedTitle = localizedTitle
        self.localizedTitleSuffix = localizedTitleSuffix
        self.style = style
        self.items = items
        self.isHomeDefault = isHomeDefault
        self.isLegacyHomeDefault = isLegacyHomeDefault
        self.browseID = browseID
        self.hasMore = hasMore
    }
}
