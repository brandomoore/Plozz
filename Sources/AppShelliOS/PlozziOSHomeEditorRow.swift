#if os(iOS)
import CoreModels
import CoreUI
import FeatureHomeCore
import FeatureSettings
import SwiftUI
import UIKit

enum HomeEditCardLayout {
    static let contentInset = PlozzTheme.Spacing.medium
    static let gap = PlozziOSPageHeaderLayout.horizontalInset
    // Leave space inside the row for the remove button's full hit target.
    static let top = PlozzTheme.Spacing.medium
    static let bottom = gap - top
    static let previewInset = PlozziOSPageHeaderLayout.horizontalInset + contentInset

    static func railInset(featured: Bool, sizeClass: UserInterfaceSizeClass?, metrics: PlozzMetrics) -> CGFloat {
        featured && !metrics.usesDesktopSizing ? PlozziOSPageHeaderLayout.horizontalInset
            : PlozziOSMediaRailLayout.pageInset(for: sizeClass, usesDesktopSizing: metrics.usesDesktopSizing)
    }
}

private struct HomeEditJiggle: ViewModifier {
    @Environment(\.usesHomeRailWidth) private var expanding
    let active: Bool
    let identifier: String

    func body(content: Content) -> some View {
        let seed = identifier.hashValue.magnitude
        TimelineView(.animation(paused: !active || expanding)) { timeline in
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

extension EnvironmentValues {
    @Entry var usesHomeRailWidth = false
    @Entry var homeHeroMotion: Namespace.ID?
}

enum HomeHeroPart: Hashable {
    case artwork, title
}

struct HomeHeroMatch: ViewModifier {
    @Environment(\.homeHeroMotion) private var namespace
    let part: HomeHeroPart
    var destination = false

    func body(content: Content) -> some View {
        if let namespace {
            if destination {
                // Only move the preview. Moving the live logo too doubles it during the handoff.
                content.background {
                    Color.clear.matchedGeometryEffect(id: part, in: namespace, properties: .position)
                }
            } else {
                content.matchedGeometryEffect(
                    id: part, in: namespace, properties: .position,
                    anchor: part == .artwork ? .topLeading : .center
                )
            }
        } else {
            content
        }
    }
}

struct HomeEditorChrome: ViewModifier {
    @Environment(\.usesHomeRailWidth) private var expanded
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
            $0.opacity(expanded ? 0 : 1)
        }
    }
}

struct HomeEditorTransition: Transition {
    let reduceMotion: Bool
    static let motion = Animation.smooth(duration: 0.46)
    static let reveal = Animation.easeOut(duration: 0.16).delay(0.26)

    func body(content: Content, phase: TransitionPhase) -> some View {
        let leaving = phase == .didDisappear
        // Let the card cover the live posters while their sizes differ.
        let fade = leaving ? Animation.easeIn(duration: 0.14).delay(0.32) : .easeOut(duration: 0.1)
        return content
            .environment(\.usesHomeRailWidth, !phase.isIdentity)
            .animation(reduceMotion ? nil : fade) {
                $0.opacity(phase.isIdentity ? 1 : 0)
            }
    }
}

struct HomeRowMotion: ViewModifier {
    let id: HomeRowID
    let namespace: Namespace.ID?
    let featured: Bool
    @Environment(\.usesHomeRailWidth) private var usesHomeRailWidth
    @Environment(\.homeRailToolbarInset) private var toolbarInset
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.plozzMetrics) private var metrics

    func body(content: Content) -> some View {
        if let namespace {
            // Match the rail's origin, not the remove badge or the outer card.
            let x = HomeEditCardLayout.previewInset - HomeEditCardLayout.railInset(
                featured: featured, sizeClass: sizeClass, metrics: metrics
            )
            let y = HomeEditCardLayout.top + HomeEditCardLayout.contentInset
            // Move the clip and the horizontal scroll viewport with the posters.
            // The matched leading edge also travels x points toward the page edge.
            let expansion = x + PlozziOSPageHeaderLayout.horizontalInset + toolbarInset
            content
                .padding(.trailing, usesHomeRailWidth ? -expansion : 0)
                .padding(.leading, -x)
                .padding(.top, -y)
                .matchedGeometryEffect(id: id, in: namespace, properties: .position, anchor: .topLeading)
                .padding(.leading, x)
                .padding(.top, y)
        } else {
            content.modifier(HomeEditorChrome())
        }
    }
}

struct PlozziOSHomeEditCard<Preview: View, Actions: View>: View {
    let title: Text
    let identifier: String
    let moving: Bool
    var pinned = false
    var rotating = false
    var emptyMessage: Text?
    var clipsPreview = true
    let edit: () -> Void
    let remove: () -> Void
    @ViewBuilder let preview: (Text) -> Preview
    @ViewBuilder let actions: () -> Actions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .title2) private var badgeDiameter: CGFloat = 22

    var body: some View {
        let side = PlozziOSPageHeaderLayout.actionDiameter
        let animates = moving && !reduceMotion && scenePhase == .active
        let shape = RoundedRectangle(cornerRadius: MobileSettingsMetrics.groupCornerRadius)
        let card = preview(heading)
            .homePreviewPresentation(isShowcase: false)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(HomeEditCardLayout.contentInset)
        Group {
            if clipsPreview { card.clipShape(shape) }
            else { card }
        }
            .background {
                Color.clear.homeEditCardSurface().modifier(HomeEditorChrome())
            }
            .overlay {
                if moving {
                    shape.strokeBorder(.primary.opacity(0.14), lineWidth: 1)
                        .allowsHitTesting(false)
                        .modifier(HomeEditorChrome())
                }
            }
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
                .modifier(HomeEditorChrome())
            }
            .modifier(HomeEditJiggle(active: animates, identifier: identifier))
            .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
            .padding(.top, HomeEditCardLayout.top)
            .padding(.bottom, HomeEditCardLayout.bottom)
    }

    private var heading: Text {
        var label = title
        if pinned { label = label + Text(verbatim: " ") + Text(Image(systemName: "pin.fill")) }
        if rotating { label = label + Text(verbatim: " ") + Text(Image(systemName: "arrow.triangle.2.circlepath")) }
        return label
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

/// A sheet and its presenter have separate SwiftUI trees. Carry just the visible
/// preview above the dismissing sheet, in the window that owns the source.
@MainActor
final class HomeRowLanding {
    let origins = HomeRowAddOrigins()
    private weak var window: UIWindow?
    private var snapshot: UIView?
    private var isPreview = false
    private var leadingOffset: CGFloat = 0
    var hasSnapshot: Bool { snapshot != nil }

    func capture(source: HomeRowID?, sizeClass: UserInterfaceSizeClass?, metrics: PlozzMetrics) {
        cancel()
        guard let marker = origins[source], let window = marker.window else { return }
        let bounds = marker.convert(marker.bounds, to: window)
        var frame = bounds
        for case let scroll as UIScrollView in sequence(first: marker as UIView, next: \.superview) {
            frame = frame.intersection(scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: window))
        }
        guard !frame.isEmpty, window.bounds.contains(frame),
              let snapshot = window.resizableSnapshotView(from: frame, afterScreenUpdates: false, withCapInsets: .zero)
        else { return }
        snapshot.frame = frame
        snapshot.isUserInteractionEnabled = false
        snapshot.accessibilityElementsHidden = true
        snapshot.layer.cornerCurve = .continuous
        snapshot.layer.cornerRadius = MobileSettingsMetrics.groupCornerRadius
        snapshot.clipsToBounds = true
        self.window = window
        self.snapshot = snapshot
        isPreview = marker.section != nil
        // The sheet rail includes a page gutter; the editor card supplies its own.
        if let section = marker.section {
            let inset = HomeEditCardLayout.railInset(
                featured: section.cardStyle == .featured, sizeClass: sizeClass, metrics: metrics
            )
            leadingOffset = marker.effectiveUserInterfaceLayoutDirection == .rightToLeft
                ? frame.maxX - (bounds.maxX - inset) : frame.minX - (bounds.minX + inset)
        }
        window.addSubview(snapshot)
        marker.lift?()
    }

    func land(destination: @escaping @MainActor () -> CGRect, impact: @escaping @MainActor () -> Void) {
        let frame = destination()
        guard let snapshot, let window, window.bounds.intersects(frame) else {
            cancel()
            impact()
            return
        }
        let origin = snapshot.center
        UIView.animate(withDuration: 0.12, delay: 0, options: .curveEaseIn) {
            snapshot.center = CGPoint(x: origin.x + (frame.midX - origin.x) * 0.3,
                                      y: origin.y + (frame.midY - origin.y) * 0.3)
        } completion: { [weak self] _ in
            guard let self, self.snapshot === snapshot else { return }
            // Use the measured destination after the lazy stack has replaced its estimates.
            self.settle(snapshot, in: destination(), impact: impact)
        }
    }

    private func settle(_ snapshot: UIView, in frame: CGRect, impact: @escaping @MainActor () -> Void) {
        let inset = PlozziOSPageHeaderLayout.horizontalInset + (isPreview ? HomeEditCardLayout.contentInset : 0)
        let scale = max(1, frame.width - 2 * inset) / snapshot.bounds.width
        UIView.animate(withDuration: 0.23, delay: 0, options: .curveEaseOut) {
            snapshot.center = CGPoint(x: frame.midX + self.leadingOffset * scale, y: frame.minY + HomeEditCardLayout.top
                + (frame.height - HomeEditCardLayout.gap) / 2)
            snapshot.transform = CGAffineTransform(scaleX: scale, y: scale)
        } completion: { [weak self] _ in
            guard let self, self.snapshot === snapshot else { return }
            impact()
        }
    }

    func cancel() {
        snapshot?.removeFromSuperview()
        snapshot = nil
        leadingOffset = 0
        window = nil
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
                .modifier(HomeEditorChrome())
            if let item {
                PlozziOSHomeHeroStill(item: item, spoilers: spoilers)
                    .id(item.stablePresentationID)
                    .environment(\.plozzArtworkArea, .home)
            }
        }
    }
}

/// Keep the live row's card type and spoiler policy, but never mount a trailer
/// or an interactive browse action under the editor's tap target.
struct PlozziOSHomeRowPreview: View {
    @Environment(\.usesHomeRailWidth) private var usesHomeRailWidth
    @Environment(\.homeRailToolbarInset) private var toolbarInset
    @Environment(\.plozziOSHomeViewportWidth) private var pageWidth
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
                // Choose columns at Home width, then fit the peek to the card edge.
                let inset = HomeEditCardLayout.railInset(
                    featured: presentation.appearance.style == .featured, sizeClass: sizeClass, metrics: metrics
                )
                let outset = HomeEditCardLayout.previewInset + PlozziOSPageHeaderLayout.horizontalInset - inset
                let homeWidth = pageWidth + toolbarInset
                PlozziOSHomeRailLayout(alignsHomeRails: true) { _ in preview(presentation) }
                    .environment(\.homeRailColumnViewport, pageWidth > 0 ? homeWidth : nil)
                    .environment(\.plozziOSHomeViewportWidth, usesHomeRailWidth ? homeWidth : max(0, pageWidth - outset))
                    .padding(.leading, -inset)
                    .padding(.trailing, -HomeEditCardLayout.contentInset)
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
