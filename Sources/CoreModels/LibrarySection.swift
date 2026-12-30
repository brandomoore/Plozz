import Foundation

public struct LibrarySection: Identifiable, Equatable, Sendable {
    public enum Style: String, Equatable, Sendable {
        case poster
        case landscape

        public func forMediaGroup(_ items: [MediaItem]) -> Self {
            !items.isEmpty && items.allSatisfy(\.isPersonalVideo) ? .landscape : self
        }
    }

    public let id: String

    public var isWatchHistory: Bool { ServerHomeSection.Kind(rawValue: id)?.isWatchHistory == true }

    public let title: String  // l10n:content — provider heading or stable fallback, not localized presentation
    public let localizedTitle: LocalizedStringResource?
    public let localizedTitleSuffix: String?  // l10n:content — server-name qualification

    public var style: Style

    public var items: [MediaItem]

    public var isHomeDefault: Bool?
    public var isLegacyHomeDefault: Bool?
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
