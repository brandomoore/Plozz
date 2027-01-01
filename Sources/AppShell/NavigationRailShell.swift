#if os(tvOS)
import SwiftUI
import CoreModels
import CoreUI
import FeatureProfiles
import FeatureHome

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
        .liveTVGlassLayoutTracking()
    }
}

private struct NavigationRailShellContent<Content: View>: View {
    let profile: Profile
    let entries: [NavigationRailLibraryEntry]
    let destinations: [NavigationRailDestination]
    @Binding var selection: NavigationRailDestination
    let onOpenProfileSwitcher: () -> Void
    let chrome: NavigationChromeModel
    let content: Content
    let contentDestination: NavigationRailDestination
    var onRequireHome: () -> Void = {}
    let startupFocusAllowed: Bool
    let onNavigationFocusChanged: (Bool) -> Void

    @Namespace private var focusScopeID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.scenePhase) private var scenePhase
    @State private var pinnedSidebarInteraction = PlozzPinnedSidebarInteraction()
    @State private var pageHoldsFocus = false
    @State private var railExpanded = false
    @State private var focusRequestToken = 0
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
                .environment(
                    \.plozzNavigationContentInset,
                    presentation.contentInset
                )
                .environment(\.plozzNavigationRootContentInset, NavigationRailMetrics.contentInset)
                .environment(\.plozzPinnedSidebarActive, true)
                .environment(\.plozzPinnedSidebarInteraction, pinnedSidebarInteraction)
                .environment(\.plozzTopNavigationScroll, contentDestination == .home ? homeScroll : nil)
                .disabled(destinationFocus.isWaiting)
                .focusSection()
                // An unconditional content focus preference can reclaim focus as
                // the rail expands and close it in the same transaction.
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
            .onChange(of: pinnedSidebarInteraction.pageHoldsFocus, initial: true) { _, holds in
                pageHoldsFocus = holds
            }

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
                        selection: selection,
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
                    .disabled(!presentation.isRailEnabled || chrome.transitionSuppressesFocus || pageHoldsFocus)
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
            if previous != destination {
                isStartupEntry = false
                contentFocusRequest = nil
                contentReturnFocus.clear()
                if let request = destinationFocus.request, request.destination != destination {
                    destinationFocus.cancel()
                }
                chrome.resetForDestinationChange()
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
            pinnedSidebarInteraction.setRailExpanded(expanded)
            TVBackDiagnostics.notice("rail expanded=\(expanded) cause=\(isOpeningNavigation ? "shell request (Back or left edge)" : "focus")")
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
        .task(id: destinationFocus.request) {
            guard let request = destinationFocus.request, !isStartupEntry else { return }
            try? await LiveTVTimer.sleep(for: NavigationDestinationFocusHandoff.staleAfter)
            guard !Task.isCancelled, !isStartupEntry, destinationFocus.cancel(ifStill: request) else { return }
            TVBackDiagnostics.notice("stale destination hand-off released destination=\(request.destination.storageValue) rail=\(railExpanded)")
            HeroFocusDiagnostics.emit("sidebar.shell stale-handoff released destination=\(request.destination.storageValue)")
            if !railExpanded, !isOpeningNavigation, contentFocusRequest == nil, !chrome.transitionSuppressesFocus {
                requestContentFocus(restoringPrevious: false)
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
            pinnedSidebarInteraction.setRailExpanded(false)
            destinationFocus.cancel()
            contentFocusRequest = nil
            contentReturnFocus.clear()
        }
    }

    private struct RailInput: View {
        let interaction: PlozzPinnedSidebarInteraction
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
                        ) && !interaction.heroHasFocus && !suppressesFocus && !interaction.pageHoldsFocus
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
            let closedPanel = pinnedSidebarInteraction.performPageBack()
            let staleWaiting = destinationFocus.isWaiting
            let staleContentRequest = contentFocusRequest != nil
            TVBackDiagnostics.notice("select on current destination=\(destination.storageValue) closedPanel=\(closedPanel) staleWaiting=\(staleWaiting) staleContentRequest=\(staleContentRequest) pageHoldsFocus=\(pinnedSidebarInteraction.pageHoldsFocus) focus=\(TVBackDiagnostics.focusSummary())")
            if staleWaiting { destinationFocus.cancel() }
            contentFocusRequest = nil
            pinnedSidebarInteraction.setPageHoldsFocus(false)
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
        if didFocus { railReturnToken &+= 1 }
    }

    private func returnFocusToPage() {
        HeroFocusDiagnostics.emit("sidebar.shell return opening=\(isOpeningNavigation) expanded=\(railExpanded) waiting=\(destinationFocus.isWaiting) contentRequest=\(String(describing: contentFocusRequest))")
        if destinationFocus.isWaiting || contentFocusRequest != nil {
            TVBackDiagnostics.notice("return to page drops stale hand-off waiting=\(destinationFocus.isWaiting) contentRequest=\(contentFocusRequest != nil)")
            destinationFocus.cancel()
            contentFocusRequest = nil
        }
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
        if selection == .home, railExpanded, !isBackHandoffInProgress {
            return nil
        }
        return handleBack
    }

    private func handleBack() {
        if isBackHandoffInProgress, !TVBackConsumption.wasJustConsumed(), pinnedSidebarInteraction.performPageBack(panelsOnly: true) {
            TVBackDiagnostics.notice("shell handleBack: the page closed its panel during a hand-off")
            return
        }
        guard !isBackHandoffInProgress else {
            TVBackDiagnostics.notice(
                "shell handleBack ignored: handoff in progress transition=\(chrome.transitionSuppressesFocus) opening=\(isOpeningNavigation) waiting=\(destinationFocus.isWaiting) contentFocus=\(contentFocusRequest != nil) rail=\(railExpanded)"
            )
            return
        }
        guard !TVBackConsumption.wasJustConsumed() else {
            TVBackDiagnostics.notice("shell handleBack ignored: a panel spent this press")
            return
        }
        if pinnedSidebarInteraction.performPageBack() {
            TVBackDiagnostics.notice("shell handleBack handled by the page's panel")
            return
        }
        guard !pinnedSidebarInteraction.pageHoldsFocus else {
            TVBackDiagnostics.notice("shell handleBack ignored: the page still holds focus after closing a panel")
            return
        }
        TVBackDiagnostics.notice("shell handleBack acts railExpanded=\(railExpanded) selection=\(String(describing: selection))")
        if railExpanded {
            onRequireHome()
            destinationFocus.begin(.home, focusTarget: .navigation)
            selection = .home
        } else {
            requestNavigationFocus()
        }
    }
}

struct NavigationRailRootContentInset: ViewModifier {
    @Environment(\.plozzPinnedSidebarActive) private var isPinned

    func body(content: Content) -> some View {
        content.environment(
            \.plozzNavigationContentInset,
            isPinned ? NavigationRailMetrics.contentInset : 0
        )
    }
}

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
    var hidesCollapsedRail: Bool { usesPageButton || destination == .liveTV }
    var showsPageButton: Bool { !chromeHidden && usesPageButton }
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
    var isRailVisible: Bool { !chromeHidden && (!hidesCollapsedRail || isExpanded || isOpening) }
    var isRailEnabled: Bool { isRailVisible }
    var contentInset: CGFloat {
        if destination == .liveTV { return NavigationRailMetrics.contentInset }
        return chromeHidden || usesPageButton ? 0 : NavigationRailMetrics.contentInset
    }
}
#endif
