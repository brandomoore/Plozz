#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit

struct PrototypeGuideGlassPlateModel: Equatable {
    var mark: LiveTVGuideStationMarkRead
    var qualityBadge: String?
    var isLightTheme: Bool
}

struct PrototypeGuideGlassRowModel: Equatable {
    let row: LiveTVGuideRowID
    let channel: LiveTVChannel
    let programs: [LiveTVProgram]
    let slots: [LiveTVGuideSlot]
    let start: Date
    let span: TimeInterval
    let now: Date
    let width: CGFloat
    let rowHeight: CGFloat
    let fontSize: CGFloat
    let favorite: Bool
    let playing: Bool
    let gapState: LiveTVGuideGapState?
    let selectionAction: LocalizedStringResource?
    let selectionMarked: Bool
    let offersReminders: Bool
    let reminders: Set<String>
    var searchMatches: Set<String> = []
    var dimsUnmatched = false
    var channelMatches = false
    let gatesFocus: Bool
    let returnTarget: LiveTVGuideFocusTarget?
    let plate: PrototypeGuideGlassPlateModel
    let animatesBars: Bool
    let isRightToLeft: Bool
    let isEnabled: Bool
    let locale: Locale
    let timeZone: TimeZone
    let calendar: Calendar
    var titleLines = 1
    var touchSelection: LiveTVGuideFocusTarget?
    var plateContentHeight: CGFloat?
    var pureBlackTheme = false

    var section: LiveTVGuideSection { row.section }
    var stationWidth: CGFloat { LiveTVLayout.stationWidth(for: width) }
    var timelineWidth: CGFloat { LiveTVLayout.timelineWidth(for: width) }
    var viewportSeconds: TimeInterval { LiveTVLayout.viewportSeconds(for: width) }
    var isEventSlot: Bool { channel.eventSlot != nil }
    var isIdleEvent: Bool { channel.eventSlot?.isIdle == true }
    var isAwaitingListings: Bool { !isIdleEvent && (gapState == .loading || gapState == .unrequested) }

    func x(_ date: Date) -> CGFloat {
        guard viewportSeconds > 0 else { return 0 }
        return timelineWidth * CGFloat(date.timeIntervalSince(start) / viewportSeconds)
    }

    var currentLibraryItem: LibraryChannelItem? {
        guard channel.source == .plozz else { return nil }
        return programs.first { $0.start <= now && now < $0.end }?.libraryItem
    }

    var defaultTarget: LiveTVGuideFocusTarget {
        guard !programs.isEmpty else { return .channelContent(channel.id, section: section) }
        let slot = slots.first { $0.start <= now && now < $0.end } ?? slots.first
        if let program = slot?.program {
            return .program(channelID: channel.id, programID: program.id, section: section)
        }
        if let slot, LiveTVGuideRow.drawsGapCell(isEventSlot: isEventSlot) {
            return .channelContent(channel.id, slotID: slot.id, section: section)
        }
        return .channel(channel.id, section: section)
    }

    func text(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = locale
        return String(localized: resource) // l10n:content — UIKit guide rows follow the app locale
    }

    func time(_ date: Date) -> String {
        var style = Date.FormatStyle.dateTime.hour().minute()
        style.locale = locale
        style.timeZone = timeZone
        style.calendar = calendar
        return date.formatted(style)
    }

    func drawsSame(as other: PrototypeGuideGlassRowModel?) -> Bool {
        guard let other else { return false }
        return row == other.row && channel == other.channel && programs == other.programs && slots == other.slots
            && start == other.start && span == other.span && now == other.now && width == other.width
            && rowHeight == other.rowHeight && fontSize == other.fontSize && favorite == other.favorite
            && playing == other.playing && gapState == other.gapState && selectionAction == other.selectionAction
            && selectionMarked == other.selectionMarked && offersReminders == other.offersReminders
            && reminders == other.reminders && searchMatches == other.searchMatches
            && dimsUnmatched == other.dimsUnmatched && channelMatches == other.channelMatches && plate == other.plate && animatesBars == other.animatesBars
            && isRightToLeft == other.isRightToLeft && locale == other.locale && timeZone == other.timeZone
            && calendar == other.calendar && titleLines == other.titleLines
            && plateContentHeight == other.plateContentHeight && pureBlackTheme == other.pureBlackTheme
    }
}

struct PrototypeGuideGlassRowInput {
    let model: PrototypeGuideGlassRowModel
    let actions: PrototypeGuideGlassRowActions
}

struct PrototypeGuideGlassRowActions {
    var tune: () -> Void = {}
    var details: (LiveTVProgram) -> Void = { _ in }
    var replay: ((LiveTVProgram) -> Void)?
    var controls: () -> Void = {}
    var top: () -> Void = {}
    var goToNow: () -> Void = {}
    var sources: () -> Void = {}
    var guideTime: () -> Void = {}
    var toggleFavorite: () -> Void = {}
    var renameChannel: (() -> Void)?
    var changeLogo: (() -> Void)?
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    var selectForPreview: (() -> Void)?
    var onChannelSelect: (() -> Void)?
    var onProgramRemind: ((LiveTVProgram) -> Void)?
    var addToMultiview: (() -> Void)?
    var channelDetails: (() -> Void)?
    var logoModel: LiveTVModel?
}

@MainActor
protocol PrototypeGuideGlassRowDelegate: AnyObject {
    func glassRow(_ row: PrototypeGuideGlassRow, focusChanged target: LiveTVGuideFocusTarget, isFocused: Bool)
    var glassRowDefersFocusLook: Bool { get }
}

@MainActor
protocol PrototypeGuideGlassControl: UIView {
    var target: LiveTVGuideFocusTarget? { get }
    func refreshFocusLook()
}

@MainActor
final class PrototypeGuideGlassRow {
    weak var delegate: PrototypeGuideGlassRowDelegate?
    var actions = PrototypeGuideGlassRowActions()
    private(set) var model: PrototypeGuideGlassRowModel?
    let stationary = PrototypeGuideGlassPlane()
    let programmes = PrototypeGuideGlassPlane()
    let plate = PrototypeGuideGlassPlate()
    private var wholeRow: PrototypeGuideGlassCell?
    private var shown: [String: PrototypeGuideGlassCell] = [:]
    private var pool: [PrototypeGuideGlassCell] = []
    private var window: Range<CGFloat>?
    private(set) var offset: CGFloat = 0
    private var inkedCells: [PrototypeGuideGlassCell] = []
    var hasInk: Bool { !inkedCells.isEmpty }
    #if DEBUG
    var programmeAppeared: ((LiveTVProgram) -> Void)?
    #endif

    init() {
        plate.row = self
        stationary.addSubview(plate)
    }

    var isLive = true

    func apply(_ model: PrototypeGuideGlassRowModel, actions: PrototypeGuideGlassRowActions) {
        self.actions = actions
        let rowChanged = model.row != self.model?.row
        let redraws = !model.drawsSame(as: self.model)
        guard model != self.model else { return }
        let selectionChanged = model.touchSelection != self.model?.touchSelection
        self.model = model
        defer { if selectionChanged, !redraws { refreshTouchSelection() } }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if rowChanged {
            for cell in shown.values { recycle(cell) }
            shown.removeAll()
        }
        plate.apply(model, actions: actions, redraws: redraws)
        if !model.programs.isEmpty {
            wholeRow?.isHidden = true
        } else {
            let cell = wholeRow ?? {
                let cell = PrototypeGuideGlassCell()
                cell.row = self
                stationary.addSubview(cell)
                wholeRow = cell
                return cell
            }()
            cell.isHidden = false
            cell.apply(.gap(slotID: nil, cellWidth: wholeRowWidth(model)), model: model)
        }
        window = nil
        if redraws {
            for (id, cell) in shown {
                guard let slot = model.slots.first(where: { $0.id == id }) else { continue }
                configure(cell, slot: slot, model: model)
            }
        }
        layoutPlanes()
    }

    private func wholeRowWidth(_ model: PrototypeGuideGlassRowModel) -> CGFloat {
        let trailing = max(LiveTVLayout.cellGap, LiveTVLayout.guideTrailingInset)
        return max(1, model.width - model.stationWidth - LiveTVLayout.columnGap - trailing)
    }

    func setOffset(_ value: CGFloat) {
        let changed = abs(value - offset) > 0.25
        if changed, UIView.inheritedAnimationDuration > 0, let model {
            let from = offset
            UIView.performWithoutAnimation {
                for cell in shown.values { alignLeadToEdge(cell, model: model, at: from) }
            }
        }
        offset = value
        guard changed || window == nil else { return }
        if let window, let model, model.timelineWidth > 0, !model.programs.isEmpty,
           window.lowerBound <= max(0, value), max(0, value) + model.timelineWidth <= window.upperBound {
            for cell in shown.values { updateLead(cell, model: model) }
            scheduleWindowUpdate()
        } else {
            updateWindow()
        }
    }

    private var windowWork: LiveTVScheduledWork?

    private func scheduleWindowUpdate() {
        windowWork?.cancel()
        windowWork = LiveTVTimer.afterMain(seconds: 0.3) { [weak self] in
            self?.windowWork = nil
            self?.updateWindow()
        }
    }

    func layoutPlanes() {
        guard let model else { return }
        let rtl = model.isRightToLeft
        let width = stationary.bounds.width > 0 ? stationary.bounds.width : model.width
        plate.frame = CGRect(x: rtl ? width - model.stationWidth : 0, y: 0, width: model.stationWidth, height: model.rowHeight)
        if let wholeRow, !wholeRow.isHidden {
            let w = wholeRowWidth(model)
            let x = model.stationWidth + LiveTVLayout.columnGap
            wholeRow.frame = CGRect(x: rtl ? width - x - w : x, y: LiveTVLayout.programInset, width: w,
                                    height: LiveTVLayout.programHeight(in: model.rowHeight))
        }
        updateWindow(force: true)
    }

    private func updateWindow(force: Bool = false) {
        guard let model, !model.programs.isEmpty, model.timelineWidth > 0 else { return }
        let page = floor(max(0, offset) / model.timelineWidth)
        let next = (page - 1) * model.timelineWidth..<(page + 3) * model.timelineWidth
        if next != window || force {
            window = next
            var keep = Set<String>()
            for slot in model.slots {
                let x0 = model.x(slot.start), x1 = model.x(slot.end)
                let current = slot.start <= model.now && model.now < slot.end
                guard (x1 > next.lowerBound && x0 < next.upperBound) || current else { continue }
                guard slot.program != nil || LiveTVGuideRow.drawsGapCell(isEventSlot: model.isEventSlot) else { continue }
                keep.insert(slot.id)
                let cell: PrototypeGuideGlassCell
                if let existing = shown[slot.id] {
                    cell = existing
                    if existing.slot != slot { configure(cell, slot: slot, model: model) }
                } else {
                    cell = dequeue()
                    shown[slot.id] = cell
                    configure(cell, slot: slot, model: model)
                    #if DEBUG
                    if let program = slot.program { programmeAppeared?(program) }
                    #endif
                }
            }
            for (id, cell) in shown where !keep.contains(id) && !cell.hasFocus {
                shown[id] = nil
                recycle(cell)
            }
        }
        for cell in shown.values { updateLead(cell, model: model) }
    }

    private func frame(for slot: LiveTVGuideSlot, model: PrototypeGuideGlassRowModel) -> CGRect {
        let x0 = model.x(slot.start)
        let slotWidth = max(0, model.x(slot.end) - x0)
        let cellWidth = max(1, slotWidth - min(LiveTVLayout.cellGap, slotWidth / 4))
        let planeWidth = programmes.bounds.width
        let x = model.isRightToLeft ? planeWidth - x0 - cellWidth : x0
        return CGRect(x: x, y: LiveTVLayout.programInset, width: cellWidth,
                      height: LiveTVLayout.programHeight(in: model.rowHeight))
    }

    private func configure(_ cell: PrototypeGuideGlassCell, slot: LiveTVGuideSlot, model: PrototypeGuideGlassRowModel) {
        cell.slot = slot
        let x0 = model.x(slot.start)
        let slotWidth = max(0, model.x(slot.end) - x0)
        let cellWidth = max(1, slotWidth - min(LiveTVLayout.cellGap, slotWidth / 4))
        if let program = slot.program {
            cell.apply(.program(
                program, elapsedWidth: model.x(model.now) - x0, cellWidth: cellWidth,
                clipsLeading: PrototypeGuideCellMetrics.continuesBeforeWindow(programStart: program.start, slotStart: slot.start)
            ), model: model)
        } else {
            cell.apply(.gap(slotID: slot.id, cellWidth: cellWidth), model: model)
        }
    }

    private func alignLeadToEdge(_ cell: PrototypeGuideGlassCell, model: PrototypeGuideGlassRowModel, at edge: CGFloat) {
        guard let slot = cell.slot else { return }
        let full = frame(for: slot, model: model)
        let cut = min(max(0, edge - model.x(slot.start)), full.width)
        let visible = CGRect(x: model.isRightToLeft ? full.minX : full.minX + cut, y: full.minY,
                             width: full.width - cut, height: full.height)
        if cell.frame != visible { cell.frame = visible }
    }

    private func updateLead(_ cell: PrototypeGuideGlassCell, model: PrototypeGuideGlassRowModel) {
        guard let slot = cell.slot else { return }
        let full = frame(for: slot, model: model)
        let cut = PrototypeGuideCellMetrics.titleLead(offset: offset, cellX: model.x(slot.start), cellWidth: full.width)
        let visible = CGRect(x: model.isRightToLeft ? full.minX : full.minX + cut, y: full.minY,
                             width: full.width - cut, height: full.height)
        if cell.frame != visible { cell.frame = visible }
        cell.setLeadingCut(cut)
    }

    private func dequeue() -> PrototypeGuideGlassCell {
        if let cell = pool.popLast() {
            cell.isHidden = false
            return cell
        }
        let cell = PrototypeGuideGlassCell()
        cell.row = self
        programmes.addSubview(cell)
        return cell
    }

    var cellCapacity: Int { shown.count + pool.count }
    var shownCellCount: Int { shown.count }

    @discardableResult
    func prewarm(to count: Int, until deadline: CFTimeInterval) -> Bool {
        while cellCapacity < count {
            guard CACurrentMediaTime() < deadline else { return false }
            let cell = PrototypeGuideGlassCell()
            cell.row = self
            cell.isHidden = true
            programmes.addSubview(cell)
            pool.append(cell)
        }
        return true
    }

    private func recycle(_ cell: PrototypeGuideGlassCell) {
        cell.slot = nil
        cell.setInk(nil, alpha: 0)
        cell.isHidden = true
        pool.append(cell)
    }

    func canFocus(_ target: LiveTVGuideFocusTarget) -> Bool {
        guard isLive, let model, model.isEnabled else { return false }
        return !(model.gatesFocus && model.returnTarget != target)
    }

    func focusChanged(_ target: LiveTVGuideFocusTarget, isFocused: Bool) {
        delegate?.glassRow(self, focusChanged: target, isFocused: isFocused)
    }

    var defersFocusLook: Bool { delegate?.glassRowDefersFocusLook ?? false }

    var entryTarget: LiveTVGuideFocusTarget? {
        guard let model else { return nil }
        let row = model.row
        guard !model.programs.isEmpty else { return .channelContent(row.channelID, section: row.section) }
        let slots = LiveTVGuideTimeline.slots(
            programs: model.programs, from: model.start, to: model.start.addingTimeInterval(model.span))
        let slot = slots.first { $0.start <= model.now && model.now < $0.end } ?? slots.first
        if let program = slot?.program {
            return .program(channelID: row.channelID, programID: program.id, section: row.section)
        }
        return .channelContent(row.channelID, slotID: slot?.id, section: row.section)
    }

    var plateTarget: LiveTVGuideFocusTarget? {
        model.map { .channel($0.row.channelID, section: $0.row.section) }
    }

    func focusView(for target: LiveTVGuideFocusTarget) -> UIView? {
        guard let model, target.rowID == model.row else { return nil }
        switch target {
        case .channel:
            return plate
        case .channelContent(_, nil, _):
            return wholeRow?.isHidden == false ? wholeRow : nil
        case .channelContent(_, let slotID?, _):
            return shown[slotID]
        case .program(_, let programID, _):
            return shown.values.first { $0.slot?.program?.id == programID }
        }
    }

    var focusedControl: PrototypeGuideGlassControl? {
        if plate.isFocused { return plate }
        if let wholeRow, wholeRow.hasFocus { return wholeRow }
        return shown.values.first { $0.hasFocus }
    }

    func applyInk(card: CGRect?, in space: UIView, alpha: CGFloat) {
        var inked: [PrototypeGuideGlassCell] = []
        if let card {
            var candidates = Array(shown.values)
            if let wholeRow, !wholeRow.isHidden { candidates.append(wholeRow) }
            for cell in candidates where !cell.isHidden {
                let local = cell.convert(card, from: space)
                let hit = local.intersection(cell.bounds)
                guard !hit.isNull, hit.width > 0.5, hit.height > 0.5 else { continue }
                cell.setInk(hit, alpha: alpha)
                inked.append(cell)
            }
        }
        for cell in inkedCells where !inked.contains(where: { $0 === cell }) { cell.setInk(nil, alpha: 0) }
        inkedCells = inked
    }

    func activate(_ target: LiveTVGuideFocusTarget) {
        guard let model else { return }
        guard case .program(_, let programID, _) = target,
              let program = model.programs.first(where: { $0.id == programID }) else {
            actions.tune()
            return
        }
        switch LiveTVGuideCellSelection.action(for: program, now: model.now, picksChannel: model.selectionAction != nil) {
        case .tune: actions.tune()
        case .details:
            if let remind = actions.onProgramRemind { remind(program) } else { actions.details(program) }
        case .nothing:
            if let replay = actions.replay, model.channel.canReplay(program, at: model.now) { replay(program) }
        }
    }

    func isTouchSelected(_ target: LiveTVGuideFocusTarget?) -> Bool {
        guard let target, let selection = model?.touchSelection else { return false }
        return selection == target
    }

    private func refreshTouchSelection() {
        plate.refreshFocusLook()
        wholeRow?.refreshFocusLook()
        for cell in shown.values { cell.refreshFocusLook() }
    }


    func menu(for target: LiveTVGuideFocusTarget) -> [UIMenuElement] {
        guard let model else { return [] }
        let actions = actions
        func item(_ title: LocalizedStringResource, _ image: String, _ handler: @escaping () -> Void) -> UIAction {
            UIAction(title: model.text(title), image: UIImage(systemName: image)) { _ in handler() }
        }
        let isSelection = model.selectionAction != nil
        let idleSlot = model.channel.eventSlot?.isIdle == true
        func channelActions(libraryItem: LibraryChannelItem?, offersWatch: Bool = true) -> [UIMenuElement] {
            var items: [UIMenuElement] = []
            if isSelection || offersWatch {
                items.append(item(model.selectionAction ?? "Play channel",
                                  isSelection ? "rectangle.split.2x2" : "play.fill", actions.tune))
            }
            if !isSelection, let addToMultiview = actions.addToMultiview {
                items.append(item("Add to Multiview", "square.grid.2x2", addToMultiview))
            }
            items.append(item(model.favorite ? "Remove from Favorites" : "Add to Favorites",
                              model.favorite ? "star.slash" : "star", actions.toggleFavorite))
            if !isSelection, let channelDetails = actions.channelDetails {
                items.append(item("Channel Details", "info.circle", channelDetails))
            }
            if !isSelection, let libraryItem, let open = actions.openLibraryItem {
                let action = UIAction(
                    title: model.text(libraryItem.navigationTitle),
                    image: UIImage(systemName: libraryItem.kind == .movie ? "film" : "tv")
                ) { _ in open(libraryItem) }
                action.accessibilityIdentifier = "library-channel-open-title"
                items.append(action)
            }
            if !isSelection, let rename = actions.renameChannel { items.append(item("Rename Channel…", "pencil", rename)) }
            if !isSelection, let changeLogo = actions.changeLogo { items.append(item("Change Logo…", "photo", changeLogo)) }
            return items
        }
        let search = item("Search channels", "magnifyingglass", actions.controls)
        let sources = UIAction(
            title: model.text(SettingsCopy.tvSources),
            image: UIImage(systemName: "antenna.radiowaves.left.and.right")) { _ in actions.sources() }
        let top = item("Back to top", "arrow.up.to.line", actions.top)
        switch target {
        case .program(_, let programID, _):
            guard let program = model.programs.first(where: { $0.id == programID }) else { return [] }
            var leading = [item("Program details", "info.circle") { actions.details(program) }]
            if !isSelection, let remind = actions.onProgramRemind,
               LiveTVProgramPhase(program: program, now: model.now) == .upcoming {
                let isSet = model.reminders.contains(program.id)
                leading.append(item(isSet ? "Remove Reminder" : "Remind Me", isSet ? "bell.slash" : "bell") { remind(program) })
            }
            let ended = LiveTVProgramPhase(program: program, now: model.now) == .ended
            return leading
                + channelActions(libraryItem: model.channel.source == .plozz ? program.libraryItem : nil,
                                 offersWatch: !ended && !idleSlot)
                + [search, sources, item("Guide time", "calendar", actions.guideTime), top,
                   item("Now", "clock", actions.goToNow)]
        case .channelContent:
            return channelActions(libraryItem: model.currentLibraryItem, offersWatch: !idleSlot) + [search, sources, top]
        case .channel:
            if isSelection { return channelActions(libraryItem: nil) }
            var trailing: [UIMenuElement] = [search, sources]
            if !model.programs.isEmpty { trailing.append(item("Guide time", "calendar", actions.guideTime)) }
            trailing.append(top)
            trailing.append(item("Now", "clock", actions.goToNow))
            return channelActions(libraryItem: model.currentLibraryItem, offersWatch: !idleSlot)
                + [UIMenu(options: .displayInline, children: trailing)]
        }
    }
}

final class PrototypeGuideGlassPlane: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var canBecomeFocused: Bool { false }
}

@MainActor
final class PrototypeGuideGlassCell: UIView, PrototypeGuideGlassControl, UIContextMenuInteractionDelegate {
    enum Content: Equatable {
        case program(LiveTVProgram, elapsedWidth: CGFloat, cellWidth: CGFloat, clipsLeading: Bool)
        case gap(slotID: String?, cellWidth: CGFloat)
    }

    weak var row: PrototypeGuideGlassRow?
    var slot: LiveTVGuideSlot?
    private(set) var target: LiveTVGuideFocusTarget?
    private var content: Content?
    private var model: PrototypeGuideGlassRowModel?
    private(set) var hasFocus = false
    private var isPressing = false
    private var lit = false
    private var leadingCut: CGFloat = 0
    private var track: UIView?
    private let title = UILabel()
    private var loopTag: UILabel?
    private var bars: PrototypeGuideGlassEqBars?
    private var reminder: PrototypeGuideGlassReminder?
    private let inkClip = UIView()
    private lazy var inkTitle: UILabel = {
        let label = UILabel()
        label.lineBreakMode = .byTruncatingTail
        inkClip.addSubview(label)
        return label
    }()
    private var inkTag: UILabel?
    private var inkRect: CGRect?
    private var inkTitleFrame: CGRect = .zero
    private var inkTagFrame: CGRect = .zero
    private var inkStale = true
    private var inkFramesStale = true
    private var inkLayout: (x: CGFloat, available: CGFloat, spacing: CGFloat, tagWidth: CGFloat, rtl: Bool)?
    private var menuInteraction: UIContextMenuInteraction?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        layer.cornerCurve = .continuous
        layer.cornerRadius = LiveTVLayout.programRadius
        layer.borderColor = UIColor.white.withAlphaComponent(PrototypePlayingGlass.cellRimOpacity).cgColor
        title.isUserInteractionEnabled = false
        title.numberOfLines = 1
        title.lineBreakMode = .byTruncatingTail
        addSubview(title)
        inkClip.isUserInteractionEnabled = false
        inkClip.clipsToBounds = true
        inkClip.isHidden = true
        addSubview(inkClip)
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }


    private var tone: PrototypeGuideTone {
        if case .program(let program, _, _, _) = content, let model { return PrototypeGuideTone(program: program, now: model.now) }
        return .noData
    }

    func apply(_ content: Content, model: PrototypeGuideGlassRowModel) {
        let target: LiveTVGuideFocusTarget = switch content {
        case .program(let program, _, _, _):
            .program(channelID: model.channel.id, programID: program.id, section: model.section)
        case .gap(let slotID, _):
            .channelContent(model.channel.id, slotID: slotID, section: model.section)
        }
        let redraws = content != self.content || !model.drawsSame(as: self.model)
        self.content = content
        self.model = model
        let old = self.target
        self.target = target
        if hasFocus, let old, old != target, let row {
            row.focusChanged(old, isFocused: false)
            row.focusChanged(target, isFocused: true)
        }
        let wantsMenu = row?.actions.onChannelSelect == nil
        if wantsMenu != (menuInteraction != nil) {
            if wantsMenu {
                let interaction = UIContextMenuInteraction(delegate: self)
                addInteraction(interaction)
                menuInteraction = interaction
            } else if let menuInteraction {
                removeInteraction(menuInteraction)
                self.menuInteraction = nil
            }
        }
        guard redraws else { return }
        if title.numberOfLines != model.titleLines {
            title.numberOfLines = model.titleLines
        }
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        switch content {
        case .program(let program, _, _, _):
            if title.text != program.title { title.text = program.title }
            if program.isContinuousLoop {
                let loopTag = self.loopTag ?? makeTag()
                loopTag.text = LiveTVProgram.loopTag
                Self.setFont(Self.font(model.fontSize * 0.8, .semibold), on: loopTag)
                loopTag.isHidden = false
            } else {
                loopTag?.isHidden = true
            }
        case .gap:
            let words: LocalizedStringResource = model.isIdleEvent ? "No event" : "No guide information"
            let text = model.isAwaitingListings ? "" : model.text(words)
            if title.text != text { title.text = text }
            loopTag?.isHidden = true
        }
        let alignment: NSTextAlignment = model.isRightToLeft ? .right : .left
        if title.textAlignment != alignment { title.textAlignment = alignment }
        inkStale = true
        inkFramesStale = true
        if let inkRect, !inkClip.isHidden { placeInk(in: inkRect) }
        let showsBars = isProgram && PrototypeGuideEqMetrics.isShown(
            channelIsPlaying: model.playing, phase: programPhase(model))
        if showsBars {
            let bars = self.bars ?? makeBars()
            bars.isHidden = false
            bars.configure(fontSize: model.fontSize, animates: model.animatesBars)
        } else {
            bars?.isHidden = true
            bars?.stop()
        }
        refreshFocusLook()
        setNeedsLayout()
    }

    private var isProgram: Bool {
        if case .program = content { return true }
        return false
    }

    private func isSearchMatch(_ model: PrototypeGuideGlassRowModel) -> Bool {
        guard !model.searchMatches.isEmpty, case .program(let program, _, _, _) = content else { return false }
        return model.searchMatches.contains(program.id)
    }

    private func programPhase(_ model: PrototypeGuideGlassRowModel) -> LiveTVProgramPhase {
        if case .program(let program, _, _, _) = content { return LiveTVProgramPhase(program: program, now: model.now) }
        return .ended
    }

    private var cellWidth: CGFloat {
        switch content {
        case .program(_, _, let width, _), .gap(_, let width): width
        case nil: bounds.width
        }
    }

    func setLeadingCut(_ cut: CGFloat) {
        guard abs(cut - leadingCut) > 0.25 else { return }
        leadingCut = cut
        setNeedsLayout()
    }

    private func makeTag() -> UILabel {
        let label = UILabel()
        label.isUserInteractionEnabled = false
        label.numberOfLines = 1
        insertSubview(label, belowSubview: inkClip)
        loopTag = label
        return label
    }

    private func makeBars() -> PrototypeGuideGlassEqBars {
        let view = PrototypeGuideGlassEqBars()
        insertSubview(view, belowSubview: inkClip)
        bars = view
        return view
    }

    private func makeReminder() -> PrototypeGuideGlassReminder {
        let view = PrototypeGuideGlassReminder()
        insertSubview(view, belowSubview: inkClip)
        reminder = view
        return view
    }

    func refreshFocusLook() {
        guard let model else { return }
        let lit = (hasFocus || row?.isTouchSelected(target) == true) && row?.defersFocusLook != true
        let litChanged = lit != self.lit
        self.lit = lit
        let tone = self.tone
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let matched = isSearchMatch(model)
        let receded = model.dimsUnmatched && !matched
        let fill: UIColor = lit ? .white : UIColor.white.withAlphaComponent(
            matched ? tone.fillOpacity + PrototypeSearchGuideMark.extraFillOpacity
                : receded ? PrototypeSearchGuideMark.recededFillOpacity : tone.fillOpacity)
        backgroundColor = fill
        let rimWidth: CGFloat = lit || model.dimsUnmatched ? 0 : 1
        if layer.borderWidth != rimWidth { layer.borderWidth = rimWidth }
        let rimOpacity = PrototypePlayingGlass.cellRimOpacity
        let rim = UIColor.white.withAlphaComponent(rimOpacity).cgColor
        if layer.borderColor != rim { layer.borderColor = rim }
        if tone == .onNow && (lit || !receded) {
            if track == nil {
                let fill = UIView()
                fill.isUserInteractionEnabled = false
                insertSubview(fill, belowSubview: title)
                track = fill
            }
            let wash = lit ? UIColor.black.withAlphaComponent(PrototypePlayingGlass.focusedTrackOpacity)
                : UIColor.white.withAlphaComponent(UIAccessibility.isDarkerSystemColorsEnabled
                    ? PrototypePlayingGlass.restingTrackOpacity * 2 : PrototypePlayingGlass.restingTrackOpacity)
            if track?.backgroundColor != wash { track?.backgroundColor = wash }
            track?.isHidden = false
        } else {
            track?.isHidden = true
        }
        let weight: UIFont.Weight = lit && isProgram ? .semibold : .medium
        Self.setFont(Self.font(model.fontSize, weight), on: title)
        let ink = !lit && receded ? UIColor.white.withAlphaComponent(PrototypeSearchGuideMark.recededInkOpacity)
            : !lit && matched ? UIColor.white
            : Self.ink(tone: tone, lit: lit, idleEvent: !isProgram && model.isIdleEvent)
        if title.textColor != ink { title.textColor = ink }
        if let loopTag {
            let tagInk = ink.withAlphaComponent(ink.cgColor.alpha * 0.7)
            if loopTag.textColor != tagInk { loopTag.textColor = tagInk }
        }
        bars?.tintColor = ink
        if isProgram, model.offersReminders, case .program(let program, _, _, _) = content {
            let mark = PrototypeGuideReminderMark.resolve(
                tone: tone, isFocused: lit, isSet: model.reminders.contains(program.id))
            if mark == .none {
                reminder?.isHidden = true
            } else {
                let view = reminder ?? makeReminder()
                view.isHidden = false
                view.configure(mark, caption: model.text(mark.isSet ? "Reminder Set" : "Remind Me"),
                               fontSize: model.fontSize, ink: ink, isFocused: lit)
            }
        } else {
            reminder?.isHidden = true
        }
        alpha = isPressing ? 0.85 : 1
        CATransaction.commit()
        if litChanged, inkRect != nil { setInk(inkRect, alpha: inkClip.alpha) }
        setNeedsLayout()
    }

    private struct FontKey: Hashable {
        let size: CGFloat
        let weight: CGFloat
    }

    private static var fonts: [FontKey: UIFont] = [:]

    static func font(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
        let key = FontKey(size: size, weight: weight.rawValue)
        if let font = fonts[key] { return font }
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        fonts[key] = font
        return font
    }

    private static func setFont(_ font: UIFont, on label: UILabel) {
        if label.font !== font { label.font = font }
    }

    private func prepareInk() {
        guard inkStale, let model else { return }
        inkStale = false
        if inkTitle.numberOfLines != title.numberOfLines { inkTitle.numberOfLines = title.numberOfLines }
        if inkTitle.text != title.text { inkTitle.text = title.text }
        if inkTitle.textAlignment != title.textAlignment { inkTitle.textAlignment = title.textAlignment }
        Self.setFont(Self.font(model.fontSize, isProgram ? .semibold : .medium), on: inkTitle)
        let litInk = Self.ink(tone: tone, lit: true)
        if inkTitle.textColor != litInk { inkTitle.textColor = litInk }
        if let loopTag, case .program(let program, _, _, _) = content, program.isContinuousLoop {
            let inkTag = self.inkTag ?? {
                let label = UILabel()
                inkClip.addSubview(label)
                self.inkTag = label
                return label
            }()
            inkTag.text = loopTag.text
            Self.setFont(loopTag.font, on: inkTag)
            inkTag.textColor = litInk.withAlphaComponent(litInk.cgColor.alpha * 0.7)
            inkTag.isHidden = false
        } else {
            inkTag?.isHidden = true
        }
    }

    static func ink(tone: PrototypeGuideTone, lit: Bool, idleEvent: Bool = false) -> UIColor {
        guard lit else { return UIColor.white.withAlphaComponent(tone.inkOpacity * (idleEvent ? 0.7 : 1)) }
        return UIColor.black.withAlphaComponent(tone == .ended || tone == .noData ? PrototypePlayingGlass.focusedEndedInkOpacity : 1)
    }

    func setInk(_ rect: CGRect?, alpha: CGFloat) {
        let shows = rect != nil && !title.isHidden && !lit
        guard rect != inkRect || inkClip.alpha != alpha || inkClip.isHidden == shows else { return }
        inkRect = rect
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let rect, !title.isHidden, !lit {
            inkClip.isHidden = false
            inkClip.alpha = alpha
            inkClip.frame = rect
            placeInk(in: rect)
        } else {
            inkClip.isHidden = true
        }
        CATransaction.commit()
    }

    override func layoutSubviews() {
        #if DEBUG
        let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("glassCell.layout", frameSpanStart) }
        #endif
        super.layoutSubviews()
        guard let model else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let rtl = model.isRightToLeft
        let width = bounds.width, height = bounds.height
        func place(_ x: CGFloat, _ w: CGFloat) -> CGFloat { rtl ? width - x - w : x }
        if let track, !track.isHidden, case .program(_, let elapsed, let cellWidth, _) = content {
            let fill = max(0, PrototypeGuideCellMetrics.elapsedFillWidth(elapsed: elapsed, cellWidth: cellWidth) - leadingCut)
            track.frame = CGRect(x: place(0, fill), y: 0, width: fill, height: height)
        }
        let fontSize = model.fontSize
        let inset = LiveTVLayout.cellInset
        let shows = PrototypeGuideCellMetrics.showsTitle(cellWidth: cellWidth - leadingCut)
        title.isHidden = !shows
        guard shows else {
            bars?.frame = .zero
            loopTag?.frame = .zero
            reminder?.frame = .zero
            inkClip.isHidden = true
            return
        }
        var x = inset
        var available = max(0, width - inset * 2)
        let spacing = fontSize * PrototypeGuideEqMetrics.titleGap
        if let bars, !bars.isHidden {
            let w = PrototypeGuideEqMetrics.width(fontSize: fontSize)
            let h = fontSize * PrototypeGuideEqMetrics.height
            bars.frame = CGRect(x: place(x, w), y: (height - h) / 2, width: w, height: h)
            x += w + spacing
            available -= w + spacing
        }
        var tagWidth: CGFloat = 0
        if let loopTag, isProgram, case .program(let program, _, _, _) = content, program.isContinuousLoop {
            loopTag.isHidden = false
            tagWidth = ceil(loopTag.intrinsicContentSize.width)
            available -= tagWidth + spacing
        }
        if let reminder, !reminder.isHidden {
            let titleWidth = ceil(title.intrinsicContentSize.width)
            let gap = fontSize * 0.6
            reminder.showsLabel = reminder.allowsLabel && titleWidth + gap + reminder.size(showingLabel: true).width <= available
            let size = reminder.size(showingLabel: reminder.showsLabel)
            reminder.frame = CGRect(x: place(width - inset - size.width, size.width), y: (height - size.height) / 2,
                                    width: size.width, height: size.height)
            available -= size.width + gap
        }
        let titleSize = Self.titleSize(title, available: available)
        let titleWidth = titleSize.width
        title.frame = CGRect(x: place(x, titleWidth), y: (height - titleSize.height) / 2, width: titleWidth, height: titleSize.height)
        if let loopTag, tagWidth > 0 {
            let tagHeight = ceil(loopTag.font.lineHeight)
            loopTag.frame = CGRect(x: place(x + titleWidth + spacing, tagWidth), y: (height - tagHeight) / 2,
                               width: tagWidth, height: tagHeight)
        }
        inkLayout = (x, available, spacing, tagWidth, rtl)
        inkFramesStale = true
        if let inkRect, !inkClip.isHidden { placeInk(in: inkRect) }
    }

    static func titleSize(_ label: UILabel, available: CGFloat) -> CGSize {
        let available = max(0, available)
        let single = ceil(label.intrinsicContentSize.width)
        let lineHeight = ceil(label.font.lineHeight)
        guard label.numberOfLines > 1, single > available, available > 0 else {
            return CGSize(width: min(available, single), height: lineHeight)
        }
        let fit = label.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude))
        return CGSize(width: available, height: min(ceil(fit.height), lineHeight * CGFloat(label.numberOfLines)))
    }

    private func layOutInk() {
        guard inkFramesStale, let layout = inkLayout else { return }
        inkFramesStale = false
        let width = bounds.width, height = bounds.height
        func place(_ x: CGFloat, _ w: CGFloat) -> CGFloat { layout.rtl ? width - x - w : x }
        let inkSize = Self.titleSize(inkTitle, available: layout.available)
        let inkTitleWidth = inkSize.width
        inkTitleFrame = CGRect(x: place(layout.x, inkTitleWidth), y: (height - inkSize.height) / 2,
                               width: inkTitleWidth, height: inkSize.height)
        if let loopTag, layout.tagWidth > 0 {
            let tagHeight = ceil(loopTag.font.lineHeight)
            inkTagFrame = CGRect(x: place(layout.x + inkTitleWidth + layout.spacing, layout.tagWidth),
                                 y: (height - tagHeight) / 2, width: layout.tagWidth, height: tagHeight)
        } else {
            inkTagFrame = .zero
        }
    }

    private func placeInk(in rect: CGRect) {
        prepareInk()
        layOutInk()
        inkTitle.frame = inkTitleFrame.offsetBy(dx: -rect.minX, dy: -rect.minY)
        inkTag?.frame = inkTagFrame.offsetBy(dx: -rect.minX, dy: -rect.minY)
    }

    override var accessibilityLabel: String? {
        get {
            switch content {
            case .program(let program, _, _, _): program.title
            case .gap: model?.channel.name
            case nil: nil
            }
        }
        set {}
    }

    override var accessibilityValue: String? {
        get {
            guard let model else { return nil }
            switch content {
            case .program(let program, _, _, _):
                var times = program.isContinuousLoop
                    ? LiveTVProgram.loopTag
                    : model.text("\(model.time(program.start)) to \(model.time(program.end))")
                if model.searchMatches.contains(program.id) { times = "\(times), \(model.text("Matches your search"))" }
                guard model.offersReminders,
                      let words = PrototypeGuideReminderMark.accessibilityValue(
                        tone: tone, isSet: model.reminders.contains(program.id)) else { return times }
                return "\(times), \(model.text(words))"
            case .gap:
                return model.gapState.flatMap {
                    $0 == .loading || $0 == .unrequested || $0 == .failed ? nil : model.text($0.title)
                }
            case nil:
                return nil
            }
        }
        set {}
    }

    override var accessibilityHint: String? {
        get {
            guard case .gap = content, let model else { return nil }
            return model.text(model.selectionAction ?? "Play channel")
        }
        set {}
    }

    override var accessibilityIdentifier: String? {
        get {
            guard let model else { return nil }
            switch content {
            case .program(let program, _, _, _): return "live-tv-programme-\(program.id)"
            case .gap(let slotID, _):
                return "live-tv-channel-content-\(model.section.rawValue)-\(model.channel.number)-\(slotID ?? "whole")"
            case nil: return nil
            }
        }
        set {}
    }

    override var accessibilityTraits: UIAccessibilityTraits {
        get {
            if case .gap = content, model?.selectionMarked == true { return [.button, .selected] }
            return .button
        }
        set {}
    }

    override func accessibilityActivate() -> Bool {
        guard let target, let row else { return false }
        row.activate(target)
        return true
    }

    override var canBecomeFocused: Bool {
        guard let target, let row, !isHidden else { return false }
        return row.canFocus(target)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedItem === self
        guard focused != hasFocus else { return }
        hasFocus = focused
        refreshFocusLook()
        guard let target else { return }
        row?.focusChanged(target, isFocused: focused)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesBegan(presses, with: event) }
        isPressing = true
        alpha = 0.85
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesEnded(presses, with: event) }
        guard isPressing else { return }
        isPressing = false
        alpha = 1
        if let target { row?.activate(target) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard presses.contains(where: { $0.type == .select }) else { return super.pressesCancelled(presses, with: event) }
        isPressing = false
        alpha = 1
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        isPressing = false
        alpha = 1
        guard let target, let row else { return nil }
        let items = row.menu(for: target)
        guard !items.isEmpty else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: items) })
    }
}

final class PrototypeGuideGlassReminder: UIView {
    private let bell = UIImageView()
    private let label = UILabel()
    private var fontSize: CGFloat = 0
    private(set) var allowsLabel = false
    var showsLabel = false { didSet { if showsLabel != oldValue { setNeedsLayout() } } }
    private var showsFocusedLook = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        bell.contentMode = .scaleAspectFit
        addSubview(bell)
        label.numberOfLines = 1
        addSubview(label)
        layer.cornerCurve = .continuous
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ mark: PrototypeGuideReminderMark, caption: String, fontSize: CGFloat, ink: UIColor, isFocused: Bool) {
        self.fontSize = fontSize
        showsFocusedLook = isFocused
        let config = UIImage.SymbolConfiguration(pointSize: fontSize * 0.8, weight: .semibold)
        bell.image = UIImage(systemName: mark.isSet ? "bell.fill" : "bell", withConfiguration: config)
        bell.tintColor = ink
        if case .capsule = mark { allowsLabel = true } else { allowsLabel = false }
        label.text = caption
        label.font = .systemFont(ofSize: fontSize * 0.8, weight: .semibold)
        label.textColor = ink
        backgroundColor = isFocused ? UIColor.black.withAlphaComponent(0.08) : .clear
        setNeedsLayout()
    }

    func size(showingLabel: Bool) -> CGSize {
        let bellSize = bell.image?.size ?? .zero
        let horizontal = fontSize * (showingLabel ? 0.5 : 0.3)
        let vertical = fontSize * 0.28
        var width = bellSize.width
        var height = bellSize.height
        if showingLabel {
            let text = label.intrinsicContentSize
            width += fontSize * 0.28 + ceil(text.width)
            height = max(height, ceil(text.height))
        }
        return CGSize(width: ceil(width + horizontal * 2), height: ceil(height + vertical * 2))
    }

    override func layoutSubviews() {
        #if DEBUG
        let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("reminder.layout", frameSpanStart) }
        #endif
        super.layoutSubviews()
        let bellSize = bell.image?.size ?? .zero
        let horizontal = fontSize * (showsLabel ? 0.5 : 0.3)
        bell.frame = CGRect(x: horizontal, y: (bounds.height - bellSize.height) / 2, width: bellSize.width, height: bellSize.height)
        label.isHidden = !showsLabel
        if showsLabel {
            let text = label.intrinsicContentSize
            label.frame = CGRect(x: bell.frame.maxX + fontSize * 0.28, y: (bounds.height - text.height) / 2,
                                 width: ceil(text.width), height: ceil(text.height))
        }
        layer.cornerRadius = bounds.height / 2
    }
}

@MainActor
final class PrototypeGuideGlassPlate: UIButton, PrototypeGuideGlassControl {
    weak var row: PrototypeGuideGlassRow?
    private(set) var target: LiveTVGuideFocusTarget?
    private var model: PrototypeGuideGlassRowModel?
    private var hasFocusLook = false
    private let logo = GuideChannelLogoView()
    private let name = UILabel()
    private let nameBadge = UILabel()
    private var glyph: UIImageView?
    private var checkmark: UIImageView?
    private var asyncLogoTask: Task<Void, Never>?
    private var asyncLogoIdentity: ThemedChannelLogoIdentity?
    private enum Mode: Equatable { case selection, select, preview, menu }
    private var mode: Mode?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        layer.cornerCurve = .continuous
        layer.cornerRadius = LiveTVLayout.rowRadius
        for view in [name, nameBadge] as [UIView] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        addSubview(logo)
        name.numberOfLines = 2
        name.textAlignment = .center
        name.adjustsFontSizeToFitWidth = true
        name.minimumScaleFactor = 0.7
        name.lineBreakMode = .byTruncatingTail
        isAccessibilityElement = true
        addAction(UIAction { [weak self] _ in self?.primaryAction() }, for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var scale: CGFloat {
        guard let model else { return LiveTVLayout.rowHeight / 82 }
        return min(model.rowHeight, model.plateContentHeight ?? model.rowHeight) / 82
    }

    func apply(_ model: PrototypeGuideGlassRowModel, actions: PrototypeGuideGlassRowActions, redraws: Bool) {
        let previous = self.model
        self.model = model
        let target = LiveTVGuideFocusTarget.channel(model.channel.id, section: model.section)
        retarget(to: target, keepingFocus: hasFocusLook)
        let mode: Mode = model.selectionAction != nil ? .selection
            : actions.onChannelSelect != nil ? .select : actions.selectForPreview != nil ? .preview : .menu
        if mode != self.mode {
            self.mode = mode
            if mode == .menu {
                menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
                    guard let self, let target = self.target, let row = self.row else { return completion([]) }
                    completion(row.menu(for: target))
                }])
                showsMenuAsPrimaryAction = true
            } else {
                menu = nil
                showsMenuAsPrimaryAction = false
            }
            isContextMenuInteractionEnabled = mode == .menu || mode == .preview
                || mode == .selection && actions.onChannelSelect == nil
        }
        guard redraws || previous?.plate != model.plate || previous?.channel != model.channel else {
            refreshFocusLook()
            return
        }
        drawMark(model, logoModel: actions.logoModel)
        if model.selectionMarked {
            let view = checkmark ?? {
                let view = UIImageView(image: UIImage(systemName: "checkmark.circle.fill")?.applyingSymbolConfiguration(
                    .init(paletteColors: [.white, UIColor.black.withAlphaComponent(0.8)])))
                view.isUserInteractionEnabled = false
                addSubview(view)
                checkmark = view
                return view
            }()
            view.isHidden = false
        } else {
            checkmark?.isHidden = true
        }
        refreshFocusLook()
        setNeedsLayout()
    }

    private func primaryAction() {
        guard let target, let row else { return }
        switch mode {
        case .selection?: row.actions.tune()
        case .select?: row.actions.onChannelSelect?()
        case .preview?:
            row.focusChanged(target, isFocused: true)
            row.actions.selectForPreview?()
        case .menu?, nil: break
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelAsyncLogo() }
    }

    private func cancelAsyncLogo() {
        asyncLogoTask?.cancel()
        asyncLogoTask = nil
        asyncLogoIdentity = nil
    }

    private func showGlyph(_ symbol: String, rowHeight: CGFloat) {
        let view = glyph ?? {
            let view = UIImageView()
            view.contentMode = .scaleAspectFit
            view.tintColor = .white
            view.isUserInteractionEnabled = false
            addSubview(view)
            glyph = view
            return view
        }()
        view.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: rowHeight))
        view.isHidden = false
    }

    private func resolveUnsyncedLogo(
        identity: ThemedChannelLogoIdentity, variants: [URL]?, regionLabel: String?, model: PrototypeGuideGlassRowModel
    ) {
        guard asyncLogoIdentity != identity || asyncLogoTask == nil else { return }
        asyncLogoTask?.cancel()
        asyncLogoIdentity = identity
        let channelID = model.channel.id
        asyncLogoTask = Task(priority: .utility) { [weak self] in
            let cache = ThemedChannelLogoArtworkCache.shared
            var ready = cache.contains(identity)
            if !ready {
                ready = await Task.detached(priority: .utility) {
                    cache.restoreFromStore(identity: identity, variants: variants)
                }.value
            }
            if !ready, !Task.isCancelled {
                let urls = variants.map { Array($0.prefix(5)) } ?? [identity.url]
                var fetched: [URL: Data] = [:]
                for url in urls {
                    if Task.isCancelled { return }
                    if let bytes = await LiveTVLogoImageStore.shared.data(for: url) { fetched[url] = bytes }
                }
                guard !Task.isCancelled, !fetched.isEmpty else { return }
                let bytesByURL = fetched
                ready = await Task.detached(priority: .utility) {
                    let outcome: ThemedChannelLogoArtworkCache.WriteOutcome = if let variants {
                        cache.storeNetworkLogo(identity: identity, variants: variants, knownUnprepared: true) { bytesByURL[$0] }
                    } else {
                        cache.store(identity: identity, knownUnprepared: true) { bytesByURL[identity.url] }
                    }
                    return outcome != .unavailable
                }.value
            }
            guard !Task.isCancelled, ready, let self, self.asyncLogoIdentity == identity,
                  let current = self.model, current.channel.id == channelID else { return }
            self.asyncLogoTask = nil
            let drawn = self.logo.apply(.init(
                name: current.channel.name, identity: identity, size: self.logoCellSize(current),
                qualityBadge: current.plate.qualityBadge,
                regionLabel: current.plate.qualityBadge == nil ? regionLabel : nil,
                isLightTheme: current.plate.isLightTheme))
            guard drawn else { return }
            self.name.isHidden = true
            self.nameBadge.isHidden = true
            self.glyph?.isHidden = true
            self.logo.isHidden = false
            self.refreshFocusLook()
            self.setNeedsLayout()
        }
    }

    private func drawMark(_ model: PrototypeGuideGlassRowModel, logoModel: LiveTVModel?) {
        let plate = model.plate
        logo.isHidden = true
        name.isHidden = true
        nameBadge.isHidden = true
        glyph?.isHidden = true
        switch plate.mark {
        case .unsynced:
            if let symbol = logoModel?.sportsGlyphSymbol(for: model.channel) {
                cancelAsyncLogo()
                showGlyph(symbol, rowHeight: model.rowHeight)
                return
            }
            let url = logoModel?.effectiveLogoURL(for: model.channel) ?? model.channel.displayedLogoURL
            guard let url else {
                cancelAsyncLogo()
                frameSpan("plate.name") { drawName(model) }
                return
            }
            let identity = ThemedChannelLogoIdentity(
                url: url, providerRequestsDarkBackground: model.channel.logoNeedsDarkBackground)
            let regionLabel = plate.qualityBadge == nil ? logoModel?.regionLabel(for: model.channel) : nil
            let drawn = frameSpan("plate.logo") { logo.apply(.init(
                name: model.channel.name, identity: identity, size: logoCellSize(model),
                qualityBadge: plate.qualityBadge, regionLabel: regionLabel, isLightTheme: plate.isLightTheme)) }
            if drawn {
                cancelAsyncLogo()
                logo.isHidden = false
            } else {
                frameSpan("plate.name") { drawName(model) }
                resolveUnsyncedLogo(
                    identity: identity, variants: LiveTVNetworkLogoRegistry.shared.variants(for: url),
                    regionLabel: regionLabel, model: model)
            }
        case .logo(let identity, let regionLabel):
            cancelAsyncLogo()
            let drawn = frameSpan("plate.logo") { logo.apply(.init(
                name: model.channel.name, identity: identity, size: logoCellSize(model),
                qualityBadge: plate.qualityBadge, regionLabel: plate.qualityBadge == nil ? regionLabel : nil,
                isLightTheme: plate.isLightTheme)) }
            if drawn { logo.isHidden = false } else { frameSpan("plate.name") { drawName(model) } }
        case .glyph(let symbol):
            cancelAsyncLogo()
            showGlyph(symbol, rowHeight: model.rowHeight)
        case .name:
            cancelAsyncLogo()
            drawName(model)
        }
    }

    private func drawName(_ model: PrototypeGuideGlassRowModel) {
        let scale = self.scale
        let font = UIFont.systemFont(ofSize: PrototypeGuidePlateContent.nameFontSize * scale, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.maximumLineHeight = font.lineHeight - scale
        paragraph.minimumLineHeight = font.lineHeight - scale
        name.attributedText = NSAttributedString(
            string: PrototypeGuidePlateContent.breakableName(model.channel.name),
            attributes: [.font: font, .foregroundColor: UIColor.white.withAlphaComponent(0.88), .paragraphStyle: paragraph])
        name.isHidden = false
        if let badge = model.plate.qualityBadge {
            GuideChannelLogoView.styleBadge(nameBadge, text: badge, fontSize: PrototypeGuidePlateContent.badgeFontSize * scale)
            nameBadge.isHidden = false
        }
    }

    private var zoneWidth: CGFloat {
        guard let model else { return 1 }
        return max(1, model.stationWidth - (LiveTVLayout.plateLeadingInset + LiveTVLayout.plateLogoTrailingInset) * scale)
    }

    private func logoCellSize(_ model: PrototypeGuideGlassRowModel) -> CGSize {
        CGSize(width: PrototypeGuidePlateContent.logoReferenceWidth(zoneWidth: zoneWidth, scale: scale),
               height: PrototypeGuidePlateContent.logoCellHeight(
                rowHeight: min(model.rowHeight, model.plateContentHeight ?? model.rowHeight)))
    }

    override func layoutSubviews() {
        #if DEBUG
        let frameSpanStart = LiveTVFrameSpans.begin(); defer { LiveTVFrameSpans.end("plate.layout", frameSpanStart) }
        #endif
        super.layoutSubviews()
        guard let model else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let rtl = model.isRightToLeft
        let width = bounds.width, height = bounds.height
        func place(_ x: CGFloat, _ w: CGFloat) -> CGFloat { rtl ? width - x - w : x }
        let scale = self.scale
        let leading = LiveTVLayout.plateLeadingInset * scale
        let zoneX = leading
        let zone = zoneWidth
        let cell = logoCellSize(model)
        let cellY = (height - cell.height) / 2
        logo.frame = CGRect(x: place(zoneX + (zone - cell.width) / 2, cell.width), y: cellY, width: cell.width, height: cell.height)
        if let glyph, !glyph.isHidden {
            let inset = min(cell.width, cell.height) * 0.18
            glyph.frame = CGRect(x: place(zoneX + (zone - cell.width) / 2, cell.width), y: cellY,
                                 width: cell.width, height: cell.height).insetBy(dx: inset, dy: inset)
        }
        if !name.isHidden {
            let badgeFont = PrototypeGuidePlateContent.badgeFontSize * scale
            let hasBadge = !nameBadge.isHidden
            let maxWidth = PrototypeGuidePlateContent.nameMaxWidth(
                zoneWidth: zone, hasBadge: hasBadge, badgeRoom: (badgeFont * 2.5).rounded())
            let size = name.sizeThatFits(CGSize(width: maxWidth, height: height))
            let textSize = CGSize(width: min(maxWidth, ceil(size.width)), height: min(height, ceil(size.height)))
            let origin = CGPoint(x: zoneX + (zone - textSize.width) / 2, y: (height - textSize.height) / 2)
            name.frame = CGRect(x: place(origin.x, textSize.width), y: origin.y, width: textSize.width, height: textSize.height)
            if hasBadge {
                let badge = GuideChannelLogoView.badgeSize(nameBadge.attributedText?.string ?? "", fontSize: badgeFont)
                let x = rtl ? name.frame.minX - badge.width : name.frame.maxX
                nameBadge.frame = CGRect(x: x, y: origin.y - badgeFont * 1.34 * 0.22, width: badge.width, height: badge.height)
            }
        }
        if let checkmark, !checkmark.isHidden {
            let side = checkmark.intrinsicContentSize
            checkmark.frame = CGRect(x: rtl ? 10 : width - side.width - 10, y: 10, width: side.width, height: side.height)
        }
    }

    override var canBecomeFocused: Bool {
        guard let target, let row else { return false }
        return row.canFocus(target)
    }

    private func retarget(to new: LiveTVGuideFocusTarget, keepingFocus: Bool) {
        let old = target
        target = new
        guard keepingFocus, let old, old != new, let row else { return }
        row.focusChanged(old, isFocused: false)
        row.focusChanged(new, isFocused: true)
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focused = context.nextFocusedItem === self
        guard focused != hasFocusLook else { return }
        hasFocusLook = focused
        refreshFocusLook()
        guard let target else { return }
        row?.focusChanged(target, isFocused: focused)
    }

    func refreshFocusLook() {
        let lit = (hasFocusLook || row?.isTouchSelected(target) == true) && row?.defersFocusLook != true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundColor = lit ? UIColor.white.withAlphaComponent(PrototypePlayingGlass.focusedPlateFillOpacity) : .clear
        let markAlpha: CGFloat = model?.dimsUnmatched == true && model?.channelMatches != true && !lit
            ? PrototypeSearchGuideMark.recededLogoOpacity : 1
        for view in [logo, name, nameBadge, glyph].compactMap({ $0 }) as [UIView] where view.alpha != markAlpha {
            view.alpha = markAlpha
        }
        CATransaction.commit()
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }) { alpha = 0.85 }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }) { alpha = 1 }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }) { alpha = 1 }
        super.pressesCancelled(presses, with: event)
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard mode == .selection || mode == .preview else {
            return super.contextMenuInteraction(interaction, configurationForMenuAtLocation: location)
        }
        guard let target, let row else { return nil }
        let items = row.menu(for: target)
        return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: items) })
    }

    override var accessibilityLabel: String? {
        get { model?.channel.name }
        set {}
    }

    override var accessibilityValue: String? {
        get { model.map { $0.text("Channel \($0.channel.number)") } }
        set {}
    }

    override var accessibilityHint: String? {
        get {
            guard let model else { return nil }
            return model.text(model.selectionAction ?? (mode == .preview ? "Play channel" : "Channel actions"))
        }
        set {}
    }

    override var accessibilityTraits: UIAccessibilityTraits {
        get { model?.playing == true || model?.selectionMarked == true ? [.button, .selected] : .button }
        set {}
    }

    override var accessibilityIdentifier: String? {
        get { model.map { "live-tv-channel-\($0.section.rawValue)-\($0.channel.number)" } }
        set {}
    }
}
#endif
