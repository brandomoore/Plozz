#if canImport(SwiftUI)
import SwiftUI

#if os(macOS)
package enum MacHeroButtonMetrics {
    package static let controlSize: ControlSize = .extraLarge
    package static let font: Font = .headline
    // Native extra-large capsule height, including its bezel.
    package static let height: CGFloat = 36
}
#endif

/// Shared with callers that need the row's full width before choosing it.
public enum PlozzContentTabsLayout {
    public static let spacing: CGFloat = 4
    #if os(macOS)
    public static let minimumLabelHeight = MacHeroButtonMetrics.height
    public static let verticalPadding: CGFloat = 0
    static let selectedFont = MacHeroButtonMetrics.font
    #else
    public static let minimumLabelHeight: CGFloat = 24
    public static let verticalPadding: CGFloat = 10
    static let selectedFont: Font = .subheadline.weight(.semibold)
    #endif
    public static let verticalInset: CGFloat = 4
    public static let horizontalPadding: CGFloat = 20
}

#if os(iOS) || os(macOS)
/// In-page navigation shared by library modes and series seasons.
public struct PlozzContentTabs<Option, ID: Hashable, Style: ButtonStyle, ContextActions: View>: View {
    private let options: [Option]
    private let id: KeyPath<Option, ID>
    private let selection: ID?
    private let horizontalInset: CGFloat
    private let tabPadding: CGFloat
    private let title: (Option) -> Text
    private let tabIdentifier: (Option) -> String
    private let tabStyle: (Bool) -> Style
    private let contextActions: (Option) -> ContextActions
    private let onSelect: (Option) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewportWidth: CGFloat = 0

    public init(
        options: [Option],
        id: KeyPath<Option, ID>,
        selection: ID?,
        horizontalInset: CGFloat,
        tabPadding: CGFloat = PlozzContentTabsLayout.horizontalPadding,
        title: @escaping (Option) -> Text,
        tabIdentifier: @escaping (Option) -> String,
        tabStyle: @escaping (Bool) -> Style,
        @ViewBuilder contextActions: @escaping (Option) -> ContextActions,
        onSelect: @escaping (Option) -> Void
    ) {
        self.options = options
        self.id = id
        self.selection = selection
        self.horizontalInset = horizontalInset
        self.tabPadding = tabPadding
        self.title = title
        self.tabIdentifier = tabIdentifier
        self.tabStyle = tabStyle
        self.contextActions = contextActions
        self.onSelect = onSelect
    }

    private var labelWidthLimit: CGFloat? {
        guard viewportWidth > 0 else { return nil }
        return max(44, viewportWidth - horizontalInset * 2 - 2 * tabPadding)
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: PlozzContentTabsLayout.spacing) {
                    ForEach(options, id: id) { option in
                        let isSelected = selection == option[keyPath: id]
                        Button {
                            onSelect(option)
                        } label: {
                            title(option)
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                                .frame(maxWidth: labelWidthLimit)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(minWidth: max(0, 44 - 2 * tabPadding), minHeight: PlozzContentTabsLayout.minimumLabelHeight)
                        }
                        .buttonStyle(tabStyle(isSelected))
                        #if os(macOS)
                        .contextMenu { contextActions(option) }
                        #endif
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityIdentifier(tabIdentifier(option))
                        .id(option[keyPath: id])
                    }
                }
            }
            .contentMargins(.horizontal, horizontalInset, for: .scrollContent)
            .contentMargins(.vertical, PlozzContentTabsLayout.verticalInset, for: .scrollContent)
            .scrollIndicators(.hidden)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
            .onChange(of: selection, initial: true) { old, new in
                guard let new else { return }
                if old != new, old != nil, !reduceMotion {
                    withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(new) }
                } else {
                    proxy.scrollTo(new)
                }
            }
            .onChange(of: options.map { $0[keyPath: id] }) { _, _ in revealSelection(using: proxy) }
            .onChange(of: viewportWidth) { _, _ in revealSelection(using: proxy) }
            .onChange(of: horizontalInset) { _, _ in revealSelection(using: proxy) }
            .onChange(of: dynamicTypeSize) { _, _ in revealSelection(using: proxy) }
        }
        .accessibilityElement(children: .contain)
    }

    private func revealSelection(using proxy: ScrollViewProxy) {
        if let selection { proxy.scrollTo(selection) }
    }
}
#endif
#endif
