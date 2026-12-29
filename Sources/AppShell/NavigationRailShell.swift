#if os(tvOS)
import SwiftUI
import CoreModels
import CoreUI
import FeatureProfiles
import FeatureHome

/// The container for ``NavigationStyle/rail``: the custom navigation rail on the
/// leading edge with the selected destination filling the rest of the screen.
///
/// Two layout rules make this feel right on a TV:
/// - the content clears the **collapsed** rail, while the expanded rail overlays
///   stationary content, so opening navigation never moves or relayouts a poster
///   grid mid-scroll; and
/// - the whole rail — and its inset — goes away while a detail page is pushed, so
///   a title page is full-bleed exactly as it is under the native chrome.
///
/// `Content` is a stored value, not a `@ViewBuilder` closure: the chrome model
/// this view observes ticks on every push/pop, and storing the built content means
/// the destination is handed back unchanged rather than rebuilt from scratch on
/// each of those ticks.
struct NavigationRailShell<Content: View>: View {
    let profile: Profile
    let entries: [NavigationRailLibraryEntry]
    let destinations: [NavigationRailDestination]
    @Binding var selection: NavigationRailDestination
    let onOpenProfileSwitcher: () -> Void
    let chrome: NavigationChromeModel
    let content: Content
    let contentDestination: NavigationRailDestination
    var onRequireHome: () -> Void = {}
    var destinationFocus = NavigationDestinationFocusHandoff()
    @Environment(\.navigationStartupFocusAllowed) private var startupFocusAllowed
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        NavigationRailFocusHost(contentExitHeading: layoutDirection == .rightToLeft ? .left : .right) { owner in
            NavigationRailShellContent(
                profile: profile, entries: entries, destinations: destinations,
                selection: $selection, onOpenProfileSwitcher: onOpenProfileSwitcher,
                chrome: chrome, content: content, contentDestination: contentDestination,
                onRequireHome: onRequireHome,
                startupFocusAllowed: startupFocusAllowed,
                onNavigationFocusChanged: { [weak owner] focused in
                    owner?.isNavigationFocused = focused
                },
                destinationFocus: destinationFocus
            )
        }
        .accessibilityElement(children: .contain)
        .ignoresSafeArea()
    }
}

// Keep interaction state inside the native host so opening the rail does not
// replace its root or propagate a new environment through the stationary page.
private struct NavigationRailShellContent<Content: View>: View {
    let profile: Profile
    let entries: [NavigationRailLibraryEntry]
    let destinations: [NavigationRailDestination]
    @Binding var selection: NavigationRailDestination
    let onOpenProfileSwitcher: () -> Void
    let chrome: NavigationChromeModel
    let content: Content
    /// The destination the supplied content actually depicts, which may lag selection.
    let contentDestination: NavigationRailDestination
    var onRequireHome: () -> Void = {}
    let startupFocusAllowed: Bool
    let onNavigationFocusChanged: (Bool) -> Void

    /// Scopes appearance-time default focus so the CONTENT is focused first. Without
    /// it the rail — a stack of focusable rows sitting at the leading edge — can win
    /// the initial pick, which would open the navigation every time the app launches
    /// or the viewer switches destination.
    @Namespace private var focusScopeID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.scenePhase) private var scenePhase
    @State private var pinnedSidebarInteraction = PlozzPinnedSidebarInteraction()
    /// Whether focus is inside the rail, reported up from it.
    @State private var railExpanded = false
    /// Bumped each time the catcher takes a Left press, so the rail claims focus.
    @State private var focusRequestToken = 0
    /// Bumped each time a Right press inside the rail resolves to nothing, so focus
    /// returns to the page.
    @State private var railReturnToken = 0
    @State private var isOpeningNavigation = false
    @State private var hasEnteredSearchContent = false
    @State var destinationFocus = NavigationDestinationFocusHandoff()
    @State private var contentFocusRequest: UInt64?
    @State private var contentFocusGeneration: UInt64 = 0
    @State private var contentReturnFocus = NavigationContentFocusRequester.ReturnFocus()
    @State private var restoresPreviousFocus = false
    @State private var hasStarted = false
    @State private var isStartupEntry = true
    @State private var homeScroll = TopNavigationScroll()

    var body: some View {
        let hidden = chrome.isChromeHidden
        let contentEntry = $hasEnteredSearchContent
        let presentation = NavigationRailPresentation(
            destination: selection,
            chromeHidden: hidden,
            isExpanded: railExpanded,
            isOpening: isOpeningNavigation
        )
        return shell(presentation: presentation, hidden: hidden, contentEntry: contentEntry)
    }

    private func shell(
        presentation: NavigationRailPresentation, hidden: Bool, contentEntry: Binding<Bool>
    ) -> some View {
        ZStack(alignment: .leading) {
            content
                .background {
                    NavigationContentFocusRequester(
                        request: contentFocusRequest, onCompleted: contentFocusCompleted,
                        returnFocus: contentReturnFocus, restoresPreviousFocus: restoresPreviousFocus,
                        isStartupRequest: isStartupEntry && startupFocusAllowed,
                        onStartupCancelled: {
                            isStartupEntry = false
                            destinationFocus.cancel()
                        }
                    )
                }
                .background {
                    NavigationDestinationPresentationAnchor(
                        destination: contentDestination,
                        request: destinationFocus.request,
                        onPresented: destinationPresented
                    )
                    .id(contentDestination)
                }
                .background {
                    SearchPageFocusObserver(
                        isEnabled: presentation.shouldEnterSearchContent && !hasEnteredSearchContent,
                        onFocusEntered: { contentEntry.wrappedValue = true }
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                // The rail makes room for itself by PUBLISHING an inset, never by
                // insetting this container.
                //
                // Insetting the container here — with padding or a safe area —
                // narrows the page as a whole, which drags the Home hero's
                // full-bleed artwork in with it and leaves a black band down the
                // side of the picture. Each surface instead applies this to its own
                // CONTENT (a row's cards, the hero's text column) and leaves its
                // artwork alone.
                .environment(
                    \.plozzNavigationContentInset,
                    presentation.contentInset
                )
                .environment(\.plozzNavigationRootContentInset, NavigationRailMetrics.contentInset)
                .environment(\.plozzPinnedSidebarActive, true)
                .environment(\.plozzPinnedSidebarInteraction, pinnedSidebarInteraction)
                .environment(\.plozzTopNavigationScroll, contentDestination == .home ? homeScroll : nil)
                .disabled(destinationFocus.isWaiting)
                // Keep page controls discoverable while the rail's section owns focus.
                .focusSection()
                // Content is the scope's preferred focus ONLY while the rail does
                // not hold focus. Opening the rail changes its focusable subtree;
                // leaving this unconditional can re-assert content focus in the
                // same transaction and immediately close the rail again.
                .prefersDefaultFocus(
                    !railExpanded && !isOpeningNavigation && !destinationFocus.isWaiting,
                    in: focusScopeID
                )

            RailInput(
                interaction: pinnedSidebarInteraction, presentation: presentation,
                suppressesFocus: chrome.transitionSuppressesFocus,
                onOpen: requestNavigationFocus, onLeave: returnFocusToPage,
                onSearchEntry: { contentEntry.wrappedValue = true }
            )

            if !hidden {
                ZStack(alignment: .leading) {
                    if presentation.showsPageButton {
                        PinnedSidebarPageButton(
                            title: NavigationRailView.searchTitle,
                            symbol: "magnifyingglass",
                            isNavigationExpanded: railExpanded || isOpeningNavigation,
                            isFocusEnabled: presentation.isPageButtonEnabled(
                                hasEnteredContent: hasEnteredSearchContent
                            ) && !chrome.transitionSuppressesFocus,
                            onOpenNavigation: requestNavigationFocus
                        )
                        .padding(.leading, NavigationRailMetrics.expandedContentHorizontalPadding)
                        .padding(.top, NavigationRailMetrics.pageButtonTopInset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .ignoresSafeArea(edges: .leading)
                    }

                    NavigationRailView(
                        profile: profile,
                        entries: entries,
                        destinations: destinations,
                        selection: $selection,
                        isExpandedOutward: $railExpanded,
                        onOpenProfileSwitcher: {
                            isStartupEntry = false
                            destinationFocus.cancel()
                            contentFocusRequest = nil
                            contentReturnFocus.clear()
                            onOpenProfileSwitcher()
                        },
                        onSelectDestination: selectDestination,
                        isFocusEnabled: !chrome.transitionSuppressesFocus,
                        focusRequestToken: focusRequestToken,
                        focusReleaseToken: railReturnToken,
                        opensExpanded: presentation.opensExpanded,
                        usesPageButtonSurface: presentation.showsPageButton,
                        onFocusRequestFailed: { token in
                            HeroFocusDiagnostics.emit("sidebar.shell request-failed token=\(token) current=\(focusRequestToken)")
                            guard focusRequestToken == token else { return }
                            isOpeningNavigation = false
                        }
                    )
                    // Keep the focus-request observer mounted while Search hides
                    // the collapsed rail, but exclude invisible rows from focus.
                    .disabled(!presentation.isRailEnabled || chrome.transitionSuppressesFocus)
                    .opacity(presentation.isRailVisible ? 1 : 0)
                    .animation(
                        reduceMotion || presentation.isRailVisible ? nil : .easeInOut(duration: 0.22),
                        value: presentation.isRailVisible
                    )
                    .accessibilityHidden(!presentation.isRailEnabled || chrome.transitionSuppressesFocus)
                    .ignoresSafeArea(edges: .leading)
                }
                .backgroundPreferenceValue(NavigationGlassAnchors.self) { anchors in
                    GeometryReader { geometry in
                        if let menu = anchors[.menu],
                           !geometry[menu].isEmpty,
                           !geometry[menu].isNull,
                           !geometry[menu].isInfinite {
                            NavigationGlassMorph(
                                buttonFrame: anchors[.button].map { geometry[$0] },
                                menuFrame: geometry[menu],
                                isExpanded: railExpanded || presentation.opensExpanded,
                                showsPageButton: presentation.showsPageButton
                            )
                        }
                    }
                }
                .transition(chrome.transitionSuppressesFocus ? .identity
                    : .offset(x: reduceMotion ? 0 : (layoutDirection == .leftToRight ? -1 : 1)
                        * NavigationChromeMotion.distance).combined(with: .opacity))
            }
        }
        .background { NavigationChromeTransitionAnchor(chrome: chrome) }
        .focusScope(focusScopeID)
        .onExitCommand(perform: backAction)
        .animation(chrome.transitionSuppressesFocus ? nil : NavigationChromeMotion.animation, value: hidden)
        .animation(reduceMotion || chrome.transitionSuppressesFocus ? nil : NavigationRailMetrics.expandAnimation, value: railExpanded)
        .onChange(of: selection, initial: true) { previous, destination in
            if !hasStarted {
                hasStarted = true
                if startupFocusAllowed, destinationFocus.request == nil { destinationFocus.begin(destination) }
            }
            // The outgoing destination's stack is torn down without reporting, so
            // without this the rail would stay hidden after leaving a detail page
            // by switching destinations rather than by pressing Back.
            if previous != destination {
                isStartupEntry = false
                contentFocusRequest = nil
                contentReturnFocus.clear()
                if let request = destinationFocus.request, request.destination != destination {
                    destinationFocus.cancel()
                }
                chrome.resetForDestinationChange()
                // Programmatic destination changes bypass the rail.
                // Preserve an existing handoff, especially Back's navigation target.
                if destinationFocus.request == nil {
                    destinationFocus.begin(destination)
                }
                isOpeningNavigation = false
                hasEnteredSearchContent = false
                pinnedSidebarInteraction.setSearchResultsFocused(false)
            }
        }
        .onChange(of: railExpanded, initial: true) { _, expanded in
            onNavigationFocusChanged(expanded)
            HeroFocusDiagnostics.emit("sidebar.shell expanded=\(expanded) opening=\(isOpeningNavigation) waiting=\(destinationFocus.isWaiting)")
            isOpeningNavigation = false
            if !expanded && !isStartupEntry {
                contentFocusRequest = nil
            }
        }
        .onChange(of: isOpeningNavigation) { _, opening in
            HeroFocusDiagnostics.emit("sidebar.shell opening=\(opening) expanded=\(railExpanded) waiting=\(destinationFocus.isWaiting)")
        }
        .onChange(of: destinationFocus.request) { _, request in
            if let request, request.destination != selection {
                destinationFocus.cancel()
            }
        }
        .onChange(of: startupFocusAllowed) { _, allowed in
            guard hasStarted, isStartupEntry else { return }
            contentFocusRequest = nil
            destinationFocus.cancel()
            if allowed { destinationFocus.begin(selection) }
        }
        .onChange(of: chrome.transitionSuppressesFocus) { _, suppressed in
            if suppressed {
                isStartupEntry = false
                contentFocusRequest = nil
                contentReturnFocus.clear()
                destinationFocus.cancel()
                isOpeningNavigation = false
                railExpanded = false
            }
        }
        .onChange(of: hidden) { _, hidden in
            if hidden {
                isStartupEntry = false
                contentFocusRequest = nil
                contentReturnFocus.clear()
                destinationFocus.cancel()
                isOpeningNavigation = false
                railExpanded = false
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active, railExpanded { returnFocusToPage() }
        }
        .onDisappear {
            if startupFocusAllowed { isStartupEntry = false }
            onNavigationFocusChanged(false)
            destinationFocus.cancel()
            contentFocusRequest = nil
            contentReturnFocus.clear()
        }
    }

    // Only the edge recognizers care when the viewer leaves the hero. Keep
    // that observation out of the page and the full destination list.
    private struct RailInput: View {
        @ObservedObject var interaction: PlozzPinnedSidebarInteraction
        let presentation: NavigationRailPresentation
        let suppressesFocus: Bool
        let onOpen: () -> Void
        let onLeave: () -> Void
        let onSearchEntry: () -> Void

        var body: some View {
            ZStack {
                if !presentation.chromeHidden {
                    NavigationRailEdgeCatcher(
                        onOpenNavigation: onOpen, onLeaveNavigation: onLeave,
                        railHasFocus: presentation.isExpanded,
                        isEnabled: presentation.isEdgeNavigationEnabled(
                            searchResultsHaveFocus: interaction.searchResultsHaveFocus
                        ) && !interaction.heroHasFocus && !suppressesFocus
                    )
                    SearchBoundaryNavigationObserver(
                        isEnabled: presentation.shouldEnterSearchContent
                            && !interaction.searchResultsHaveFocus && !suppressesFocus,
                        onOpenNavigation: onOpen
                    )
                }
            }
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: interaction.searchResultsHaveFocus) { _, focused in
                if focused && presentation.shouldEnterSearchContent { onSearchEntry() }
            }
            .onChange(of: interaction.openRequest) { _, _ in onOpen() }
        }
    }

    private func selectDestination(_ destination: NavigationRailDestination) {
        isStartupEntry = false
        HeroFocusDiagnostics.emit("sidebar.shell select destination=\(destination.storageValue) previous=\(selection.storageValue) content=\(contentDestination.storageValue)")
        guard destination != selection || destinationFocus.isWaiting else {
            if destination == .home, homeScroll.scrollToTop() {
                contentReturnFocus.clear()
                requestContentFocus(restoringPrevious: false)
                return
            }
            returnFocusToPage()
            return
        }
        destinationFocus.begin(destination)
        contentReturnFocus.clear()
        selection = destination
    }

    private func destinationPresented(_ request: NavigationDestinationFocusHandoff.Request) {
        HeroFocusDiagnostics.emit("sidebar.shell presented destination=\(request.destination.storageValue) selection=\(selection.storageValue) content=\(contentDestination.storageValue) request=\(request.generation)")
        guard !isStartupEntry || startupFocusAllowed else { return }
        guard destinationFocus.complete(request) else { return }
        guard selection == request.destination,
              !chrome.transitionSuppressesFocus, !chrome.isChromeHidden else { return }
        switch request.focusTarget {
        case .content:
            requestContentFocus(restoringPrevious: false)
        case .navigation:
            focusRequestToken &+= 1
        }
    }

    private func contentFocusCompleted(_ request: UInt64, didFocus: Bool) {
        guard contentFocusRequest == request else { return }
        isStartupEntry = false
        contentFocusRequest = nil
        // Keep the real rail row eligible until the content request has run.
        // Removing it first lets spatial focus flash on a later card.
        if didFocus { railReturnToken &+= 1 }
    }

    private func returnFocusToPage() {
        HeroFocusDiagnostics.emit("sidebar.shell return opening=\(isOpeningNavigation) expanded=\(railExpanded) waiting=\(destinationFocus.isWaiting) contentRequest=\(String(describing: contentFocusRequest))")
        guard !destinationFocus.isWaiting, contentFocusRequest == nil else { return }
        requestContentFocus(restoringPrevious: true)
    }

    private func requestContentFocus(restoringPrevious: Bool) {
        contentFocusGeneration &+= 1
        restoresPreviousFocus = restoringPrevious
        contentFocusRequest = contentFocusGeneration
    }

    private func requestNavigationFocus() {
        HeroFocusDiagnostics.emit("sidebar.shell open opening=\(isOpeningNavigation) expanded=\(railExpanded) waiting=\(destinationFocus.isWaiting)")
        guard !DetailTransitionNavigation.isNavigationInputSuppressed,
              !chrome.isChromeHidden, !isOpeningNavigation, !railExpanded else { return }
        isStartupEntry = false
        contentReturnFocus.capture()
        contentFocusRequest = nil
        hasEnteredSearchContent = false
        isOpeningNavigation = true
        focusRequestToken &+= 1
    }

    private var isBackHandoffInProgress: Bool {
        chrome.transitionSuppressesFocus || isOpeningNavigation
            || destinationFocus.isWaiting || contentFocusRequest != nil
    }

    private var backAction: (() -> Void)? {
        guard !chrome.isChromeHidden else { return nil }
        // Remove the command entirely at the final step so tvOS owns exiting.
        if selection == .home, railExpanded, !isBackHandoffInProgress {
            return nil
        }
        return handleBack
    }

    private func handleBack() {
        guard !isBackHandoffInProgress else { return }
        if railExpanded {
            onRequireHome()
            destinationFocus.begin(.home, focusTarget: .navigation)
            selection = .home
        } else {
            requestNavigationFocus()
        }
    }
}

/// A retained root keeps its geometry while the shell hides behind pushed pages.
struct NavigationRailRootContentInset: ViewModifier {
    @Environment(\.plozzPinnedSidebarActive) private var isPinned

    func body(content: Content) -> some View {
        content.environment(
            \.plozzNavigationContentInset,
            isPinned ? NavigationRailMetrics.contentInset : 0
        )
    }
}

/// Reserve the page button's space on Search, never on its navigation stack.
struct NavigationRailSearchRootInset: ViewModifier {
    @Environment(\.plozzPinnedSidebarActive) private var isPinned

    func body(content: Content) -> some View {
        content.padding(.top, isPinned ? NavigationRailMetrics.searchHeaderHeight : 0)
    }
}

struct NavigationRailPresentation: Equatable {
    let destination: NavigationRailDestination
    let chromeHidden: Bool
    let isExpanded: Bool
    let isOpening: Bool

    var usesPageButton: Bool { destination == .search }
    var showsPageButton: Bool { !chromeHidden && usesPageButton }
    // Only Search needs to reveal a previously invisible menu for entry.
    // A pinned rail expands when a row actually receives focus, not merely
    // because the page requested it.
    var opensExpanded: Bool { showsPageButton && isOpening }
    var shouldEnterSearchContent: Bool { showsPageButton && !isExpanded && !isOpening }
    func isEdgeNavigationEnabled(searchResultsHaveFocus: Bool = false) -> Bool {
        !chromeHidden && (
            !usesPageButton || isExpanded || (!isOpening && searchResultsHaveFocus)
        )
    }
    func isPageButtonEnabled(hasEnteredContent: Bool) -> Bool {
        shouldEnterSearchContent && hasEnteredContent
    }
    // UIKit cannot move focus into a fully transparent view. Reveal the rail
    // before its focus-request observer adopts the selected destination.
    var isRailVisible: Bool { !chromeHidden && (!usesPageButton || isExpanded || isOpening) }
    var isRailEnabled: Bool { isRailVisible }
    var contentInset: CGFloat {
        // Live TV also suppresses navigation while handing focus to its guide.
        // Keep that guide in place; its video and Search already use full bounds.
        if destination == .liveTV { return NavigationRailMetrics.contentInset }
        return chromeHidden || usesPageButton ? 0 : NavigationRailMetrics.contentInset
    }
}
#endif
