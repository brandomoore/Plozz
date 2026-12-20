import CoreModels
import SharedRendering
import SwiftUI
#if os(tvOS)
import UIKit
#endif

struct FamilyGuidanceTile: View {
    let item: MediaItem
    let summary: FamilyGuidanceSummary
    @State private var isPresented = false
    @State private var authorizationID: String?
    @Environment(\.familyGuidanceProvider) private var provider
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ScaledMetric(relativeTo: .title2) private var scaledAgeSize: CGFloat = 30
    @ScaledMetric(relativeTo: .body) private var expandedMinimumWidth: CGFloat = 280
    #endif

    var body: some View {
        Button {
            authorizationID = provider?.contextID
            isPresented = true
        } label: {
            ViewThatFits(in: .horizontal) {
                horizontalContent
                    .frame(minWidth: expandedContentWidth, idealWidth: expandedContentWidth)
                compactContent
            }
            .plozzForeground(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DetailInformationLayout.cellPadding)
        }
        .plozzCardButton(cornerRadius: DetailInformationLayout.cornerRadius,
                        focusedScale: PlozzTheme.Metrics.readOnlyFocusedCardScale)
        .accessibilityIdentifier("family-guidance-tile")
        .accessibilityHint("Open family guidance")
        #if os(tvOS)
        .plozzSheet(isPresented: $isPresented, style: .floatingCard) {
            FamilyGuidanceSheet(item: item, summary: summary, authorizationID: authorizationID)
        }
        #else
        .plozzSheet(isPresented: $isPresented) {
            FamilyGuidanceSheet(item: item, summary: summary, authorizationID: authorizationID)
        }
        #endif
    }

    private var horizontalContent: some View {
        HStack(alignment: .center, spacing: 16) {
            FamilyGuidanceAge(age: summary.recommendedAge, size: ageSize)
            VStack(alignment: .leading, spacing: 6) {
                FamilyGuidanceBrand(compact: true)
                    .font(sourceFont)
                overview
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            disclosure
        }
    }

    private var compactContent: some View {
        VStack(spacing: 4) {
            HStack(spacing: compactIconSize / 2) {
                FamilyGuidanceIcon(size: compactIconSize)
                FamilyGuidanceAge(age: summary.recommendedAge, size: ageSize * (22.0 / 30))
            }
            .frame(minHeight: compactIconSize * 1.5)
            Text(verbatim: "Common Sense")
                .font(sourceFont)
                .plozzForeground(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .trailing) { disclosure }
    }

    private var expandedContentWidth: CGFloat {
        #if os(tvOS)
        320
        #else
        expandedMinimumWidth
        #endif
    }

    private var compactIconSize: CGFloat {
        #if os(tvOS)
        32
        #else
        horizontalSizeClass == .compact ? 24 : 28
        #endif
    }

    @ViewBuilder
    private var overview: some View {
        if let overview = summary.overview {
            Text(overview)
                .font(summaryFont)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .plozzForeground(.secondary)
        }
    }

    private var disclosure: some View {
        Image(systemName: "chevron.forward")
            .font(sourceFont)
            .plozzForeground(.secondary)
            .accessibilityHidden(true)
    }

    private var ageSize: CGFloat {
        #if os(tvOS)
        38
        #else
        scaledAgeSize
        #endif
    }
    private var sourceFont: Font {
        #if os(tvOS)
        .system(size: 18, weight: .semibold)
        #else
        .caption.weight(.semibold)
        #endif
    }
    private var summaryFont: Font {
        #if os(tvOS)
        .system(size: 22)
        #else
        .subheadline
        #endif
    }
}

struct FamilyGuidanceSheet: View {
    let item: MediaItem
    let summary: FamilyGuidanceSummary
    let authorizationID: String?
    @Environment(\.themePalette) private var palette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        FamilyGuidanceReader(item: item, summary: summary, authorizationID: authorizationID) { displayedSummary, state, retry in
            #if os(tvOS)
            ZStack {
                PlozzDialogBackdrop()
                TVFamilyGuidanceDialog(
                    title: item.title, summary: displayedSummary, state: state, retry: retry, close: { dismiss() }
                )
                .plozzSurface(.overlay, cornerRadius: 28)
            }
            .environment(\.colorScheme, palette.isLight ? .light : .dark)
            .onExitCommand { dismiss() }
            #else
            NavigationStack {
                FamilyGuidanceMobileOverview(
                    title: item.title, summary: displayedSummary, state: state, retry: retry
                )
                .navigationTitle("Family guidance")
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(for: FamilyGuidancePage.self) { page in
                    ScrollView {
                        FamilyGuidanceDetailContent(page: page, summary: displayedSummary, state: state, retry: retry) {
                            Text(verbatim: $0).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background { SettingsPageBackground() }
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
            #endif
        }
        .foregroundStyle(palette.primaryText)
    }
}

#if os(tvOS)
struct TVFamilyGuidanceDialog: View {
    let title: String // l10n:content — media title supplied by the provider
    let summary: FamilyGuidanceSummary
    let state: LoadState<FamilyGuidanceAvailability>
    let retry: () -> Void
    let close: () -> Void
    @State private var selection: FamilyGuidancePage = .overview
    @FocusState private var focusedPage: FamilyGuidancePage?
    @State private var readerFocused = false
    // Keep the return target exclusive until the menu actually regains focus.
    @State private var returnsToSelection = false
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack {
                Text("Family guidance").font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                Button("Done", action: close)
                    .buttonStyle(PlozzPanelHeaderButtonStyle())
                    .focusEffectDisabled()
            }
            .focusSection()
            FamilyGuidanceHeader(title: title, summary: summary)
            Divider()
            HStack(alignment: .top, spacing: 28) {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(pages, id: \.self) { page in
                            Button {
                                selection = page
                            } label: {
                                FamilyGuidanceMenuLabel(page: page, guidance: state.guidance)
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 16)
                                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                            }
                            .plozzCardButton(cornerRadius: 14, focusedScale: PlozzTheme.Metrics.readOnlyFocusedCardScale)
                            .focused($focusedPage, equals: page)
                            .disabled(returnsToSelection && page != selection)
                            .accessibilityIdentifier(page.identifier)
                        }
                    }
                    .padding(24)
                }
                .frame(width: 380)
                .focusSection()
                FamilyGuidanceDetailContent(page: selection, summary: summary, state: state, retry: retry) { text in
                    TVFamilyGuidanceReader(text: text) {
                        readerFocused = $0
                        if $0 { returnsToSelection = true }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("family-guidance-reader")
                }
                .id(selection)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.horizontal, 28)
                .padding(.top, 28)
                .padding(.bottom, 20)
                .background(palette.raised.fill, in: RoundedRectangle(cornerRadius: 20))
                .overlay {
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(palette.primaryText.opacity(readerFocused ? 0.45 : 0), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .focusSection()
            }
        }
        .padding(.horizontal, 40)
        .padding(.top, 40)
        .padding(.bottom, 24)
        .frame(width: 1480, height: 920)
        .defaultFocus($focusedPage, .overview, priority: .userInitiated)
        .onChange(of: focusedPage) { _, page in
            if let page {
                selection = page
                returnsToSelection = false
            }
        }
        .onChange(of: pages) { _, current in
            if !current.contains(selection) { selection = .overview }
        }
    }

    private var pages: [FamilyGuidancePage] {
        FamilyGuidancePage.pages(summary: summary, guidance: state.guidance)
    }
}
#else
private struct FamilyGuidanceMobileOverview: View {
    let title: String // l10n:content — media title supplied by the provider
    let summary: FamilyGuidanceSummary
    let state: LoadState<FamilyGuidanceAvailability>
    let retry: () -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                FamilyGuidanceHeader(title: title, summary: summary)
                ForEach(FamilyGuidancePage.pages(summary: summary, guidance: state.guidance), id: \.self) { page in
                    NavigationLink(value: page) {
                        FamilyGuidanceMenuLabel(page: page, guidance: state.guidance)
                            .padding(18)
                    }
                    .plozzCardButton(cornerRadius: 16)
                }
                if state.guidance == nil {
                    FamilyGuidanceStatus(state: state, retry: retry)
                }
            }
            .padding(24)
        }
        .background { SettingsPageBackground() }
    }
}
#endif

private struct FamilyGuidanceAge: View {
    let age: Double?
    let size: CGFloat
    @Environment(\.locale) private var locale

    var body: some View {
        if let age {
            Text(verbatim: age.formatted(.number.locale(locale).precision(.fractionLength(0...1))) + "+")
                .font(.system(size: size, weight: .bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityLabel("Recommended age: \(age, format: .number.precision(.fractionLength(0...1)))+")
        } else {
            Text("No age recommendation").font(.headline)
        }
    }
}

struct FamilyGuidanceHeader: View {
    let title: String // l10n:content — media title supplied by the provider
    let summary: FamilyGuidanceSummary
    @Environment(\.themePalette) private var palette
    #if os(iOS)
    @ScaledMetric(relativeTo: .largeTitle) private var scaledAgeSize: CGFloat = 60
    #endif

    var body: some View {
        #if os(tvOS)
        Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 4) {
            GridRow(alignment: .center) {
                FamilyGuidanceAge(age: summary.recommendedAge, size: ageSize)
                FamilyGuidanceHeaderIdentity(title: title)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            GridRow(alignment: .firstTextBaseline) {
                ageCaption
                synopsis
            }
        }
        .accessibilityIdentifier("family-guidance-header")
        #else
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                FamilyGuidanceAge(age: summary.recommendedAge, size: ageSize)
                ageCaption
            }
            VStack(alignment: .leading, spacing: 10) {
                FamilyGuidanceHeaderIdentity(title: title)
                synopsis
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("family-guidance-header")
        #endif
    }

    private var ageCaption: some View {
        Text("Recommended age").font(.caption)
            .foregroundStyle(palette.secondaryText)
    }

    @ViewBuilder
    private var synopsis: some View {
        if let overview = summary.overview {
            Text(overview)
                .font(summaryFont)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var ageSize: CGFloat {
        #if os(tvOS)
        92
        #else
        scaledAgeSize
        #endif
    }
    private var summaryFont: Font {
        #if os(tvOS)
        .system(size: 24)
        #else
        .body
        #endif
    }
}

private struct FamilyGuidanceHeaderIdentity: View {
    let title: String // l10n:content — media title supplied by the provider
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(titleFont).lineLimit(2)
            FamilyGuidanceBrand(compact: false)
                .font(brandFont)
                .foregroundStyle(palette.secondaryText)
        }
    }

    private var titleFont: Font {
        #if os(tvOS)
        .system(size: 30, weight: .semibold)
        #else
        .headline
        #endif
    }

    private var brandFont: Font {
        #if os(tvOS)
        .system(size: 18, weight: .semibold)
        #else
        .subheadline.weight(.semibold)
        #endif
    }
}

#if os(tvOS)
struct TVFamilyGuidanceReader: UIViewRepresentable {
    let text: String
    let onFocus: @MainActor (Bool) -> Void
    @Environment(\.themePalette) private var palette

    @MainActor
    final class Coordinator {
        var onFocus: @MainActor (Bool) -> Void
        init(onFocus: @escaping @MainActor (Bool) -> Void) { self.onFocus = onFocus }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onFocus: onFocus) }

    func makeUIView(context: Context) -> Reader {
        let view = Reader()
        view.onFocus = { [weak coordinator = context.coordinator] in coordinator?.onFocus($0) }
        view.backgroundColor = .clear
        // The enclosing card owns rounding; keep the scrolling text viewport rectangular.
        view.layer.cornerRadius = 0
        view.isSelectable = true
        view.isScrollEnabled = true
        view.isUserInteractionEnabled = context.environment.isEnabled
        view.textContainerInset = UIEdgeInsets(top: 0, left: 0, bottom: 8, right: 8)
        view.textContainer.lineFragmentPadding = 0
        view.accessibilityIdentifier = "family-guidance-reader"
        return view
    }

    func updateUIView(_ view: Reader, context: Context) {
        context.coordinator.onFocus = onFocus
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 16
        let content = NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: 26),
            .foregroundColor: UIColor(palette.primaryText),
            .paragraphStyle: style
        ])
        if view.attributedText?.isEqual(to: content) != true { view.attributedText = content }
        view.isUserInteractionEnabled = context.environment.isEnabled
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Reader, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    final class Reader: UITextView {
        var onFocus: (@MainActor (Bool) -> Void)?
        private var ownsFocus = false
        override var canBecomeFocused: Bool { true }

        private var isAtTop: Bool {
            contentOffset.y <= -adjustedContentInset.top + 1 / traitCollection.displayScale
        }

        override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
            let leavingReader = context.previouslyFocusedItem.map { $0 === self || self.contains($0) } == true
                && context.nextFocusedItem.map { $0 === self || self.contains($0) } != true
            let scrollsUp = context.focusHeading.contains(.up) && !isAtTop
            if leavingReader && (scrollsUp || context.focusHeading.contains(.down)) {
                return false
            }
            return super.shouldUpdateFocus(in: context)
        }

        // UITextView handles remote swipes; physical arrows need bounded page scrolling.
        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let vertical = presses.filter {
                $0.type == .downArrow || ($0.type == .upArrow && !isAtTop)
            }
            guard ownsFocus, let press = vertical.first else {
                super.pressesBegan(presses, with: event)
                return
            }
            let minimumY = -adjustedContentInset.top
            let maximumY = max(minimumY, contentSize.height - bounds.height + adjustedContentInset.bottom)
            let direction: CGFloat = press.type == .downArrow ? 1 : -1
            let nextY = min(maximumY, max(minimumY, contentOffset.y + direction * bounds.height * 0.75))
            setContentOffset(CGPoint(x: contentOffset.x, y: nextY), animated: true)
            let remaining = presses.subtracting(vertical)
            if !remaining.isEmpty { super.pressesBegan(remaining, with: event) }
        }

        override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in: context, with: coordinator)
            // UITextView can focus a paragraph item rather than a UIView.
            ownsFocus = context.nextFocusedItem.map { $0 === self || self.contains($0) } ?? false
            onFocus?(ownsFocus)
        }
    }
}
#endif

private struct FamilyGuidanceBrand: View {
    let compact: Bool

    var body: some View {
        HStack(spacing: 8) {
            FamilyGuidanceIcon(size: 32)
            Text(verbatim: compact ? "Common Sense" : "Common Sense Media")
        }
    }
}

struct FamilyGuidanceIcon: View {
    let size: CGFloat

    var body: some View {
        FamilyGuidanceMark(size: size, assets: .module)
    }
}
