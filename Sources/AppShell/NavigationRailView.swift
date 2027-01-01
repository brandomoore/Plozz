#if os(tvOS)
import SwiftUI
import CoreModels
import CoreUI
import FeatureProfiles
import FeatureHome

enum NavigationRailMetrics {
    static let leadingInset: CGFloat = 28
    static let iconColumnWidth: CGFloat = 42
    static let collapsedWidth: CGFloat = leadingInset + iconColumnWidth + 18

    static let contentInset: CGFloat = 64
    static let searchHeaderHeight: CGFloat = 80
    static let pageButtonTopInset: CGFloat = 12

    static let expandedWidth: CGFloat = 426
    static let expandedPanelOuterMargin: CGFloat = 32
    static let expandedPanelEdgeCompensation: CGFloat = 4
    static let expandedPanelLayoutInset: CGFloat =
        expandedPanelOuterMargin + expandedPanelEdgeCompensation
    static let expandedRowBackgroundOutset: CGFloat = 4
    static let expandedPanelContentInset: CGFloat = 14
    static let expandedContentHorizontalPadding: CGFloat =
        expandedPanelLayoutInset + expandedPanelContentInset + expandedRowBackgroundOutset
    static let expandedContentHorizontalOffset: CGFloat =
        expandedContentHorizontalPadding - leadingInset
    static let expandedTrailingPadding: CGFloat =
        expandedContentHorizontalPadding + expandedContentHorizontalOffset
    static func expandedPanelVerticalPadding(safeAreaInset: CGFloat) -> CGFloat {
        expandedPanelLayoutInset - safeAreaInset
    }
    static func expandedContentVerticalPadding(safeAreaInset: CGFloat) -> CGFloat {
        expandedPanelLayoutInset
            + expandedPanelContentInset
            - edgeSpacerHeight
            - itemVerticalPadding
            - safeAreaInset
    }
    static let rowInnerPadding: CGFloat = 10
    static let expandedRowHeight: CGFloat =
        rowContentHeight + (rowInnerPadding * 2)
    static let expandedRowCornerRadius: CGFloat =
        expandedRowHeight / 2
    static let rowHorizontalPadding: CGFloat =
        expandedRowCornerRadius - (iconColumnWidth / 2)
    static let expandedRowContentWidth: CGFloat =
        expandedWidth
            - leadingInset
            - expandedTrailingPadding
            - (rowHorizontalPadding * 2)
    static let expandedLabelOffset: CGFloat = iconColumnWidth + PlozzTheme.Spacing.medium
    static let expandedLabelWidth: CGFloat =
        expandedRowContentWidth - expandedLabelOffset
    static let expandedPanelCornerRadius: CGFloat =
        expandedRowCornerRadius + expandedPanelContentInset
    static let itemIconSize: CGFloat = 24
    static let labelFont: Font = .system(size: 25, weight: .semibold)
    static let itemSpacing: CGFloat = 10
    static let itemVerticalPadding: CGFloat = 2
    static let avatarSize: CGFloat = iconColumnWidth
    static let rowContentHeight: CGFloat = 44
    static let profileRowHeight: CGFloat = rowContentHeight
    static let edgeSpacerHeight: CGFloat = 10
    static let listEdgeFade: CGFloat = 44
    static let listFadeHorizontalOverhang: CGFloat = 40
    static let expandAnimationDuration: Double = 0.22
    static let expandAnimation = Animation.easeOut(duration: expandAnimationDuration)
}

struct NavigationRailView: View {
    private var navigationTitles = NavigationTitles()
    let profile: Profile
    let entries: [NavigationRailLibraryEntry]
    let destinations: [NavigationRailDestination]
    let selection: NavigationRailDestination
    @Binding var isExpandedOutward: Bool
    let onOpenProfileSwitcher: () -> Void
    let onSelectDestination: (NavigationRailDestination) -> Void
    var isFocusEnabled = true
    var focusRequestToken: Int = 0
    var focusReleaseToken: Int = 0
    var opensExpanded: Bool = false
    var usesPageButtonSurface: Bool = false
    var onFocusRequestFailed: (Int) -> Void = { _ in }

    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.liveTVGlassLayout) private var glassLayout
    @Namespace private var railFocusScope
    @FocusState private var focusedTarget: RailFocusTarget?
    @State private var pendingFocusRequest: Int?
    @State private var pendingFocusTarget: RailFocusTarget?
    @State private var focusRequestGeneration = 0
    @State private var isReleasingFocus = true
    @State private var libraryListFade = ListEdgeFade()
    @State private var physicalVerticalInset: CGFloat = 0
    @State private var animatedExpansionProgress: CGFloat = 0

    private var expansionProgress: CGFloat {
        usesPageButtonSurface ? 1 : animatedExpansionProgress
    }

    private var isExpanded: Bool { isFocusEnabled && (hasFocus || opensExpanded) }

    private var hasFocus: Bool { currentTarget != nil }
    private var currentTarget: RailFocusTarget? {
        isFocusEnabled && !isReleasingFocus ? focusedTarget : nil
    }

    private var animatedRailWidth: CGFloat {
        NavigationRailMetrics.collapsedWidth
            + (
                NavigationRailMetrics.expandedWidth - NavigationRailMetrics.collapsedWidth
            ) * expansionProgress
    }

    private var animatedRowContentWidth: CGFloat {
        NavigationRailMetrics.iconColumnWidth
            + (
                NavigationRailMetrics.expandedRowContentWidth
                    - NavigationRailMetrics.iconColumnWidth
            ) * expansionProgress
    }

    private var animatedContentOffset: CGFloat {
        NavigationRailMetrics.expandedContentHorizontalOffset * expansionProgress
    }

    private var animatedLabelOpacity: Double {
        Double(min(max(expansionProgress * 6, 0), 1))
    }

    private func isRowFocusable(_ target: RailFocusTarget) -> Bool {
        guard isFocusEnabled, isEnabled else { return false }
        if isReleasingFocus { return false }
        if let pendingFocusTarget {
            return target == pendingFocusTarget || target == focusedTarget
        }
        if hasFocus { return true }
        return target == .destination(selection)
    }

    var body: some View {
        return VStack(alignment: .leading, spacing: 0) {
            edgeSpacing

            profileButton
                .padding(.bottom, PlozzTheme.Spacing.large)

            destinationList

            edgeSpacing
        }
        .padding(.vertical, NavigationRailMetrics.expandedContentVerticalPadding(
            safeAreaInset: physicalVerticalInset
        ))
        .padding(.leading, NavigationRailMetrics.leadingInset)
        .padding(
            .trailing,
            NavigationRailMetrics.expandedTrailingPadding * expansionProgress
        )
        .frame(width: animatedRailWidth, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottomLeading) {
            if selection == .liveTV {
                let placement = NavigationRailClock.Placement(layout: glassLayout, isExpanded: isExpanded)
                Group {
                    if isExpanded { NavigationRailExpandedClock() } else { NavigationRailClock() }
                }
                .frame(width: placement.width, height: placement.height)
                .offset(
                    x: placement.centerX - placement.width / 2,
                    y: -(placement.centerFromBottom - placement.height / 2 - physicalVerticalInset)
                )
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            max(proxy.frame(in: .global).minY, 0)
        } action: { inset in
            physicalVerticalInset = inset
        }
        .background(alignment: .leading) { backdrop }
        .focusSection()
        .focusScope(railFocusScope)
        .accessibilityLabel(Text(Self.accessibilityTitle))
        .onChange(of: isExpanded, initial: true) { _, expanded in
            withAnimation(isFocusEnabled ? NavigationRailMetrics.expandAnimation : nil) {
                animatedExpansionProgress = expanded ? 1 : 0
            }
        }
        .onChange(of: hasFocus) { _, focused in
            HeroFocusDiagnostics.emit("sidebar.rail focused=\(focused) releasing=\(isReleasingFocus) pending=\(String(describing: pendingFocusRequest))")
            isExpandedOutward = focused
            if !focused {
                pendingFocusRequest = nil
                pendingFocusTarget = nil
            }
        }
        .onChange(of: currentTarget) { _, target in
            HeroFocusDiagnostics.emit("sidebar.rail target=\(String(describing: target))")
        }
        .onDisappear {
            pendingFocusRequest = nil
            pendingFocusTarget = nil
            isExpandedOutward = false
        }
        .onChange(of: isFocusEnabled) { _, enabled in
            if !enabled {
                focusRequestGeneration &+= 1
                pendingFocusRequest = nil
                pendingFocusTarget = nil
                focusedTarget = nil
            }
        }
        .onChange(of: focusRequestToken) { _, _ in
            adoptFocus(.destination(selection))
        }
        .onChange(of: focusReleaseToken) { _, _ in
            releaseFocusToPage()
        }
    }

    private var edgeSpacing: some View {
        Color.clear
            .frame(height: NavigationRailMetrics.edgeSpacerHeight)
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Clearing FocusState alone does not force tvOS to move focus. Keep rows unfocusable until
    /// explicit reentry or a slow page can send focus straight back to the rail.
    private func releaseFocusToPage() {
        HeroFocusDiagnostics.emit("sidebar.rail release focused=\(hasFocus) pending=\(String(describing: pendingFocusRequest))")
        pendingFocusRequest = nil
        pendingFocusTarget = nil
        isReleasingFocus = true
        focusedTarget = nil
    }

    private func adoptFocus(_ target: RailFocusTarget) {
        guard isFocusEnabled, isEnabled else { return }
        isReleasingFocus = false
        focusRequestGeneration &+= 1
        pendingFocusTarget = target
        pendingFocusRequest = focusRequestGeneration
    }

    private func focusRequester(for target: RailFocusTarget) -> some View {
        let requestState = $pendingFocusRequest
        let targetState = $pendingFocusTarget
        let shellRequest = focusRequestToken
        let onFailed = onFocusRequestFailed
        return NavigationRowFocusRequester(
            request: isFocusEnabled && isEnabled && !isReleasingFocus && pendingFocusTarget == target
                ? pendingFocusRequest : nil,
            onCompleted: { request, didFocus in
                guard requestState.wrappedValue == request else { return }
                requestState.wrappedValue = nil
                targetState.wrappedValue = nil
                if !didFocus { onFailed(shellRequest) }
            }
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Pieces

    private var destinationList: some View {
        ScrollViewReader { proxy in
            scrollingDestinations
                .onChange(of: selection, initial: true) { _, destination in
                    reveal(destination, using: proxy)
                }
                .onChange(of: destinations) { _, _ in
                    if !hasFocus { reveal(selection, using: proxy) }
                }
                .onChange(of: pendingFocusRequest) { _, request in
                    if request != nil, case let .destination(destination) = pendingFocusTarget {
                        reveal(destination, using: proxy)
                    }
                }
        }
    }

    private func reveal(_ destination: NavigationRailDestination, using proxy: ScrollViewProxy) {
        // Native focus discovery cannot see rows outside the scroll viewport, so reveal the
        // selected row before requesting focus.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(destination)
        }
    }

    private var scrollingDestinations: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: NavigationRailMetrics.itemSpacing) {
                ForEach(destinations, id: \.storageValue) { destination in
                    destinationItem(destination)
                        .id(destination)
                }
            }
        }
        .scrollIndicators(.hidden)
        .frame(maxHeight: .infinity, alignment: .top)
        .scrollClipDisabled()
        .mask(libraryListFade.mask)
        .onScrollGeometryChange(for: ListEdgeFade.self) { geometry in
            let top = geometry.contentOffset.y + geometry.contentInsets.top
            let bottom = geometry.contentSize.height
                - (geometry.contentOffset.y + geometry.containerSize.height)
            return ListEdgeFade(
                top: ListEdgeFade.height(for: top),
                bottom: ListEdgeFade.height(for: bottom)
            )
        } action: { _, fade in
            libraryListFade = fade
        }
    }

    @ViewBuilder
    private func destinationItem(_ destination: NavigationRailDestination) -> some View {
        switch destination {
        case .home:
            item(.home, symbol: "house.fill", label: Text(Self.homeTitle))
        case .search:
            item(.search, symbol: "magnifyingglass", label: Text(Self.searchTitle))
        case .watchlist:
            item(.watchlist, symbol: "bookmark.fill", label: Text(Self.watchlistTitle))
        case .upcoming:
            item(.upcoming, symbol: "calendar", label: Text("Upcoming"))
        case .liveTV:
            item(
                .liveTV, symbol: "antenna.radiowaves.left.and.right",
                label: Text(Self.liveTVTitle)
            )
        case .music:
            item(.music, symbol: "music.note", label: Text(Self.musicTitle))
        case .settings:
            item(.settings, symbol: "gearshape.fill", label: Text(Self.settingsTitle))
        case .allLibraries, .library:
            if let entry = entries.first(where: { $0.destination == destination }) {
                libraryItem(entry)
            }
        }
    }

    private func libraryItem(_ entry: NavigationRailLibraryEntry) -> some View {
        let symbol = entry.library?.library.navigationSymbolName ?? "square.stack.3d.up.fill"
        let label = entry.library?.library.displayName ?? Text(Self.allLibrariesTitle)
        return item(entry.destination, symbol: symbol, label: label, isOffline: entry.isOffline)
    }

    private var profileButton: some View {
        Button(action: onOpenProfileSwitcher) {
            HStack(spacing: 0) {
                ProfileAvatarView(profile: profile, size: NavigationRailMetrics.avatarSize)
                    .frame(width: NavigationRailMetrics.iconColumnWidth)
                Spacer(minLength: 0)
            }
            .frame(height: NavigationRailMetrics.profileRowHeight)
            .frame(width: animatedRowContentWidth, alignment: .leading)
            .overlay(alignment: .leading) {
                railLabel(
                    Text(verbatim: profile.name),
                    color: foregroundColor(for: .profile, isSelected: false),
                    isFocused: currentTarget == .profile
                )
                .frame(width: NavigationRailMetrics.expandedLabelWidth, alignment: .leading)
                .offset(x: NavigationRailMetrics.expandedLabelOffset)
                .opacity(animatedLabelOpacity)
            }
            .contentShape(Rectangle())
            .background {
                focusRequester(for: .profile)
                if HeroFocusDiagnostics.isEnabled {
                    NativeFocusRegionObserver {
                        HeroFocusDiagnostics.emit("sidebar.profile native-focus")
                    }
                }
            }
        }
        .focused($focusedTarget, equals: .profile)
        .prefersDefaultFocus(pendingFocusTarget == .profile, in: railFocusScope)
        .disabled(!isRowFocusable(.profile))
        .buttonStyle(
            NavigationRailItemStyle(
                expansionProgress: expansionProgress,
                isSelected: false,
                accent: palette.accent
            )
        )
        .padding(.vertical, NavigationRailMetrics.itemVerticalPadding)
        .offset(x: animatedContentOffset)
        .accessibilityLabel(Text(Self.switchProfileSubtitle))
        .accessibilityValue(Text(verbatim: profile.name))
    }

    private func item(
        _ destination: NavigationRailDestination,
        symbol: String,
        label: Text,
        isOffline: Bool = false
    ) -> some View {
        let label = navigationTitles(NavigationRailPlan.key(for: destination), default: label)
        return Button {
            onSelectDestination(destination)
        } label: {
            HStack(spacing: 0) {
                Image(systemName: symbol)
                    .font(PlozzTypography.font(size: NavigationRailMetrics.itemIconSize, weight: .semibold))
                    .frame(width: NavigationRailMetrics.iconColumnWidth)
                    .overlay(alignment: .bottomTrailing) {
                        if isOffline {
                            Image(systemName: "wifi.slash")
                                .font(PlozzTypography.font(size: 12, weight: .bold))
                                .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
                                .padding(3)
                                .background(colorScheme == .dark ? Color.black : Color.white, in: Circle())
                        }
                    }
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            .frame(height: NavigationRailMetrics.rowContentHeight)
            .frame(width: animatedRowContentWidth, alignment: .leading)
            .overlay(alignment: .leading) {
                VStack(alignment: .leading, spacing: 0) {
                    railLabel(
                        label,
                        color: foregroundColor(
                            for: .destination(destination),
                            isSelected: selection == destination
                        ),
                        isFocused: currentTarget == .destination(destination)
                    )
                    if isOffline {
                        Text("Offline")
                            .font(PlozzTypography.font(size: 12, weight: .semibold))
                            .foregroundStyle(foregroundColor(
                                for: .destination(destination),
                                isSelected: selection == destination
                            ))
                    }
                }
                .frame(width: NavigationRailMetrics.expandedLabelWidth, alignment: .leading)
                .offset(x: NavigationRailMetrics.expandedLabelOffset)
                .opacity(animatedLabelOpacity)
            }
            .contentShape(Rectangle())
            .background { focusRequester(for: .destination(destination)) }
        }
        .focused($focusedTarget, equals: .destination(destination))
        .prefersDefaultFocus(
            pendingFocusTarget.map { $0 == .destination(destination) } ?? (destination == selection),
            in: railFocusScope
        )
        .disabled(!isRowFocusable(.destination(destination)))
        .buttonStyle(
            NavigationRailItemStyle(
                expansionProgress: expansionProgress,
                isSelected: selection == destination,
                accent: palette.accent,
                usesNeutralSelection: destination == .liveTV
            )
        )
        .padding(.vertical, NavigationRailMetrics.itemVerticalPadding)
        .offset(x: animatedContentOffset)
        .accessibilityLabel(label)
        .accessibilityIdentifier("navigation-rail-\(destination.storageValue)")
        .accessibilityValue(isOffline ? Text("Offline") : Text(verbatim: ""))
        .accessibilityAddTraits(selection == destination ? [.isSelected] : [])
    }

    private func railLabel(
        _ text: Text, color: Color, isFocused: Bool,
        font: Font = NavigationRailMetrics.labelFont
    ) -> some View {
        PlozzMarqueeText(
            text: text,
            font: font,
            color: color,
            inset: 0,
            fadeWidth: 16,
            isFocused: isFocused
        )
    }

    private func foregroundColor(
        for target: RailFocusTarget,
        isSelected: Bool
    ) -> Color {
        let focused = currentTarget == target
        if focused {
            return colorScheme == .dark ? .black : .white
        }
        if isSelected, case .destination(.liveTV) = target { return .primary }
        return isSelected ? palette.accent : .primary
    }

    private var backdrop: some View {
        expandedBackdrop
            .opacity(Double(expansionProgress))
    }

    private var expandedBackdrop: some View {
        Color.clear
            .anchorPreference(key: NavigationGlassAnchors.self, value: .bounds) { [.menu: $0] }
            .padding(.horizontal, NavigationRailMetrics.expandedPanelLayoutInset)
            .padding(
                .vertical,
                NavigationRailMetrics.expandedPanelVerticalPadding(
                    safeAreaInset: physicalVerticalInset
                )
            )
            .allowsHitTesting(false)
    }

    // MARK: - Copy

    private static let homeTitle = LocalizedStringResource(
        "navigationRail.home",
        defaultValue: "Home",
        comment: "Navigation rail destination."
    )
    static let searchTitle = LocalizedStringResource(
        "navigationRail.search",
        defaultValue: "Search",
        comment: "Navigation rail destination."
    )
    private static let watchlistTitle = LocalizedStringResource(
        "navigationRail.watchlist",
        defaultValue: "Watchlist",
        comment: "Navigation rail destination for the user's universal Watchlist."
    )
    private static let liveTVTitle = LocalizedStringResource(
        "navigationRail.liveTV",
        defaultValue: "Live TV",
        comment: "Live TV navigation destination."
    )
    private static let musicTitle = LocalizedStringResource(
        "navigationRail.music",
        defaultValue: "Music",
        comment: "Navigation rail destination."
    )
    private static let settingsTitle = LocalizedStringResource(
        "navigationRail.settings",
        defaultValue: "Settings",
        comment: "Navigation rail destination."
    )
    static let allLibrariesTitle = LocalizedStringResource(
        "navigationRail.allLibraries",
        defaultValue: "All Libraries",
        comment: "Navigation destination that browses every library at once."
    )
    private static let switchProfileSubtitle = LocalizedStringResource(
        "navigationRail.switchProfile",
        defaultValue: "Switch profile",
        comment: "Subtitle under the profile name in the navigation rail."
    )
    private static let accessibilityTitle = LocalizedStringResource(
        "navigationRail.accessibilityLabel",
        defaultValue: "Navigation",
        comment: "VoiceOver label for the app's left navigation rail."
    )
}

struct ListEdgeFade: Equatable {
    var top: CGFloat = 0
    var bottom: CGFloat = 0

    var mask: VerticalEdgeFadeMask {
        VerticalEdgeFadeMask(
            topFade: top, bottomFade: bottom,
            horizontalOverhang: NavigationRailMetrics.listFadeHorizontalOverhang
        )
    }

    static func height(for overflow: CGFloat) -> CGFloat {
        min(max(overflow, 0), NavigationRailMetrics.listEdgeFade)
    }
}

private enum RailFocusTarget: Hashable {
    case profile
    case destination(NavigationRailDestination)
}

struct NavigationRailItemStyle: ButtonStyle {
    let expansionProgress: CGFloat
    let isSelected: Bool
    let accent: Color
    var usesNeutralSelection = false
    var horizontalPadding: CGFloat = NavigationRailMetrics.rowHorizontalPadding
    var verticalPadding: CGFloat = NavigationRailMetrics.rowInnerPadding
    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let invertedFill: Color = colorScheme == .dark ? .white : .black
        let invertedText: Color = colorScheme == .dark ? .black : .white
        let foreground: AnyShapeStyle = isFocused
            ? AnyShapeStyle(invertedText)
            : AnyShapeStyle(isSelected && !usesNeutralSelection ? AnyShapeStyle(accent) : AnyShapeStyle(.primary))
        let fill: AnyShapeStyle = isFocused
            ? AnyShapeStyle(invertedFill)
            : AnyShapeStyle(
                isSelected
                    ? (usesNeutralSelection ? invertedFill.opacity(0.20) : accent.opacity(0.20))
                    : Color.clear
            )
        return configuration.label
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .foregroundStyle(foreground)
            .background(
                Capsule(style: .continuous)
                    .fill(fill)
                    .padding(
                        .horizontal,
                        -NavigationRailMetrics.expandedRowBackgroundOutset
                            * expansionProgress
                    )
            )
    }
}

struct NavigationRailClock: View {
    static let size: CGFloat = 84
    static let width: CGFloat = 132
    static let timeFontSize: CGFloat = 31
    static let periodFontSize: CGFloat = 20
    static let centerX: CGFloat = 60
    static let centerFromBottom: CGFloat = 81

    struct Metrics: Equatable {
        let size, width, timeFontSize, periodFontSize, centerX, centerFromBottom: CGFloat

        init(layout: LiveTVGlassLayout) {
            size = layout.ui(NavigationRailClock.size)
            width = layout.ui(NavigationRailClock.width)
            timeFontSize = layout.ui(NavigationRailClock.timeFontSize)
            periodFontSize = layout.ui(NavigationRailClock.periodFontSize)
            centerX = layout.ui(NavigationRailClock.centerX)
            centerFromBottom = layout.ui(NavigationRailClock.centerFromBottom)
        }
    }

    struct Placement: Equatable {
        let centerX, width, height, centerFromBottom: CGFloat

        init(layout: LiveTVGlassLayout, isExpanded: Bool) {
            let metrics = Metrics(layout: layout)
            height = metrics.size
            centerFromBottom = metrics.centerFromBottom
            if isExpanded {
                width = NavigationRailMetrics.expandedWidth - 2 * NavigationRailMetrics.expandedPanelLayoutInset
                centerX = NavigationRailMetrics.expandedWidth / 2
            } else {
                width = metrics.width
                centerX = metrics.centerX
            }
        }
    }

    @Environment(\.locale) private var locale
    @Environment(\.liveTVGlassLayout) private var layout

    var body: some View {
        let metrics = Metrics(layout: layout)
        TimelineView(.everyMinute) { context in
            let parts = Self.parts(for: context.date, locale: locale)
            VStack(spacing: -3.8 * layout.uiScale) {
                Text(verbatim: parts.time)
                    .font(PlozzTypography.font(size: metrics.timeFontSize, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(height: metrics.timeFontSize * 1.05)
                if let period = parts.period {
                    Text(verbatim: period)
                        .font(PlozzTypography.font(size: metrics.periodFontSize, weight: .semibold))
                        .tracking(0.8 * layout.uiScale)
                        .opacity(0.62)
                        .frame(height: metrics.periodFontSize * 1.05)
                }
            }
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.9))
            .shadow(color: .black.opacity(0.45), radius: 6 * layout.uiScale, y: 1)
            .frame(width: metrics.width, height: metrics.size)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func parts(for date: Date, locale: Locale) -> (time: String, period: String?) {
        let pattern = DateFormatter.dateFormat(fromTemplate: "j:mm", options: 0, locale: locale) ?? "h:mm a"
        let uses12Hour = pattern.contains("a")
        var calendar = Calendar.current
        calendar.locale = locale
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let hour = components.hour ?? 0, minute = components.minute ?? 0
        let minuteText = String(format: "%02d", minute)
        guard uses12Hour else { return ("\(hour):\(minuteText)", nil) }
        let display = hour % 12 == 0 ? 12 : hour % 12
        let period = hour < 12 ? calendar.amSymbol : calendar.pmSymbol
        return ("\(display):\(minuteText)", period)
    }
}
struct NavigationRailExpandedClock: View {
    static let timeFontSize: CGFloat = 34
    static let periodFontSize: CGFloat = 24
    static let dateFontSize: CGFloat = 22
    static let lineGap: CGFloat = 4

    struct Metrics: Equatable {
        let timeFontSize, periodFontSize, dateFontSize, lineGap: CGFloat

        init(layout: LiveTVGlassLayout) {
            timeFontSize = layout.ui(NavigationRailExpandedClock.timeFontSize)
            periodFontSize = layout.ui(NavigationRailExpandedClock.periodFontSize)
            dateFontSize = layout.ui(NavigationRailExpandedClock.dateFontSize)
            lineGap = layout.ui(NavigationRailExpandedClock.lineGap)
        }
    }

    @Environment(\.locale) private var locale
    @Environment(\.liveTVGlassLayout) private var layout

    var body: some View {
        let metrics = Metrics(layout: layout)
        TimelineView(.everyMinute) { context in
            let parts = NavigationRailClock.parts(for: context.date, locale: locale)
            VStack(spacing: metrics.lineGap) {
                HStack(alignment: .firstTextBaseline, spacing: metrics.timeFontSize * 0.25) {
                    Text(verbatim: parts.time)
                        .font(PlozzTypography.font(size: metrics.timeFontSize, weight: .semibold))
                    if let period = parts.period {
                        Text(verbatim: period)
                            .font(PlozzTypography.font(size: metrics.periodFontSize, weight: .semibold))
                            .tracking(0.48 * layout.uiScale)
                            .opacity(0.72)
                    }
                }
                .lineLimit(1)
                Text(verbatim: Self.dateText(for: context.date, locale: locale))
                    .font(PlozzTypography.font(size: metrics.dateFontSize, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.9))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func dateText(for date: Date, locale: Locale) -> String {
        date.formatted(.dateTime.weekday(.wide).month(.wide).day().locale(locale))
    }
}
#endif
