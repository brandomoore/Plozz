import Foundation
import CoreGraphics

public struct SubtitleCue: Identifiable, Sendable, Equatable {
    public let id: Int
    /// Start and end are media timeline seconds before the user's sync offset.
    public var start: Double
    public var end: Double
    public var body: Body

    public enum Body: Sendable, Equatable {
        case text(SubtitleText)
        case image(SubtitleImage)
    }

    public init(id: Int, start: Double, end: Double, body: Body) {
        self.id = id
        self.start = start
        self.end = end
        self.body = body
    }

    public var text: String? {
        if case .text(let t) = body { return t.string }
        return nil
    }

    public var isImage: Bool {
        if case .image = body { return true }
        return false
    }

    public var removingASSMarkup: Self {
        guard case .text(let text) = body, text.rawASS != nil else { return self }
        return Self(id: id, start: start, end: end, body: .text(.init(text.string)))
    }
}

public struct SubtitleText: Sendable, Equatable {
    public var string: String
    public var isItalic: Bool
    public var isBold: Bool
    public var layout: SubtitleCueLayout?
    public var rawASS: String?
    public var runs: [SubtitleTextRun]?

    public var alignment: SubtitleAlignment? { layout?.alignment }

    public init(
        _ string: String,
        isItalic: Bool = false,
        isBold: Bool = false,
        alignment: SubtitleAlignment? = nil,
        rawASS: String? = nil
    ) {
        self.string = string
        self.isItalic = isItalic
        self.isBold = isBold
        self.layout = alignment.map { SubtitleCueLayout(alignment: $0) }
        self.rawASS = rawASS
    }

    public init(
        _ string: String,
        isItalic: Bool = false,
        isBold: Bool = false,
        layout: SubtitleCueLayout?,
        rawASS: String? = nil
    ) {
        self.string = string
        self.isItalic = isItalic
        self.isBold = isBold
        self.layout = layout
        self.rawASS = rawASS
    }
}

public struct SubtitleTextRun: Sendable, Equatable {
    public var text: String
    public var color: SubtitleColor?

    public init(_ text: String, color: SubtitleColor? = nil) {
        self.text = text
        self.color = color
    }
}

public extension SubtitleText {
    init(
        runs: [SubtitleTextRun],
        isItalic: Bool = false,
        isBold: Bool = false,
        layout: SubtitleCueLayout? = nil,
        rawASS: String? = nil
    ) {
        self.init(runs.map(\.text).joined(), isItalic: isItalic, isBold: isBold, layout: layout, rawASS: rawASS)
        if runs.contains(where: { $0.color != nil }) { self.runs = runs }
    }
}

/// The normalized rectangle is relative to the subtitle canvas, not the screen. A zero canvas size
/// means the video frame.
public struct SubtitleImage: @unchecked Sendable, Equatable {
    public enum ControlAvoidance: Sendable, Equatable {
        case automatic
        case fixed
        case lowerRegion(envelope: CGRect, minimumY: CGFloat)
    }

    public var cgImage: CGImage
    public var normalizedRect: CGRect
    public var canvasSize: CGSize
    public var controlAvoidance: ControlAvoidance

    public init(
        cgImage: CGImage,
        normalizedRect: CGRect,
        canvasSize: CGSize = .zero,
        controlAvoidance: ControlAvoidance = .automatic
    ) {
        self.cgImage = cgImage
        self.normalizedRect = normalizedRect
        self.canvasSize = canvasSize
        self.controlAvoidance = controlAvoidance
    }

    public static func == (lhs: SubtitleImage, rhs: SubtitleImage) -> Bool {
        lhs.cgImage === rhs.cgImage && lhs.normalizedRect == rhs.normalizedRect
            && lhs.canvasSize == rhs.canvasSize && lhs.controlAvoidance == rhs.controlAvoidance
    }
}

public enum SubtitleAlignment: Int, Sendable, Equatable, CaseIterable {
    case bottomLeft = 1, bottomCenter = 2, bottomRight = 3
    case middleLeft = 4, middleCenter = 5, middleRight = 6
    case topLeft = 7, topCenter = 8, topRight = 9

    public enum Vertical: Sendable { case top, middle, bottom }
    public enum Horizontal: Sendable { case leading, center, trailing }

    public var vertical: Vertical {
        switch self {
        case .topLeft, .topCenter, .topRight: return .top
        case .middleLeft, .middleCenter, .middleRight: return .middle
        default: return .bottom
        }
    }

    public var horizontal: Horizontal {
        switch self {
        case .bottomLeft, .middleLeft, .topLeft: return .leading
        case .bottomRight, .middleRight, .topRight: return .trailing
        default: return .center
        }
    }
}

public struct SubtitleEdgeInsets: Sendable, Equatable {
    public var top: Double
    public var leading: Double
    public var bottom: Double
    public var trailing: Double

    public init(top: Double = 0, leading: Double = 0, bottom: Double = 0, trailing: Double = 0) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }

    public static let zero = SubtitleEdgeInsets()

    public var isZero: Bool { top == 0 && leading == 0 && bottom == 0 && trailing == 0 }
}

public struct SubtitleCueLayout: Sendable, Equatable {
    public var alignment: SubtitleAlignment
    /// The anchor uses 0–1 coordinates in the video rectangle. Alignment still selects which
    /// point of the text box sits on that anchor.
    public var anchor: CGPoint?
    public var margins: SubtitleEdgeInsets
    public var boxWidth: Double?
    public var isSourcePositioned: Bool

    public init(
        alignment: SubtitleAlignment = .bottomCenter,
        anchor: CGPoint? = nil,
        margins: SubtitleEdgeInsets = .zero,
        boxWidth: Double? = nil,
        isSourcePositioned: Bool = true
    ) {
        self.alignment = alignment
        self.anchor = anchor
        self.margins = margins
        self.boxWidth = boxWidth
        self.isSourcePositioned = isSourcePositioned
    }
}

extension SubtitleCue {
    package static func lookupTime(_ time: Double, offset: Double) -> Double {
        let relative = time - offset
        // Packet ticks multiplied by a timebase and picture ticks divided by a timescale
        // can differ by two floating-point steps after adding a duration or applying a delay.
        return relative + 2 * max(time.ulp, offset.ulp, relative.ulp)
    }
}

public extension Sequence where Element == SubtitleCue {
    func active(at time: Double, offset: Double = 0) -> [SubtitleCue] {
        let t = SubtitleCue.lookupTime(time, offset: offset)
        return filter { t >= $0.start && t < $0.end }
    }
}
