#if os(iOS)
import CoreModels
import CoreUI
import FeatureHomeCore
import SwiftUI
import UIKit

/// Home and the editor have different row heights. Track the leading row, not
/// the scroll offset, and don't invalidate Home as rows pass the viewport edge.
@MainActor
final class PlozziOSHomeEditViewport {
    var windowTop: CGFloat?
    var leadingRow: HomeRowID?
    var isAtTop = true
    var pendingRow: HomeRowID?
    var anchor: HomeRowID? { isAtTop ? nil : leadingRow }

    func restore(_ id: HomeRowID?) {
        leadingRow = nil
        isAtTop = true
        pendingRow = id
    }
}

struct PlozziOSHomeRowAnchor: ViewModifier {
    let id: HomeRowID
    let viewport: PlozziOSHomeEditViewport

    func body(content: Content) -> some View {
        content.id(id)
            .onGeometryChange(for: Bool.self) { proxy in
                let frame = proxy.frame(in: .scrollView(axis: .vertical))
                let edge = PlozziOSPageHeaderLayout.actionDiameter * 2
                return frame.minY <= edge + PlozziOSMediaRailLayout.sectionSpacing && frame.maxY > edge
            } action: { leading in
                if leading { viewport.leadingRow = id }
                else if viewport.leadingRow == id { viewport.leadingRow = nil }
            }
    }
}

struct PlozziOSHomeRestorePosition: ViewModifier {
    let viewport: PlozziOSHomeEditViewport
    let rows: [HomeRowID]

    func body(content: Content) -> some View {
        ScrollViewReader { scroll in
            content
                .onChange(of: rows, initial: true) { _, ids in
                    guard let id = viewport.pendingRow, ids.contains(id) else { return }
                    viewport.pendingRow = nil
                    scroll.scrollTo(id, anchor: .top)
                }
        }
    }
}

enum PlozziOSHomeContentEntrance {
    case initial, waiting, revealed

    var opacity: Double { self == .waiting ? 0 : 1 }
}

struct PlozziOSObserveHomeContent: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.plozzHomeEntranceReady) private var profileEntrance
    @Binding var entrance: PlozziOSHomeContentEntrance
    let visibleContent: Bool?

    func body(content: Content) -> some View {
        content.onChange(of: visibleContent, initial: true) { _, hasMedia in
            guard let hasMedia, entrance != .revealed else { return }
            if hasMedia {
                // The profile overlay owns the reveal; don't uncover a second fade.
                let fades = entrance == .waiting && !reduceMotion && profileEntrance == nil
                withAnimation(fades ? .easeOut(duration: 0.35) : nil) { entrance = .revealed }
            } else {
                entrance = .waiting
            }
        }
    }
}

struct PlozziOSHomeScrollView<Hero: View, Rows: View, PageActions: View>: View {
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.plozzMetrics) private var metrics
    @State private var windowTop: CGFloat?
    let editViewport: PlozziOSHomeEditViewport?
    let heroActive: Bool
    let showsPageActions: Bool
    let mediaOpacity: Double
    let hero: Hero
    let rows: Rows
    let pageActions: PageActions

    init(
        heroActive: Bool,
        showsPageActions: Bool = false,
        editViewport: PlozziOSHomeEditViewport? = nil,
        mediaOpacity: Double = 1,
        @ViewBuilder hero: () -> Hero,
        @ViewBuilder rows: () -> Rows,
        @ViewBuilder pageActions: () -> PageActions = { EmptyView() }
    ) {
        self.heroActive = heroActive
        self.showsPageActions = showsPageActions
        self.editViewport = editViewport
        self.mediaOpacity = mediaOpacity
        self.hero = hero()
        self.rows = rows()
        self.pageActions = pageActions()
    }

    var body: some View {
        // Matched rows need their final footprints on the first layout, before
        // SwiftUI starts moving them out of their editor cards.
        GeometryReader { proxy in
            styledScroll(safeAreaTop: showsPageActions ? proxy.safeAreaInsets.top : 0)
                .homeRailViewport(width: proxy.size.width, toolbarInset: usesVerticalToolbar ? proxy.safeAreaInsets.trailing : 0)
        }
        .background {
            if showsPageActions {
                PlozziOSWindowSafeAreaTopReader {
                    windowTop = $0
                    editViewport?.windowTop = $0
                }
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                HomeNavigationBarReturnFade().frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private func styledScroll(safeAreaTop: CGFloat) -> some View {
        if #available(iOS 26.0, *), heroActive && usesVerticalToolbar {
            scrollContent(safeAreaTop: safeAreaTop)
                .scrollEdgeEffectHidden(true, for: .top)
        } else if #available(iOS 26.0, *) {
            scrollContent(safeAreaTop: safeAreaTop)
                .scrollEdgeEffectStyle(heroActive && !showsPageActions ? .soft : .automatic, for: .top)
        } else {
            scrollContent(safeAreaTop: safeAreaTop)
        }
    }

    private func scrollContent(safeAreaTop: CGFloat) -> some View {
        // On return, using the navigation bar inset until the window reader
        // reports would shift every matched row by one toolbar height.
        let windowTop = windowTop ?? editViewport?.windowTop
        return ScrollView {
            // Eager vertical sizing avoids estimated heights changing during scrolling.
            VStack(alignment: .leading, spacing: PlozziOSMediaRailLayout.sectionGap(metrics: metrics)) {
                if heroActive {
                    hero.opacity(mediaOpacity).overlay(alignment: .top) {
                        if showsPageActions {
                            pageActions.padding(.top, windowTop ?? safeAreaTop)
                        }
                    }
                    // Underlap only the artwork, not the scroll view's safe-area boundary.
                    .padding(.top, showsPageActions ? -safeAreaTop : 0)
                } else if showsPageActions {
                    pageActions.padding(.top, (windowTop ?? safeAreaTop) - safeAreaTop)
                }
                rows.opacity(mediaOpacity)
            }
            .padding(.bottom)
            .plozzDesktopMediaRailLayout()
        }
        // Keep a native scroll boundary even when the artwork extends behind the bar.
        .ignoresSafeArea(.container, edges: heroActive && !showsPageActions ? .top : [])
        .modifier(PlozziOSReducedTransparencyScrollFade(enabled: heroActive))
        .background {
            if UIDevice.current.userInterfaceIdiom != .phone {
                PlozziOSStationaryNavigationSource()
                    .frame(width: 0, height: 0)
            }
        }
    }
}

extension View {
    func homeRailViewport(width: CGFloat, toolbarInset: CGFloat, editing: Bool = false) -> some View {
        // Home draws under the toolbar; editor cards stop at the safe area.
        environment(\.homeRailToolbarInset, toolbarInset)
            .environment(\.plozziOSHomeViewportWidth, editing ? width : width + toolbarInset)
    }
}

/// Compact Home has no bar items of its own. Let the native pop scrub the
/// outgoing chrome's opacity; UIKit still owns Back, its actions and its gesture.
private struct HomeNavigationBarReturnFade: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            guard animated, let navigation = navigationController,
                  let transition = transitionCoordinator, transition.isInteractive,
                  let home = transition.viewController(forKey: .to),
                  home === navigation.viewControllers.first, let parent,
                  sequence(first: parent, next: \.parent).contains(where: { $0 === home })
            else { return }
            let bar = navigation.navigationBar
            let previousAlpha = bar.alpha
            // Restore the same instance and its original value on either outcome;
            // do not set appearances, delegates, or per-tab navigation state.
            transition.animate(alongsideTransition: { _ in
                bar.alpha = 0
            }, completion: { _ in
                bar.alpha = previousAlpha
            })
        }
    }
}

struct PlozziOSHomePageActions: View {
    let showsAudio: Bool
    let isMuted: Bool
    let onToggleMute: () -> Void
    var onEditHome: (() -> Void)?
    let onShowSettings: () -> Void

    var body: some View {
        HStack(spacing: PlozziOSPageHeaderLayout.actionSpacing) {
            Spacer(minLength: 0)
            if showsAudio {
                PlozziOSHeroAudioMuteToolbarButton(isMuted: isMuted, onToggle: onToggleMute)
                    .plozziOSPageAction()
            }
            PlozziOSSettingsAvatarButton(onEditHome: onEditHome, action: onShowSettings)
                .contentShape(
                    .interaction,
                    Rectangle().inset(by: onEditHome == nil ? 0 : -PlozziOSPageHeaderLayout.actionSpacing / 2)
                )
        }
        .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
    }
}

struct PlozziOSReducedTransparencyScrollFade: ViewModifier {
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    @Environment(\.themePalette) private var palette
    @State private var safeAreaTop: CGFloat = 0
    @State private var scrolledFraction: CGFloat = 0
    var enabled = true

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                min(max((geometry.contentOffset.y + geometry.contentInsets.top) / 64, 0), 1)
            } action: { _, fraction in
                scrolledFraction = fraction
            }
            .overlay(alignment: .top) {
                if #available(iOS 26.0, *), enabled, !isRunningOnMac, !usesVerticalToolbar,
                   systemReduceTransparency || reduceTransparency {
                    // Protect status text without restoring the opaque native edge
                    // over the hero. The artwork remains untouched at scroll origin.
                    LinearGradient(
                        stops: [
                            .init(color: palette.backgroundBase, location: 0),
                            .init(color: palette.backgroundBase, location: safeAreaTop / (safeAreaTop + 44)),
                            .init(color: palette.backgroundBase.opacity(0), location: 1)
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: safeAreaTop + 44)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .ignoresSafeArea(.container, edges: .top)
                    .opacity(scrolledFraction)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .background {
                PlozziOSWindowSafeAreaTopReader { safeAreaTop = $0 }
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

#endif
