#if os(tvOS)
import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

enum PrototypeGuideTone: Equatable {
    case upcoming, onNow, ended, noData

    init(program: LiveTVProgram?, now: Date) {
        guard let program else {
            self = .noData
            return
        }
        if program.end <= now { self = .ended }
        else if program.start <= now { self = .onNow }
        else { self = .upcoming }
    }

    var fillOpacity: Double {
        switch self {
        case .upcoming, .onNow: PrototypePlayingGlass.cellFillOpacity
        case .ended, .noData: PrototypePlayingGlass.quietCellFillOpacity
        }
    }

    var inkOpacity: Double {
        switch self {
        case .upcoming: 1
        case .onNow: 0.8
        case .ended, .noData: PrototypePlayingGlass.quietInkOpacity
        }
    }
}

enum PrototypeGuideCellMetrics {
    static let minimumTitleWidth: CGFloat = 110
    static func showsTitle(cellWidth: CGFloat) -> Bool {
        cellWidth >= minimumTitleWidth
    }

    static func nowMarkerSize(fontSize: CGFloat) -> CGSize {
        CGSize(width: (fontSize * 0.9).rounded(), height: (fontSize * 0.55).rounded())
    }

    static func elapsedFillWidth(elapsed: CGFloat, cellWidth: CGFloat) -> CGFloat {
        guard elapsed > 0, cellWidth > 0 else { return 0 }
        return min(elapsed, cellWidth)
    }

    static func titleLead(offset: CGFloat, cellX: CGFloat, cellWidth: CGFloat) -> CGFloat {
        guard offset.isFinite, cellX.isFinite, cellWidth.isFinite else { return 0 }
        return min(max(0, offset - cellX), max(0, cellWidth - minimumTitleWidth))
    }

    static func rulerLabelLead(offset: CGFloat, tickX: CGFloat, tickWidth: CGFloat, labelWidth: CGFloat) -> CGFloat? {
        guard offset.isFinite, tickX.isFinite else { return 0 }
        let past = offset - tickX
        guard past > 0.5 else { return 0 }
        return past <= tickWidth - labelWidth ? past : nil
    }

    static let rulerLabelGap: CGFloat = 24

    static func isLeadingRulerLabel(offset: CGFloat, tickX: CGFloat, tickWidth: CGFloat) -> Bool {
        guard offset.isFinite, tickX.isFinite, tickWidth > 0 else { return false }
        let edge = max(0, offset) + 0.5
        return tickX <= edge && edge < tickX + tickWidth
    }

    static func rulerLabelWidth(fontSize: CGFloat) -> CGFloat { fontSize * 5.5 }

    static func continuesBeforeWindow(programStart: Date, slotStart: Date) -> Bool {
        programStart < slotStart
    }

    static func cornerRadii(radius: CGFloat, clipsLeading: Bool) -> RectangleCornerRadii {
        RectangleCornerRadii(
            topLeading: clipsLeading ? 0 : radius, bottomLeading: clipsLeading ? 0 : radius,
            bottomTrailing: radius, topTrailing: radius)
    }
}

enum PrototypeGuideEqMetrics {
    static let barWidth: CGFloat = 0.17
    static let barGap: CGFloat = 0.13
    static let height: CGFloat = 0.78
    static let cornerRadius: CGFloat = 0.1
    static let titleGap: CGFloat = 0.45
    static let period: TimeInterval = 1.1
    static let lowScale: CGFloat = 0.4
    static let delays: [TimeInterval] = [0, -0.35, -0.7]
    static let restingScales: [CGFloat] = [0.55, 1, 0.4]

    static func isShown(channelIsPlaying: Bool, phase: LiveTVProgramPhase) -> Bool {
        channelIsPlaying && phase == .onNow
    }

    static func scale(bar: Int, at time: TimeInterval) -> CGFloat {
        let progress = ((time - delays[bar]) / period).truncatingRemainder(dividingBy: 1)
        let wave = 0.5 - 0.5 * cos(2 * .pi * progress)
        return lowScale + (1 - lowScale) * CGFloat(wave)
    }

    static func width(fontSize: CGFloat) -> CGFloat { fontSize * (barWidth * 3 + barGap * 2) }
}

enum PrototypeGuideReminderMark: Equatable {
    case none
    case capsule(isSet: Bool)
    case bell

    static func resolve(tone: PrototypeGuideTone, isFocused: Bool, isSet: Bool) -> Self {
        guard tone == .upcoming else { return .none }
        if isFocused { return .capsule(isSet: isSet) }
        return isSet ? .bell : .none
    }

    var isSet: Bool {
        switch self {
        case let .capsule(isSet): isSet
        case .bell: true
        case .none: false
        }
    }

    static func accessibilityValue(tone: PrototypeGuideTone, isSet: Bool) -> LocalizedStringResource? {
        guard tone == .upcoming, isSet else { return nil }
        return "Reminder set"
    }
}

@MainActor
@Observable
final class PrototypeGuideFocusGate: Equatable {
    var isDeferred = false

    nonisolated static func == (lhs: PrototypeGuideFocusGate, rhs: PrototypeGuideFocusGate) -> Bool { lhs === rhs }
}

extension EnvironmentValues {
    @Entry var prototypeGuideFocusGate: PrototypeGuideFocusGate?
    @Entry var prototypeGuideFocusLit: Bool?
}

extension EnvironmentValues {
    @Entry var prototypeGuideAnimationsPaused = false
}

struct PrototypeGuideCellStyle: ButtonStyle {
    let tone: PrototypeGuideTone
    let cellWidth: CGFloat
    let elapsedWidth: CGFloat
    var clipsLeading = false
    var selected = false
    var focusChanged: ((Bool) -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        PrototypeGuideCellBody(
            configuration: configuration, tone: tone, cellWidth: cellWidth,
            elapsedWidth: elapsedWidth, clipsLeading: clipsLeading, selected: selected, focusChanged: focusChanged)
    }
}

private struct PrototypeGuideCellBody: View {
    let configuration: ButtonStyle.Configuration
    let tone: PrototypeGuideTone
    let cellWidth: CGFloat
    let elapsedWidth: CGFloat
    let clipsLeading: Bool
    let selected: Bool
    let focusChanged: ((Bool) -> Void)?
    @Environment(\.isFocused) private var focused
    @Environment(\.prototypeGuideFocusGate) private var gate

    var body: some View {
        let lit = selected || (focused && gate?.isDeferred != true)
        let shape = UnevenRoundedRectangle(
            cornerRadii: PrototypeGuideCellMetrics.cornerRadii(
                radius: LiveTVLayout.programRadius, clipsLeading: clipsLeading && Self.flattensContinuedPrograms),
            style: .continuous)
        configuration.label
            .background {
                ZStack {
                    shape.fill(lit ? Color.white : Color.white.opacity(tone.fillOpacity))
                    if tone == .onNow, lit || Self.restingTrackOpacity > 0 {
                        Rectangle()
                            .fill(lit ? Color.black.opacity(PrototypePlayingGlass.focusedTrackOpacity)
                                : Color.white.opacity(Self.restingTrackOpacity))
                            .frame(width: PrototypeGuideCellMetrics.elapsedFillWidth(elapsed: elapsedWidth, cellWidth: cellWidth))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .clipShape(shape)
                    }
                }
            }
            .environment(\.prototypeGuideFocusLit, lit)
            .zIndex(focused ? 1 : 0)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .transaction { $0.animation = nil }
            .onChange(of: focused, initial: true) { _, value in
                focusChanged?(value)
            }
    }

    static var flattensContinuedPrograms: Bool {
        true
    }

    private static var restingTrackOpacity: Double {
        0
    }
}

struct PrototypeGuidePlateStyle: ButtonStyle {
    var focusChanged: ((Bool) -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        PrototypeGuidePlateBody(configuration: configuration, focusChanged: focusChanged)
    }
}

private struct PrototypeGuidePlateBody: View {
    let configuration: ButtonStyle.Configuration
    let focusChanged: ((Bool) -> Void)?
    @Environment(\.isFocused) private var focused
    @Environment(\.prototypeGuideFocusGate) private var gate

    var body: some View {
        let lit = focused && gate?.isDeferred != true
        let shape = RoundedRectangle(cornerRadius: LiveTVLayout.rowRadius, style: .continuous)
        configuration.label
            .background {
                if lit { shape.fill(.white.opacity(PrototypePlayingGlass.focusedPlateFillOpacity)) }
            }
            .environment(\.prototypeGuideFocusLit, lit)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .transaction { $0.animation = nil }
            .onChange(of: focused, initial: true) { _, value in
                focusChanged?(value)
            }
    }
}

struct PrototypeGuideCellTitle: View {
    let program: LiveTVProgram
    let now: Date
    let cellWidth: CGFloat
    var channelIsPlaying = false
    var reminder: Reminder?
    @Environment(\.isFocused) private var isFocused
    @Environment(\.prototypeGuideFocusLit) private var focusLit
    private var focused: Bool { focusLit ?? isFocused }
    @ScaledMetric(relativeTo: .subheadline) private var baseFontSize = LiveTVLayout.guideFontSize
    @Environment(\.liveTVGuideDensity) private var density

    private var fontSize: CGFloat {
        baseFontSize
    }
    private var titleLines: Int {
        1
    }

    struct Reminder: Equatable {
        var isSet: Bool
    }

    static func ink(tone: PrototypeGuideTone, focused: Bool) -> Color {
        guard focused else { return Color.white.opacity(tone.inkOpacity) }
        return Color.black.opacity(tone == .ended ? PrototypePlayingGlass.focusedEndedInkOpacity : 1)
    }

    var body: some View {
        let tone = PrototypeGuideTone(program: program, now: now)
        let mark = reminder.map { PrototypeGuideReminderMark.resolve(tone: tone, isFocused: focused, isSet: $0.isSet) } ?? .none
        Group {
            if PrototypeGuideCellMetrics.showsTitle(cellWidth: cellWidth) {
                let ink = Self.ink(tone: tone, focused: focused)
                if mark == .none {
                    titleRow(ink: ink, truncates: true)
                } else {
                    withReminder(mark, ink: ink)
                }
            } else {
                Color.clear
            }
        }
        #if DEBUG && os(tvOS)
        .observesGuideProgramme(program)
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(program.title))
        .accessibilityValue(accessibilityValue(tone: tone))
    }

    private func accessibilityValue(tone: PrototypeGuideTone) -> Text {
        let times: Text = program.isContinuousLoop
            ? Text(verbatim: LiveTVProgram.loopTag)
            : Text("\(program.start, format: .dateTime.hour().minute()) to \(program.end, format: .dateTime.hour().minute())")
        guard let reminder, let words = PrototypeGuideReminderMark.accessibilityValue(tone: tone, isSet: reminder.isSet) else { return times }
        return times + Text(verbatim: ", ") + Text(words)
    }

    private func titleRow(ink: Color, truncates: Bool) -> some View {
        HStack(spacing: fontSize * PrototypeGuideEqMetrics.titleGap) {
            if PrototypeGuideEqMetrics.isShown(
                channelIsPlaying: channelIsPlaying, phase: LiveTVProgramPhase(program: program, now: now)) {
                PrototypeGuideEqBars(fontSize: fontSize, ink: ink)
            }
            Text(program.title)
                .font(PlozzTypography.font(size: fontSize, weight: focused ? .semibold : .medium))
                .foregroundStyle(ink)
                .lineLimit(truncates ? titleLines : 1)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: !truncates, vertical: false)
            if program.isContinuousLoop {
                Text(verbatim: LiveTVProgram.loopTag)
                    .font(PlozzTypography.font(size: fontSize * 0.8, weight: .semibold))
                    .foregroundStyle(ink.opacity(0.7))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }

    @ViewBuilder
    private func withReminder(_ mark: PrototypeGuideReminderMark, ink: Color) -> some View {
        if case .capsule = mark {
            ViewThatFits(in: .horizontal) {
                reminderRow(mark, ink: ink, label: true, truncates: false)
                reminderRow(mark, ink: ink, label: false, truncates: false)
                reminderRow(mark, ink: ink, label: false, truncates: true)
            }
        } else {
            ViewThatFits(in: .horizontal) {
                reminderRow(mark, ink: ink, label: false, truncates: false)
                reminderRow(mark, ink: ink, label: false, truncates: true)
            }
        }
    }

    private func reminderRow(_ mark: PrototypeGuideReminderMark, ink: Color, label: Bool, truncates: Bool) -> some View {
        HStack(spacing: fontSize * 0.6) {
            titleRow(ink: ink, truncates: truncates)
            Spacer(minLength: 0)
            PrototypeGuideReminderCapsule(isSet: mark.isSet, showsLabel: label, isFocused: focused, fontSize: fontSize, ink: ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PrototypeGuideReminderCapsule: View {
    let isSet: Bool
    let showsLabel: Bool
    let isFocused: Bool
    let fontSize: CGFloat
    let ink: Color

    var body: some View {
        HStack(spacing: fontSize * 0.28) {
            Image(systemName: isSet ? "bell.fill" : "bell")
                .font(PlozzTypography.font(size: fontSize * 0.8, weight: .semibold))
            if showsLabel {
                Text(isSet ? "Reminder Set" : "Remind Me")
                    .font(PlozzTypography.font(size: fontSize * 0.8, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .foregroundStyle(ink)
        .padding(.horizontal, fontSize * (showsLabel ? 0.5 : 0.3))
        .padding(.vertical, fontSize * 0.28)
        .background { if isFocused { Capsule().fill(Color.black.opacity(0.08)) } }
        .accessibilityHidden(true)
    }
}

struct PrototypeGuideEqBars: View {
    let fontSize: CGFloat
    let ink: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prototypeGuideAnimationsPaused) private var animationsPaused

    var body: some View {
        Bars(fontSize: fontSize, ink: UIColor(ink), animates: !reduceMotion && !animationsPaused)
            .frame(width: PrototypeGuideEqMetrics.width(fontSize: fontSize), height: fontSize * PrototypeGuideEqMetrics.height)
            .accessibilityHidden(true)
    }

    private struct Bars: UIViewRepresentable {
        let fontSize: CGFloat
        let ink: UIColor
        let animates: Bool

        func makeUIView(context: Context) -> PrototypeGuideGlassEqBars { PrototypeGuideGlassEqBars() }

        func updateUIView(_ view: PrototypeGuideGlassEqBars, context: Context) {
            if view.tintColor != ink { view.tintColor = ink }
            view.configure(fontSize: fontSize, animates: animates)
        }
    }
}

final class PrototypeGuideGlassEqBars: UIView {
    private let bars = (0..<3).map { _ in CALayer() }
    private var fontSize: CGFloat = 0
    private var animates = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        for bar in bars {
            bar.anchorPoint = CGPoint(x: 0.5, y: 1)
            layer.addSublayer(bar)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars { bar.backgroundColor = tintColor.cgColor }
        CATransaction.commit()
    }

    func configure(fontSize: CGFloat, animates: Bool) {
        guard fontSize != self.fontSize || animates != self.animates || bars[0].animation(forKey: "eq") == nil && animates else { return }
        self.fontSize = fontSize
        self.animates = animates
        stop()
        for (index, bar) in bars.enumerated() {
            if animates {
                let samples = 24
                let animation = CAKeyframeAnimation(keyPath: "transform.scale.y")
                animation.values = (0...samples).map { step in
                    PrototypeGuideEqMetrics.scale(
                        bar: index, at: PrototypeGuideEqMetrics.period * Double(step) / Double(samples))
                }
                animation.duration = PrototypeGuideEqMetrics.period
                animation.repeatCount = .infinity
                animation.calculationMode = .linear
                animation.isRemovedOnCompletion = false
                bar.add(animation, forKey: "eq")
            } else {
                bar.transform = CATransform3DMakeScale(1, PrototypeGuideEqMetrics.restingScales[index], 1)
            }
        }
        setNeedsLayout()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, animates, bars[0].animation(forKey: "eq") == nil else { return }
        configure(fontSize: fontSize, animates: true)
    }

    func stop() {
        for bar in bars {
            bar.removeAnimation(forKey: "eq")
            bar.transform = CATransform3DIdentity
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let width = fontSize * PrototypeGuideEqMetrics.barWidth
        let gap = fontSize * PrototypeGuideEqMetrics.barGap
        let height = bounds.height
        for (index, bar) in bars.enumerated() {
            let transform = bar.transform
            bar.transform = CATransform3DIdentity
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            bar.position = CGPoint(x: CGFloat(index) * (width + gap) + width / 2, y: height)
            bar.cornerRadius = fontSize * PrototypeGuideEqMetrics.cornerRadius
            bar.transform = transform
        }
        CATransaction.commit()
    }
}

struct PrototypeNameWithBadge: Layout {
    let maxWidth: CGFloat
    let badgeRise: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        return text.sizeThatFits(ProposedViewSize(width: min(maxWidth, proposal.width ?? maxWidth), height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let text = subviews.first else { return }
        text.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        guard subviews.count > 1 else { return }
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.minY - badgeRise), anchor: .topLeading, proposal: .unspecified)
    }
}

struct PrototypeGuidePlateContent: View {
    let channel: LiveTVChannel
    let size: CGSize
    @Environment(\.isFocused) private var isFocused
    @Environment(\.prototypeGuideFocusLit) private var focusLit
    private var focused: Bool { focusLit ?? isFocused }
    @Environment(LiveTVModel.self) private var logoModel: LiveTVModel?
    @Environment(\.liveTVGuideStationMarks) private var stationMarks

    private var scale: CGFloat { size.height / 82 }

    var body: some View {
        logoZone
        .padding(.leading, LiveTVLayout.plateLeadingInset * scale)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .contentShape(Rectangle())
    }

    static let nameFontSize: CGFloat = 21

    private func nameMark(width: CGFloat) -> some View {
        let badge = channel.guideQualityBadgeText()
        let badgeFont = Self.badgeFontSize * scale
        return PrototypeNameWithBadge(maxWidth: Self.nameMaxWidth(zoneWidth: width, hasBadge: badge != nil, badgeRoom: (badgeFont * 2.5).rounded()),
                                      badgeRise: badgeFont * 1.34 * 0.22) {
            Text(Self.breakableName(channel.name))
                .font(PlozzTypography.font(size: Self.nameFontSize * scale, weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))
                .multilineTextAlignment(.center)
                .lineSpacing(-1 * scale)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            if let badge { QualityBadge(text: badge, fontSize: badgeFont) }
        }
    }

    static func drawsNameAsMark(_ channel: LiveTVChannel, logoURL: URL?) -> Bool {
        logoURL == nil && channel.source != .plozz
    }

    static let badgeFontSize: CGFloat = 15

    static func nameMaxWidth(zoneWidth: CGFloat, hasBadge: Bool, badgeRoom: CGFloat) -> CGFloat {
        max(1, zoneWidth - 8 - (hasBadge ? badgeRoom : 0))
    }

    static func breakableName(_ name: String) -> String {
        name.replacingOccurrences(of: "/", with: "/\u{200B}")
    }

    static let logoScale: CGFloat = 1.12

    static func logoReferenceWidth(zoneWidth: CGFloat, scale: CGFloat) -> CGFloat {
        let reference = 252 * logoScale * scale
        let box = 164 * logoScale * scale
        return reference * min(1, zoneWidth / box)
    }

    static func logoCellHeight(rowHeight: CGFloat) -> CGFloat { rowHeight * logoScale }

    private var logoZone: some View {
        let zoneWidth = max(
            1, size.width - (LiveTVLayout.plateLeadingInset + LiveTVLayout.plateLogoTrailingInset) * scale)
        let synced = stationMarks.read(channel)
        return Group {
            if synced == .name
                || (synced == .unsynced
                    && Self.drawsNameAsMark(channel, logoURL: logoModel?.effectiveLogoURL(for: channel) ?? channel.displayedLogoURL)) {
                nameMark(width: zoneWidth)
            } else {
                LiveTVStationMark(
                    channel: channel,
                    plateSize: CGSize(
                        width: Self.logoReferenceWidth(zoneWidth: zoneWidth, scale: scale),
                        height: Self.logoCellHeight(rowHeight: size.height)),
                    cornerRadius: LiveTVLayout.rowRadius, usesBareLogo: true,
                    qualityBadge: channel.guideQualityBadgeText(), usesSyncedMarks: true)
                    .fixedSize()
            }
        }
        .frame(width: zoneWidth, height: size.height)
        #if DEBUG
        .observesGuidePlate(channel)
        #endif
    }
}

extension View {
    @ViewBuilder
    func programSlotClip() -> some View {
        self
    }

    @ViewBuilder
    func optionalContextMenu<Menu: View>(
        isAttached: Bool, @ViewBuilder content menu: () -> Menu
    ) -> some View {
        if isAttached { contextMenu { menu() } } else { self }
    }
}
#endif
