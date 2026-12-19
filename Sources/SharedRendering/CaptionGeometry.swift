#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public enum CaptionGeometry {
    public struct BitmapLayout: Equatable {
        public var style: SubtitleStyle
        public var videoRect: CGRect?
        public var activePictureRect: CGRect?
        public var sourceAspectRatio: CGFloat?
        public var controls: [CGRect]

        public init(style: SubtitleStyle, videoRect: CGRect?, activePictureRect: CGRect?,
                    sourceAspectRatio: CGFloat?, controls: [CGRect]) {
            self.style = style
            self.videoRect = videoRect
            self.activePictureRect = activePictureRect
            self.sourceAspectRatio = sourceAspectRatio
            self.controls = controls
        }

        public func frames(for images: [SubtitleImage], in bounds: CGRect) -> [CGRect] {
            let video = videoRect ?? bounds
            let reference = positionReference(style: style, video: video, active: activePictureRect, bounds: bounds)
            let offsets = pictureBitmapOffsets(
                images: images, style: style, video: video, reference: reference, bounds: bounds,
                controls: controls, sourceAspectRatio: sourceAspectRatio
            )
            return images.enumerated().map { index, image in
                let frame = bitmapRect(normalizedRect: image.normalizedRect, canvasSize: image.canvasSize,
                                       videoRect: video, sourceAspectRatio: sourceAspectRatio)
                let lift = offsets[index] ?? bitmapOffset(for: image, videoRect: video, controls: controls,
                                                          bounds: bounds, sourceAspectRatio: sourceAspectRatio)
                let width = max(1, frame.width), height = max(1, frame.height)
                return CGRect(x: frame.midX - width / 2, y: frame.midY + lift - height / 2,
                              width: width, height: height)
            }
        }
    }

    public static func localControls(_ frames: [CGRect], style: SubtitleStyle, origin: CGPoint) -> [CGRect] {
        style.avoidsPlayerControls ? frames.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) } : []
    }

    public static func positionReference(style: SubtitleStyle, video: CGRect, active: CGRect?, bounds: CGRect) -> CGRect {
        guard style.positionReference == .picture else { return bounds }
        let visible = (active ?? video).intersection(bounds)
        return visible.isNull || visible.isEmpty || !visible.width.isFinite || !visible.height.isFinite
            ? bounds : visible
    }

    public static func pictureBitmapOffsets(
        images: [SubtitleImage], style: SubtitleStyle, video: CGRect, reference: CGRect,
        bounds: CGRect, controls: [CGRect], sourceAspectRatio: CGFloat?
    ) -> [Int: CGFloat] {
        guard style.positionReference == .picture else { return [:] }
        let frames = images.map {
            bitmapRect(normalizedRect: $0.normalizedRect, canvasSize: $0.canvasSize,
                       videoRect: video, sourceAspectRatio: sourceAspectRatio)
        }
        var candidates: [(index: Int, envelope: CGRect, minimumY: CGFloat)] = []
        for (index, image) in images.enumerated() {
            switch image.controlAvoidance {
            case .fixed: break
            case .automatic:
                let frame = frames[index]
                if frame.height <= video.height * 0.15, frame.midY >= video.midY {
                    candidates.append((index, frame, reference.minY))
                }
            case let .lowerRegion(envelope, minimumY):
                let region = bitmapRect(normalizedRect: envelope, canvasSize: image.canvasSize,
                                        videoRect: video, sourceAspectRatio: sourceAspectRatio)
                let limit = bitmapRect(normalizedRect: CGRect(x: 0, y: minimumY, width: 1, height: 1 - minimumY),
                                       canvasSize: image.canvasSize, videoRect: video, sourceAspectRatio: sourceAspectRatio)
                candidates.append((index, region, max(reference.minY, limit.minY)))
            }
        }
        guard let bottom = candidates.map(\.envelope.maxY).max() else { return [:] }
        candidates = candidates.filter { $0.envelope.minY >= bottom - video.height * 0.2 }
        let block = candidates.reduce(CGRect.null) { $0.union($1.envelope) }
        let minimumY = candidates.map(\.minimumY).max() ?? reference.minY
        let limits = CGRect(x: reference.minX, y: minimumY, width: reference.width,
                            height: max(0, reference.maxY - minimumY))
        guard !block.isNull, block.height <= limits.height else { return [:] }
        let anchor: CGFloat = switch style.verticalAnchor {
        case .top: 0
        case .center: 0.5
        case .bottom: 1
        }
        let top = reference.maxY - reference.height * style.verticalPosition - block.height * anchor
        var offset = min(max(top, limits.minY), limits.maxY - block.height) - block.minY
        offset += upwardOffset(for: block.offsetBy(dx: 0, dy: offset), avoiding: controls, in: limits)
        let moved = block.offsetBy(dx: 0, dy: offset)
        let selected = Set(candidates.map(\.index))
        let fallbackFrames = images.enumerated().map { index, image in
            frames[index].offsetBy(dx: 0, dy: bitmapOffset(
                for: image, videoRect: video, controls: controls, bounds: bounds,
                sourceAspectRatio: sourceAspectRatio
            ))
        }
        guard moved.minY >= limits.minY, moved.maxY <= limits.maxY,
              !controls.contains(where: {
                  let visible = $0.intersection(bounds)
                  return !visible.isNull && !visible.isEmpty
                      && moved.intersects(visible.insetBy(dx: 0, dy: -controlsClearance + 0.5))
              }),
              !fallbackFrames.enumerated().contains(where: { !selected.contains($0.offset) && $0.element.intersects(moved) })
        else { return [:] }
        return Dictionary(uniqueKeysWithValues: candidates.map { ($0.index, offset) })
    }

    public static var controlsClearance: CGFloat {
        #if os(tvOS)
        24
        #else
        12
        #endif
    }

    public static func upwardOffset(
        for subtitle: CGRect, avoiding controls: CGRect?, in bounds: CGRect,
        clearance: CGFloat = controlsClearance
    ) -> CGFloat {
        upwardOffset(for: subtitle, avoiding: controls.map { [$0] } ?? [], in: bounds, clearance: clearance)
    }

    public static func upwardOffset(
        for subtitle: CGRect, avoiding controls: [CGRect], in bounds: CGRect,
        clearance: CGFloat = controlsClearance
    ) -> CGFloat {
        func valid(_ rect: CGRect) -> Bool {
            !rect.isNull && !rect.isEmpty && rect.minX.isFinite && rect.minY.isFinite
                && rect.width.isFinite && rect.height.isFinite
        }
        guard valid(subtitle), valid(bounds) else { return 0 }
        let visible = controls.filter(valid).map { $0.intersection(bounds) }.filter(valid)
        var moved = subtitle
        var total: CGFloat = 0
        for _ in visible {
            guard let top = visible.filter({ moved.intersects($0) }).map(\.minY).min() else { break }
            #if os(iOS)
            let lift = min(0, top - max(0, clearance) - moved.maxY)
            guard moved.minY + lift >= bounds.minY else { return 0 }
            #else
            let lift = min(0, max(top - max(0, clearance) - moved.maxY, bounds.minY - moved.minY))
            #endif
            guard lift < 0 else { break }
            moved = moved.offsetBy(dx: 0, dy: lift)
            total += lift
        }
        return total
    }

    public static func aspectFitRect(
        in bounds: CGRect,
        aspectRatio: CGFloat?
    ) -> CGRect? {
        guard bounds.width > 0,
              bounds.height > 0,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.minX.isFinite, bounds.minY.isFinite,
              let aspectRatio,
              aspectRatio.isFinite,
              aspectRatio > 0 else {
            return nil
        }

        let boundsAspectRatio = bounds.width / bounds.height
        let size: CGSize
        if aspectRatio >= boundsAspectRatio {
            size = CGSize(
                width: bounds.width,
                height: bounds.width / aspectRatio
            )
        } else {
            size = CGSize(
                width: bounds.height * aspectRatio,
                height: bounds.height
            )
        }

        return CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    /// Top-left of a source-anchored cue. The box's `alignment` point sits on
    /// `anchor` (top-left for ASS `\an7` or WebVTT `line:` with left alignment,
    /// top-centre for a centred WebVTT cue), and the result is kept inside
    /// `limits`, as WebVTT keeps positioned cues inside the title area. A source
    /// box width only sets where the text wraps: the text is justified to the
    /// same edge the box is pinned by, so that edge lands on the anchor either way.
    public static func anchoredOrigin(
        anchor: CGPoint, alignment: SubtitleAlignment,
        contentSize: CGSize, videoRect: CGRect, limits: CGRect
    ) -> CGPoint {
        let horizontal: CGFloat = switch alignment.horizontal {
        case .leading: 0
        case .center: 0.5
        case .trailing: 1
        }
        let vertical: CGFloat = switch alignment.vertical {
        case .top: 0
        case .middle: 0.5
        case .bottom: 1
        }
        let point = CGPoint(
            x: videoRect.minX + anchor.x * videoRect.width,
            y: videoRect.minY + anchor.y * videoRect.height
        )
        let x = point.x - contentSize.width * horizontal
        let y = point.y - contentSize.height * vertical
        func clamp(_ value: CGFloat, _ length: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
            upper - lower < length ? lower : min(max(value, lower), upper - length)
        }
        return CGPoint(
            x: clamp(x, contentSize.width, limits.minX, limits.maxX),
            y: clamp(y, contentSize.height, limits.minY, limits.maxY)
        )
    }

    /// Widest a source-anchored cue may wrap to without its pinned edge having to
    /// move: the room between the anchor and the `limits` edge(s) its text grows
    /// towards. A left-pinned roll-up line then grows rightwards only, however
    /// long the next row is, and only a centred cue grows both ways. An anchor
    /// too close to an edge to hold readable text keeps `minimum` and is clamped
    /// back inside instead.
    public static func anchoredWrapWidth(
        anchor: CGPoint, alignment: SubtitleAlignment, preferred: CGFloat,
        videoRect: CGRect, limits: CGRect, minimum: CGFloat
    ) -> CGFloat {
        let x = videoRect.minX + anchor.x * videoRect.width
        let room: CGFloat = switch alignment.horizontal {
        case .leading: limits.maxX - x
        case .trailing: x - limits.minX
        case .center: 2 * min(x - limits.minX, limits.maxX - x)
        }
        return min(preferred, max(room, min(minimum, preferred)))
    }

    public static func bitmapRect(
        normalizedRect: CGRect,
        canvasSize: CGSize,
        videoRect: CGRect,
        sourceAspectRatio: CGFloat? = nil
    ) -> CGRect {
        let canvasRect: CGRect
        if canvasSize.width > 0,
           canvasSize.height > 0,
           canvasSize.width.isFinite,
           canvasSize.height.isFinite {
            let scale = videoRect.width / canvasSize.width
            let verticalScale: CGFloat
            if let sourceAspectRatio, sourceAspectRatio.isFinite, sourceAspectRatio > 0, videoRect.width > 0 {
                verticalScale = videoRect.height * sourceAspectRatio / videoRect.width
            } else {
                verticalScale = 1
            }
            let mappedHeight = canvasSize.height * scale * verticalScale
            canvasRect = CGRect(
                x: videoRect.minX,
                y: videoRect.midY - mappedHeight / 2,
                width: videoRect.width,
                height: mappedHeight
            )
        } else {
            canvasRect = videoRect
        }

        return CGRect(
            x: canvasRect.minX + normalizedRect.minX * canvasRect.width,
            y: canvasRect.minY + normalizedRect.minY * canvasRect.height,
            width: normalizedRect.width * canvasRect.width,
            height: normalizedRect.height * canvasRect.height
        )
    }

    public static func bitmapOffset(
        for image: SubtitleImage, videoRect: CGRect, controls: [CGRect], bounds: CGRect,
        sourceAspectRatio: CGFloat? = nil
    ) -> CGFloat {
        let frame = bitmapRect(
            normalizedRect: image.normalizedRect, canvasSize: image.canvasSize,
            videoRect: videoRect, sourceAspectRatio: sourceAspectRatio
        )
        switch image.controlAvoidance {
        case .automatic:
            return upwardOffset(for: frame, avoiding: controls, in: bounds)
        case .fixed:
            return 0
        case let .lowerRegion(envelope, minimumY):
            let layout = bitmapRect(
                normalizedRect: envelope, canvasSize: image.canvasSize,
                videoRect: videoRect, sourceAspectRatio: sourceAspectRatio
            )
            let limit = bitmapRect(
                normalizedRect: CGRect(x: 0, y: minimumY, width: 1, height: 1 - minimumY),
                canvasSize: image.canvasSize, videoRect: videoRect, sourceAspectRatio: sourceAspectRatio
            ).intersection(bounds)
            let lift = upwardOffset(for: layout, avoiding: controls, in: limit)
            let moved = layout.offsetBy(dx: 0, dy: lift)
            let obstructions = controls.map { $0.intersection(bounds) }.filter { !$0.isNull && !$0.isEmpty }
            let tolerance: CGFloat = 0.001
            guard limit.insetBy(dx: -tolerance, dy: -tolerance).contains(moved),
                  !obstructions.contains(where: {
                      moved.intersects($0.insetBy(dx: 0, dy: -max(0, controlsClearance - tolerance)))
                  }) else {
                return 0
            }
            return lift
        }
    }
}

package struct CaptionDialogue<Content: View>: View {
    let style: SubtitleStyle
    let size: CGSize
    let reference: CGRect
    let controls: [CGRect]
    let spacing: CGFloat
    let content: Content

    package init(style: SubtitleStyle, size: CGSize, reference: CGRect, controls: [CGRect],
                 spacing: CGFloat, @ViewBuilder content: () -> Content) {
        self.style = style
        self.size = size
        self.reference = reference
        self.controls = controls
        self.spacing = spacing
        self.content = content()
    }

    package var body: some View {
        let nudge = style.horizontalOffset * reference.width * 0.25
        SubtitlePositionLayout(
            verticalPosition: style.verticalPosition, verticalAnchor: style.verticalAnchor, spacing: spacing,
            controlsFrames: controls.map {
                $0.offsetBy(dx: -reference.minX - reference.width * 0.04 - nudge, dy: -reference.minY)
            }
        ) { content }
        .frame(width: reference.width * 0.92, height: reference.height)
        .frame(width: size.width, height: size.height)
        .offset(x: reference.midX - size.width / 2 + nudge, y: reference.midY - size.height / 2)
    }
}

package struct SubtitleLaneHeight: LayoutValueKey {
    package static let defaultValue: CGFloat = 0
}

/// Anchors the visible text block while retaining empty dual-subtitle lanes.
/// Measuring the outer ink edges separately keeps lane padding off screen edges.
package struct SubtitlePositionLayout: Layout {
    let verticalPosition: Double
    let verticalAnchor: SubtitleStyle.VerticalAnchor
    let spacing: CGFloat
    let controlsFrames: [CGRect]

    package init(verticalPosition: Double, verticalAnchor: SubtitleStyle.VerticalAnchor,
                 spacing: CGFloat, controlsFrames: [CGRect]) {
        self.verticalPosition = verticalPosition
        self.verticalAnchor = verticalAnchor
        self.spacing = spacing
        self.controlsFrames = controlsFrames
    }

    private var anchorFraction: CGFloat {
        switch verticalAnchor {
        case .top: 0
        case .center: 0.5
        case .bottom: 1
        }
    }

    package func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        let height = zip(subviews, sizes).reduce(CGFloat.zero) {
            $0 + max($1.0[SubtitleLaneHeight.self], $1.1.height)
        } + spacing * CGFloat(max(0, subviews.count - 1))
        return CGSize(
            width: proposal.width ?? sizes.map(\.width).max() ?? 0,
            height: proposal.height ?? height
        )
    }

    package func blockOrigin(height: CGFloat, in bounds: CGRect) -> CGFloat {
        let travel = bounds.height - height
        if verticalPosition < 0 {
            // Continue smoothly below 0% regardless of the selected anchor.
            return travel - bounds.height * verticalPosition
        }
        let anchored = bounds.height * (1 - verticalPosition) - height * anchorFraction
        return min(max(anchored, min(0, travel)), max(0, travel))
    }

    package func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let contentProposal = ProposedViewSize(width: bounds.width, height: nil)
        let sizes = subviews.map { $0.sizeThatFits(contentProposal) }
        let heights = zip(subviews, sizes).map { max($0.0[SubtitleLaneHeight.self], $0.1.height) }
        let last = sizes.count - 1
        let topInset = sizes[0].height > 0 ? (heights[0] - sizes[0].height) * anchorFraction : 0
        let bottomInset = sizes[last].height > 0
            ? (heights[last] - sizes[last].height) * (1 - anchorFraction) : 0
        let height = heights.reduce(0, +) + spacing * CGFloat(last) - topInset - bottomInset
        let origin = blockOrigin(height: height, in: bounds)
        var visibleBlock = CGRect.null
        var naturalY = origin - topInset
        for index in sizes.indices {
            if sizes[index].width > 0, sizes[index].height > 0 {
                visibleBlock = visibleBlock.union(CGRect(
                    x: (bounds.width - sizes[index].width) / 2,
                    y: naturalY + (heights[index] - sizes[index].height) * anchorFraction,
                    width: sizes[index].width, height: sizes[index].height
                ))
            }
            naturalY += heights[index] + spacing
        }
        let lift = CaptionGeometry.upwardOffset(
            for: visibleBlock, avoiding: controlsFrames,
            in: CGRect(origin: .zero, size: bounds.size)
        )
        var y = bounds.minY + origin - topInset + lift
        for (index, subview) in subviews.enumerated() {
            let inset = (heights[index] - sizes[index].height) * anchorFraction
            subview.place(at: CGPoint(x: bounds.midX, y: y + inset), anchor: .top, proposal: contentProposal)
            y += heights[index] + spacing
        }
    }
}

package struct SubtitleSourcePositionLayout: Layout {
    let layout: SubtitleCueLayout
    let videoRect: CGRect
    let controlsFrames: [CGRect]
    let titleSafeFraction: CGFloat

    package init(layout: SubtitleCueLayout, videoRect: CGRect, controlsFrames: [CGRect], titleSafeFraction: CGFloat) {
        self.layout = layout
        self.videoRect = videoRect
        self.controlsFrames = controlsFrames
        self.titleSafeFraction = titleSafeFraction
    }

    package func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    package func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let viewport = CGRect(origin: .zero, size: bounds.size)
        let safe = CGRect(
            x: videoRect.minX + videoRect.width * (titleSafeFraction + layout.margins.leading),
            y: videoRect.minY + videoRect.height * (titleSafeFraction + layout.margins.top),
            width: max(0, videoRect.width * (1 - 2 * titleSafeFraction - layout.margins.leading - layout.margins.trailing)),
            height: max(0, videoRect.height * (1 - 2 * titleSafeFraction - layout.margins.top - layout.margins.bottom))
        ).intersection(viewport)
        let titleSafe = videoRect.insetBy(
            dx: videoRect.width * titleSafeFraction, dy: videoRect.height * titleSafeFraction
        ).intersection(viewport)
        let width: CGFloat
        if let anchor = layout.anchor {
            width = CaptionGeometry.anchoredWrapWidth(
                anchor: anchor, alignment: layout.alignment,
                preferred: min(titleSafe.width, layout.boxWidth.map { videoRect.width * CGFloat($0) } ?? videoRect.width * 0.92),
                videoRect: videoRect, limits: titleSafe, minimum: min(titleSafe.width, videoRect.width * 0.25)
            )
        } else {
            width = min(safe.width, videoRect.width * 0.92)
        }
        let contentProposal = ProposedViewSize(width: width, height: nil)
        let size = subview.sizeThatFits(contentProposal)
        let origin: CGPoint
        if let anchor = layout.anchor {
            origin = CaptionGeometry.anchoredOrigin(
                anchor: anchor, alignment: layout.alignment,
                contentSize: size, videoRect: videoRect, limits: titleSafe
            )
        } else {
            let x: CGFloat
            switch layout.alignment.horizontal {
            case .leading: x = safe.minX
            case .center: x = safe.midX - size.width / 2
            case .trailing: x = safe.maxX - size.width
            }
            let y: CGFloat
            switch layout.alignment.vertical {
            case .top: y = safe.minY
            case .middle: y = safe.midY - size.height / 2
            case .bottom: y = safe.maxY - size.height
            }
            origin = CGPoint(x: x, y: y)
        }
        let lift = CaptionGeometry.upwardOffset(
            for: CGRect(origin: origin, size: size), avoiding: controlsFrames,
            in: CGRect(origin: .zero, size: bounds.size)
        )
        subview.place(
            at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y + lift),
            anchor: .topLeading, proposal: contentProposal
        )
    }
}
#endif
