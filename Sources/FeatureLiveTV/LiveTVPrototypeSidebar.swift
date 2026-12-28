import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

struct PrototypeBrowseSidebar: View {
    @Bindable var model: LiveTVPrototypeModel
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
    @State private var categoryFade = PrototypeScrollFade()
    @State private var completedCategoryFocusRequest = 0
    @State private var hasFocusedControl = false
    @ScaledMetric(relativeTo: .subheadline) private var fontSize = PrototypeLayout.guideFontSize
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
        // Try during the reveal; if UIKit rejected the moving target, try the
        // settled layout. A confirmed focus request is never replayed.
        if requestNativeFocus != nil, restoresCategoryFocus {
            return isRevealing ? -categoryFocusRequest : categoryFocusRequest
        }
        #endif
        return restoresCategoryFocus && !isRevealing ? categoryFocusRequest : nil
    }

    @ViewBuilder private func nativeFocusRequest(for control: Control) -> some View {
        #if os(tvOS)
        NativeControlFocusRequest(request: isRestoringFocus && control == entryTarget ? readyCategoryFocusRequest : nil)
            // A moving virtual item may not yet be capturable as the rail's return target.
            .navigationEntryFocus(control == entryTarget ? .content : nil)
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PrototypeLayout.gap) {
            #if os(tvOS)
            PrototypeBrowseSourceMenu(
                configuration: configuration, serverChoices: serverChoices, selectedSourceID: model.configuredSourceID,
                includesLibraryChannels: model.includesLibraryChannels,
                selectSource: selectSource, addSource: addSource
            )
            .modifier(PrototypeSidebarNativeControl())
            .focused($focused, equals: .source)
            .onMoveCommand { move(from: .source, direction: $0) }
            .background { nativeFocusRequest(for: .source) }
            .prototypeFocusGate(isFocusDisabled(.source))

            HStack(spacing: PrototypeLayout.gap) {
                Button(action: search) {
                    Label(isSearching ? "Back to guide" : "Search", systemImage: isSearching ? "chevron.backward" : "magnifyingglass")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .modifier(PrototypeSidebarNativeControl())
                .focused($focused, equals: .search)
                .onMoveCommand { move(from: .search, direction: $0) }
                .background { nativeFocusRequest(for: .search) }
                .prototypeFocusGate(isFocusDisabled(.search))
                .accessibilityValue(model.query)
                .accessibilityIdentifier("live-tv-search")
                #if DEBUG
                .modifier(PrototypeBrowseLayoutObservation(element: "sidebar-search"))
                #endif

                sidebarActions
            }
            #else
            sidebarActions
            #endif

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: PrototypeLayout.smallGap) {
                        ForEach([nil] + model.browsingCategories.map { Optional($0.name) }, id: \.self) { category in
                            Button {
                                if let selectCategory { selectCategory(category) }
                                else { model.category = category }
                            } label: {
                                HStack(spacing: PrototypeLayout.smallGap) {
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
                                    maxWidth: .infinity, minHeight: PrototypeLayout.controlHeight, alignment: .leading
                                )
                                .padding(.horizontal, PrototypeLayout.gap)
                                #else
                                .frame(maxWidth: .infinity, alignment: .leading)
                                #endif
                                .contentShape(Rectangle())
                            }
                            #if os(tvOS)
                            .buttonStyle(PrototypeButtonStyle(padded: false, surface: .category))
                            .focusEffectDisabled()
                            .onMoveCommand { move(from: .category(category), direction: $0) }
                            #else
                            .buttonStyle(.bordered)
                            #endif
                            .focused($focused, equals: .category(category))
                            .background { nativeFocusRequest(for: .category(category)) }
                            .prototypeFocusGate(isFocusDisabled(.category(category)))
                            .id(Control.category(category))
                            .accessibilityAddTraits(model.category == category ? .isSelected : [])
                            .accessibilityLabel(category.map { Text(verbatim: $0) } ?? Text("All categories"))
                            .accessibilityValue(Text("\(model.categoryChannelCount(category)) channels"))
                            .accessibilityIdentifier("live-tv-sidebar-category-\(category ?? "all")")
                        }
                    }
                    .padding(.vertical, PrototypeLayout.smallGap)
                }
                .scrollIndicators(.hidden)
                #if os(tvOS)
                .focusSection()
                #endif
                .verticalEdgeFadeMask(
                    fadeHeight: PrototypeLayout.verticalFade,
                    topStrength: categoryFade.leading,
                    bottomStrength: categoryFade.trailing
                )
                .onScrollGeometryChange(for: PrototypeScrollFade.self) { geometry in
                    PrototypeScrollFade(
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
        .font(.system(size: fontSize, weight: .regular))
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
                // Native sidebar navigation can land on Source by geometry.
                // Redirect only after focus has actually returned to this pane.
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
                    .font(.system(size: 30))
                    .frame(width: 38, height: 38)
                    #else
                    .frame(maxWidth: .infinity, alignment: .leading)
                    #endif
            }
            #if os(tvOS)
            .modifier(PrototypeSidebarNativeControl(iconOnly: true))
            .onMoveCommand { move(from: .multiviews, direction: $0) }
            .help("Multiviews")
            #else
            .buttonStyle(.bordered)
            #endif
            .focused($focused, equals: .multiviews)
            .background { nativeFocusRequest(for: .multiviews) }
            .prototypeFocusGate(isFocusDisabled(.multiviews))
            .accessibilityIdentifier("live-tv-multiview-favorites")
        }
        if let manageChannels {
            Button(action: manageChannels) {
                Label("Manage channels", systemImage: "slider.horizontal.3")
                    #if os(tvOS)
                    .labelStyle(.iconOnly)
                    .font(.system(size: 30))
                    .frame(width: 38, height: 38)
                    #else
                    .frame(maxWidth: .infinity, alignment: .leading)
                    #endif
            }
            #if os(tvOS)
            .modifier(PrototypeSidebarNativeControl(iconOnly: true))
            .onMoveCommand { move(from: .manageChannels, direction: $0) }
            .help("Manage channels")
            #else
            .buttonStyle(.bordered)
            #endif
            .focused($focused, equals: .manageChannels)
            .background { nativeFocusRequest(for: .manageChannels) }
            .prototypeFocusGate(isFocusDisabled(.manageChannels))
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
    /// Navigation can exclude a control without telling its native style that its action is unavailable.
    @ViewBuilder func prototypeFocusGate(_ blocked: Bool) -> some View {
        #if os(tvOS)
        allowsHitTesting(!blocked).accessibilityHidden(blocked)
        #else
        disabled(blocked)
        #endif
    }
}

#if os(tvOS)
private struct PrototypeSidebarNativeControl: ViewModifier {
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
        // On tvOS 26 a bordered button uses the tint as its entire resting fill.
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
