#if os(tvOS)
import CoreModels
import SwiftUI

/// The sample is drawn inside the card; moving focus never opens an actual channel.
public struct LiveTVPreviewStylePicker: View {
    let selection: LiveTVPreviewStyle?
    let isIntroduction: Bool
    let choose: (LiveTVPreviewStyle) -> Void
    @FocusState private var focus: LiveTVPreviewStyle?
    @Environment(\.themePalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(selection: LiveTVPreviewStyle?, isIntroduction: Bool = false,
                choose: @escaping (LiveTVPreviewStyle) -> Void) {
        self.selection = selection
        self.isIntroduction = isIntroduction
        self.choose = choose
    }

    public var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 20)) : AnyLayout(HStackLayout(alignment: .top, spacing: 20))
        layout {
            ForEach(LiveTVPreviewStyle.allCases, id: \.self) { style in
                PreviewCard(title: style.title, isSelected: selection == style, accent: palette.accent,
                            compact: true, swatchAspectRatio: 16 / 9, titleLineLimit: nil,
                            titleSizeGroup: LiveTVPreviewStyle.allCases.map(\.title), action: { choose(style) }) {
                    LiveTVPreviewSwatch(style: style, focused: focus == style)
                }
                .focused($focus, equals: style)
                .accessibilityLabel(Text(style.title))
                .accessibilityAddTraits(selection == style ? .isSelected : [])
                .accessibilityIdentifier(style.identifier)
            }
        }
        .focusSection()
        .defaultFocus($focus, isIntroduction ? .behindGuide : nil)
        .onAppear { if isIntroduction { focus = .behindGuide } }
    }
}

private extension LiveTVPreviewStyle {
    var title: LocalizedStringResource {
        switch self {
        case .behindGuide: "Behind the guide"
        case .topRight: "Top right"
        case .off: "No preview"
        }
    }

    var identifier: String {
        switch self {
        case .behindGuide: "live-tv-preview-enable"
        case .topRight: "live-tv-preview-corner"
        case .off: "live-tv-preview-disable"
        }
    }
}

private struct LiveTVPreviewSwatch: View {
    let style: LiveTVPreviewStyle
    let focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var motionStart: Date?

    var body: some View {
        let animates = focused && !reduceMotion && style != .off && scenePhase == .active
        TimelineView(.animation(minimumInterval: 1 / 24, paused: !animates)) { timeline in
            let elapsed = animates ? motionStart.map { max(0, timeline.date.timeIntervalSince($0)) } ?? 0 : 0
            LiveTVPreviewIllustration(style: style, elapsed: elapsed)
        }
        .onChange(of: animates, initial: true) { _, active in motionStart = active ? .now : nil }
    }
}

struct LiveTVPreviewIllustration: View {
    let style: LiveTVPreviewStyle
    let elapsed: TimeInterval
    private let guideRadius: CGFloat = 6

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 160, y: size.height / 90)
            let screen = CGRect(x: 0, y: 0, width: 160, height: 90)
            context.fill(Path(screen), with: .color(Color(white: 0.12)))
            if style != .off {
                let frame = style == .behindGuide ? screen : CGRect(x: 99, y: 6, width: 55, height: 31)
                // Open with the cable car clear of the title; it can still cross the entire frame.
                let phase = (0.55 + elapsed / 8).truncatingRemainder(dividingBy: 1)
                drawBroadcast(in: frame, phase: phase, context: context)
            }
            func bar(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color) {
                context.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: 1.5),
                             with: .color(color))
            }
            bar(7, 17, 47, 4, .white)
            bar(7, 25, 30, 2, .white.opacity(0.65))
            let guide = Path(roundedRect: CGRect(x: 5, y: 41, width: 150, height: 57),
                             cornerRadius: guideRadius, style: .continuous)
            context.fill(guide, with: .color(.black.opacity(0.62)))
            context.clip(to: guide)
            for (row, width) in [CGFloat(49), 68, 36, 57].enumerated() {
                let y = CGFloat(45 + row * 13)
                bar(8, y, 22, 10, .white.opacity(0.3))
                bar(33, y, width, 10, .white.opacity(row == 0 ? 0.65 : 0.24))
                bar(36 + width, y, 116 - width, 10, .white.opacity(0.18))
            }
        }
        .clipShape(.rect(cornerRadius: PlozzTheme.Metrics.Radius.content))
        .accessibilityHidden(true)
    }

    private func drawBroadcast(in frame: CGRect, phase: Double, context: GraphicsContext) {
        var scene = context
        scene.clip(to: Path(roundedRect: frame, cornerRadius: style == .topRight ? guideRadius : 0, style: .continuous))
        scene.translateBy(x: frame.minX, y: frame.minY)
        scene.scaleBy(x: frame.width / 160, y: frame.height / 90)
        let pan = CGFloat(sin(phase * 2 * .pi))
        scene.fill(Path(CGRect(x: 0, y: 0, width: 160, height: 90)), with: .linearGradient(
            Gradient(colors: [Color(red: 0.13, green: 0.44, blue: 0.56), Color(red: 0.96, green: 0.72, blue: 0.42)]),
            startPoint: CGPoint(x: 22 * pan, y: 0), endPoint: CGPoint(x: 125 + 22 * pan, y: 90)))
        scene.fill(Path(ellipseIn: CGRect(x: 110 + 8 * pan, y: 10, width: 17, height: 17)), with: .color(.white.opacity(0.86)))
        func ridge(_ peaks: [CGPoint], offset: CGFloat, color: Color) {
            var layer = scene
            layer.translateBy(x: offset, y: 0)
            var ridge = Path()
            ridge.addLines(peaks)
            ridge.addLine(to: CGPoint(x: 200, y: 90))
            ridge.addLine(to: CGPoint(x: -40, y: 90))
            ridge.closeSubpath()
            layer.fill(ridge, with: .color(color))
        }
        ridge([.init(x: -40, y: 34), .init(x: 2, y: 53), .init(x: 48, y: 24), .init(x: 79, y: 46),
               .init(x: 108, y: 29), .init(x: 156, y: 55), .init(x: 200, y: 31)],
              offset: 19 * pan, color: Color(red: 0.24, green: 0.44, blue: 0.47))
        ridge([.init(x: -40, y: 64), .init(x: 8, y: 40), .init(x: 69, y: 74), .init(x: 125, y: 47),
               .init(x: 163, y: 64), .init(x: 200, y: 44)],
              offset: 34 * pan, color: Color(red: 0.1, green: 0.29, blue: 0.34))
        var cable = Path()
        cable.move(to: CGPoint(x: 0, y: 6))
        cable.addLine(to: CGPoint(x: 160, y: 32))
        scene.stroke(cable, with: .color(.black.opacity(0.72)), lineWidth: 1)
        let x = -12 + phase * 184
        let y = 6 + x * 26 / 160
        scene.fill(Path(CGRect(x: x - 0.7, y: y, width: 1.4, height: 5)), with: .color(.black))
        scene.fill(Path(roundedRect: CGRect(x: x - 7, y: y + 4, width: 14, height: 10), cornerRadius: 2),
                   with: .color(Color(red: 0.98, green: 0.43, blue: 0.23)))
        scene.fill(Path(CGRect(x: x - 5, y: y + 5.5, width: 10, height: 3)), with: .color(.white.opacity(0.85)))
    }
}
#endif
