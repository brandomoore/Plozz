#if canImport(SwiftUI)
import SwiftUI
import UIKit
import CoreModels
import CoreUI

typealias SubtitleOverlayGeometry = CaptionGeometry

/// Plozz's **own** subtitle renderer: an engine-agnostic SwiftUI overlay that
/// draws a normalized `[SubtitleCue]` stream with full styling.
///
/// This is the keystone of the v2 subtitle architecture. Neither AVPlayer nor
/// Plozzigen (AetherEngine) draws subtitles any more — they emit cues, and this
/// view renders them. That single inversion is what makes HDR-luminance control,
/// live restyling, bitmap subtitles, dual subtitles, offset/sync and (later)
/// word-level features all possible, because we control every pixel.
///
/// It is deliberately **pure data-in**: it has no reference to the player, the
/// engines, or AVFoundation. It takes cues + a ``SubtitleStyle`` and renders.
/// That is why the same view serves both the debug preview harness (mock cues
/// over a backdrop) and, later, live playback (real cues over the video surface)
/// with no changes.
///
/// ### HDR luminance
/// The overlay is an SDR UI layer, so on an HDR display the system already maps
/// its "white" to reference white (~100–203 nits) rather than peak — subtitles
/// don't glare by default. ``SubtitleStyle/hdrLuminanceScale`` then lets the user
/// dim the white point further on HDR frames (a future EDR path can push it
/// brighter). The scale is applied to the text fill and to bitmap cues only on
/// HDR frames; SDR frames are untouched.
public struct SubtitleOverlayView: View {

    /// Cues currently on screen for the primary track (already time-filtered via
    /// `Sequence.active(at:offset:)`). Overlapping cues are allowed.
    public var primary: [SubtitleCue]
    /// Cues for an optional secondary (dual-subtitle) track.
    public var secondary: [SubtitleCue]
    /// Whether a secondary (dual) track is actively selected. The reserved second
    /// lane is drawn only when this is `true`, so a persisted secondary *style*
    /// alone (with no active second track) never reserves a phantom empty lane.
    public var secondaryActive: Bool
    public var style: SubtitleStyle
    /// Whether the underlying video frame is HDR; gates luminance scaling.
    public var isHDR: Bool
    /// The on-screen rect of the video image, used to place bitmap cues. `nil`
    /// means "fill the container" (fine for text and for the harness).
    public var videoRect: CGRect?
    public var activePictureRect: CGRect?
    public var sourceVideoAspectRatio: Double?
    /// Visible bottom controls in global coordinates; never a persisted position.
    public var controlsFrame: CGRect?
    public var controlsFrames: [CGRect]
    #if os(tvOS)
    var retainsDialogueView = false
    #endif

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

    /// Platform baseline at `fontScale == 1.0`: 42 points for the 10-foot tvOS
    /// experience and 25 points on iPhone/iPad. The iOS value matches the former
    /// 60% rendering size, which is the appropriate native-device default.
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
                #if os(tvOS)
                if retainsDialogueView, isHDR, style.positionReference == .screen, style.verticalAnchor == .bottom,
                   !secondaryActive, controlsFrames.isEmpty, controlsFrame == nil, rect.height > 0,
                   rect.maxY > 0, rect.maxY < geo.size.height,
                   primary.count <= 1, primary.allSatisfy({ !$0.isImage && !isSourcePositioned($0) }) {
                    letterboxDialogue(in: geo.size, videoBottom: rect.maxY)
                } else {
                    textLayer(in: geo.size, videoRect: rect, controls: controls)
                }
                #else
                textLayer(in: geo.size, videoRect: rect, controls: controls)
                #endif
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
                    // HDR-only luminance clamp on the bitmap (white-multiply dims).
                    .colorMultiply(Color(white: lumaScale))
            }
        }
    }

    // MARK: - Text cues (primary + secondary)

    #if os(tvOS)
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
    #endif

    /// Fraction of the container kept as a title-safe margin for edge-anchored
    /// cues, so ASS signs near a screen edge aren't lost to tvOS overscan.
    private static let titleSafeFraction: CGFloat = 0.05

    @ViewBuilder
    private func textLayer(in size: CGSize, videoRect: CGRect, controls: [CGRect]) -> some View {
        let bounds = CGRect(origin: .zero, size: size)
        let vertical = SubtitleOverlayGeometry.positionReference(
            style: style, video: videoRect, active: activePictureRect, bounds: bounds
        )
        // Picture analysis can change the side-bar estimates while a line is held.
        // Only its vertical edges should affect the dialogue's bottom reference.
        let horizontal = SubtitleOverlayGeometry.positionReference(
            style: style, video: videoRect, active: nil, bounds: bounds
        )
        let reference = CGRect(x: horizontal.minX, y: vertical.minY,
                               width: horizontal.width, height: vertical.height)
        let text = primary.filter { !$0.isImage }
        // A cue whose layout is source-positioned is a sign/caption placed
        // independently in its own plane (against the video rect). Everything
        // else is dialogue and shares the user's configured default seat — so a
        // top sign never drags dialogue with it.
        let positioned = text.filter { isSourcePositioned($0) }
        let dialogue = text.filter { !isSourcePositioned($0) }

        ZStack {
            CaptionDialogue(style: style, size: size, reference: reference, controls: controls,
                            spacing: secondaryActive ? style.secondary?.gap ?? 0 : 0) {
                dialogueStack(dialogue)
            }

            // Positioned cues (ASS signs / captions): each honours its own
            // layout independently, placed against the video rect.
            ForEach(positioned) { cue in
                positionedCue(cue, videoRect: videoRect, bounds: CGRect(origin: .zero, size: size), controls: controls)
            }
        }
    }

    /// Places one source-positioned cue against the video rect: at its explicit
    /// normalized `anchor` when present (ASS `\pos`, VTT position), otherwise on
    /// its `\an` plane inset by the title-safe margin plus any source margins.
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

    /// The shared default-position stack: primary dialogue plus the optional
    /// secondary (dual-subtitle) block, ordered per ``SubtitleStyle/Secondary``.
    ///
    /// When dual subtitles are on, each line gets a **fixed lane** (a reserved
    /// one-line minimum height) so neither block collapses to zero while its cue
    /// momentarily has no text. Without that, the empty block vanishes and the
    /// other line slides into the freed space — the "second track hopping up and
    /// down as the bottom line comes and goes" that dual subtitles suffer because
    /// the two tracks' cues rarely start/end together.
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

    /// Height to reserve for one subtitle line at the given scale, so a dual-sub
    /// lane holds its place while its cue is momentarily empty. Tracks the font
    /// size (a constant multiple of the glyph height) rather than a fixed point
    /// value, so it stays right as the user scales subtitles.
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
            // Default: the secondary line inherits the primary look (colour +
            // size) so dual subs read as one system. `differentiate` opts into a
            // distinct colour/size for language-learning clarity.
            let secFill = sec.differentiate ? scaled(sec.textColor) : scaled(style.textColor)
            let secScale = sec.differentiate ? sec.relativeScale : 1.0
            VStack(spacing: 2) {
                ForEach(secondary.filter { !$0.isImage }) { cue in
                    if case .text(let t) = cue.body {
                        // A distinct second-line colour is an explicit choice, so it
                        // wins over the file's colours.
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

    /// Apply the HDR luminance scale to a colour (no-op on SDR frames).
    private func scaled(_ c: SubtitleStyle.Color) -> Color {
        let k = lumaScale
        return Color(.sRGB, red: c.red * k, green: c.green * k, blue: c.blue * k, opacity: c.alpha)
    }
}

#if os(tvOS)
/// Keep the transparent drawing surface stationary while dialogue fits below the picture.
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
        let layout = SubtitlePositionLayout(verticalPosition: style.verticalPosition, verticalAnchor: .bottom,
                                            spacing: 0, controlsFrames: [])
        UIView.performWithoutAnimation {
            surface.line.configureDialogue(line, in: band, maxWidth: size.width * 0.92) { measured in
                CGRect(x: screen.midX + style.horizontalOffset * (size.width * 0.25) - measured.width / 2,
                       y: layout.blockOrigin(height: measured.height, in: screen),
                       width: measured.width, height: measured.height)
            }
        }
    }
}
#endif

// MARK: - ASS `\an` plane → text justification

private extension SubtitleAlignment {
    /// Multi-line justification within a positioned cue's own box.
    var textAlignment: TextAlignment {
        switch horizontal {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

// MARK: - A single styled cue line (background, outline, shadow, glyphs)

/// Draws one text cue: an optional background box (SwiftUI) wrapping the glyphs,
/// which are rendered by ``CoreTextSubtitleLine`` with a **true outer outline**
/// and shadow. This maps the high-level ``SubtitleStyle`` (border + edge) onto the
/// renderer's outline/shadow inputs:
///
/// * **Outline** — enabled by an explicit border *or* a `.uniform` edge; colour
///   from whichever is set, width = the larger of the two, scaled with the font
///   so it stays a constant fraction of the glyph height.
/// * **Shadow** — the directional edge styles (`.dropShadow` / `.raised` /
///   `.depressed`) become a soft or hard offset shadow drawn behind the outline.
struct StyledCueText: View {
    let text: SubtitleText
    let fontSize: CGFloat
    let fillColor: Color
    var textAlignment: TextAlignment = .center
    let style: SubtitleStyle
    /// HDR luminance scale applied to source colours, matching `fillColor`.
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

    /// The file's colour spans, as UTF-16 ranges, when the style honours them.
    /// Uncoloured spans are left to `fillColor`.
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

    /// The rounded background box, drawn inside the renderer so it hugs the text
    /// box at the user's padding while big outlines/shadows can overflow freely.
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
