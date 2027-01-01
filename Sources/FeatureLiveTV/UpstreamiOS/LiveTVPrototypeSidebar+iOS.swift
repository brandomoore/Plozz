#if os(iOS)
import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

struct LiveTVBrowseSidebar: View {
    @Bindable var model: LiveTVModel
    let configuration: LiveTVSourcesConfiguration
    var serverChoices: [LiveTVServerChoice] = []
    @Binding var active: Bool
    @Binding var lastFocusedControl: Control?
    let focusRequest: Int
    var isSearching = false
    var categoryFocusRequest = 0
    var restoresCategoryFocus = false
    var isRevealing = false
    let search: () -> Void
    let enterGuide: () -> Void
    let selectSource: (String?) -> Void
    let addSource: () -> Void
    var selectCategory: ((String?) -> Void)?
    var multiviews: (() -> Void)?
    var manageChannels: (() -> Void)?
    @FocusState private var focused: Control?
    @State private var categoryFade = LiveTVScrollFade()
    @State private var completedCategoryFocusRequest = 0
    @State private var hasFocusedControl = false
    @ScaledMetric(relativeTo: .subheadline) private var fontSize = LiveTVLayout.guideFontSize
    @Environment(\.layoutDirection) private var layoutDirection
    #if os(tvOS)
    @Environment(\.plozzNativeControlFocusRequest) private var requestNativeFocus
    #endif

    enum Control: Hashable {
        case source
        case search
        case multiviews
        case manageChannels
        case category(String?)
    }

    private var isRestoringFocus: Bool {
        restoresCategoryFocus && categoryFocusRequest > completedCategoryFocusRequest
    }

    private var entryTarget: Control {
        switch lastFocusedControl {
        case .source:
            return .source
        case .search:
            return .search
        case .multiviews where multiviews != nil:
            return .multiviews
        case .manageChannels where manageChannels != nil:
            return .manageChannels
        case .category(let category) where category == nil || model.browsingCategories.contains(where: { $0.name == category }):
            return .category(category)
        default:
            return .category(model.category)
        }
    }

    private func isFocusDisabled(_ control: Control) -> Bool {
        isRestoringFocus && control != entryTarget
    }

    private var readyCategoryFocusRequest: Int? {
        #if os(tvOS)
        if requestNativeFocus != nil, restoresCategoryFocus {
            return isRevealing ? -categoryFocusRequest : categoryFocusRequest
        }
        #endif
        return restoresCategoryFocus && !isRevealing ? categoryFocusRequest : nil
    }

    @ViewBuilder private func nativeFocusRequest(for control: Control) -> some View {
        #if os(tvOS)
        NativeControlFocusRequest(request: isRestoringFocus && control == entryTarget ? readyCategoryFocusRequest : nil)
            .navigationEntryFocus(control == entryTarget ? .content : nil)
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LiveTVLayout.gap) {
            #if os(tvOS)
            LiveTVBrowseSourceMenu(
                configuration: configuration, serverChoices: serverChoices, selectedSourceID: model.configuredSourceID,
                includesLibraryChannels: model.includesLibraryChannels,
                selectSource: selectSource, addSource: addSource
            )
            .modifier(LiveTVSidebarNativeControl())
            .focused($focused, equals: .source)
            .onMoveCommand { move(from: .source, direction: $0) }
            .background { nativeFocusRequest(for: .source) }
            .liveTVFocusGate(isFocusDisabled(.source))

            HStack(spacing: LiveTVLayout.gap) {
                Button(action: search) {
                    Label(isSearching ? "Back to guide" : "Search", systemImage: isSearching ? "chevron.backward" : "magnifyingglass")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .modifier(LiveTVSidebarNativeControl())
                .focused($focused, equals: .search)
                .onMoveCommand { move(from: .search, direction: $0) }
                .background { nativeFocusRequest(for: .search) }
                .liveTVFocusGate(isFocusDisabled(.search))
                .accessibilityValue(model.query)
                .accessibilityIdentifier("live-tv-search")
                #if DEBUG
                .modifier(LiveTVBrowseLayoutObservation(element: "sidebar-search"))
                #endif

                sidebarActions
            }
            #else
            sidebarActions
            #endif

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: LiveTVLayout.smallGap) {
                        ForEach([nil] + model.browsingCategories.map { Optional($0.name) }, id: \.self) { category in
                            Button {
                                if let selectCategory { selectCategory(category) }
                                else { model.category = category }
                            } label: {
                                HStack(spacing: LiveTVLayout.smallGap) {
                                    if let category { Text(category) } else { Text("All categories") }
                                    Spacer(minLength: 0)
                                    Text(model.categoryChannelCount(category), format: .number)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Image(systemName: "checkmark")
                                        .font(.caption)
                                        .opacity(model.category == category ? 1 : 0)
                                        .accessibilityHidden(true)
                                }
                                .lineLimit(2)
                                #if os(tvOS)
                                .frame(
                                    maxWidth: .infinity, minHeight: LiveTVLayout.controlHeight, alignment: .leading
                                )
                                .padding(.horizontal, LiveTVLayout.gap)
                                #else
                                .frame(maxWidth: .infinity, alignment: .leading)
                                #endif
                                .contentShape(Rectangle())
                            }
                            #if os(tvOS)
                            .buttonStyle(LiveTVButtonStyle(padded: false, surface: .category))
                            .focusEffectDisabled()
                            .onMoveCommand { move(from: .category(category), direction: $0) }
                            #else
                            .buttonStyle(.bordered)
                            #endif
                            .focused($focused, equals: .category(category))
                            .background { nativeFocusRequest(for: .category(category)) }
                            .liveTVFocusGate(isFocusDisabled(.category(category)))
                            .id(Control.category(category))
                            .accessibilityAddTraits(model.category == category ? .isSelected : [])
                            .accessibilityLabel(category.map { Text(verbatim: $0) } ?? Text("All categories"))
                            .accessibilityValue(Text("\(model.categoryChannelCount(category)) channels"))
                            .accessibilityIdentifier("live-tv-sidebar-category-\(category ?? "all")")
                        }
                    }
                    .padding(.vertical, LiveTVLayout.smallGap)
                }
                .scrollIndicators(.hidden)
                #if os(tvOS)
                .focusSection()
                #endif
                .verticalEdgeFadeMask(
                    fadeHeight: LiveTVLayout.verticalFade,
                    topStrength: categoryFade.leading,
                    bottomStrength: categoryFade.trailing
                )
                .onScrollGeometryChange(for: LiveTVScrollFade.self) { geometry in
                    LiveTVScrollFade(
                        before: geometry.contentOffset.y + geometry.contentInsets.top,
                        after: geometry.contentSize.height - (geometry.contentOffset.y + geometry.containerSize.height)
                    )
                } action: { _, fade in
                    categoryFade = fade
                }
                .accessibilityIdentifier("live-tv-category-list")
                .onChange(of: readyCategoryFocusRequest, initial: true) { _, request in
                    guard request != nil, isRestoringFocus else { return }
                    let target = entryTarget
                    if case .category = target, !hasFocusedControl || target != lastFocusedControl {
                        proxy.scrollTo(target)
                    }
                    #if os(tvOS)
                    if requestNativeFocus == nil || !isRevealing { focused = target }
                    #else
                    focused = target
                    #endif
                }
            }
        }
        #if os(tvOS)
        .font(PlozzTypography.font(size: fontSize, weight: .regular))
        #endif
        .lineLimit(1)
        #if os(tvOS)
        .focusSection()
        .defaultFocus(
            $focused, restoresCategoryFocus ? entryTarget : .search,
            priority: .automatic
        )
        #endif
        .onChange(of: focused) { previous, target in
            guard let target else { return }
            guard !isRestoringFocus || target == entryTarget else { return }
            #if os(tvOS)
            if previous == nil, hasFocusedControl, active, restoresCategoryFocus, target != entryTarget {
                focused = entryTarget
                return
            }
            #endif
            hasFocusedControl = true
            if target == entryTarget {
                completedCategoryFocusRequest = categoryFocusRequest
            }
            lastFocusedControl = target
            active = true
        }
        .onChange(of: focusRequest, initial: true) { _, request in
            guard request > 0, active, !restoresCategoryFocus else { return }
            completedCategoryFocusRequest = categoryFocusRequest
            focused = .search
        }
    }

    @ViewBuilder private var sidebarActions: some View {
        if let multiviews {
            Button(action: multiviews) {
                Label("Multiviews", systemImage: "rectangle.split.2x2")
                    #if os(tvOS)
                    .labelStyle(.iconOnly)
                    .font(PlozzTypography.font(size: 30, weight: .regular))
                    .frame(width: 38, height: 38)
                    #else
                    .frame(maxWidth: .infinity, alignment: .leading)
                    #endif
            }
            #if os(tvOS)
            .modifier(LiveTVSidebarNativeControl(iconOnly: true))
            .onMoveCommand { move(from: .multiviews, direction: $0) }
            .help("Multiviews")
            #else
            .buttonStyle(.bordered)
            #endif
            .focused($focused, equals: .multiviews)
            .background { nativeFocusRequest(for: .multiviews) }
            .liveTVFocusGate(isFocusDisabled(.multiviews))
            .accessibilityIdentifier("live-tv-multiview-favorites")
        }
        if let manageChannels {
            Button(action: manageChannels) {
                Label("Manage channels", systemImage: "slider.horizontal.3")
                    #if os(tvOS)
                    .labelStyle(.iconOnly)
                    .font(PlozzTypography.font(size: 30, weight: .regular))
                    .frame(width: 38, height: 38)
                    #else
                    .frame(maxWidth: .infinity, alignment: .leading)
                    #endif
            }
            #if os(tvOS)
            .modifier(LiveTVSidebarNativeControl(iconOnly: true))
            .onMoveCommand { move(from: .manageChannels, direction: $0) }
            .help("Manage channels")
            #else
            .buttonStyle(.bordered)
            #endif
            .focused($focused, equals: .manageChannels)
            .background { nativeFocusRequest(for: .manageChannels) }
            .liveTVFocusGate(isFocusDisabled(.manageChannels))
            .accessibilityIdentifier("live-tv-manage-channels")
        }
    }

    #if os(tvOS)
    private func move(from control: Control, direction: MoveCommandDirection) {
        if control == .manageChannels, direction == .down {
            focused = .category(nil)
            return
        }
        guard direction == (layoutDirection == .rightToLeft ? .left : .right) else { return }
        if control == .search, multiviews != nil || manageChannels != nil { return }
        if control == .multiviews, manageChannels != nil { return }
        enterGuide()
    }
    #endif
}

extension View {
    @ViewBuilder func liveTVFocusGate(_ blocked: Bool) -> some View {
        #if os(tvOS)
        allowsHitTesting(!blocked).accessibilityHidden(blocked)
        #else
        disabled(blocked)
        #endif
    }
}

#if os(tvOS)
private struct LiveTVSidebarNativeControl: ViewModifier {
    var iconOnly = false
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        sized(content)
            .buttonStyle(.bordered)
            .buttonBorderShape(iconOnly ? .circle : .capsule)
            .controlSize(.regular)
            .tint(sidebarTint)
    }

    private var sidebarTint: Color? {
        if #available(tvOS 26.0, *) { return nil }
        return palette.accent
    }

    @ViewBuilder private func sized(_ content: Content) -> some View {
        if #available(tvOS 26.0, *), !iconOnly {
            content.buttonSizing(.flexible)
        } else {
            content
        }
    }
}
#endif
#endif
