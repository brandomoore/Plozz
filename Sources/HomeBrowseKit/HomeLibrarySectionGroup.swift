import CoreModels

public struct HomeLibrarySectionGroup: Identifiable, Equatable, Sendable {
    public let library: AggregatedLibrary

    public var sections: [LibrarySection]
    public var loadingRows: Set<LibraryHomeRowKind>
    public var failures: [LibraryHomeRowKind: AppError]

    public var id: String { library.key }

    public init(
        library: AggregatedLibrary,
        sections: [LibrarySection],
        loadingRows: Set<LibraryHomeRowKind> = [],
        failures: [LibraryHomeRowKind: AppError] = [:]
    ) {
        self.library = library
        self.sections = sections
        self.loadingRows = loadingRows
        self.failures = failures
    }

    public struct Row: Identifiable, Equatable, Sendable {
        public internal(set) var section: LibrarySection
        public let isPending: Bool
        public let refreshFailure: AppError?
        public var isLoading: Bool { isPending && section.items.isEmpty }
        public var failure: AppError? { section.items.isEmpty ? refreshFailure : nil }
        public var browseItem: MediaItem? = nil
        public var issue: HomeSectionIssue? = nil
        public var collectionCardStyle: CollectionSection.CardStyle? = nil
        public var id: String { section.id }
        public var usesPersonalVideoLayout: Bool { collectionCardStyle == nil && section.id != "continueWatching" }
        public var cardStyle: LibrarySection.Style {
            if let collectionCardStyle { return collectionCardStyle == .poster ? .poster : .landscape }
            return usesPersonalVideoLayout ? section.style.forMediaGroup(section.items) : section.style
        }

        public var showcaseCardStyle: LibrarySection.Style {
            guard let collectionCardStyle else { return cardStyle }
            return collectionCardStyle.showcaseStyle == .landscape ? .landscape : .poster
        }

        public init(
            section: LibrarySection, isLoading: Bool, failure: AppError?,
            browseItem: MediaItem? = nil, issue: HomeSectionIssue? = nil,
            collectionCardStyle: CollectionSection.CardStyle? = nil
        ) {
            self.section = section
            self.isPending = isLoading
            self.refreshFailure = failure
            self.browseItem = browseItem
            self.issue = issue
            self.collectionCardStyle = collectionCardStyle
        }
    }

    public var rows: [Row] {
        var result: [Row] = []
        for kind in LibraryHomeRowKind.allCases {
            let completed = sections.filter {
                (LibraryHomeRowKind(rawValue: $0.id) ?? .hubs) == kind
            }
            result += completed.map { Row(section: $0, isLoading: loadingRows.contains(kind), failure: failures[kind]) }
            guard completed.isEmpty else { continue }
            guard loadingRows.contains(kind) || failures[kind] != nil else { continue }
            let row = Row(
                section: LibrarySection(
                    id: kind == .hubs ? "pending-hubs" : kind.rawValue,
                    title: library.library.title, localizedTitle: kind.displayName,
                    style: kind == .nextUp ? .landscape : .poster, items: []
                ),
                isLoading: loadingRows.contains(kind),
                failure: failures[kind]
            )
            result.append(row)
        }
        return result
    }

    public var cardCount: Int { sections.reduce(0) { $0 + $1.items.count } }

    public var isEmpty: Bool {
        sections.allSatisfy { $0.items.isEmpty } && loadingRows.isEmpty && failures.isEmpty
    }
}
