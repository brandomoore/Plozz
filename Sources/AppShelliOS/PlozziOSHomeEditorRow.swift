#if os(iOS)
import CoreModels
import CoreUI
import FeatureHomeCore
import SwiftUI

enum HomeEditCardLayout {
    static let contentInset = PlozzTheme.Spacing.medium
    static let gap = PlozziOSPageHeaderLayout.horizontalInset
    // Leave space inside the List cell for the remove button's full hit target.
    static let top = PlozzTheme.Spacing.medium
    static let bottom = gap - top
}

private struct HomeEditLiftShape: Shape {
    let badgeDiameter: CGFloat

    var layoutDirectionBehavior: LayoutDirectionBehavior { .mirrors }

    func path(in rect: CGRect) -> Path {
        let card = RoundedRectangle(cornerRadius: MobileSettingsMetrics.groupCornerRadius).path(in: rect)
        let offset = (PlozziOSPageHeaderLayout.actionDiameter - badgeDiameter) / 2 - HomeEditCardLayout.top
        let badge = CGRect(x: rect.minX + offset, y: rect.minY + offset, width: badgeDiameter, height: badgeDiameter)
        return card.union(Path(ellipseIn: badge))
    }
}

private struct HomeEditJiggle: ViewModifier {
    let active: Bool
    let identifier: String

    func body(content: Content) -> some View {
        let seed = identifier.hashValue.magnitude
        TimelineView(.animation(paused: !active)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            content.modifier(HomeEditMotion(time: active ? time : nil, seed: seed).ignoredByLayout())
        }
    }
}

struct HomeEditMotion: GeometryEffect {
    let time: TimeInterval?
    let seed: UInt

    func effectValue(size: CGSize) -> ProjectionTransform {
        guard let time else { return ProjectionTransform(CGAffineTransform.identity) }
        // The three measured widget oscillations drift independently. Sample
        // elapsed time rather than rounding half-cycles to display frames.
        func wave(_ frequency: Double, shift: Int) -> Double {
            let phase = Double((seed >> shift) & 0xffff) / 65536
            return sin(2 * .pi * (frequency * time + phase))
        }
        let x = 0.4 * wave(3.726, shift: 0)
        let y = 0.4 * wave(3.515, shift: 16)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        // Cap the edge travel at 1.5 points on wider tablet cards.
        let angle = min(0.00747, 1.5 / max(1, center.x)) * wave(3.9, shift: 32)
        return ProjectionTransform(CGAffineTransform(translationX: center.x + x, y: center.y + y)
            .rotated(by: angle)
            .translatedBy(x: -center.x, y: -center.y))
    }
}

struct PlozziOSHomeEditCard<Preview: View, Actions: View>: View {
    let title: Text
    let identifier: String
    let moving: Bool
    var pinned = false
    var rotating = false
    var arriving = false
    var emptyMessage: Text?
    let edit: () -> Void
    let remove: () -> Void
    @ViewBuilder let preview: (Text) -> Preview
    @ViewBuilder let actions: () -> Actions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .title2) private var badgeDiameter: CGFloat = 22

    var body: some View {
        let side = PlozziOSPageHeaderLayout.actionDiameter
        let animates = moving && !arriving && !reduceMotion && scenePhase == .active
        preview(heading)
            .homePreviewPresentation(isShowcase: false)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.leading, .vertical], HomeEditCardLayout.contentInset)
            .clipped()
            .padding(.trailing, HomeEditCardLayout.contentInset)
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
                        .resizable()
                        .scaledToFit()
                        .frame(width: badgeDiameter, height: badgeDiameter)
                        .frame(width: side, height: side)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Remove \(title) from Home"))
                .accessibilityIdentifier("home-remove-\(identifier)")
                .padding([.leading, .top], -HomeEditCardLayout.top)
            }
            .contentShape(.dragPreview, HomeEditLiftShape(badgeDiameter: badgeDiameter))
            .modifier(HomeEditJiggle(active: animates, identifier: identifier))
            .opacity(arriving && !reduceMotion ? 0 : 1)
            .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
            .padding(.top, HomeEditCardLayout.top)
            .padding(.bottom, HomeEditCardLayout.bottom)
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
        if let emptyMessage {
            return pinned ? Text("Pinned. \(emptyMessage)") : emptyMessage
        }
        return switch (pinned, rotating) {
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
        let height = max(0, frame.height - HomeEditCardLayout.gap)
        VStack(alignment: .leading, spacing: 7) {
            Capsule().frame(width: width * 0.32, height: 8)
            Capsule().frame(width: width * 0.44, height: 6)
        }
        .foregroundStyle(palette.primaryText.opacity(0.16))
        .padding(.leading, HomeEditCardLayout.contentInset)
        .frame(width: width, height: height, alignment: .leading)
        .background(palette.backgroundBase, in: RoundedRectangle(cornerRadius: radius))
        .settingsGroupSurface(cornerRadius: radius)
        .shadow(color: .black.opacity(settled ? 0 : 0.22), radius: 18, y: 8)
        .scaleEffect(settled ? 1 : 1.16)
        .position(x: frame.midX, y: frame.minY + HomeEditCardLayout.top + height / 2)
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
    @Environment(\.plozzMetrics) private var metrics

    var body: some View {
        VStack(alignment: .leading, spacing: PlozziOSMediaRailLayout.headingSpacing(metrics: metrics)) {
            Text("Hero")
                .font(PlozziOSMediaRailLayout.headingFont)
                .plozzForeground(.primary)
                .frame(minHeight: item == nil ? MobileSettingsMetrics.rowMinHeight : nil)
            if let item {
                PlozziOSHomeHeroStill(item: item, spoilers: spoilers)
                    .id(item.stablePresentationID)
                    .environment(\.plozzArtworkArea, .home)
                    .clipShape(RoundedRectangle(cornerRadius: metrics.borderlessLandscapeCornerRadius))
            }
        }
    }
}

/// Keep the live row's card type and spoiler policy, but never mount a trailer
/// or an interactive browse action under the editor's tap target.
struct PlozziOSHomeRowPreview: View {
    let title: Text
    let presentation: HomePresentationRow?
    let emptyMessage: Text?
    let appModel: PlozziOSAppModel
    let viewModel: HomeViewModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.plozzMetrics) private var metrics

    private var spoilers: SpoilerSettings { appModel.settings.spoilers.settings }

    var body: some View {
        Group {
            if let presentation, presentation.showsHomeMedia {
                // The card supplies its own gutter. Give the rail back its page
                // inset so it fits the artwork to the actual preview width.
                let inset = presentation.appearance.style == .featured && !metrics.usesDesktopSizing
                    ? PlozziOSPageHeaderLayout.horizontalInset
                    : PlozziOSMediaRailLayout.pageInset(for: sizeClass, usesDesktopSizing: metrics.usesDesktopSizing)
                preview(presentation)
                    .padding(.leading, -inset)
                    .environment(\.plozzLandscapeTitleLogo, presentation.appearance.titleLogo)
            } else {
                VStack(alignment: .leading, spacing: PlozzTheme.Spacing.xxSmall) {
                    title.font(PlozziOSMediaRailLayout.headingFont)
                        .plozzForeground(.primary)
                    if let emptyMessage {
                        emptyMessage.font(.subheadline)
                            .plozzForeground(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(minHeight: MobileSettingsMetrics.rowMinHeight)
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
