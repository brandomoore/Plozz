#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct LiveTVGlassQuickMenu: View {
    let entries: [LiveTVGlassQuickMenuEntry]
    let headingWidth: CGFloat
    var layout: LiveTVGlassQuickMenuLayout?
    var caption: String?
    var maxHeight: CGFloat = .infinity
    var initialFocusID: String?
    let onSelect: (String) -> Void
    var onHold: ((String) -> Void)?
    var movingID: String?
    var onMoveRow: ((LiveTVFavoriteFilterState.Direction) -> Void)?
    var onEndMove: (() -> Void)?
    let onClose: () -> Void
    var query: Binding<String>?

    private static let holdDuration = 0.45
    private static let holdConsumedLifetime: Duration = .seconds(1)

    @FocusState private var focusedID: String?
    @State private var lastFocusedID: String?
    @State private var holdConsumed = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = self.layout ?? LiveTVGlassQuickMenuLayout(entries: entries, headingWidth: headingWidth, caption: caption)
        let height = layout.height(available: maxHeight)
        let scroll = layout.scrollOffset(focusedID: focusedID, height: height)
        let visibleEntries = layout.visibleEntries(scroll: scroll, height: height, focusedID: focusedID, movingID: movingID)
        ZStack(alignment: .topLeading) {
            if let divider = layout.dividerFrame {
                Rectangle()
                    .fill(.white.opacity(0.14))
                    .frame(width: divider.width, height: divider.height)
                    .offset(x: divider.minX, y: divider.minY)
            }
            if let captionFrame = layout.captionFrame {
                captionText(focusedTool: layout.entries.first { $0.id == focusedID && $0.kind == .tool })
                    .frame(width: captionFrame.width, height: captionFrame.height, alignment: .leading)
                    .offset(x: captionFrame.minX, y: captionFrame.minY)
            }
            ForEach(visibleEntries) { entry in
                if let frame = layout.frames[entry.id], entry.kind == .searchField, let query {
                    LiveTVGlassQuickMenuSearchField(
                        placeholder: entry.title, query: query, isFocused: focusedID == entry.id)
                        .focused($focusedID, equals: entry.id)
                        .disabled(movingID != nil)
                        .accessibilityIdentifier("live-tv-filter-search")
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                } else if let frame = layout.frames[entry.id], entry.kind != .searchField {
                    Button { select(entry.id) } label: {
                        LiveTVGlassQuickMenuLabel(
                            entry: entry, isMoving: entry.id == movingID, highlight: query?.wrappedValue ?? "")
                    }
                    .buttonStyle(LiveTVGlassButtonStyle())
                    .focusEffectDisabled()
                    .focused($focusedID, equals: entry.id)
                    .disabled(movingID != nil && entry.id != movingID)
                    .simultaneousGesture(
                        LongPressGesture(minimumDuration: Self.holdDuration).onEnded { _ in hold(entry.id) },
                        including: onHold == nil && movingID == nil ? .subviews : .all)
                    .accessibilityLabel(entry.title)
                    .accessibilityAddTraits(entry.isSelected ? .isSelected : [])
                    .accessibilityValue(entry.id == movingID ? Text("Moving") : Text(verbatim: entry.count ?? ""))
                    .accessibilityIdentifier("live-tv-filter-row-\(entry.id)")
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                }
            }
        }
        .offset(y: -scroll)
        .frame(width: layout.width, height: height, alignment: .topLeading)
        .clipped()
        .mask(alignment: .top) { fade(overflows: layout.contentHeight > height, scrolled: scroll > 0) }
        .liveTVGlassSurface(cornerRadius: LiveTVGlassQuickMenuLayout.cornerRadius)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: scroll)
        .focusSection()
        .onMoveCommand { direction in
            switch direction {
            case .left: if movingID != nil { onEndMove?() } else { onClose() }
            case .up: if movingID != nil { onMoveRow?(.up) }
            case .down: if movingID != nil { onMoveRow?(.down) }
            default: break
            }
        }
        .onExitCommand {
            TVBackConsumption.closePanel("quickMenu") {
                if movingID != nil {
                    onEndMove?()
                } else if let field = layout.searchFieldID, focusedID != field, scroll > 0 {
                    focusedID = field
                } else if let query, !query.wrappedValue.isEmpty {
                    query.wrappedValue = ""
                } else {
                    onClose()
                }
            }
        }
        .onAppear { focusedID = initialFocusID ?? layout.initialFocusID }
        .onDisappear { query?.wrappedValue = "" }
        .onChange(of: focusedID) { _, id in
            if let id { lastFocusedID = id }
        }
        .onChange(of: isEnabled) { _, enabled in
            guard enabled else { return }
            let exists = { (id: String?) in id.flatMap { id in entries.contains { $0.id == id } ? id : nil } }
            focusedID = exists(initialFocusID) ?? exists(lastFocusedID) ?? layout.initialFocusID
        }
    }

    private func select(_ id: String) {
        guard !holdConsumed else { return }
        if movingID != nil { onEndMove?() } else { onSelect(id) }
    }

    private func hold(_ id: String) {
        if movingID != nil {
            consumeHold()
            onEndMove?()
        } else if let onHold {
            consumeHold()
            onHold(id)
        }
    }

    private func consumeHold() {
        holdConsumed = true
        Task { @MainActor in
            try? await LiveTVTimer.sleep(for: Self.holdConsumedLifetime)
            holdConsumed = false
        }
    }

    @ViewBuilder
    private func fade(overflows: Bool, scrolled: Bool) -> some View {
        if overflows {
            VStack(spacing: 0) {
                if scrolled {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: LiveTVGlassListMetrics.bottomFade)
                }
                Rectangle().fill(.black)
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: LiveTVGlassListMetrics.bottomFade)
            }
        } else {
            Rectangle().fill(.black)
        }
    }

    @ViewBuilder
    private func captionText(focusedTool: LiveTVGlassQuickMenuEntry?) -> some View {
        if let focusedTool {
            Text(focusedTool.title)
                .font(PlozzTypography.font(size: LiveTVGlassQuickMenuLayout.captionFontSize, weight: .semibold))
                .tracking(-0.01 * LiveTVGlassQuickMenuLayout.captionFontSize)
                .foregroundStyle(.white)
                .lineLimit(1)
        } else if let caption {
            Text(caption)
                .font(PlozzTypography.font(size: LiveTVGlassQuickMenuLayout.captionFontSize, weight: .medium))
                .tracking(-0.01 * LiveTVGlassQuickMenuLayout.captionFontSize)
                .foregroundStyle(LiveTVGlassInk.menuSecondary)
                .lineLimit(1)
        }
    }
}

private struct LiveTVGlassQuickMenuSearchField: View {
    let placeholder: String
    @Binding var query: String
    let isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let fontSize: CGFloat = 28
    private static let glyphSize: CGFloat = (28 * 1.14).rounded()

    var body: some View {
        ZStack {
            TextField(text: $query) { Text(verbatim: placeholder) }
                .autocorrectionDisabled()
                .focusEffectDisabled()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(0.011)
            HStack(spacing: 16) {
                LiveTVGlassQuickMenuGlyphView(glyph: .search, size: Self.glyphSize)
                    .frame(width: (Self.fontSize * 1.14 * 1.2).rounded())
                Group {
                    if query.isEmpty {
                        Text(verbatim: placeholder)
                            .foregroundStyle(isFocused ? Color.black.opacity(0.45) : LiveTVGlassInk.menuTertiary)
                    } else {
                        Text(verbatim: query)
                    }
                }
                .font(PlozzTypography.font(size: Self.fontSize, weight: .medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "mic")
                    .font(PlozzTypography.font(size: 24, weight: .medium))
                    .opacity(isFocused ? 0.55 : 0.5)
                    .frame(width: 28)
            }
            .foregroundStyle(isFocused ? LiveTVGlassInk.menuFocusedInk : .white)
            .padding(.horizontal, LiveTVGlassQuickMenuLayout.rowInset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: (Self.fontSize * 0.6).rounded(), style: .continuous)
                .fill(isFocused ? LiveTVGlassInk.menuFocusedFill : .clear)
                .shadow(color: .black.opacity(isFocused ? 0.45 : 0), radius: 15, x: 0, y: 12)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
    }
}

private struct LiveTVGlassQuickMenuLabel: View {
    let entry: LiveTVGlassQuickMenuEntry
    var isMoving = false
    var highlight = ""
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var wiggles = false

    private static let largeFontSize: CGFloat = 31
    private static let rowFontSize: CGFloat = 28
    private static let accessorySize: CGFloat = 28

    var body: some View {
        Group {
            if entry.kind == .tool { toolBody } else { rowBody }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
        .overlay { movingOutline }
        .rotationEffect(.degrees(isMoving && !reduceMotion ? (wiggles ? 0.9 : -0.9) : 0))
        .animation(isMoving && !reduceMotion ? .easeInOut(duration: 0.12).repeatForever(autoreverses: true) : nil, value: wiggles)
        .onChange(of: isMoving, initial: true) { _, moving in wiggles = moving }
    }

    @ViewBuilder
    private var movingOutline: some View {
        if isMoving {
            RoundedRectangle(cornerRadius: (fontSize * 0.6).rounded(), style: .continuous)
                .strokeBorder(Color.white.opacity(reduceMotion ? 0.95 : 0.6), lineWidth: reduceMotion ? 4 : 2)
        }
    }

    private var isLarge: Bool { entry.kind != .facet }

    static func marked(_ title: String, highlight: String) -> AttributedString {
        var text = AttributedString(title)
        let words = highlight.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty,
              let range = text.range(of: words, options: [.caseInsensitive, .diacriticInsensitive]) else { return text }
        text[range].inlinePresentationIntent = .stronglyEmphasized
        text[range].underlineStyle = .single
        return text
    }
    private var leadsWithGlyph: Bool { entry.kind == .newFilter || entry.kind == .setUpMyChannels || entry.kind == .search }
    private var fontSize: CGFloat { isLarge ? Self.largeFontSize : Self.rowFontSize }
    private var ink: Color { isFocused ? LiveTVGlassInk.menuFocusedInk : .white }
    private var accessoryInk: Color { isFocused ? Color.black.opacity(0.55) : LiveTVGlassInk.menuTertiary }

    private var toolBody: some View {
        LiveTVGlassQuickMenuGlyphView(glyph: entry.glyph ?? .search, size: LiveTVGlassQuickMenuLayout.toolFontSize)
            .foregroundStyle(isFocused ? LiveTVGlassInk.menuFocusedInk : Color.white.opacity(0.88))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Circle().fill(isFocused ? LiveTVGlassInk.focusedFill : .clear))
            .shadow(color: .black.opacity(isFocused ? 0.5 : 0), radius: 17, x: 0, y: 12)
    }

    private var rowBody: some View {
        HStack(spacing: 16) {
            if !isLarge || leadsWithGlyph, let glyph = entry.glyph {
                LiveTVGlassQuickMenuGlyphView(glyph: glyph, size: (Self.rowFontSize * 1.14).rounded())
                    .foregroundStyle(ink)
                    .frame(width: (Self.rowFontSize * 1.14 * 1.2).rounded())
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(Self.marked(entry.title, highlight: highlight))
                    .font(PlozzTypography.font(size: fontSize, weight: isFocused ? .semibold : (isLarge ? .semibold : .medium)))
                    .foregroundStyle(isLarge || isFocused ? ink : ink.opacity(0.92))
                    .lineLimit(1)
                    .layoutPriority(0)
                if let count = entry.count {
                    let total = isFocused ? entry.countWithTotal : nil
                    (total.map { Text($0) } ?? Text(verbatim: count))
                        .font(PlozzTypography.font(size: (fontSize * 0.8).rounded(), weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(isFocused ? Color.black.opacity(0.5) : LiveTVGlassInk.menuCount)
                        .fixedSize()
                        .layoutPriority(1)
                }
                Spacer(minLength: 0)
            }
            .tracking(-0.01 * fontSize)
            accessory.frame(width: Self.accessorySize)
        }
        .padding(.horizontal, LiveTVGlassQuickMenuLayout.rowInset)
        .frame(maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: (fontSize * 0.6).rounded(), style: .continuous)
                .fill(isFocused ? LiveTVGlassInk.menuFocusedFill : .clear)
                .shadow(color: .black.opacity(isFocused ? 0.45 : 0), radius: 15, x: 0, y: 12)
        }
    }

    @ViewBuilder
    private var accessory: some View {
        if entry.isSelected {
            LiveTVGlassQuickMenuMark(kind: .check, size: 25)
                .foregroundStyle(isFocused ? LiveTVGlassInk.focusedCheck : LiveTVGlassInk.selectedCheck)
        } else if entry.kind == .facet {
            LiveTVGlassQuickMenuMark(kind: .chevron, size: 21).foregroundStyle(accessoryInk)
        } else if !leadsWithGlyph, let glyph = entry.glyph {
            LiveTVGlassQuickMenuGlyphView(glyph: glyph, size: 25).foregroundStyle(isFocused ? Color.black.opacity(0.55) : .white)
        }
    }
}

struct LiveTVGlassQuickMenuGlyphView: View {
    let glyph: LiveTVGlassQuickMenuGlyph
    let size: CGFloat

    var body: some View {
        LiveTVGlassMockupShape(glyph: glyph)
            .stroke(style: StrokeStyle(lineWidth: size * 1.9 / 24, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
    }
}

struct LiveTVGlassQuickMenuMark: View {
    enum Kind { case check, chevron }
    let kind: Kind
    let size: CGFloat

    var body: some View {
        LiveTVGlassMockupShape(glyph: kind == .check ? .check : .chevron)
            .stroke(style: StrokeStyle(lineWidth: size * 1.9 / 24, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
    }
}

struct LiveTVGlassMockupShape: Shape {
    let glyph: LiveTVGlassQuickMenuGlyph

    func path(in rect: CGRect) -> Path {
        let k = rect.width / 24
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
        var path = Path()
        switch glyph {
        case .search:
            path.addEllipse(in: CGRect(x: 4 * k, y: 4 * k, width: 13 * k, height: 13 * k))
            path.move(to: point(15.5, 15.5)); path.addLine(to: point(20, 20))
        case .plus:
            path.move(to: point(12, 5)); path.addLine(to: point(12, 19))
            path.move(to: point(5, 12)); path.addLine(to: point(19, 12))
        case .check:
            path.move(to: point(5, 12.5)); path.addLine(to: point(9.5, 17)); path.addLine(to: point(19, 7.5))
        case .play:
            path.move(to: point(7.2, 4.6)); path.addLine(to: point(7.2, 19.4)); path.addLine(to: point(19.2, 12)); path.closeSubpath()
        case .star:
            let pts: [(CGFloat, CGFloat)] = [(12, 3.8), (14.5, 9), (20.1, 9.7), (16, 13.6), (17, 19.2), (12, 16.5), (7, 19.2), (8, 13.6), (3.9, 9.7), (9.5, 9)]
            path.move(to: point(pts[0].0, pts[0].1))
            for q in pts.dropFirst() { path.addLine(to: point(q.0, q.1)) }
            path.closeSubpath()
        case .chevron:
            path.move(to: point(10, 6)); path.addLine(to: point(16, 12)); path.addLine(to: point(10, 18))
        case .multiview:
            path.addRoundedRect(in: CGRect(x: 3 * k, y: 4.5 * k, width: 18 * k, height: 15 * k), cornerSize: CGSize(width: 3 * k, height: 3 * k))
            path.move(to: point(12, 4.5)); path.addLine(to: point(12, 19.5))
            path.move(to: point(3, 12)); path.addLine(to: point(21, 12))
        case .sliders:
            for (x0, x1, y) in [(4.0, 13.0, 7.0), (17.0, 20.0, 7.0), (4.0, 7.0, 17.0), (11.0, 20.0, 17.0)] {
                path.move(to: point(x0, y)); path.addLine(to: point(x1, y))
            }
            for (x, y) in [(15.0, 7.0), (9.0, 17.0)] {
                path.addEllipse(in: CGRect(x: (x - 2) * k, y: (y - 2) * k, width: 4 * k, height: 4 * k))
            }
        case .pencil:
            path.move(to: point(15.2, 5.2)); path.addLine(to: point(18.8, 8.8))
            path.move(to: point(4.5, 19.5)); path.addLine(to: point(5.5, 15.2)); path.addLine(to: point(16.3, 4.4))
            path.addCurve(to: point(18.6, 4.4), control1: point(17.0, 3.7), control2: point(17.9, 3.7))
            path.addLine(to: point(19.6, 5.4))
            path.addCurve(to: point(19.6, 7.7), control1: point(20.3, 6.1), control2: point(20.3, 7.0))
            path.addLine(to: point(8.8, 18.5))
            path.closeSubpath()
        }
        return path
    }
}

#Preview("Quick menu") {
    LiveTVGlassQuickMenu(
        entries: LiveTVGlassQuickMenuFixture.mockup,
        headingWidth: 300,
        caption: "Updated 6:41 PM",
        onSelect: { _ in },
        onClose: {}
    )
    .padding(80)
    .background(Color.black)
}

enum LiveTVGlassQuickMenuFixture {
    static let tools: [LiveTVGlassQuickMenuEntry] = [
        .init(id: "search", kind: .tool, title: "Search", glyph: .search),
        .init(id: "multiview", kind: .tool, title: "Multiview", glyph: .multiview),
        .init(id: "manage", kind: .tool, title: "Set Up My Channels", glyph: .sliders)
    ]
    static let mockup: [LiveTVGlassQuickMenuEntry] = [
        .init(id: "all", kind: .myChannels, title: "My Channels", count: "16.3k"),
        .init(id: "filter:canada", kind: .favoriteFilter, title: "Canada", count: "7", isSelected: true),
        .init(id: "filter:sports", kind: .favoriteFilter, title: "Sports · 4K", count: "5"),
        .init(id: "editFilters", kind: .facet, title: "Edit Smart Guides", glyph: .pencil)
    ] + tools
}
#endif
