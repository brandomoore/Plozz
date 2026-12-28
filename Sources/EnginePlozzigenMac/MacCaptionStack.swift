#if os(macOS)
import AppKit
import CoreModels
import SharedRendering
import SwiftUI

package struct MacSubtitlePreviewPage: PreferenceKey {
    package static let defaultValue: SettingsSearchSubtitlePage? = nil
    package static func reduce(value: inout SettingsSearchSubtitlePage?, nextValue: () -> SettingsSearchSubtitlePage?) {
        value = nextValue() ?? value
    }
}

package struct MacCaptionStack: View {
    let style: SubtitleStyle
    let size: CGFloat
    let dual: Bool
    let primary: [SubtitleCue]
    let secondary: [SubtitleCue]
    let videoSize: CGSize
    let controlsInset: CGFloat
    let editing: Bool
    let samplePage: SettingsSearchSubtitlePage?
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var direction

    package init(style: SubtitleStyle, size: CGFloat, dual: Bool, primary: [SubtitleCue], secondary: [SubtitleCue],
                 videoSize: CGSize = .zero, controlsInset: CGFloat = 0, editing: Bool = false,
                 samplePage: SettingsSearchSubtitlePage? = nil) {
        self.style = style
        self.size = size
        self.dual = dual || samplePage == .dual
        self.primary = primary
        self.secondary = secondary
        self.videoSize = videoSize
        self.controlsInset = controlsInset
        self.editing = editing
        self.samplePage = samplePage
    }

    package var body: some View {
        let primary = displayedPrimary
        let secondary = displayedSecondary
        GeometryReader { canvas in
            let bounds = CGRect(origin: .zero, size: canvas.size)
            let aspect = videoSize.height > 0 ? videoSize.width / videoSize.height : nil
            let video = CaptionGeometry.aspectFitRect(in: bounds, aspectRatio: aspect) ?? bounds
            // Keep the real picture's vertical anchors; only wrap dialogue beside the inspector.
            let inset = editing ? MacVideoLayout.editorWidth(in: bounds.width) + MacVideoLayout.inset : 0
            let available = bounds.divided(atDistance: inset, from: direction == .rightToLeft ? .minXEdge : .maxXEdge).remainder
            let reference = CaptionGeometry.positionReference(style: style, video: video, active: nil, bounds: available)
            let controls = style.avoidsPlayerControls && controlsInset > 0
                ? [CGRect(x: 0, y: bounds.height - controlsInset, width: bounds.width, height: controlsInset)] : []
            let second = style.secondary ?? .init()
            let images = primary.compactMap { cue -> SubtitleImage? in
                if case .image(let image) = cue.body { return image }
                return nil
            }
            let frames = CaptionGeometry.BitmapLayout(style: style, videoRect: video, activePictureRect: nil,
                sourceAspectRatio: aspect, controls: controls).frames(for: images, in: bounds)
            ZStack {
                ForEach(images.indices, id: \.self) { index in
                    let frame = frames[index]
                    Image(decorative: images[index].cgImage, scale: 1)
                        .resizable().frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                }
                CaptionDialogue(style: style, size: canvas.size, reference: reference, controls: controls,
                                spacing: dual ? second.gap : 0) {
                    if dual && second.placement == .above { lane(secondary, second: second) }
                    lane(primary.filter { !$0.isImage && position($0) == nil })
                    if dual && second.placement == .below { lane(secondary, second: second) }
                }
                ForEach(primary) { cue in
                    if let layout = position(cue), case .text(let text) = cue.body {
                        SubtitleSourcePositionLayout(layout: layout, videoRect: video, controlsFrames: controls,
                                                     titleSafeFraction: 0.05) {
                            MacCaptionLine(text: text, style: style, size: size, alignment: layout.alignment.horizontal)
                        }
                    }
                }
            }
        }
        .opacity(style.opacity)
        .clipped()
        .accessibilityHidden(true)
    }

    private var displayedPrimary: [SubtitleCue] {
        guard let samplePage, primary.isEmpty, secondary.isEmpty else { return primary }
        let formatted = samplePage == .formatting
        let sample = LocalizedStringResource("Subtitle preview").macString(locale: locale)
        let line = SubtitleText(runs: [.init(sample, color: formatted ? .yellow : nil)],
                                isItalic: formatted, isBold: formatted,
                                layout: formatted ? .init(alignment: .topCenter) : nil)
        return [.init(id: 0, start: 0, end: 1, body: .text(line))]
    }

    private var displayedSecondary: [SubtitleCue] {
        guard samplePage == .dual, secondary.isEmpty else { return secondary }
        let line = SubtitleText(LocalizedStringResource("Second language").macString(locale: locale))
        return [.init(id: 1, start: 0, end: 1, body: .text(line))]
    }

    private func position(_ cue: SubtitleCue) -> SubtitleCueLayout? {
        guard style.usesSourcePosition, case .text(let text) = cue.body,
              let layout = text.layout, layout.isSourcePositioned else { return nil }
        return layout
    }

    private func lane(_ cues: [SubtitleCue], second: SubtitleStyle.Secondary? = nil) -> some View {
        let distinct = second.flatMap { $0.differentiate ? $0 : nil }
        return VStack(spacing: 2) {
            ForEach(cues) { cue in
                if case .text(let text) = cue.body {
                    MacCaptionLine(text: text, style: style, size: size, distinct: distinct)
                }
            }
        }
        .layoutValue(key: SubtitleLaneHeight.self, value: dual ? size * style.fontScale * (distinct?.relativeScale ?? 1) * 1.25 : 0)
    }
}

private extension SubtitleColor {
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}

private struct MacCaptionLine: NSViewRepresentable, Equatable {
    let text: SubtitleText
    let style: SubtitleStyle
    let size: CGFloat
    var distinct: SubtitleStyle.Secondary?
    var alignment: SubtitleAlignment.Horizontal = .center

    private var scale: CGFloat { style.fontScale * (distinct?.relativeScale ?? 1) }

    private var font: NSFont {
        let points = size * scale
        let italic = style.usesSourceEmphasis && text.isItalic
        let weight = style.usesSourceEmphasis && text.isBold ? .bold : style.fontWeight
        let native: NSFont.Weight = switch weight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
        let base: NSFont
        if case .named(let name) = style.systemFont, let family = NSFont(name: name, size: points)?.familyName {
            let descriptor = NSFontDescriptor(fontAttributes: [
                .family: family, .traits: [NSFontDescriptor.TraitKey.weight: native.rawValue]
            ])
            base = NSFont(descriptor: descriptor, size: points) ?? .systemFont(ofSize: points, weight: native)
        } else if let named = style.fontFamily.postScriptNameCandidates(weight: weight, isItalic: italic)
            .lazy.compactMap({ NSFont(name: $0, size: points) }).first {
            base = named
        } else {
            let system = NSFont.systemFont(ofSize: points, weight: native)
            base = style.fontFamily.usesRoundedDesign
                ? system.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: points) } ?? system : system
        }
        return italic ? NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask) : base
    }

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        configure(view)
    }

    private func configure(_ view: Surface) {
        guard view.line != self else { return }
        view.line = self
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = switch alignment {
        case .leading: .left
        case .center: .center
        case .trailing: .right
        }
        let value = NSMutableAttributedString(string: text.string, attributes: [
            .font: font, .paragraphStyle: paragraph, .foregroundColor: (distinct?.textColor ?? style.textColor).nsColor
        ])
        if distinct == nil, let runs = text.runs {
            var start = 0
            for run in runs {
                let length = run.text.utf16.count
                if let source = run.color, let color = style.sourceTextColor(source) {
                    value.addAttribute(.foregroundColor, value: color.nsColor, range: NSRange(location: start, length: length))
                }
                start += length
            }
        }
        view.configure(value, style: style, size: size, scale: scale)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Surface, context: Context) -> CGSize? {
        configure(nsView)
        return nsView.measure(width: proposal.width ?? .greatestFiniteMagnitude)
    }

    final class Surface: NSView {
        var line: MacCaptionLine?
        private var fill = NSAttributedString()
        private var lineBackground: NSAttributedString?
        private var stroke: NSAttributedString?
        private var inset = CGSize.zero
        private var box = SubtitleStyle.Background()
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(_ value: NSMutableAttributedString, style: SubtitleStyle, size: CGFloat, scale: CGFloat) {
            let all = NSRange(location: 0, length: value.length)
            if style.glyphBackground.alpha > 0 {
                let background = NSMutableAttributedString(attributedString: value)
                background.addAttributes([.foregroundColor: NSColor.clear,
                                          .backgroundColor: style.glyphBackground.nsColor], range: all)
                lineBackground = background
            } else { lineBackground = nil }
            let shadow = style.shadow(scale: scale)
            if let shadow {
                let effect = NSShadow()
                effect.shadowOffset = shadow.offset
                effect.shadowBlurRadius = shadow.blur
                effect.shadowColor = style.edge.color.nsColor
                value.addAttribute(.shadow, value: effect, range: all)
            }
            if let color = style.outlineColor, style.outlineWidth > 0 {
                // AppKit's stroke width is a percentage of the font size. Paint the fill over its inner half.
                let outline = NSMutableAttributedString(attributedString: value)
                outline.addAttributes([.strokeColor: color.nsColor, .strokeWidth: 200 * style.outlineWidth / size], range: all)
                stroke = outline
                value.removeAttribute(.shadow, range: all)
            } else { stroke = nil }
            fill = value
            box = style.background
            let margin = max(style.outlineWidth * scale, shadow.map { $0.blur + abs($0.offset.width) } ?? 0)
            inset = CGSize(width: max(margin, box.isEnabled ? box.horizontalPadding : 0),
                           height: max(margin, box.isEnabled ? box.verticalPadding : 0))
            needsDisplay = true
        }

        func measure(width: CGFloat) -> CGSize {
            let limit = CGSize(width: max(1, width - 2 * inset.width), height: .greatestFiniteMagnitude)
            let rect = fill.boundingRect(with: limit, options: [.usesLineFragmentOrigin, .usesFontLeading])
            return CGSize(width: ceil(rect.width) + 2 * inset.width, height: ceil(rect.height) + 2 * inset.height)
        }

        override func draw(_ dirtyRect: NSRect) {
            let rect = bounds.insetBy(dx: inset.width, dy: inset.height)
            if box.isEnabled {
                box.color.nsColor.setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: -box.horizontalPadding, dy: -box.verticalPadding),
                             xRadius: box.cornerRadius, yRadius: box.cornerRadius).fill()
            }
            lineBackground?.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            stroke?.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            fill.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }
}
#endif
