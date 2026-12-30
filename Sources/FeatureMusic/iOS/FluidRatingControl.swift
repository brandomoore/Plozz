// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
#if os(iOS)
import SwiftUI
import CoreModels

// MARK: - Tunables
enum RatingTuning {
    static let starCount = 5
    static let stripStarSize: CGFloat = 30
    static let stripStarSpacing: CGFloat = 10
    static let moveSlop: CGFloat = 10
    static let longPressDuration: Double = 0.18
    static let revealYOffset: CGFloat = -78
    static let clearRevealDelay: Double = 0.5
    static let clearRowHeight: CGFloat = 44
    static let revealCornerRadius: CGFloat = 24
    static let revealTailBase: CGFloat = 52
    static let revealTailHeight: CGFloat = 17
    static let revealTailShoulder: CGFloat = 0.5
    static let revealTailTip: CGFloat = 6
    static let tint: Color = .primary
    static let inactiveTint: Color = .secondary
}

struct TailedBubble: Shape {
    var cornerRadius: CGFloat = RatingTuning.revealCornerRadius
    var tailBase: CGFloat = RatingTuning.revealTailBase
    var tailHeight: CGFloat = RatingTuning.revealTailHeight
    var tailShoulder: CGFloat = RatingTuning.revealTailShoulder
    var tailTip: CGFloat = RatingTuning.revealTailTip
    var tailX: CGFloat? = nil
    var tailUp: Bool = false

    func path(in rect: CGRect) -> Path {
        let p = bottomTailPath(in: rect)
        guard tailUp else { return p }
        return p.applying(CGAffineTransform(a: 1, b: 0, c: 0, d: -1,
                                            tx: 0, ty: rect.minY + rect.maxY))
    }

    private func bottomTailPath(in rect: CGRect) -> Path {
        let r = min(cornerRadius, min(rect.width, rect.height - tailHeight) / 2)
        let w = rect.width
        let bottom = rect.maxY - tailHeight        // body's bottom edge (tail base)
        let baseHalf = tailBase / 2
        let cx = min(max(tailX ?? rect.midX, rect.minX + r + baseHalf),
                     rect.maxX - r - baseHalf)
        let tipY = rect.maxY

        var p = Path()
        p.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        p.addLine(to: CGPoint(x: w - r, y: rect.minY))
        p.addArc(center: CGPoint(x: w - r, y: rect.minY + r), radius: r,
                 startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: w, y: bottom - r))
        p.addArc(center: CGPoint(x: w - r, y: bottom - r), radius: r,
                 startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: cx + baseHalf, y: bottom))
        p.addCurve(to: CGPoint(x: cx, y: tipY),
                   control1: CGPoint(x: cx + baseHalf * tailShoulder, y: bottom),
                   control2: CGPoint(x: cx + tailTip, y: tipY))
        p.addCurve(to: CGPoint(x: cx - baseHalf, y: bottom),
                   control1: CGPoint(x: cx - tailTip, y: tipY),
                   control2: CGPoint(x: cx - baseHalf * tailShoulder, y: bottom))
        p.addLine(to: CGPoint(x: rect.minX + r, y: bottom))
        p.addArc(center: CGPoint(x: rect.minX + r, y: bottom - r), radius: r,
                 startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(center: CGPoint(x: rect.minX + r, y: rect.minY + r), radius: r,
                 startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}

// MARK: - Rating math
enum RatingMath {
    static func stripWidth(starSize: CGFloat = RatingTuning.stripStarSize,
                           spacing: CGFloat = RatingTuning.stripStarSpacing) -> CGFloat {
        CGFloat(RatingTuning.starCount) * starSize
            + CGFloat(RatingTuning.starCount - 1) * spacing
    }

    /// Measure x from the first star's leading edge. A negative x clears the rating rather than
    /// selecting half a star.
    static func rating(atX x: CGFloat,
                       starSize: CGFloat = RatingTuning.stripStarSize,
                       spacing: CGFloat = RatingTuning.stripStarSpacing) -> Double? {
        if x < 0 { return nil }
        let pitch = starSize + spacing
        let index = Int(x / pitch)
        if index >= RatingTuning.starCount { return 5.0 }
        let within = x - CGFloat(index) * pitch
        let value = within < starSize / 2 ? Double(index) + 0.5 : Double(index) + 1.0
        return min(value, 5.0)
    }
}

// MARK: - Selection haptics
final class RatingHaptic {
#if canImport(UIKit)
    private let generator = UISelectionFeedbackGenerator()
    func prepare() { generator.prepare() }
    func tick() {
        generator.selectionChanged()
        generator.prepare()
    }
#else
    func prepare() {}
    func tick() {}
#endif
}

// MARK: - Star strip
struct RatingStripView: View {
    let value: Double?
    var starSize: CGFloat = RatingTuning.stripStarSize
    var spacing: CGFloat = RatingTuning.stripStarSpacing
    var onPreview: ((Double?) -> Void)? = nil
    var onCommit: ((Double?) -> Void)? = nil

    @State private var tracking = false
    @State private var lastReported: Double?
    private let haptic = RatingHaptic()

    private var isInteractive: Bool { onCommit != nil }

    var body: some View {
        let stars = HStack(spacing: spacing) {
            ForEach(0..<RatingTuning.starCount, id: \.self) { i in
                Image(mozz: symbol(for: i))
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(isFilled(i) ? RatingTuning.tint : RatingTuning.inactiveTint)
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: starSize, height: starSize)
            }
        }

        if isInteractive {
            stars
                .padding(.vertical, max(0, (PlayerControlMetrics.minHit - starSize) / 2))
                .contentShape(Rectangle())
                .gesture(dragGesture)
                .animation(.snappy(duration: 0.12), value: value)
        } else {
            stars.animation(.snappy(duration: 0.12), value: value)
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { event in
                if !tracking { haptic.prepare(); tracking = true; lastReported = value }
                let v = RatingMath.rating(atX: event.location.x, starSize: starSize, spacing: spacing)
                if v != lastReported {
                    haptic.tick()
                    lastReported = v
                }
                onPreview?(v)
            }
            .onEnded { event in
                let v = RatingMath.rating(atX: event.location.x, starSize: starSize, spacing: spacing)
                onCommit?(v)
                tracking = false
            }
    }

    private func symbol(for index: Int) -> String {
        let v = value ?? 0
        let starValue = Double(index + 1)
        if v >= starValue { return "star.fill" }
        if v >= starValue - 0.5 { return "star.leadinghalf.filled" }
        return "star"
    }

    private func isFilled(_ index: Int) -> Bool {
        (value ?? 0) >= Double(index + 1) - 0.5
    }
}

// MARK: - Rating bubble body (shared)
struct RatingBubbleContent: View {
    let initialRating: Double?
    let onSet: (Double?) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var current: Double?
    @State private var showClear: Bool
    @State private var clearWork: DispatchWorkItem?

    init(rating: Double?, onSet: @escaping (Double?) -> Void) {
        self.initialRating = rating
        self.onSet = onSet
        _current = State(initialValue: rating)
        _showClear = State(initialValue: (rating ?? 0) > 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            RatingStripView(
                value: current,
                onPreview: { previewing($0) },
                onCommit: { committed($0) }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Rating")
            .accessibilityValue(current.map { Text("\(LikeControl.format($0)) stars") } ?? Text("No rating"))
            .accessibilityAdjustableAction { direction in
                adjust(direction)
            }

            if showClear {
                Button {
                    setClear(false)
                    current = nil
                    onSet(nil)
                } label: {
                    Text("Clear")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 24)
                        .frame(maxWidth: .infinity)
                        .frame(height: RatingTuning.clearRowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .transition(.opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.13)))
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .padding(.bottom, showClear ? 6 : 24)
    }

    private func previewing(_ value: Double?) {
        current = value
    }

    private func committed(_ value: Double?) {
        current = value
        onSet(value)
        scheduleClear(to: (value ?? 0) > 0)
    }

    private func scheduleClear(to target: Bool) {
        clearWork?.cancel()
        guard target != showClear else { return }
        let work = DispatchWorkItem { applyShowClear(target) }
        clearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + RatingTuning.clearRevealDelay, execute: work)
    }

    private func setClear(_ on: Bool) {
        clearWork?.cancel()
        applyShowClear(on)
    }

    private func applyShowClear(_ target: Bool) {
        guard target != showClear else { return }
        if reduceMotion {
            showClear = target
        } else {
            withAnimation(target ? .smooth(duration: 0.55) : .easeOut(duration: 0.18)) {
                showClear = target
            }
        }
    }

    private func adjust(_ direction: AccessibilityAdjustmentDirection) {
        let step = 0.5
        let base = current ?? 0
        let next = direction == .increment ? min(base + step, 5) : max(base - step, 0)
        current = next == 0 ? nil : next
        onSet(current)
        setClear((current ?? 0) > 0)
    }
}

struct PlayerRatingAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct RatingReveal: Equatable {
    var preview: Double?
}

struct RatingRevealKey: PreferenceKey {
    static let defaultValue: RatingReveal? = nil
    static func reduce(value: inout RatingReveal?, nextValue: () -> RatingReveal?) {
        value = nextValue() ?? value
    }
}

// MARK: - Player fluid rating control
struct FluidRatingControl: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var rating: Double?
    let onSet: (Double?) -> Void
    var onRequestPicker: () -> Void
    var emitsAnchor: Bool = true
    var hostReveal: Bool = false
    var glyphSize: CGFloat = PlayerControlMetrics.utilityGlyph

    @State private var preview: Double?
    @State private var isDragging = false
    @State private var stripFrame: CGRect = .zero
    @State private var lastHapticValue: Double?
    @State private var touchDownAt: Date?
    @State private var lastX: CGFloat = 0
    @State private var revealWork: DispatchWorkItem?
    @State private var pressed = false
    @State private var pressedAt = Date.now
    @State private var pendingLift: DispatchWorkItem?

    private let haptic = RatingHaptic()
    private let space = "fluidRating"

    var body: some View {
        surface
            .anchorPreference(key: PlayerRatingAnchorKey.self,
                              value: .bounds) { emitsAnchor ? $0 : nil }
            .preference(key: RatingRevealKey.self,
                        value: (hostReveal && isDragging) ? RatingReveal(preview: preview) : nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Rating")
            .accessibilityValue(rating.map { Text("\(LikeControl.format($0)) stars") } ?? Text("No rating"))
            .accessibilityAdjustableAction { direction in accessibilityAdjust(direction) }
    }

    @ViewBuilder private var surface: some View {
        if reduceMotion {
            collapsedStar
                .playerHitTarget()
                .onTapGesture { onRequestPicker() }
        } else {
            collapsedStar
                // Measure before the press transform so scaling the star doesn't
                // shift the drag targets.
                .background(starFrameReader)
                .background { pressWash }
                .scaleEffect(pressed ? PlayerButtonStyle.pressScale : 1)
                .opacity(pressed ? PlayerButtonStyle.pressOpacity : 1)
                .animation(PlayerButtonStyle.spring(down: pressed), value: pressed)
                .sensoryFeedback(trigger: pressed) { _, down in
                    down ? PlayerButtonStyle.pressHaptic : nil
                }
                .overlay(alignment: .center) {
                    if isDragging && !hostReveal { revealStrip.offset(y: RatingTuning.revealYOffset) }
                }
                .frame(minWidth: PlayerControlMetrics.minHit, minHeight: PlayerControlMetrics.minHit)
                .coordinateSpace(name: space)
                .contentShape(Rectangle())
                .gesture(rateGesture)
        }
    }

    private var pressWash: some View {
        Capsule()
            .fill(.primary.opacity(PlayerButtonStyle.washOpacity))
            .padding(-PlayerButtonStyle.washInset)
            .scaleEffect(pressed ? 1 : PlayerButtonStyle.washRestScale)
            .opacity(pressed ? 1 : 0)
            .animation(PlayerButtonStyle.washSpring, value: pressed)
            .allowsHitTesting(false)
    }

    private var starFrameReader: some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { stripFrame = centeredStrip(around: geo.frame(in: .named(space))) }
                .onChange(of: geo.frame(in: .named(space))) { _, new in
                    stripFrame = centeredStrip(around: new)
                }
        }
    }

    private func centeredStrip(around star: CGRect) -> CGRect {
        let w = RatingMath.stripWidth()
        return CGRect(x: star.midX - w / 2, y: star.midY, width: w, height: 0)
    }

    // MARK: Collapsed display (single star + number when rated)

    private var collapsedStar: some View {
        let rated = (rating ?? 0) > 0
        return HStack(spacing: 4) {
            Image(mozz: rated ? "star.fill" : "star")
                .resizable().scaledToFit()
                .frame(width: glyphSize, height: glyphSize)
            if let r = rating, r > 0 {
                Text(LikeControl.format(r))
                    .font(.title3).monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .foregroundStyle(rated ? RatingTuning.tint : .primary)
    }

    // MARK: Hold-drag reveal (self-contained overlay; non-interactive)

    private var revealStrip: some View {
        VStack(spacing: 14) {
            RatingStripView(value: preview)
            Text((preview ?? 0) > 0 ? LikeControl.format(preview!) + " stars" : "No rating")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.top, 26)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .padding(.bottom, RatingTuning.revealTailHeight)
        .glassBackground(TailedBubble())
        .transition(.scale(scale: 0.9).combined(with: .opacity))
        .allowsHitTesting(false)
    }

    private var rateGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
            .onChanged { value in
                lastX = value.location.x
                if touchDownAt == nil {
                    touchDownAt = Date()
                    haptic.prepare()
                    scheduleReveal()
                    press()
                }
                let moved = hypot(value.translation.width, value.translation.height) > RatingTuning.moveSlop
                if moved && !isDragging { engage() }
                if isDragging { updatePreview(forX: value.location.x) }
            }
            .onEnded { value in
                revealWork?.cancel(); revealWork = nil
                lift()
                let elapsed = touchDownAt.map { Date().timeIntervalSince($0) } ?? 0
                let moved = hypot(value.translation.width, value.translation.height) > RatingTuning.moveSlop
                if isDragging {
                    updatePreview(forX: value.location.x)
                    commit(preview)
                    endDragging()
                } else if !moved && elapsed < RatingTuning.longPressDuration + 0.25 {
                    onRequestPicker()
                }
                touchDownAt = nil
            }
    }

    private func scheduleReveal() {
        let work = DispatchWorkItem {
            guard touchDownAt != nil, !isDragging else { return }
            engage()
            updatePreview(forX: lastX)
        }
        revealWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + RatingTuning.longPressDuration, execute: work)
    }

    private func engage() {
        guard !isDragging else { return }
        preview = rating
        lastHapticValue = rating
        cancelPress()
        withAnimation(.snappy(duration: 0.18)) { isDragging = true }
    }

    private func press() {
        pendingLift?.cancel()
        pendingLift = nil
        pressedAt = .now
        pressed = true
    }

    private func lift() {
        let remaining = PlayerButtonStyle.minimumHold
            - Date.now.timeIntervalSince(pressedAt)
        guard remaining > 0 else { pressed = false; return }
        let work = DispatchWorkItem { pressed = false }
        pendingLift = work
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
    }

    private func cancelPress() {
        pendingLift?.cancel()
        pendingLift = nil
        pressed = false
    }

    private func updatePreview(forX x: CGFloat) {
        let localX = x - stripFrame.minX
        let newValue = RatingMath.rating(atX: localX)
        if newValue != preview {
            preview = newValue
            if newValue != lastHapticValue {
                haptic.tick()
                lastHapticValue = newValue
            }
        }
    }

    private func endDragging() {
        withAnimation(.snappy(duration: 0.18)) { isDragging = false }
    }

    private func commit(_ newValue: Double?) {
        onSet(newValue)
    }

    private func accessibilityAdjust(_ direction: AccessibilityAdjustmentDirection) {
        let step = 0.5
        let base = rating ?? 0
        let next = direction == .increment ? min(base + step, 5) : max(base - step, 0)
        commit(next == 0 ? nil : next)
    }
}

#endif
