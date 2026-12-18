#if os(iOS)
import CoreModels
import CoreUI
import FeatureHomeCore
import SwiftUI

struct PlozziOSHomeEditCard<Preview: View, Actions: View>: View {
    let title: Text
    let identifier: String
    let moving: Bool
    var pinned = false
    var rotating = false
    let edit: () -> Void
    let remove: () -> Void
    @ViewBuilder let preview: (Text) -> Preview
    @ViewBuilder let actions: () -> Actions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var tilted = false

    var body: some View {
        let side = PlozziOSPageHeaderLayout.actionDiameter
        let animates = moving && !reduceMotion && scenePhase == .active
        preview(heading)
            .homePreviewPresentation(isShowcase: false)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, MobileSettingsMetrics.rowVerticalInset)
            .clipShape(RoundedRectangle(cornerRadius: MobileSettingsMetrics.groupCornerRadius))
            .settingsGroupSurface(cornerRadius: MobileSettingsMetrics.groupCornerRadius)
            .overlay {
                Button(action: edit) {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Edit \(title)"))
                .accessibilityValue(status)
                .accessibilityActions { actions() }
                .accessibilityIdentifier("home-edit-\(identifier)")
            }
            .overlay(alignment: .topLeading) {
                Button(action: remove) {
                    Image(systemName: "minus.circle.fill")
                        .font(.title2)
                        .frame(width: side, height: side)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Remove \(title) from Home"))
                .accessibilityIdentifier("home-remove-\(identifier)")
                .padding(.leading, -side / 2)
                .padding(.top, -side / 2)
            }
            .rotationEffect(.degrees(animates ? (tilted ? 0.4 : -0.4) : 0))
            .onChange(of: animates, initial: true) { _, active in
                withAnimation(active ? .easeInOut(duration: 0.31).repeatForever() : nil) { tilted = active }
            }
            .padding(.horizontal, side / 2)
            .padding(.top, side / 2)
            .padding(.bottom, PlozzTheme.Spacing.small)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    private var heading: Text {
        let pin = Image(systemName: "pin.fill")
        let rotate = Image(systemName: "arrow.triangle.2.circlepath")
        switch (pinned, rotating) {
        case (true, true): return Text("\(title) \(pin) \(rotate)")
        case (true, false): return Text("\(title) \(pin)")
        case (false, true): return Text("\(title) \(rotate)")
        case (false, false): return title
        }
    }

    private var status: Text {
        switch (pinned, rotating) {
        case (true, true): Text("Pinned, rotates daily")
        case (true, false): Text("Pinned")
        case (false, true): Text("Rotates daily")
        case (false, false): Text(verbatim: "")
        }
    }
}

struct PlozziOSHomeHeroPreview: View {
    let item: MediaItem?
    let spoilers: SpoilerSettings

    var body: some View {
        HStack {
            Text("Hero")
                .font(PlozziOSMediaRailLayout.headingFont)
                .plozzForeground(.primary)
            Spacer()
            Group {
                if let item {
                    GeometryReader { proxy in
                        FeaturedCardArtwork(item: item, size: proxy.size, spoilerSettings: spoilers) { EmptyView() }
                    }
                } else {
                    HomeLayoutSwatch(style: .carousel)
                }
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .frame(height: MobileSettingsMetrics.rowMinHeight * 2)
        }
        .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
    }
}

/// Keep the live row's card type and spoiler policy, but never mount a trailer
/// or an interactive browse action under the editor's tap target.
struct PlozziOSHomeRowPreview: View {
    let title: Text
    let presentation: HomePresentationRow?
    let appModel: PlozziOSAppModel
    let viewModel: HomeViewModel

    private var spoilers: SpoilerSettings { appModel.settings.spoilers.settings }

    var body: some View {
        Group {
            if let presentation, presentation.showsHomeMedia {
                preview(presentation)
                    .environment(\.plozzLandscapeTitleLogo, presentation.appearance.titleLogo)
            } else {
                title.font(PlozziOSMediaRailLayout.headingFont)
                    .plozzForeground(.primary)
                    .frame(minHeight: MobileSettingsMetrics.rowMinHeight)
                    .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
            }
        }
    }

    @ViewBuilder private func preview(_ presentation: HomePresentationRow) -> some View {
        switch presentation.source {
        case let .home(row) where row.kind == .libraries && row.layoutOverride == .featured:
            FeaturedMediaRowPresentation(title: title) { size in
                ForEach(row.libraries.prefix(8)) { library in
                    HomeFeaturedLibraryArtwork(library: library, source: viewModel.libraryArtworkSource(for: library), size: size)
                }
            }
        case let .home(row) where row.kind == .libraries:
            PlozziOSHomeRowView(
                row: row, appModel: appModel, viewModel: viewModel,
                watchlistIntentRevision: 0, watchlistLoadingPlaceholderCount: 0, onBrowse: nil
            )
        case let .home(row) where row.kind == .continueWatching:
            PlozziOSHomeMediaRail(
                title: title, items: Array(row.items.prefix(8)),
                style: appModel.settings.homeVisibility.continueWatchingLayout.cardStyle,
                appModel: appModel, showsResumeChip: true,
                showsSeriesArtwork: appModel.settings.homeVisibility.continueWatchingUsesSeriesArtwork
            )
            .environment(\.plozzArtworkArea, .continueWatching)
        case let .home(row):
            HomeRowPreviewView(
                title: title, items: Array(row.items.prefix(8)),
                style: row.layoutOverride ?? (row.style == .landscape ? .landscape : .poster), spoilers: spoilers
            )
        case let .library(row):
            HomeRowPreviewView(
                title: title, items: Array(row.section.items.prefix(8)),
                style: row.collectionCardStyle ?? (row.cardStyle == .landscape ? .landscape : .poster), spoilers: spoilers
            )
        case let .releases(releases):
            UpcomingHomeRow(
                title: title, releases: Array(releases.prefix(8)), layout: presentation.appearance.style,
                spoilers: spoilers, onSeeAll: nil
            )
        case let .liveTV(channels):
            if presentation.appearance.style == .featured {
                HomeFeaturedLiveTVRow(title: title, channels: Array(channels.prefix(8)))
            } else {
                PlozziOSHomeMediaRail(
                    title: title, items: [], style: presentation.appearance.style == .poster ? .poster : .landscape,
                    appModel: appModel, liveChannels: Array(channels.prefix(8))
                )
            }
        }
    }
}
#endif
