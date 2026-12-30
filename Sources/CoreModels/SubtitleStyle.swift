import Foundation

public enum SubtitleFontFamily: String, Codable, Sendable, Equatable, CaseIterable {
    case atkinson
    case system
    case roboto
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

    public var usesSystemFont: Bool { postScriptStem == nil }

    public var usesRoundedDesign: Bool { self == .sfRounded }

    public var availableWeights: [SubtitleFontWeight] {
        switch self {
        case .atkinson, .openDyslexic:
            return [.regular, .bold]
        case .system, .sfRounded, .roboto, .lexend, .fredoka, .avenirNext:
            return [.regular, .medium, .semibold, .bold]
        }
    }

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

    public var value: Int {
        switch self {
        case .regular: return 400
        case .medium: return 500
        case .semibold: return 600
        case .bold: return 700
        }
    }

    public var faceToken: String {
        switch self {
        case .regular: return "Regular"
        case .medium: return "Medium"
        case .semibold: return "SemiBold"
        case .bold: return "Bold"
        }
    }

    public func snapped(to available: [SubtitleFontWeight]) -> SubtitleFontWeight {
        guard !available.isEmpty else { return self }
        if available.contains(self) { return self }
        return available.min(by: { abs($0.value - value) < abs($1.value - value) }) ?? self
    }
}


public struct SubtitleStyle: Codable, Equatable, Sendable {

    public typealias Color = SubtitleColor
    public typealias EdgeStyle = SubtitleEdgeStyle

    // MARK: Size & placement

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

    public var fontFamily: SubtitleFontFamily
    public var systemFont: SubtitleSystemFont?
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
    public var captionEdgeStyleRawValue: Int?
    public var availableFontWeights: [SubtitleFontWeight] {
        systemFont == nil && fontDescriptor == nil ? fontFamily.availableWeights : SubtitleFontWeight.allCases
    }
    public var fontWeight: SubtitleFontWeight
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
    public var verticalPosition: Double
    public var verticalAnchor: VerticalAnchor
    public static let verticalPositionRange: ClosedRange<Double> = -0.05...1
    public static let verticalPositionStep: Double = 0.005
    public static let verticalPositionOptions: [Double] = {
        let first = Int((verticalPositionRange.lowerBound / verticalPositionStep).rounded())
        let last = Int((verticalPositionRange.upperBound / verticalPositionStep).rounded())
        return (first...last).map { Double($0) * verticalPositionStep }
    }()
    public var horizontalOffset: Double

    // MARK: Colour & opacity

    public var textColor: Color
    public var glyphBackground: Color
    public var opacity: Double

    // MARK: HDR luminance

    public var hdrLuminanceScale: Double

    // MARK: Background box

    public struct Background: Codable, Equatable, Sendable {
        public var isEnabled: Bool
        public var color: Color          // colour + opacity via its alpha
        public var cornerRadius: Double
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
        public var differentiate: Bool
        public var relativeScale: Double
        public var textColor: Color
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
    public var secondary: Secondary?

    // MARK: Behaviour

    public var followsSystemStyle: Bool

    // MARK: Source formatting

    public var overridesASSStyling: Bool

    public var resettingAppearance: Self {
        var style = Self.default
        style.overridesASSStyling = overridesASSStyling
        return style
    }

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
        // Without an explicit caption policy, the legacy decoder converts a newly selected
        // uniform edge into a border.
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

    public var usesSourcePosition: Bool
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

    public static let `default` = SubtitleStyle(
        background: Background(isEnabled: false),
        edge: Edge(style: .dropShadow, color: Color(red: 0, green: 0, blue: 0, alpha: 0.75), thickness: 2.5),
        border: Border(isEnabled: true, color: .black, width: 2.5)
    )

    public static let profileDefault: SubtitleStyle = {
        var style = SubtitleStyle.default
        style.followsSystemStyle = true
        return style
    }()

    /// MediaAccessibility allows separate overrides for text color and opacity. Forcing one
    /// must not suppress the other.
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
    func style(for category: SubtitleContentCategory) -> SubtitleStyle {
        self
    }
}

// MARK: - Migration from the retired CaptionSettings

public extension SubtitleStyle {
    init(from legacy: LegacyCaptionSettings) {
        self.init(
            fontScale: legacy.fontScale,
            textColor: legacy.textColor,
            background: Background(
                isEnabled: legacy.backgroundColor.alpha > 0.001,
                color: legacy.backgroundColor
            ),
            edge: Edge(style: legacy.edgeStyle)
        )
        foldUniformEdgeIntoBorder()
    }
}

// MARK: - Edge normalisation

extension SubtitleStyle {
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
        if captionSourceOverrides == nil { foldUniformEdgeIntoBorder() }
    }
}
