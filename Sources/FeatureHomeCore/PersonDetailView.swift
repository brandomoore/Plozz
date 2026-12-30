#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import MetadataKit


public struct PersonDetailView: View {
    private let person: MediaPerson
    @State private var viewModel: PersonDetailViewModel
    private let onSelectItem: (MediaItem) -> Void

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.locale) private var locale
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var onSelectArtwork: ((MediaItem, MediaArtworkZoomSource) -> Void)?

    public func artworkNavigation(
        _ action: @escaping (MediaItem, MediaArtworkZoomSource) -> Void
    ) -> Self {
        var copy = self
        copy.onSelectArtwork = action
        return copy
    }
    #endif
    @Environment(\.dismiss) private var dismiss

    /// Without a focusable control while credits are empty, the tvOS Menu button can quit the
    /// app instead of popping this page.
    @FocusState private var backFocused: Bool

    @State private var availableWidth: CGFloat = 0

    private var nameFont: Font {
        #if os(tvOS)
        .system(size: metrics.sectionHeaderFontSize * 1.6, weight: .bold)
        #else
        .largeTitle.bold()
        #endif
    }

    private var roleFont: Font {
        #if os(tvOS)
        .system(size: metrics.sectionHeaderFontSize * 0.8)
        #else
        .title3
        #endif
    }

    private var bodyFont: Font {
        #if os(tvOS)
        .system(size: metrics.sectionHeaderFontSize * 0.72)
        #else
        .body
        #endif
    }

    private var railInset: CGFloat {
        PlozzTheme.Metrics.screenPadding + pageInset
    }

    private var pageInset: CGFloat {
        #if os(iOS)
        return PlozziOSMediaRailLayout.pageInset(for: horizontalSizeClass, usesDesktopSizing: metrics.usesDesktopSizing)
        #else
        return PlozzTheme.Metrics.screenPadding
        #endif
    }

    private var stacksHeader: Bool {
        #if os(tvOS)
        return false
        #else
        return availableWidth > 0 && availableWidth < 500
        #endif
    }

    private var headshotDiameter: CGFloat {
        guard availableWidth > 0 else { return 220 }
        return min(220, (availableWidth * 0.3).rounded())
    }

    private var biographyWidth: CGFloat {
        guard availableWidth > 0 else { return 1000 }
        return min(1000, availableWidth)
    }

    private let libraryNames: [String: String]

    public init(
        person: MediaPerson,
        viewModel: PersonDetailViewModel,
        libraryNames: [String: String] = [:],
        onSelectItem: @escaping (MediaItem) -> Void
    ) {
        self.person = person
        _viewModel = State(initialValue: viewModel)
        self.libraryNames = libraryNames
        self.onSelectItem = onSelectItem
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PlozzTheme.Spacing.large) {
                header
                #if os(iOS)
                PlozziOSHomeRailLayout(pageInset: pageInset) { _ in credits }
                #else
                credits
                #endif
            }
            .padding(.top, PlozzTheme.Spacing.large)
        }
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onAppear { availableWidth = geometry.size.width }
                    .onChange(of: geometry.size.width) { _, width in
                        availableWidth = width
                    }
            }
        }
        .task { await viewModel.load() }
        .task(id: locale.identifier) { await viewModel.updateMetadataLanguage(locale.identifier) }
        .detailOpenFeedback()
        .environment(\.plozzCardCaptionView, .filmography)
    }

    @ViewBuilder
    private var header: some View {
        if stacksHeader {
            VStack(alignment: .leading, spacing: PlozzTheme.Spacing.medium) {
                headshot
                headerText
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, pageInset)
        } else {
            wideHeader
        }
    }

    private var wideHeader: some View {
        HStack(alignment: .center, spacing: PlozzTheme.Spacing.large) {
            headshot
            headerText
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, PlozzTheme.Metrics.screenPadding + pageInset)
        .personFocusSection()
    }

    private var headerText: some View {
        VStack(alignment: .leading, spacing: PlozzTheme.Spacing.small) {
                Text(person.name)
                    .font(nameFont)
                if let kind = person.kind, !kind.isEmpty, !person.isCast {
                    Text(kind)
                        .font(roleFont)
                        .plozzForeground(.secondary)
                }
                if let biography = viewModel.biography {
                    ExpandableOverviewText(
                        text: HTMLText.plainText(from: biography),
                        title: person.name,
                        lineLimit: 3,
                        font: bodyFont
                    )
                    .plozzForeground(.secondary)
                    .padding(.top, PlozzTheme.Spacing.small)
                }
            }
            .frame(maxWidth: biographyWidth, alignment: .leading)
    }

    @ViewBuilder
    private var headshot: some View {
        Group {
            if let url = person.imageURL {
                FallbackAsyncImage(urls: [url], variant: .personHeadshot) { headshotPlaceholder }
            } else {
                headshotPlaceholder
            }
        }
        .frame(width: headshotDiameter, height: headshotDiameter)
        .clipShape(Circle())
    }

    private var headshotPlaceholder: some View {
        ZStack {
            Circle().fill(Color.primary.opacity(0.12))
            Text(initials)
                .font(.system(size: headshotDiameter * 0.28, weight: .semibold))
                .plozzForeground(.secondary)
        }
    }

    private var initials: String {
        let parts = person.name.split(separator: " ").prefix(2)
        return parts.compactMap(\.first).map(String.init).joined().uppercased()
    }

    @ViewBuilder
    private var credits: some View {
        switch viewModel.state {
        case .loaded where !viewModel.libraryCredits.isEmpty && viewModel.creditsAreFinal:
            VStack(alignment: .leading, spacing: 0) {
                shelf(
                    LocalizedStringResource(
                        "Known for",
                        comment: "Heading for a shelf of the titles a person is best known for, shown at the top of their page. Includes titles the viewer does not own."
                    ),
                    items: viewModel.libraryCredits
                )

                ForEach(ownedShelves, id: \.key) { group in
                    shelfBody(group.title.text, items: group.items)
                }
            }
        case .loading, .loaded where !viewModel.creditsAreFinal:
            creditShelfSkeleton
        case .loaded, .unavailable:
            creditlessState {
                Text(
                    "Nothing else in your library with \(person.name).",
                    comment: "Empty state on a person's page. The placeholder is a person's name. Means the viewer owns nothing else featuring them, not that a lookup failed."
                )
                    .font(bodyFont)
                    .multilineTextAlignment(.center)
                    .plozzForeground(.secondary)
            }
        }
    }

    @ViewBuilder
    private var creditShelfSkeleton: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<2, id: \.self) { _ in
                VStack(alignment: .leading, spacing: metrics.sectionTitleSpacing) {
                    Text(verbatim: " ")
                        .font(PlozzRailTitle.font(
                            sectionHeaderFontSize: metrics.sectionHeaderFontSize
                        ))
                        .hidden()
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(.white.opacity(0.10))
                                .frame(width: 240)
                        }
                        .padding(.leading, railInset)
                    MediaRowView(title: nil, items: [], style: .poster, leadingInset: railInset,
                                 loadingPlaceholderCount: Self.skeletonCardCount, onSelect: { _ in })
                        .scrollDisabled(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static let skeletonCardCount = 8

    private func shelf(_ title: LocalizedStringResource, items: [MediaItem]) -> some View {
        shelfBody(Text(title), items: items)
    }

    @ViewBuilder
    private func shelfBody(_ title: Text, items: [MediaItem]) -> some View {
        if !items.isEmpty {
            MediaRowView(
                title: title,
                items: items,
                leadingInset: railInset,
                onSelect: onSelectItem
            )
                #if os(iOS)
                .artworkNavigation(onSelectArtwork)
                #endif
                // The biography sits to the right of the headshot, so tvOS can skip
                // a short shelf on the left unless the focus section spans the full
                // width.
                .personFocusSection()
        }
    }

    private var ownedShelves: [(key: String, title: ShelfTitle, items: [MediaItem])] {
        let owned = viewModel.libraryCredits.filter { $0.availability != .unknown }
        guard !owned.isEmpty else { return [] }

        var groups: [String: [MediaItem]] = [:]
        var titles: [String: ShelfTitle] = [:]
        var order: [String] = []
        for item in owned {
            let title = item.libraryID.flatMap { libraryNames[$0] }
                .map(ShelfTitle.library) ?? Self.fallbackTitle(item)
            let key = title.key
            if groups[key] == nil { order.append(key); titles[key] = title }
            groups[key, default: []].append(item)
        }

        var shelves = order.map {
            (key: $0, title: titles[$0] ?? .other, items: groups[$0] ?? [])
        }
        if shelves.count > Self.maximumOwnedShelves {
            let sorted = shelves.sorted { $0.items.count > $1.items.count }
            let kept = Array(sorted.prefix(Self.maximumOwnedShelves - 1))
            let rest = sorted.dropFirst(Self.maximumOwnedShelves - 1).flatMap(\.items)
            shelves = kept
            if !rest.isEmpty {
                shelves.append((key: ShelfTitle.other.key, title: .other, items: rest))
            }
        }
        return shelves
    }

    private enum ShelfTitle {
        case library(String)
        case movies
        case series
        case other

        var key: String {
            switch self {
            case .library(let name): return "library:\(name)"
            case .movies: return "kind:movies"
            case .series: return "kind:series"
            case .other: return "kind:other"
            }
        }

        var text: Text {
            switch self {
            case .library(let name):
                return Text(verbatim: name)
            case .movies:
                return Text("Movies")
            case .series:
                return Text("TV Shows")
            case .other:
                return Text(LocalizedStringResource(
                    "person.shelf.inYourLibrary",
                    defaultValue: "In your library",
                    comment: "Heading for a shelf of titles the viewer owns featuring this person, used when the title's library is unknown or several small libraries are folded together."
                ))
            }
        }
    }

    private static func fallbackTitle(_ item: MediaItem) -> ShelfTitle {
        switch item.kind {
        case .movie: return .movies
        case .series, .episode: return .series
        default: return .other
        }
    }

    private static let maximumOwnedShelves = 4

    private func creditlessState(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: PlozzTheme.Spacing.large) {
            content()
            goBackButton
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
        .defaultFocus($backFocused, true)
    }

    private var goBackButton: some View {
        Button {
            dismiss()
        } label: {
            Label("Go Back", systemImage: "chevron.backward")
                .frame(minWidth: 260)
        }
        .buttonStyle(.borderedProminent)
        .focused($backFocused)
    }
}
private extension View {
    @ViewBuilder
    func personFocusSection() -> some View {
        #if os(tvOS)
        focusSection()
        #else
        self
        #endif
    }
}
#endif
