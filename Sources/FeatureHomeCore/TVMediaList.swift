#if os(tvOS)
import CoreModels
import CoreUI
import HeroKit
import HomeBrowseKit
import SwiftUI

public struct TVBrowseLayoutButton: View {
    let presentation: LibraryPresentationSettingsModel

    public init(presentation: LibraryPresentationSettingsModel) {
        self.presentation = presentation
    }

    public var body: some View {
        Button {
            presentation.settings.usesTVList.toggle()
        } label: {
            if presentation.settings.usesTVList {
                Label("Grid", systemImage: "square.grid.2x2")
            } else {
                Label("List", systemImage: "list.bullet")
            }
        }
        .labelStyle(.iconOnly)
        .accessibilityIdentifier("browse-layout")
    }
}

/// The browser owns paging and selection. Only the leading column scrolls;
/// resolve the preview from the live results, never a retained copy of a title.
public struct TVMediaList<Header: View, Rows: View, Footer: View>: View {
    let item: MediaItem?
    let spoilers: SpoilerSettings
    let leading: CGFloat
    let trailing: CGFloat
    let isPendingRemoval: Bool
    let header: Header
    let rows: Rows
    let footer: Footer
    @State private var headerHeight: CGFloat = 0

    public init(
        item: MediaItem?, spoilers: SpoilerSettings, leading: CGFloat, trailing: CGFloat,
        isPendingRemoval: Bool = false,
        @ViewBuilder header: () -> Header, @ViewBuilder rows: () -> Rows, @ViewBuilder footer: () -> Footer
    ) {
        self.item = item
        self.spoilers = spoilers
        self.leading = leading
        self.trailing = trailing
        self.isPendingRemoval = isPendingRemoval
        self.header = header()
        self.rows = rows()
        self.footer = footer()
    }

    public var body: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width - leading - trailing)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                    LazyVStack(spacing: 32) {
                        rows
                        footer
                    }
                    .padding(.trailing, 36)
                    .padding(.vertical, 16)
                    .frame(width: width * 0.40)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, leading)
                .padding(.trailing, trailing)
                .padding(.top, 24)
                .padding(.bottom, PlozzTheme.Metrics.screenVerticalPadding)
            }
            .scrollClipDisabled()
            .overlay(alignment: .trailing) {
                if let item {
                    TVMediaPreview(item: item, spoilers: spoilers, isPendingRemoval: isPendingRemoval)
                        .id(item.stablePresentationID)
                        .frame(width: width * 0.56)
                        .padding(.vertical, headerHeight + 48)
                        .padding(.trailing, trailing)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

public struct TVMediaListRow: View {
    let item: MediaItem
    let spoilers: SpoilerSettings
    let isPendingRemoval: Bool
    let select: () -> Void
    @Environment(\.plozzMetrics) private var metrics

    public init(item: MediaItem, spoilers: SpoilerSettings, isPendingRemoval: Bool = false, select: @escaping () -> Void) {
        self.item = item
        self.spoilers = spoilers
        self.isPendingRemoval = isPendingRemoval
        self.select = select
    }

    public var body: some View {
        Button(action: select) {
            HStack(spacing: 20) {
                if item.kind == .folder { Image(systemName: "folder") }
                item.listTitle(spoilers)
                    .font(PlozzTypography.font(size: metrics.posterTitleFontSize, weight: .semibold))
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                if isPendingRemoval { ProgressView() }
                if let detail = item.seasonEpisodeLabel {
                    Text(verbatim: detail).font(.subheadline).monospacedDigit().opacity(0.7)
                        .fixedSize()
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        }
        .buttonStyle(.plain)
        .mediaItemContextMenu(for: item)
        .navigationEntryFocus(.content)
    }
}

private extension MediaItem {
    func listTitle(_ spoilers: SpoilerSettings) -> Text {
        if kind == .episode, let parentTitle, !parentTitle.isEmpty { return Text(verbatim: parentTitle) }
        if spoilers.shouldHideText(for: self) { return Text(spoilers.maskedTitle(for: self)) }
        return Text(verbatim: title)
    }
}

private struct TVMediaPreview: View {
    let item: MediaItem
    let spoilers: SpoilerSettings
    let isPendingRemoval: Bool
    @Environment(HeroSettingsModel.self) private var hero: HeroSettingsModel?
    @Environment(\.plozzHeroBaseTextScale) private var appTextScale

    var body: some View {
        let presentation = HeroPresentation(item: item, artworkStyle: .landscape, surface: .home)
        let settings = hero?.effectiveSettings ?? .default
        let metadataScale = PlozzTypography.heroMetadataScale(local: settings.textSize.scale, app: appTextScale)
        let metadata = PlozzTypography.heroMetadata.scaled(by: metadataScale)
        let synopsis = PlozzTypography.heroDescription.scaled(
            by: PlozzTypography.scale(local: settings.textSize.scale, app: appTextScale)
        )
        GeometryReader { geometry in
            HStack(alignment: .center, spacing: 40) {
                PosterCardView(item: item, style: .poster, spoilerSettings: spoilers, isPendingRemoval: isPendingRemoval) {}
                    .artworkOnly(cornerRadius: 18, playbackTextSize: 22, playbackInset: 14)
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .frame(width: min(geometry.size.width * 0.43, geometry.size.height * 2 / 3))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 16) {
                    if item.kind == .episode, item.parentTitle?.isEmpty == false, !spoilers.shouldHideText(for: item) {
                        Text(verbatim: item.title).font(.headline).lineLimit(2)
                    }
                    let facts = HeroContentPolicy.detailFacts(focused: presentation)
                    let genres = HeroContentPolicy.compactDetailGenres(focused: presentation, root: presentation)
                    if !facts.isEmpty {
                        Text(verbatim: facts.joined(separator: "  ·  "))
                            .font(PlozzTypography.font(size: metadata.pointSize, weight: .medium))
                            .lineLimit(2)
                    }
                    if !genres.isEmpty {
                        Text(verbatim: genres.joined(separator: "  ·  "))
                            .font(PlozzTypography.font(size: metadata.pointSize, weight: .medium))
                            .plozzForeground(.secondary).lineLimit(2)
                    }
                    MediaBadgeRow(badges: [presentation.ratingBadge].compactMap { $0 } + presentation.technicalBadges)
                    if settings.shouldShowRatings(for: item, spoilerSettings: spoilers) {
                        RatingsBadgeRow(
                            ratings: settings.ratingPreferences.headerRatings(
                                from: item.ratings, kind: item.kind, isAnime: presentation.isAnime, hidesRatings: false
                            ),
                            familyGuidanceAge: settings.ratingPreferences.headerFamilyGuidanceAge(
                                from: presentation.familyGuidanceAge, hidesRatings: false
                            )
                        )
                    }
                    if !spoilers.shouldHideText(for: item),
                       let overview = presentation.overview ?? HeroContentPolicy.homeDescription(for: presentation) {
                        Text(overview.overviewWithoutLinks)
                            .font(PlozzTypography.font(size: synopsis.pointSize, weight: .regular))
                            .lineLimit(4).lineSpacing(synopsis.lineSpacing)
                            .layoutPriority(-1)
                            .accessibilityIdentifier("browse-preview-description")
                    }
                }
                .environment(\.metadataTextScale, metadataScale)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}
#endif
