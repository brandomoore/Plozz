import Foundation

/// The user-selectable subtitle typeface.
///
/// We default to **Atkinson Hyperlegible** — an SIL OFL font from the Braille
/// Institute engineered for legibility and character disambiguation (I/l/1, 0/O),
/// which is exactly what captions viewed from a couch need. It is bundled with the
/// app (Latin glyphs only); the renderer cascades to the tvOS system CJK fonts for
/// Japanese/Korean/Chinese so mixed-language and dual-subtitle lines still render.
/// `system` falls back to SF (no bundle). The enum is deliberately small and
/// additive. Avenir Next uses the face supplied by iOS/tvOS rather than a bundled font.
public enum SubtitleFontFamily: String, Codable, Sendable, Equatable, CaseIterable {
    case atkinson
    case system
    case roboto
    // Preserve the stored identifier so existing Avenir selections upgrade in place.
    case avenirNext = "avenir"
    case lexend
    case sfRounded
    case fredoka
    case openDyslexic

    public var displayName: String {  // l10n:content — bundled font family names (proper nouns), never translated
        switch self {
        case .atkinson: return "Atkinson Hyperlegible"
        case .system: return "System (SF)"
        case .sfRounded: return "SF Rounded"
        case .roboto: return "Roboto"
        case .lexend: return "Lexend"
        case .fredoka: return "Fredoka"
        case .openDyslexic: return "OpenDyslexic"
        case .avenirNext: return "Avenir Next"
        }
    }

    /// The PostScript family stem of a named face, or `nil` for SF.
    /// Use `postScriptNameCandidates` to resolve family-specific weight/slant names.
    public var postScriptStem: String? {
        switch self {
        case .atkinson: return "AtkinsonHyperlegible"
        case .system, .sfRounded: return nil
        case .roboto: return "Roboto"
        case .lexend: return "Lexend"
        case .fredoka: return "Fredoka"
        case .openDyslexic: return "OpenDyslexic"
        case .avenirNext: return "AvenirNext"
        }
    }

    /// True for the default system-font APIs (SF and SF Rounded), not named faces.
    public var usesSystemFont: Bool { postScriptStem == nil }

    /// True when the system font should adopt the rounded design (SF Rounded).
    public var usesRoundedDesign: Bool { self == .sfRounded }

    /// The weights this family actually offers. A global weight choice snaps to
    /// the nearest of these, so the picker only ever shows real faces: the system
    /// families expose the full range; the static bundled faces (Atkinson,
    /// OpenDyslexic) only Regular/Bold; the variable-derived faces (Lexend,
    /// Roboto, Fredoka) ship Regular/Medium/SemiBold/Bold. Avenir Next maps those
    /// choices to its built-in Regular/Medium/DemiBold/Bold faces.
    public var availableWeights: [SubtitleFontWeight] {
        switch self {
        case .atkinson, .openDyslexic:
            return [.regular, .bold]
        case .system, .sfRounded, .roboto, .lexend, .fredoka, .avenirNext:
            return [.regular, .medium, .semibold, .bold]
        }
    }

    /// Ordered face names for rendering and picker previews. Unsupported bundled
    /// italic weights preserve slant first, then fall back to an upright face.
    public func postScriptNameCandidates(
        weight: SubtitleFontWeight = .regular, isItalic: Bool = false
    ) -> [String] {
        guard let stem = postScriptStem else { return [] }
        let weight = weight.snapped(to: availableWeights)
        if self == .avenirNext {
            let face: String
            switch weight {
            case .regular: face = isItalic ? "Italic" : "Regular"
            case .medium: face = isItalic ? "MediumItalic" : "Medium"
            case .semibold: face = isItalic ? "DemiBoldItalic" : "DemiBold"
            case .bold: face = isItalic ? "BoldItalic" : "Bold"
            }
            return ["\(stem)-\(face)"]
        }
        var candidates: [String] = []
        if isItalic {
            if weight == .bold { candidates.append("\(stem)-BoldItalic") }
            candidates.append("\(stem)-Italic")
        }
        let downChain = availableWeights.filter { $0.value <= weight.value }.sorted { $0.value > $1.value }
        candidates += downChain.map { "\(stem)-\($0.faceToken)" }
        if !downChain.contains(.regular) { candidates.append("\(stem)-Regular") }
        return candidates
    }
}


/// A subtitle typeface weight. The user picks a global weight; each family snaps
/// it to the nearest weight it actually bundles (``SubtitleFontFamily/availableWeights``).
public enum SubtitleFontWeight: String, Codable, Sendable, Equatable, CaseIterable {
    case regular
    case medium
    case semibold
    case bold

    public var displayName: LocalizedStringResource {
        switch self {
        case .regular:
            return LocalizedStringResource(
                "subtitleWeight.regular",
                defaultValue: "Regular",
                comment: "Subtitle font-weight option in the in-player subtitle style panel."
            )
        case .medium:
            return LocalizedStringResource(
                "subtitleWeight.medium",
                defaultValue: "Medium",
                comment: "Subtitle font-weight option in the in-player subtitle style panel."
            )
        case .semibold:
            return LocalizedStringResource(
                "subtitleWeight.semibold",
                defaultValue: "Semibold",
                comment: "Subtitle font-weight option in the in-player subtitle style panel."
            )
        case .bold:
            return LocalizedStringResource(
                "subtitleWeight.bold",
                defaultValue: "Bold",
                comment: "Subtitle font-weight option in the in-player subtitle style panel."
            )
        }
    }

    /// CSS-style numeric weight, used to snap to the nearest available face.
    public var value: Int {
        switch self {
        case .regular: return 400
        case .medium: return 500
        case .semibold: return 600
        case .bold: return 700
        }
    }

    /// The PostScript suffix token for a bundled face name (`<stem>-<token>`).
    public var faceToken: String {
        switch self {
        case .regular: return "Regular"
        case .medium: return "Medium"
        case .semibold: return "SemiBold"
        case .bold: return "Bold"
        }
    }

    /// The nearest weight in `available` (by numeric distance), so a global choice
    /// always resolves to a face the family really ships.
    public func snapped(to available: [SubtitleFontWeight]) -> SubtitleFontWeight {
        guard !available.isEmpty else { return self }
        if available.contains(self) { return self }
        return available.min(by: { abs($0.value - value) < abs($1.value - value) }) ?? self
    }
}


/// This is the style model for Plozz's owned subtitle renderer and the persisted
/// source of truth for subtitle appearance. It covers every knob the product
/// brief calls for: size, position, offset, colour, overall opacity, an
/// HDR-luminance control, a background box, an edge (shadow) treatment and an
/// explicit border — each with adjustable colour, opacity and thickness where it
/// applies — plus an optional secondary style for dual subtitles.
///
/// It ships a tolerant `Codable` and is persisted via `SubtitleStyleStore`. A
/// profile's previously-saved look carries over from the retired `CaptionSettings`
/// via ``init(from:)`` (the decode-only `LegacyCaptionSettings` shim) during the
/// one-time migration.
///
/// Lives in `CoreModels` (dependency-free) so the renderer, the settings UI and
/// the future policy engine all share one definition.
public struct SubtitleStyle: Codable, Equatable, Sendable {

    // Reuse the shared, neutral colour and edge primitives so there is exactly
    // one colour type and one edge vocabulary across behaviour, style and policy.
    public typealias Color = SubtitleColor
    public typealias EdgeStyle = SubtitleEdgeStyle

    // MARK: Size & placement

    /// Stored values describe the drawing anchor; labels describe where extra
    /// lines grow, so a bottom anchor is presented as "Above".
    public enum VerticalAnchor: String, Codable, Sendable, Equatable, CaseIterable {
        case bottom, center, top

        public var displayName: LocalizedStringResource {
            switch self {
            case .bottom: "Above"
            case .center: LocalizedStringResource(
                "Center",
                comment: "Extra Line Position option: additional subtitle lines expand around the same vertical midpoint, rather than only above or below."
            )
            case .top: "Below"
            }
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            if value == "automatic" {
                self = .bottom
            } else if let anchor = Self(rawValue: value) {
                self = anchor
            } else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "Unknown subtitle vertical anchor: \(value)"
                )
            }
        }
    }

    /// The subtitle typeface. Defaults to bundled Atkinson Hyperlegible.
    public var fontFamily: SubtitleFontFamily
    /// An optional device font, independent of following the complete system style.
    public var systemFont: SubtitleSystemFont?
    /// Exact font copied from the device caption preference. Kept until the
    /// viewer deliberately chooses a different family; weight edits preserve
    /// its other descriptor attributes.
    public var fontDescriptor: SubtitleFontDescriptor?
    public var usesSourceEmphasis: Bool {
        get { captionSourceOverrides?.font ?? true }
        set {
            guard newValue != usesSourceEmphasis else { return }
            if captionSourceOverrides == nil {
                var policy = SubtitleCaptionSourceOverrides()
                policy.foregroundColor = usesSourceColors
                policy.foregroundOpacity = usesSourceColors
                captionSourceOverrides = policy
            }
            captionSourceOverrides?.font = newValue
        }
    }
    public var captionSourceOverrides: SubtitleCaptionSourceOverrides?
    /// Retains Apple's "undefined" or future edge preference independently of
    /// the drawable fallback in `edge`. Cleared when the edge is edited.
    public var captionEdgeStyleRawValue: Int?
    public var availableFontWeights: [SubtitleFontWeight] {
        systemFont == nil && fontDescriptor == nil ? fontFamily.availableWeights : SubtitleFontWeight.allCases
    }
    /// The global typeface weight. The active family snaps this to the nearest
    /// weight it actually bundles, so the value persists across family switches
    /// even when a family (e.g. Atkinson) offers fewer weights.
    public var fontWeight: SubtitleFontWeight
    /// Multiplier on the base caption size (1.0 == default).
    public var fontScale: Double
    public static let fontScaleRange: ClosedRange<Double> = 0.2...4
    public static let fontScaleStep: Double = 0.01
    public static let fontScalePercentages = Array(
        Int((fontScaleRange.lowerBound * 100).rounded())...Int((fontScaleRange.upperBound * 100).rounded())
    )
    public enum PositionReference: String, Codable, CaseIterable, Sendable {
        case screen, picture

        public var displayName: LocalizedStringResource {
            switch self {
            case .screen: "Bottom of screen"
            case .picture: "Bottom of video"
            }
        }
    }

    public var positionReference: PositionReference
    public var avoidsPlayerControls: Bool
    public static var controlAvoidanceTitle: LocalizedStringResource {
        LocalizedStringResource(
            "Auto-Move Away from Controls",
            comment: "Subtitle positioning switch. When enabled, subtitles move only enough to avoid visible playback controls. Turning it off keeps their chosen position."
        )
    }
    /// Vertical position measured upward from the selected reference's bottom. The chosen
    /// anchor stays fixed as lines change.
    /// `0` aligns the block's bottom with the screen bottom, `1` aligns its top.
    /// Negative values deliberately move the block past the bottom edge.
    public var verticalPosition: Double
    /// Which part of the block stays fixed when a cue gains or loses lines.
    /// Screen-edge limits take precedence so 0% and 100% remain fully visible.
    public var verticalAnchor: VerticalAnchor
    public static let verticalPositionRange: ClosedRange<Double> = -0.05...1
    public static let verticalPositionStep: Double = 0.005
    /// Integer indices avoid accumulating floating-point error while stepping.
    public static let verticalPositionOptions: [Double] = {
        let first = Int((verticalPositionRange.lowerBound / verticalPositionStep).rounded())
        let last = Int((verticalPositionRange.upperBound / verticalPositionStep).rounded())
        return (first...last).map { Double($0) * verticalPositionStep }
    }()
    /// Horizontal nudge, `-1` … `1` (0 = centred). Lets users dodge burned-in
    /// signage or letterbox furniture.
    public var horizontalOffset: Double

    // MARK: Colour & opacity

    /// Fill colour of the glyphs (its own alpha is respected).
    public var textColor: Color
    /// Color/opacity behind each rendered text line, independent of the enclosing
    /// window (`background`). Old custom styles did not have this layer.
    public var glyphBackground: Color
    /// Master opacity applied to the **whole** subtitle (text + background +
    /// edge + border). A separate axis from colour and from HDR luminance.
    public var opacity: Double

    // MARK: HDR luminance

    /// Luminance scale applied **only when the video frame is HDR**, `0.2 … 1.0`.
    /// `1.0` (default) renders at SDR reference white — which on an HDR display
    /// the system already maps to a comfortable ~100–203 nits, so subtitles do
    /// not glare. Lowering it dims the white point further for very dark rooms.
    ///
    /// Pushing *brighter than* reference white requires an EDR rendering path and
    /// is a documented future extension; the control is modelled here so the UI
    /// and persistence are ready when that lands.
    public var hdrLuminanceScale: Double

    // MARK: Background box

    public struct Background: Codable, Equatable, Sendable {
        public var isEnabled: Bool
        public var color: Color          // colour + opacity via its alpha
        public var cornerRadius: Double
        /// Padding around the text, in points at 1.0 font scale.
        public var horizontalPadding: Double
        public var verticalPadding: Double

        public init(
            isEnabled: Bool = true,
            color: Color = Color(red: 0, green: 0, blue: 0, alpha: 0.5),
            cornerRadius: Double = 8,
            horizontalPadding: Double = 14,
            verticalPadding: Double = 6
        ) {
            self.isEnabled = isEnabled
            self.color = color
            self.cornerRadius = cornerRadius
            self.horizontalPadding = horizontalPadding
            self.verticalPadding = verticalPadding
        }
    }
    public var background: Background

    // MARK: Edge (shadow / raised / depressed / outline glow)

    public struct Edge: Codable, Equatable, Sendable {
        public var style: EdgeStyle
        public var color: Color
        /// Edge weight in points (drop-shadow radius / outline width).
        public var thickness: Double

        public init(
            style: EdgeStyle = .dropShadow,
            color: Color = Color(red: 0, green: 0, blue: 0, alpha: 0.9),
            thickness: Double = 2
        ) {
            self.style = style
            self.color = color
            self.thickness = thickness
        }
    }
    public var edge: Edge

    // MARK: Border (explicit glyph outline, independent of `edge`)

    public struct Border: Codable, Equatable, Sendable {
        public var isEnabled: Bool
        public var color: Color
        public var width: Double

        public init(
            isEnabled: Bool = false,
            color: Color = .black,
            width: Double = 1
        ) {
            self.isEnabled = isEnabled
            self.color = color
            self.width = width
        }
    }
    public var border: Border

    // MARK: Dual subtitles (secondary track)

    public struct Secondary: Codable, Equatable, Sendable {
        public enum Placement: String, Codable, Sendable, CaseIterable {
            case below, above
        }
        public var placement: Placement
        /// When `false` (default) the secondary line shares the **primary** look
        /// — same colour and size — so dual subtitles read as one cohesive
        /// system. Flip it on to visually distinguish the second language (handy
        /// for learning) via the overrides below.
        public var differentiate: Bool
        /// Secondary size relative to the primary — applied only when
        /// ``differentiate`` is on (e.g. 0.85 = a touch smaller).
        public var relativeScale: Double
        /// Secondary fill colour — applied only when ``differentiate`` is on.
        public var textColor: Color
        /// Gap between primary and secondary blocks, in points.
        public var gap: Double

        public init(
            placement: Placement = .above,
            differentiate: Bool = false,
            relativeScale: Double = 0.85,
            textColor: Color = Color(red: 0.85, green: 0.92, blue: 1.0),
            gap: Double = 6
        ) {
            self.placement = placement
            self.differentiate = differentiate
            self.relativeScale = relativeScale
            self.textColor = textColor
            self.gap = gap
        }
    }
    /// Style for a second simultaneous subtitle stream (e.g. a learner's native
    /// language). `nil` = dual subtitles off.
    public var secondary: Secondary?

    // MARK: Behaviour

    /// System-style matching: draw subtitles in the style set for
    /// the whole device (Settings › Accessibility › Subtitles & Captioning). The
    /// device decides the typeface, size, colours, box and edge, for every
    /// engine using the owned overlay; source formatting follows the system's
    /// per-field policy. Placement, HDR brightness and dual subtitles remain
    /// Plozz controls.
    public var followsSystemStyle: Bool

    // MARK: Source formatting

    /// Opt in to viewer-styled text rather than the ASS/SSA script's artwork.
    public var overridesASSStyling: Bool

    public var resettingAppearance: Self {
        var style = Self.default
        style.overridesASSStyling = overridesASSStyling
        return style
    }

    /// Commit an edit against the displayed values, not stale custom settings.
    /// Control avoidance and ASS policy are independent of system matching.
    package func applyingEdit(_ next: Self, displayed effective: Self) -> Self {
        guard next != effective else { return self }
        var policyOnly = effective
        policyOnly.avoidsPlayerControls = next.avoidsPlayerControls
        policyOnly.overridesASSStyling = next.overridesASSStyling
        if next == policyOnly {
            var saved = self
            saved.avoidsPlayerControls = next.avoidsPlayerControls
            saved.overridesASSStyling = next.overridesASSStyling
            return saved
        }
        var next = next
        if next.fontFamily != effective.fontFamily || next.systemFont != effective.systemFont {
            next.fontDescriptor = nil
        }
        if next.edge.style != effective.edge.style { next.captionEdgeStyleRawValue = nil }
        if next.usesSourceColors != effective.usesSourceColors {
            next.captionSourceOverrides?.foregroundColor = next.usesSourceColors
        } else if next.captionSourceOverrides?.foregroundColor != effective.captionSourceOverrides?.foregroundColor,
                  let allowsColor = next.captionSourceOverrides?.foregroundColor {
            next.usesSourceColors = allowsColor
        }
        // Mark a new uniform edge so legacy decoding doesn't fold it into the border.
        if next.edge.style == .uniform, next.captionSourceOverrides == nil {
            var policy = SubtitleCaptionSourceOverrides()
            policy.foregroundColor = next.usesSourceColors
            policy.foregroundOpacity = next.usesSourceColors
            next.captionSourceOverrides = policy
        }
        next.followsSystemStyle = false
        return next
    }

    package var outlineColor: Color? {
        if border.isEnabled { return border.color }
        return edge.style == .uniform ? edge.color : nil
    }

    package var outlineWidth: Double {
        max(0, border.isEnabled ? border.width : 0, edge.style == .uniform ? edge.thickness : 0)
    }

    package func shadow(scale: Double) -> (offset: CGSize, blur: CGFloat)? {
        let t = edge.thickness * scale
        guard t > 0 else { return nil }
        switch edge.style {
        case .dropShadow: return (CGSize(width: t * 0.6, height: t * 0.6), t)
        case .raised: return (CGSize(width: t, height: t), 0)
        case .depressed: return (CGSize(width: -t, height: -t), 0)
        case .none, .uniform: return nil
        }
    }

    /// Draw text cues where the subtitle file places them (ASS `\an`/`\pos`,
    /// SRT `{\an8}`, WebVTT `line`/`position`). Off seats every cue in the
    /// dialogue lane at ``verticalPosition``. Cues without placement always
    /// use that lane.
    public var usesSourcePosition: Bool
    /// Draw text in the colours the subtitle file specifies (ASS `\c`, SRT
    /// `<font color>`, WebVTT colour classes). Off paints everything in
    /// ``textColor``. Uncoloured text always uses ``textColor``.
    public var usesSourceColors: Bool

    public init(
        fontFamily: SubtitleFontFamily = .atkinson,
        systemFont: SubtitleSystemFont? = nil,
        fontDescriptor: SubtitleFontDescriptor? = nil,
        captionSourceOverrides: SubtitleCaptionSourceOverrides? = nil,
        captionEdgeStyleRawValue: Int? = nil,
        fontWeight: SubtitleFontWeight = .regular,
        fontScale: Double = 1.0,
        verticalPosition: Double = 0.06,
        verticalAnchor: VerticalAnchor = .bottom,
        positionReference: PositionReference = .screen,
        avoidsPlayerControls: Bool = true,
        horizontalOffset: Double = 0,
        textColor: Color = .white,
        glyphBackground: Color = .clear,
        opacity: Double = 1.0,
        hdrLuminanceScale: Double = 1.0,
        background: Background = Background(),
        edge: Edge = Edge(),
        border: Border = Border(),
        secondary: Secondary? = nil,
        followsSystemStyle: Bool = false,
        overridesASSStyling: Bool = false,
        usesSourcePosition: Bool = true,
        usesSourceColors: Bool = true
    ) {
        self.fontFamily = fontFamily
        self.systemFont = systemFont
        self.fontDescriptor = fontDescriptor
        self.captionSourceOverrides = captionSourceOverrides
        self.captionEdgeStyleRawValue = captionEdgeStyleRawValue
        self.fontWeight = fontWeight
        self.fontScale = fontScale
        self.verticalPosition = verticalPosition
        self.verticalAnchor = verticalAnchor
        self.positionReference = positionReference
        self.avoidsPlayerControls = avoidsPlayerControls
        self.horizontalOffset = horizontalOffset
        self.textColor = textColor
        self.glyphBackground = glyphBackground
        self.opacity = opacity
        self.hdrLuminanceScale = hdrLuminanceScale
        self.background = background
        self.edge = edge
        self.border = border
        self.secondary = secondary
        self.followsSystemStyle = followsSystemStyle
        self.overridesASSStyling = overridesASSStyling
        self.usesSourcePosition = usesSourcePosition
        self.usesSourceColors = usesSourceColors
    }

    /// The historical custom baseline: white Atkinson with a **true outer outline** and
    /// a soft drop shadow, no background box — the modern, clean, highly-legible
    /// baseline. Users can switch on the box (one toggle) for the BBC/high-contrast
    /// style. The outline width is in points at the base size and the renderer
    /// scales it with the font, landing at roughly 5–6% of the glyph height as the
    /// subtitle-rendering research recommends.
    public static let `default` = SubtitleStyle(
        background: Background(isEnabled: false),
        edge: Edge(style: .dropShadow, color: Color(red: 0, green: 0, blue: 0, alpha: 0.75), thickness: 2.5),
        border: Border(isEnabled: true, color: .black, width: 2.5)
    )

    /// New profiles use current device captions. Explicit Reset uses `.default`,
    /// Plozz's own appearance, without enabling system matching.
    public static let profileDefault: SubtitleStyle = {
        var style = SubtitleStyle.default
        style.followsSystemStyle = true
        return style
    }()

    /// Color and text opacity are separate MediaAccessibility preferences.
    /// A forced device color must not discard permitted source alpha (or vice versa).
    public func sourceTextColor(_ source: Color) -> Color? {
        let permitsColor = usesSourceColors && (captionSourceOverrides?.foregroundColor ?? true)
        let permitsOpacity = captionSourceOverrides?.foregroundOpacity ?? usesSourceColors
        guard permitsColor || permitsOpacity else { return nil }
        var result = permitsColor ? source : textColor
        result.alpha = permitsOpacity ? source.alpha : textColor.alpha
        return result
    }
}

// MARK: - Per-content-type resolution seam

public extension SubtitleStyle {
    /// The appearance to use for a given content category. Today appearance is a
    /// single global base, so this returns `self` for every category — but it is
    /// the resolution seam the renderer/policy call through, so adding a
    /// `[SubtitleContentCategory: SubtitleStyle]` overrides map later (in
    /// `SubtitleStyleStore`) is a drop-in with zero call-site churn.
    func style(for category: SubtitleContentCategory) -> SubtitleStyle {
        self
    }
}

// MARK: - Migration from the retired CaptionSettings

public extension SubtitleStyle {
    /// Build appearance from a decoded legacy `CaptionSettings` blob so a
    /// profile's previously-saved look (size / colour / background / edge) carries
    /// over into the new persisted style store.
    ///
    /// `followsSystemStyle` is deliberately **not** carried over. The old flag was
    /// honoured only on the AVPlayer path and is ignored by Plozz's own overlay
    /// renderer, so preserving it would give a migrated viewer system captions on
    /// one path and Plozz styling on the other. Normalising it to `false` (the new
    /// custom baseline) makes Plozz own subtitle appearance consistently everywhere.
    init(from legacy: LegacyCaptionSettings) {
        self.init(
            fontScale: legacy.fontScale,
            textColor: legacy.textColor,
            background: Background(
                isEnabled: legacy.backgroundColor.alpha > 0.001,
                color: legacy.backgroundColor
            ),
            edge: Edge(style: legacy.edgeStyle)
            // followsSystemStyle intentionally omitted → defaults to false.
        )
        foldUniformEdgeIntoBorder()
    }
}

// MARK: - Edge normalisation

extension SubtitleStyle {
    /// Folds a legacy `.uniform` edge — the old "second outline" — into the single
    /// explicit `border`, then drops the edge to shadow-only. Shadow and outline
    /// are independent concerns in the model and menu. Only legacy styles without
    /// an explicit caption policy go through this migration; current captured or
    /// deliberately edited uniform edges must keep the public system edge value.
    mutating func foldUniformEdgeIntoBorder() {
        guard edge.style == .uniform else { return }
        if !border.isEnabled {
            border = Border(isEnabled: true, color: edge.color, width: edge.thickness)
        }
        edge.style = .none
    }
}

// MARK: - Presets

public extension SubtitleStyle {
    struct Preset: Identifiable, Sendable {
        public let id: String
        public let name: String
        public let style: SubtitleStyle
    }

    /// A small, opinionated set of starting points. Users tweak from here.
    static let presets: [Preset] = [
        Preset(id: "clean", name: "Clean", style: SubtitleStyle(
            background: Background(isEnabled: false),
            edge: Edge(style: .dropShadow, thickness: 3)
        )),
        Preset(id: "boxed", name: "Boxed", style: SubtitleStyle(
            background: Background(isEnabled: true,
                                   color: Color(red: 0, green: 0, blue: 0, alpha: 0.65)),
            edge: Edge(style: .none, thickness: 0)
        )),
        Preset(id: "outline", name: "Outline", style: SubtitleStyle(
            background: Background(isEnabled: false),
            edge: Edge(style: .none),
            border: Border(isEnabled: true, color: .black, width: 1.5)
        )),
        Preset(id: "classic-yellow", name: "Classic Yellow", style: SubtitleStyle(
            textColor: .yellow,
            background: Background(isEnabled: false),
            edge: Edge(style: .dropShadow, thickness: 3)
        ))
    ]
}

// MARK: - Tolerant decoding (persist-ready, forward-compatible)

extension SubtitleStyle {
    private enum CodingKeys: String, CodingKey {
        case fontFamily, systemFont, fontDescriptor, captionSourceOverrides, fontWeight, fontScale, verticalPosition, verticalAnchor, horizontalOffset
        case textColor, glyphBackground, opacity, hdrLuminanceScale
        case background, edge, border, secondary, followsSystemStyle, captionEdgeStyleRawValue
        case overridesASSStyling, usesSourcePosition, usesSourceColors, positionReference, avoidsPlayerControls
    }

    /// Custom decoder so a style persisted by an older build (missing keys added
    /// later) still decodes, each unknown key falling back to its default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SubtitleStyle.default
        self.init(
            fontFamily: try c.decodeIfPresent(SubtitleFontFamily.self, forKey: .fontFamily) ?? d.fontFamily,
            systemFont: try c.decodeIfPresent(SubtitleSystemFont.self, forKey: .systemFont),
            fontDescriptor: try c.decodeIfPresent(SubtitleFontDescriptor.self, forKey: .fontDescriptor),
            captionSourceOverrides: try c.decodeIfPresent(SubtitleCaptionSourceOverrides.self, forKey: .captionSourceOverrides),
            captionEdgeStyleRawValue: try c.decodeIfPresent(Int.self, forKey: .captionEdgeStyleRawValue),
            fontWeight: try c.decodeIfPresent(SubtitleFontWeight.self, forKey: .fontWeight) ?? d.fontWeight,
            fontScale: try c.decodeIfPresent(Double.self, forKey: .fontScale) ?? d.fontScale,
            verticalPosition: try c.decodeIfPresent(Double.self, forKey: .verticalPosition) ?? d.verticalPosition,
            verticalAnchor: try c.decodeIfPresent(VerticalAnchor.self, forKey: .verticalAnchor) ?? d.verticalAnchor,
            positionReference: (try c.decodeIfPresent(String.self, forKey: .positionReference))
                .flatMap(PositionReference.init(rawValue:)) ?? .screen,
            avoidsPlayerControls: try c.decodeIfPresent(Bool.self, forKey: .avoidsPlayerControls) ?? d.avoidsPlayerControls,
            horizontalOffset: try c.decodeIfPresent(Double.self, forKey: .horizontalOffset) ?? d.horizontalOffset,
            textColor: try c.decodeIfPresent(Color.self, forKey: .textColor) ?? d.textColor,
            glyphBackground: try c.decodeIfPresent(Color.self, forKey: .glyphBackground) ?? .clear,
            opacity: try c.decodeIfPresent(Double.self, forKey: .opacity) ?? d.opacity,
            hdrLuminanceScale: try c.decodeIfPresent(Double.self, forKey: .hdrLuminanceScale) ?? d.hdrLuminanceScale,
            background: try c.decodeIfPresent(Background.self, forKey: .background) ?? d.background,
            edge: try c.decodeIfPresent(Edge.self, forKey: .edge) ?? d.edge,
            border: try c.decodeIfPresent(Border.self, forKey: .border) ?? d.border,
            secondary: try c.decodeIfPresent(Secondary.self, forKey: .secondary),
            followsSystemStyle: try c.decodeIfPresent(Bool.self, forKey: .followsSystemStyle) ?? d.followsSystemStyle,
            overridesASSStyling: try c.decodeIfPresent(Bool.self, forKey: .overridesASSStyling) ?? false,
            usesSourcePosition: try c.decodeIfPresent(Bool.self, forKey: .usesSourcePosition) ?? d.usesSourcePosition,
            usesSourceColors: try c.decodeIfPresent(Bool.self, forKey: .usesSourceColors) ?? d.usesSourceColors
        )
        // Frozen system edges are already explicit; preserve the public uniform
        // style instead of rewriting it during a save/load round trip.
        if captionSourceOverrides == nil { foldUniformEdgeIntoBorder() }
    }
}
