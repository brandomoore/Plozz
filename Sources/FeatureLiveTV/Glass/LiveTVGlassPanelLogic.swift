#if os(tvOS)
import CoreGraphics
import CoreText
import CoreUI
import FeatureLiveTVCore
import Foundation
import UIKit

struct LiveTVGlassRow: Identifiable, Equatable {
    let id: String
    var title: String
    var count: String?
    var value: String?
    var isSelected = false
    var icon: String?
    var isFacet = false
}

enum LiveTVGlassListItem: Identifiable, Equatable {
    case row(LiveTVGlassRow)
    case spacer(CGFloat)
    case gap(id: String)
    case divider(id: String)
    case label(String)
    case footer(String)
    case title(id: String, text: String)

    var id: String {
        switch self {
        case let .row(row): row.id
        case let .spacer(height): "spacer-\(height)"
        case let .gap(id): "gap-\(id)"
        case let .divider(id): "divider-\(id)"
        case let .label(text): "label-\(text)"
        case .footer: "footer"
        case let .title(id, _): "title-\(id)"
        }
    }

    var isFocusable: Bool {
        switch self {
        case .row, .title: true
        case .spacer, .gap, .divider, .label, .footer: false
        }
    }
}

struct LiveTVGlassListMetrics: Equatable {
    var width: CGFloat
    var padding: CGFloat
    var rowHeight: CGFloat
    var labelHeight: CGFloat
    var fontSize: CGFloat
    var cornerRadius: CGFloat
    var maxHeight: CGFloat

    static let gapHeight: CGFloat = 18
    static let dividerHeight: CGFloat = 25
    static let bottomFade: CGFloat = 80

    static let contextMenu = LiveTVGlassListMetrics(
        width: 500, padding: 14, rowHeight: 62, labelHeight: 52,
        fontSize: 28, cornerRadius: 34, maxHeight: 1080
    )

    func height(of item: LiveTVGlassListItem) -> CGFloat {
        switch item {
        case .row, .title: rowHeight
        case let .spacer(height): height
        case .gap: Self.gapHeight
        case .divider: Self.dividerHeight
        case .label, .footer: labelHeight
        }
    }

    func contentHeight(of items: [LiveTVGlassListItem]) -> CGFloat {
        items.reduce(0) { $0 + height(of: $1) }
    }

    func panelHeight(for items: [LiveTVGlassListItem]) -> CGFloat {
        min(maxHeight, contentHeight(of: items) + 2 * padding)
    }

    func scrollOffset(items: [LiveTVGlassListItem], focusedID: String?) -> CGFloat {
        let visible = panelHeight(for: items) - 2 * padding
        let total = contentHeight(of: items)
        guard total > visible, let focusedID else { return 0 }
        var top: CGFloat = 0
        for item in items {
            let h = height(of: item)
            if item.id == focusedID {
                let wanted = top + h + rowHeight * 2 - visible
                return min(max(wanted, 0), total - visible)
            }
            top += h
        }
        return 0
    }
}

enum LiveTVGlassQuickMenuKind: Equatable {
    case searchField
    case favoriteFilter
    case newFilter
    case setUpMyChannels
    case search
    case myChannels
    case facet
    case tool
}

enum LiveTVGlassQuickMenuGlyph: Equatable {
    case search, multiview, sliders, pencil, plus
    case check, chevron
    case play, star
}

struct LiveTVGlassQuickMenuEntry: Identifiable, Equatable {
    let id: String
    var kind: LiveTVGlassQuickMenuKind
    var title: String
    var count: String?
    var focusedTotal: String?
    var isSelected = false
    var glyph: LiveTVGlassQuickMenuGlyph?

    static func myChannels(
        id: String, title: String, count: Int, mergedTotal: Int, showsTotal: Bool, isSelected: Bool
    ) -> LiveTVGlassQuickMenuEntry {
        LiveTVGlassQuickMenuEntry(
            id: id, kind: .myChannels, title: title, count: LiveTVGlassFormatting.shortCount(count),
            focusedTotal: showsTotal && count < mergedTotal ? LiveTVGlassFormatting.shortCount(mergedTotal) : nil,
            isSelected: isSelected)
    }

    var countWithTotal: LocalizedStringResource? {
        guard let count, let focusedTotal else { return nil }
        return "\(count) of \(focusedTotal)"
    }

    func countText(isFocused: Bool) -> String? {
        guard isFocused, let countWithTotal else { return count }
        return LiveTVDisplayText.resolve(countWithTotal, locale: .current)
    }
}

enum LiveTVGlassQuickMenuCaption {
    static func updated(
        _ date: Date?, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current,
        timeZone: TimeZone? = nil
    ) -> String? {
        guard let date else { return nil }
        let resolvedTimeZone = timeZone ?? calendar.timeZone
        var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: resolvedTimeZone)
        if !calendar.isDate(date, inSameDayAs: now) {
            style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, calendar: calendar, timeZone: resolvedTimeZone)
        }
        let text = date.formatted(style)
        return LiveTVDisplayText.resolve("Updated \(text)", locale: locale)
    }
}

enum LiveTVGlassTextMeasure {
    static func width(_ text: String, size: CGFloat, bold: Bool) -> CGFloat {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let font = bold ? (CTFontCreateCopyWithSymbolicTraits(base, size, nil, .boldTrait, .boldTrait) ?? base) : base
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]) as CFAttributedString)
        return CTLineGetTypographicBounds(line, nil, nil, nil).rounded(.up)
    }

    static func width(_ text: String, size: CGFloat, weight: UIFont.Weight) -> CGFloat {
        let font = UIFont.systemFont(ofSize: size, weight: weight) as CTFont
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]) as CFAttributedString)
        return CTLineGetTypographicBounds(line, nil, nil, nil).rounded(.up)
    }
}

struct LiveTVGlassQuickMenuLayout: Equatable {
    static let minWidth: CGFloat = 520
    static let padding: CGFloat = 14
    static let cornerRadius: CGFloat = 45
    static let largeRowHeight: CGFloat = 70
    static let rowHeight: CGFloat = 62
    static let dividerHeight: CGFloat = 25
    static let toolsRowHeight: CGFloat = 74
    static let rowInset: CGFloat = 24
    static let toolSize: CGFloat = 60
    static let toolPitch: CGFloat = 70
    static let toolFontSize: CGFloat = 32
    static let firstToolAllowance: CGFloat = 19
    static let captionFontSize: CGFloat = 24
    static let bottomMargin: CGFloat = 30
    static let searchFieldGap: CGFloat = 8

    let width: CGFloat
    let contentHeight: CGFloat
    let frames: [String: CGRect]
    let captionFrame: CGRect?
    let dividerFrame: CGRect?
    let entries: [LiveTVGlassQuickMenuEntry]
    let anchorID: String?

    init(entries supplied: [LiveTVGlassQuickMenuEntry], headingWidth: CGFloat, caption: String? = nil) {
        let pad = Self.padding
        var frames: [String: CGRect] = [:]
        var order: [LiveTVGlassQuickMenuEntry] = []
        var y = pad

        func row(_ entry: LiveTVGlassQuickMenuEntry, height: CGFloat, width: CGFloat) {
            frames[entry.id] = CGRect(x: pad, y: y, width: width, height: height)
            order.append(entry)
            y += height
        }
        let actions = supplied.filter { $0.kind == .newFilter || $0.kind == .setUpMyChannels || $0.kind == .search }
        let tools = supplied.filter { $0.kind == .tool }

        let captionWidth = ([caption].compactMap { $0 }.map { LiveTVGlassTextMeasure.width($0, size: Self.captionFontSize, bold: false) }
            + tools.map { LiveTVGlassTextMeasure.width($0.title, size: Self.captionFontSize, bold: true) }).max() ?? 0
        let toolsWidth = 2 * pad + 2 * Self.rowInset + Self.firstToolAllowance + CGFloat(tools.count) * Self.toolPitch + 8 + captionWidth
        let width = tools.isEmpty ? max(Self.minWidth, headingWidth + 2 * pad) : max(Self.minWidth, headingWidth + 2 * pad, toolsWidth.rounded(.up))
        let inner = width - 2 * pad

        for entry in supplied where entry.kind == .searchField {
            row(entry, height: Self.largeRowHeight, width: inner)
            y += Self.searchFieldGap
        }
        for entry in supplied where entry.kind == .myChannels { row(entry, height: Self.largeRowHeight, width: inner) }
        for entry in supplied where entry.kind == .favoriteFilter { row(entry, height: Self.largeRowHeight, width: inner) }
        for entry in supplied where entry.kind == .facet { row(entry, height: Self.rowHeight, width: inner) }

        var captionFrame: CGRect?
        var dividerFrame: CGRect?
        if !actions.isEmpty || !tools.isEmpty {
            dividerFrame = CGRect(
                x: pad + Self.rowInset, y: y + (Self.dividerHeight / 2).rounded(), width: inner - 2 * Self.rowInset, height: 1)
            y += Self.dividerHeight
        }
        for entry in actions { row(entry, height: Self.largeRowHeight, width: inner) }
        if !tools.isEmpty {
            let iconColumn = (Self.toolFontSize * 1.2).rounded()
            let firstX = pad + Self.rowInset + (iconColumn / 2 - Self.toolSize / 2).rounded()
            let top = y + ((Self.toolsRowHeight - Self.toolSize) / 2).rounded()
            for (index, entry) in tools.enumerated() {
                frames[entry.id] = CGRect(
                    x: firstX + CGFloat(index) * Self.toolPitch, y: top, width: Self.toolSize, height: Self.toolSize)
                order.append(entry)
            }
            let captionX = firstX + CGFloat(tools.count) * Self.toolPitch + 8
            captionFrame = CGRect(
                x: captionX, y: y, width: max(0, pad + inner - Self.rowInset - captionX), height: Self.toolsRowHeight)
            y += Self.toolsRowHeight
        }

        self.width = width
        self.contentHeight = y + pad
        self.frames = frames
        self.captionFrame = captionFrame
        self.dividerFrame = dividerFrame
        self.entries = order
        self.anchorID = order.first { $0.isSelected && $0.kind != .tool && $0.kind != .facet }?.id
            ?? order.first { $0.kind != .tool && $0.kind != .searchField }?.id
    }

    func height(available: CGFloat) -> CGFloat { min(contentHeight, max(available, 0)) }

    func top(headingCenter: CGFloat) -> CGFloat {
        guard let id = anchorID, let frame = frames[id] else { return max(24, headingCenter - Self.padding - Self.largeRowHeight / 2) }
        return max(24, (headingCenter - frame.midY).rounded())
    }

    func scrollOffset(focusedID: String?, height: CGFloat) -> CGFloat {
        guard contentHeight > height, let focusedID, let frame = frames[focusedID] else { return 0 }
        let wanted = frame.maxY + Self.rowHeight * 2 - (height - Self.padding)
        return min(max(wanted, 0), contentHeight - height)
    }

    func visibleEntries(
        scroll: CGFloat, height: CGFloat, focusedID: String?, movingID: String?, bufferRows: Int = 6
    ) -> [LiveTVGlassQuickMenuEntry] {
        guard entries.count > bufferRows * 2 + 16 else { return entries }
        let buffer = CGFloat(bufferRows) * Self.largeRowHeight
        let minY = scroll - buffer
        let maxY = scroll + height + buffer
        return entries.filter { entry in
            if entry.id == focusedID || entry.id == movingID || entry.kind == .searchField { return true }
            guard let frame = frames[entry.id] else { return false }
            return frame.maxY >= minY && frame.minY <= maxY
        }
    }

    var initialFocusID: String? {
        entries.first(where: \.isSelected)?.id ?? entries.first { $0.kind != .searchField }?.id ?? entries.first?.id
    }

    var searchFieldID: String? { entries.first { $0.kind == .searchField }?.id }

    static func headingWidth(title: String, count: String = "") -> CGFloat {
        let name = LiveTVGlassTextMeasure.width(title, size: PrototypeGlassHeading.fontSize, weight: .bold)
        let countWidth = count.isEmpty ? 0 : PrototypeGlassHeading.countGap
            + LiveTVGlassTextMeasure.width(count, size: PrototypeGlassHeading.countFontSize, weight: .medium)
        return (2 * PrototypeGlassHeading.horizontalPadding + name + countWidth
            + PrototypeGlassHeading.chevronGap + PrototypeGlassHeading.chevronSize).rounded(.up)
    }
}

struct LiveTVGlassContextEntry: Identifiable, Equatable {
    let id: String
    var titleResource: LocalizedStringResource
    var icon: String
    var isDestructive: Bool

    init(id: String, title: LocalizedStringResource, icon: String, isDestructive: Bool = false) {
        self.id = id
        titleResource = title
        self.icon = icon
        self.isDestructive = isDestructive
    }

    var title: String { LiveTVDisplayText.resolve(titleResource, locale: .current) }
}

struct LiveTVGlassUpcomingProgram: Identifiable, Equatable {
    let id: String
    var title: String
    var timeText: String
    var startsTomorrow: Bool
}

enum LiveTVGlassUpcomingRow: Identifiable, Equatable {
    case separator
    case program(LiveTVGlassUpcomingProgram)

    var id: String {
        switch self {
        case .separator: "separator"
        case let .program(program): program.id
        }
    }
}

enum LiveTVGlassChannelPanelLayout {
    static let width: CGFloat = 600
    static let padding: CGFloat = 56
    static let cornerRadius: CGFloat = 48
    static let trailingMargin: CGFloat = 40
    static let topMargin: CGFloat = 40
    static let maxUpcoming = 6
    static let upcomingRowHeight: CGFloat = 54
    static let separatorHeight: CGFloat = 42
    static let labelHeight: CGFloat = 42
    static let sectionSpacing: CGFloat = 30

    static func originX(canvasWidth: CGFloat, layout: LiveTVGlassLayout = .hd1080) -> CGFloat {
        canvasWidth - layout.panelMargin - layout.panelWidth
    }
    static func unitWidth(_ layout: LiveTVGlassLayout) -> CGFloat { layout.panelWidth / layout.uiScale }
    static func contentWidth(_ layout: LiveTVGlassLayout) -> CGFloat { unitWidth(layout) - 2 * padding }
    static func maxHeight(canvasHeight: CGFloat, layout: LiveTVGlassLayout = .hd1080) -> CGFloat {
        (canvasHeight - 2 * layout.panelMargin) / layout.uiScale
    }

    struct Content: Equatable {
        var hasMatchupCard = false
        var hasProviders = false
        var hasTags = false
        var isEvent = false
        var hasEventService = false
        var titleLines = 0
        var descriptionLines = 0
        var hasReplayActions = false
        var hasProgram: Bool { titleLines > 0 }
    }

    static let titleLineHeight: CGFloat = 58
    static let descriptionLineHeight: CGFloat = 39
    static let maxTitleLines = 4
    static func titleLineLimit(isEvent: Bool) -> Int { maxTitleLines }
    static let maxDescriptionLines = 3
    static let titleFontSize: CGFloat = 52
    static let descriptionFontSize: CGFloat = 29

    static func reservedHeight(_ content: Content) -> CGFloat {
        let logo: CGFloat = content.hasMatchupCard ? 259 : 124
        var header: CGFloat = logo + 16 + 34 + (content.hasTags ? 12 + 30 : 0) + (content.hasProviders ? 8 + 28 : 0) + 44
        if content.isEvent && !content.hasMatchupCard {
            header = (content.hasEventService ? 44 : 0) + (content.hasProviders ? 8 + 28 : 0) + (content.hasEventService ? 44 : 0)
        }
        let now: CGFloat
        if content.hasProgram {
            let description = content.descriptionLines > 0
                ? 24 + CGFloat(min(content.descriptionLines, maxDescriptionLines)) * descriptionLineHeight : 0
            now = CGFloat(min(content.titleLines, titleLineLimit(isEvent: content.isEvent))) * titleLineHeight + 16 + 35 + description
        } else {
            now = 35
        }
        let actions: CGFloat = 40 + 60 + (content.hasReplayActions ? 16 + 60 : 0)
        return header + now + actions
    }

    static func upcomingRoom(canvasHeight: CGFloat, content: Content, layout: LiveTVGlassLayout = .hd1080) -> CGFloat {
        maxHeight(canvasHeight: canvasHeight, layout: layout) - 2 * padding - reservedHeight(content) - sectionSpacing - labelHeight
    }

    static func content(
        title: String?, description: String?, hasMatchupCard: Bool, hasProviders: Bool, hasTags: Bool,
        isEvent: Bool = false, hasEventService: Bool = false, hasReplayActions: Bool = false, layout: LiveTVGlassLayout = .hd1080
    ) -> Content {
        let width = contentWidth(layout)
        return Content(
            hasMatchupCard: hasMatchupCard, hasProviders: hasProviders, hasTags: hasTags,
            isEvent: isEvent, hasEventService: hasEventService,
            titleLines: title.map { lineCount($0, fontSize: titleFontSize, bold: true, width: width, limit: titleLineLimit(isEvent: isEvent)) } ?? 0,
            descriptionLines: description.flatMap { $0.isEmpty ? nil : $0 }
                .map { lineCount($0, fontSize: descriptionFontSize, bold: false, width: width, limit: maxDescriptionLines) } ?? 0,
            hasReplayActions: hasReplayActions)
    }

    static func lineCount(_ text: String, fontSize: CGFloat, bold: Bool, width: CGFloat = width - 2 * padding, limit: Int) -> Int {
        guard !text.isEmpty else { return 1 }
        let base = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let attributed = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): base])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed as CFAttributedString)
        let length = attributed.length
        var start = 0, lines = 0
        while start < length, lines < limit {
            let count = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
            if count <= 0 { break }
            start += count
            lines += 1
        }
        return max(lines, 1)
    }

    static func headlineAndLater<Program>(current: Program?, next: [Program]) -> (headline: Program?, later: [Program]) {
        if let current { return (current, next) }
        return (next.first, Array(next.dropFirst()))
    }

    static func mergingConsecutiveTitles(_ programs: [LiveTVGlassUpcomingProgram]) -> [LiveTVGlassUpcomingProgram] {
        var merged: [LiveTVGlassUpcomingProgram] = []
        for program in programs {
            if let last = merged.last, last.title.caseInsensitiveCompare(program.title) == .orderedSame { continue }
            merged.append(program)
        }
        return merged
    }

    static func upcomingRows(
        _ programs: [LiveTVGlassUpcomingProgram],
        room: CGFloat
    ) -> [LiveTVGlassUpcomingRow] {
        var rows: [LiveTVGlassUpcomingRow] = []
        var used: CGFloat = 0
        var separated = false
        for program in programs.prefix(maxUpcoming) {
            var cost = upcomingRowHeight
            let needsSeparator = program.startsTomorrow && !separated
            if needsSeparator { cost += separatorHeight }
            guard used + cost <= room else { break }
            if needsSeparator {
                rows.append(.separator)
                separated = true
            }
            rows.append(.program(program))
            used += cost
        }
        return rows
    }
}

enum LiveTVGlassPanelLeftPress {
    enum Stop: Equatable, Sendable {
        case firstControl
        case upcomingRow
    }

    static func closesPanel(startingAt stop: Stop?) -> Bool {
        switch stop {
        case .firstControl, .upcomingRow: true
        case nil: false
        }
    }

    static func stop(forFocusedFrame focused: CGRect, among stops: [(stop: Stop, frame: CGRect)]) -> Stop? {
        guard !focused.isNull, !focused.isInfinite, !focused.isEmpty else { return nil }
        let centre = CGPoint(x: focused.midX, y: focused.midY)
        return stops.first { $0.frame.contains(centre) }?.stop
    }
}
#endif
