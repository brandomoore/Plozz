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
    var arriving = false
    let edit: () -> Void
    let remove: () -> Void
    @ViewBuilder let preview: (Text) -> Preview
    @ViewBuilder let actions: () -> Actions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var tilted = false
    @State private var lifted = false

    var body: some View {
        let side = PlozziOSPageHeaderLayout.actionDiameter
        let animates = moving && !arriving && !reduceMotion && scenePhase == .active
        let direction = animates ? (tilted ? 1.0 : -1.0) : 0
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
                .padding(.leading, -PlozzTheme.Spacing.medium)
                .padding(.top, -PlozzTheme.Spacing.medium)
            }
            .visualEffect { effect, geometry in
                // Keep the edges moving about 1.4 points even on wide iPad rows.
                effect.rotationEffect(.radians(direction * atan(2.8 / max(1, geometry.size.width))))
            }
            .offset(y: animates ? (lifted ? -0.4 : 0.4) : 0)
            .onChange(of: animates, initial: true) { _, active in
                let phase = identifier.hashValue.magnitude
                let tilt = Animation.easeInOut(duration: 0.128).repeatForever().delay(Double(phase % 256) / 1000)
                let lift = Animation.easeInOut(duration: 0.142).repeatForever().delay(Double((phase >> 8) % 284) / 1000)
                withAnimation(active ? tilt : nil) { tilted = active }
                withAnimation(active ? lift : nil) { lifted = active }
            }
            .opacity(arriving && !reduceMotion ? 0 : 1)
            .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
            .padding(.top, PlozzTheme.Spacing.medium)
            .padding(.bottom, PlozzTheme.Spacing.xSmall)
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

/// The native list clips its cells, so the incoming card travels above the list
/// until it reaches the real row. The preview keeps loading in its final slot.
struct HomeRowLanding: View {
    let frame: CGRect
    let onLanded: () -> Void
    @Environment(\.themePalette) private var palette
    @State private var settled = false

    var body: some View {
        let radius = MobileSettingsMetrics.groupCornerRadius
        let width = max(0, frame.width - 2 * PlozziOSPageHeaderLayout.horizontalInset)
        let height = max(0, frame.height - PlozzTheme.Spacing.medium - PlozzTheme.Spacing.xSmall)
        VStack(alignment: .leading, spacing: 7) {
            Capsule().frame(width: width * 0.32, height: 8)
            Capsule().frame(width: width * 0.44, height: 6)
        }
        .foregroundStyle(palette.primaryText.opacity(0.16))
        .padding(.leading, PlozziOSPageHeaderLayout.horizontalInset)
        .frame(width: width, height: height, alignment: .leading)
        .background(palette.backgroundBase, in: RoundedRectangle(cornerRadius: radius))
        .settingsGroupSurface(cornerRadius: radius)
        .shadow(color: .black.opacity(settled ? 0 : 0.22), radius: 18, y: 8)
        .scaleEffect(settled ? 1 : 1.16)
        .position(x: frame.midX, y: frame.minY + PlozzTheme.Spacing.medium + height / 2)
        .offset(y: settled ? 0 : max(180, height))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transition(.opacity)
        .onAppear {
            withAnimation(.spring(duration: 0.48, bounce: 0.1), completionCriteria: .logicallyComplete) {
                settled = true
            } completion: {
                withAnimation(.easeOut(duration: 0.15)) { onLanded() }
            }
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
