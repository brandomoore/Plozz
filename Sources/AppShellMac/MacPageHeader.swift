#if os(macOS)
import SharedRendering
import SwiftUI

enum MacPageLayout {
    // Align page content with the first card, clear of the previous-page arrow.
    static let inset = MacRailLayout.inset
    static let headerHeight = MacHeroButtonMetrics.height
    static let heroTitleSize: CGFloat = 32
    static let verticalInset: CGFloat = 18
    static let sidebarRowHeight: CGFloat = 32
    static let spacing: CGFloat = 16
    static let sectionSpacing: CGFloat = 32
    static let actionSpacing = DesktopMediaRailLayout.headingSpacing

    // The native plain list adds its own horizontal cell margin outside listRowInsets.
    static let listCellMargin: CGFloat = 8
    static let listRowInsets = EdgeInsets(top: 0, leading: inset - listCellMargin, bottom: 0, trailing: inset - listCellMargin)
}

extension View {
    func macBrowseSidebar(@ViewBuilder footer: () -> some View) -> some View {
        VStack(spacing: 0) {
            self
                .listStyle(.sidebar)
                .font(.title3)
                .imageScale(.large)
                .environment(\.defaultMinListRowHeight, MacPageLayout.sidebarRowHeight)
                .scrollContentBackground(.hidden)
            Divider()
            footer()
        }
    }

    func macPageControl() -> some View {
        controlSize(MacHeroButtonMetrics.controlSize)
            .environment(\.macHeroControlSize, MacHeroButtonMetrics.controlSize)
            .font(MacHeroButtonMetrics.font)
            .buttonBorderShape(.capsule)
    }
}

struct MacSheetNavigationButton: View {
    let back: Bool
    let action: () -> Void

    var body: some View {
        Button(role: .cancel, action: action) {
            Image(systemName: back ? "chevron.backward" : "xmark")
                .frame(width: 16, height: 16)
        }
        .accessibilityLabel(back ? "Back" : "Close")
        .help(back ? "Back" : "Close")
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .imageScale(.large)
        .macPageControl()
        .keyboardShortcut(.cancelAction)
    }
}

struct MacSheetHeader<Actions: View>: View {
    let title: Text
    let back: (() -> Void)?
    @ViewBuilder let actions: Actions
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 12) {
            MacSheetNavigationButton(back: back != nil) {
                if let back { back() } else { dismiss() }
            }
            // Re-register Escape when the sheet's cancel action changes from Close to Back.
            .id(back != nil)
            .accessibilityIdentifier(back == nil ? "sheet-close" : "sheet-back")
            Spacer()
            actions
        }
        .macPageControl()
        .overlay {
            title
                .font(.title2.bold()).lineLimit(1)
                .padding(.horizontal, 2 * MacPageLayout.headerHeight + 12)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

struct MacPageHeader<Actions: View>: View {
    private let title: Text
    private let count: Int?
    private let subtitle: Text?
    private let actions: Actions
    @Environment(\.themePalette) private var palette

    init(_ title: Text, count: Int? = nil, subtitle: Text? = nil,
         @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title
        self.count = count
        self.subtitle = subtitle
        self.actions = actions()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: MacPageLayout.actionSpacing) {
                heading
                HStack(spacing: MacPageLayout.actionSpacing) { actions }.fixedSize()
            }
            VStack(alignment: .leading, spacing: MacPageLayout.actionSpacing) {
                heading
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: MacPageLayout.actionSpacing) { actions }
                    VStack(alignment: .leading, spacing: MacPageLayout.actionSpacing) { actions }
                }
            }
        }
        .padding(.horizontal, MacPageLayout.inset)
        .macPageControl()
    }

    func listRow() -> some View {
        padding(.horizontal, -MacPageLayout.listCellMargin)
            .listRowInsets(EdgeInsets(top: MacPageLayout.verticalInset, leading: 0, bottom: MacPageLayout.spacing, trailing: 0))
            .listRowSeparator(.hidden)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            MacPageHeading(title: title, count: count)
                .frame(minHeight: MacPageLayout.headerHeight)
            if let subtitle {
                subtitle.font(.subheadline).foregroundStyle(palette.secondaryText).lineLimit(1).help(subtitle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MacPageHeading: View {
    let title: Text
    var count: Int?
    var section = false
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if section { title.macRailHeading() }
            else { title.font(.largeTitle.bold()) }
            if let count, count > 0 {
                Text(count, format: .number)
                    .font(.title3.weight(.medium)).monospacedDigit()
                    .foregroundStyle(palette.secondaryText).fixedSize()
            }
        }
        .foregroundStyle(palette.primaryText)
        .lineLimit(2).help(title)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
#endif
