#if canImport(SwiftUI)
import SwiftUI
import UIKit
import CoreModels
import CoreUI

typealias SubtitleOverlayGeometry = CaptionGeometry

public struct SubtitleOverlayView: View {

    public var primary: [SubtitleCue]
    public var secondary: [SubtitleCue]
    public var secondaryActive: Bool
    public var style: SubtitleStyle
    public var isHDR: Bool
    public var videoRect: CGRect?
    public var activePictureRect: CGRect?
    public var sourceVideoAspectRatio: Double?
    public var controlsFrame: CGRect?
    public var controlsFrames: [CGRect]
    var retainsDialogueView = false

    public init(
        primary: [SubtitleCue],
        secondary: [SubtitleCue] = [],
        secondaryActive: Bool = false,
        style: SubtitleStyle,
        isHDR: Bool = false,
        videoRect: CGRect? = nil,
        activePictureRect: CGRect? = nil,
        sourceVideoAspectRatio: Double? = nil,
        controlsFrame: CGRect? = nil,
        controlsFrames: [CGRect] = []
    ) {
        self.primary = style.overridesASSStyling ? primary.map(\.removingASSMarkup) : primary
        self.secondary = style.overridesASSStyling ? secondary.map(\.removingASSMarkup) : secondary
        self.secondaryActive = secondaryActive
        self.style = style
        self.isHDR = isHDR
        self.videoRect = videoRect
        self.activePictureRect = activePictureRect
        self.sourceVideoAspectRatio = sourceVideoAspectRatio
        self.controlsFrame = controlsFrame
        self.controlsFrames = controlsFrames
    }

    static var baseFontSize: CGFloat {
        #if os(iOS)
        25
        #else
        42
        #endif
    }

    private var lumaScale: Double { isHDR ? style.hdrLuminanceScale : 1.0 }

    public var body: some View {
        GeometryReader { geo in
            let rect = videoRect ?? CGRect(origin: .zero, size: geo.size)
            let origin = geo.frame(in: .global).origin
            let controls = SubtitleOverlayGeometry.localControls(
                controlsFrames + (controlsFrame.map { [$0] } ?? []), style: style, origin: origin
            )
            ZStack {
                bitmapLayer(in: rect, bounds: CGRect(origin: .zero, size: geo.size), controls: controls)
                if retainsDialogueView, isHDR, style.positionReference == .screen, style.verticalAnchor == .bottom,
                   !secondaryActive, controlsFrames.isEmpty, controlsFrame == nil, rect.height > 0,
                   rect.maxY > 0, rect.maxY < geo.size.height,
                   primary.count <= 1, primary.allSatisfy({ !$0.isImage && !isSourcePositioned($0) }) {
                    letterboxDialogue(in: geo.size, videoBottom: rect.maxY)
                } else {
                    textLayer(in: geo.size, videoRect: rect, controls: controls)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .opacity(style.opacity)          // master opacity: text + bg + edge together
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Bitmap cues (PGS / DVB / DVD)

    @ViewBuilder
    private func bitmapLayer(in rect: CGRect, bounds: CGRect, controls: [CGRect]) -> some View {
        let cues = primary.filter(\.isImage)
        let images = cues.compactMap { cue -> SubtitleImage? in
            if case .image(let image) = cue.body { return image }
            return nil
        }
        let frames = SubtitleOverlayGeometry.BitmapLayout(
            style: style, videoRect: rect, activePictureRect: activePictureRect,
            sourceAspectRatio: sourceVideoAspectRatio.map { CGFloat($0) }, controls: controls
        ).frames(for: images, in: bounds)
        ForEach(Array(cues.enumerated()), id: \.element.id) { index, cue in
            if case .image(let img) = cue.body {
                let frame = frames[index]
                Image(decorative: img.cgImage, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .colorMultiply(Color(white: lumaScale))
            }
        }
    }

    // MARK: - Text cues (primary + secondary)

    private func letterboxDialogue(in size: CGSize, videoBottom: CGFloat) -> some View {
        let text: SubtitleText
        if case let .text(active)? = primary.first?.body { text = active } else { text = SubtitleText("") }
        return LetterboxDialogueSurface(
            line: StyledCueText(text: text, fontSize: Self.baseFontSize * style.fontScale,
                                fillColor: scaled(style.textColor), style: style, colorScale: lumaScale)
                .renderedLine.configuration,
            size: size, videoBottom: videoBottom, style: style
        )
        .frame(width: size.width, height: size.height)
    }

    static func dialogueImage(_ text: SubtitleText, style: SubtitleStyle, in bounds: CGRect,
                              scale: CGFloat) -> (SubtitleImage, CGRect)? {
        let line = SubtitleLineView()
        let fill = style.textColor
        let color = Color(.sRGB, red: fill.red, green: fill.green, blue: fill.blue, opacity: fill.alpha)
        line.configure(StyledCueText(text: text, fontSize: baseFontSize * style.fontScale,
                                     fillColor: color, style: style).renderedLine.configuration)
        let measured = line.measure(maxWidth: bounds.width * 0.92)
        guard measured.width > 0, measured.height > 0, measured.height <= bounds.height else { return nil }
        line.bounds = CGRect(origin: .zero, size: measured)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: measured, format: format).image { _ in
            line.draw(line.bounds)
        }
        guard let cgImage = image.cgImage else { return nil }
        let rect = LetterboxDialogueSurface.placement(measured, in: bounds, style: style)
        return (.init(cgImage: cgImage, normalizedRect: .zero), rect)
    }

    private static let titleSafeFraction: CGFloat = 0.05

    @ViewBuilder
    private func textLayer(in size: CGSize, videoRect: CGRect, controls: [CGRect]) -> some View {
        let bounds = CGRect(origin: .zero, size: size)
        let vertical = SubtitleOverlayGeometry.positionReference(
            style: style, video: videoRect, active: activePictureRect, bounds: bounds
        )
        // Picture analysis can revise the side bars mid-cue. Use only its vertical bounds
        // so dialogue does not drift sideways.
        let horizontal = SubtitleOverlayGeometry.positionReference(
            style: style, video: videoRect, active: nil, bounds: bounds
        )
        let reference = CGRect(x: horizontal.minX, y: vertical.minY,
                               width: horizontal.width, height: vertical.height)
        let text = primary.filter { !$0.isImage }
        let positioned = text.filter { isSourcePositioned($0) }
        let dialogue = text.filter { !isSourcePositioned($0) }

        ZStack {
            CaptionDialogue(style: style, size: size, reference: reference, controls: controls,
                            spacing: secondaryActive ? style.secondary?.gap ?? 0 : 0) {
                dialogueStack(dialogue)
            }

            ForEach(positioned) { cue in
                positionedCue(cue, videoRect: videoRect, bounds: CGRect(origin: .zero, size: size), controls: controls)
            }
        }
    }

    @ViewBuilder
    private func positionedCue(
        _ cue: SubtitleCue, videoRect: CGRect, bounds: CGRect, controls: [CGRect]
    ) -> some View {
        if case .text(let t) = cue.body, let layout = t.layout {
            let a = layout.alignment
            let text = StyledCueText(
                text: t,
                fontSize: Self.baseFontSize * style.fontScale,
                fillColor: scaled(style.textColor),
                textAlignment: a.textAlignment,
                style: style,
                colorScale: lumaScale
            )
            SubtitleSourcePositionLayout(
                layout: layout, videoRect: videoRect, controlsFrames: controls,
                titleSafeFraction: Self.titleSafeFraction
            ) { text }
            .frame(width: bounds.width, height: bounds.height)
        }
    }

    /// The two tracks rarely start and end cues together. Reserve a line for each so gaps in
    /// one track do not move the other.
    @ViewBuilder
    private func dialogueStack(_ dialogue: [SubtitleCue]) -> some View {
        if secondaryActive, let sec = style.secondary {
            let above = sec.placement == .above
            let secScale = sec.differentiate ? sec.relativeScale : 1.0
            let primaryLane = reservedLineHeight(scale: 1.0)
            let secondaryLane = reservedLineHeight(scale: secScale)
            if above {
                secondaryBlock().layoutValue(key: SubtitleLaneHeight.self, value: secondaryLane)
            }
            primaryBlock(dialogue).layoutValue(key: SubtitleLaneHeight.self, value: primaryLane)
            if !above {
                secondaryBlock().layoutValue(key: SubtitleLaneHeight.self, value: secondaryLane)
            }
        } else {
            primaryBlock(dialogue)
        }
    }

    private func reservedLineHeight(scale: Double) -> CGFloat {
        Self.baseFontSize * CGFloat(style.fontScale) * CGFloat(scale) * 1.25
    }

    @ViewBuilder
    private func primaryBlock(_ cues: [SubtitleCue]) -> some View {
        VStack(spacing: 2) {
            ForEach(cues) { cue in
                if case .text(let t) = cue.body {
                    StyledCueText(
                        text: t,
                        fontSize: Self.baseFontSize * style.fontScale,
                        fillColor: scaled(style.textColor),
                        style: style,
                        colorScale: lumaScale
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func secondaryBlock() -> some View {
        if let sec = style.secondary {
            let secFill = sec.differentiate ? scaled(sec.textColor) : scaled(style.textColor)
            let secScale = sec.differentiate ? sec.relativeScale : 1.0
            VStack(spacing: 2) {
                ForEach(secondary.filter { !$0.isImage }) { cue in
                    if case .text(let t) = cue.body {
                        StyledCueText(
                            text: t,
                            fontSize: Self.baseFontSize * style.fontScale * secScale,
                            fillColor: secFill,
                            style: style,
                            colorScale: lumaScale,
                            usesSourceColors: sec.differentiate ? false : nil
                        )
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func isSourcePositioned(_ cue: SubtitleCue) -> Bool {
        guard style.usesSourcePosition else { return false }
        if case .text(let t) = cue.body { return t.layout?.isSourcePositioned == true }
        return false
    }

    private func scaled(_ c: SubtitleStyle.Color) -> Color {
        let k = lumaScale
        return Color(.sRGB, red: c.red * k, green: c.green * k, blue: c.blue * k, opacity: c.alpha)
    }
}

private struct LetterboxDialogueSurface: UIViewRepresentable {
    final class Surface: UIView {
        let line = SubtitleLineView()
        override init(frame: CGRect) {
            super.init(frame: frame)
            isOpaque = false
            isUserInteractionEnabled = false
            addSubview(line)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }

    let line: SubtitleLineView.Config
    let size: CGSize
    let videoBottom: CGFloat
    let style: SubtitleStyle

    func makeUIView(context: Context) -> Surface { Surface(frame: .zero) }

    func updateUIView(_ surface: Surface, context: Context) {
        let screen = CGRect(origin: .zero, size: size)
        let scale = context.environment.displayScale
        let top = ceil(videoBottom * scale) / scale
        let band = CGRect(x: 0, y: top, width: size.width, height: max(0, size.height - top))
        UIView.performWithoutAnimation {
            surface.line.configureDialogue(line, in: band, maxWidth: size.width * 0.92) { measured in
                Self.placement(measured, in: screen, style: style)
            }
        }
    }

    static func placement(_ measured: CGSize, in screen: CGRect, style: SubtitleStyle) -> CGRect {
        let layout = SubtitlePositionLayout(verticalPosition: style.verticalPosition, verticalAnchor: style.verticalAnchor,
                                            spacing: 0, controlsFrames: [])
        return CGRect(x: screen.midX + style.horizontalOffset * (screen.width * 0.25) - measured.width / 2,
                      y: layout.blockOrigin(height: measured.height, in: screen),
                      width: measured.width, height: measured.height)
    }
}

// MARK: - ASS `\an` plane → text justification

private extension SubtitleAlignment {
    var textAlignment: TextAlignment {
        switch horizontal {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

// MARK: - A single styled cue line (background, outline, shadow, glyphs)

struct StyledCueText: View {
    let text: SubtitleText
    let fontSize: CGFloat
    let fillColor: Color
    var textAlignment: TextAlignment = .center
    let style: SubtitleStyle
    var colorScale: Double = 1
    var usesSourceColors: Bool? = nil

    var body: some View {
        renderedLine
    }

    var renderedLine: CoreTextSubtitleLine {
        CoreTextSubtitleLine(
            text: text.string,
            family: style.fontFamily,
            weight: style.fontWeight,
            fontSize: fontSize,
            isBold: allowsSourceFont && text.isBold,
            isItalic: allowsSourceFont && text.isItalic,
            fill: UIColor(fillColor),
            outline: style.outlineColor.map(uiColor),
            outlineWidth: style.outlineWidth * (fontSize / SubtitleOverlayView.baseFontSize),
            shadow: shadowSpec,
            background: backgroundSpec,
            alignment: nsAlignment,
            fillSpans: fillSpans,
            systemFontDescriptor: fontDescriptor,
            glyphBackground: style.glyphBackground.alpha > 0 ? uiColor(style.glyphBackground) : nil
        )
    }

    private var allowsSourceFont: Bool {
        style.usesSourceEmphasis
    }

    private var fontDescriptor: UIFontDescriptor? {
        style.resolvedFontDescriptor
    }

    private var fillSpans: [SubtitleFillSpan] {
        guard usesSourceColors != false, let runs = text.runs else { return [] }
        var spans: [SubtitleFillSpan] = []
        var location = 0
        for run in runs {
            let length = (run.text as NSString).length
            if let source = run.color, let c = style.sourceTextColor(source) {
                let k = colorScale
                spans.append(SubtitleFillSpan(
                    location: location, length: length,
                    color: UIColor(red: c.red * k, green: c.green * k, blue: c.blue * k, alpha: c.alpha)
                ))
            }
            location += length
        }
        return spans
    }

    private var backgroundSpec: SubtitleBackgroundSpec? {
        guard style.background.isEnabled else { return nil }
        return SubtitleBackgroundSpec(
            color: uiColor(style.background.color),
            cornerRadius: style.background.cornerRadius,
            horizontalPadding: style.background.horizontalPadding,
            verticalPadding: style.background.verticalPadding)
    }

    private var shadowSpec: SubtitleShadowSpec? {
        style.shadow(scale: fontSize / SubtitleOverlayView.baseFontSize).map {
            SubtitleShadowSpec(offset: $0.offset, blur: $0.blur, color: uiColor(style.edge.color))
        }
    }

    private var nsAlignment: NSTextAlignment {
        switch textAlignment {
        case .leading: return .left
        case .trailing: return .right
        default: return .center
        }
    }

    private func uiColor(_ c: SubtitleStyle.Color) -> UIColor {
        UIColor(red: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
    }
}
#endif
