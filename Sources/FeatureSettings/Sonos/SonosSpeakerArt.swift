#if canImport(SwiftUI)
import SwiftUI

/// The Plozz speaker illustrations from the design (soundbar, spatial speaker, sub, big stereo speaker), drawn
/// plainly in a three-quarter view: no glow, no perspective. Drawn with `Canvas`, so they follow the theme and
/// need no asset. Each is laid out in the design's own units and scaled to `width`.
struct SonosSpeakerArt: View {
    typealias Kind = SonosArtKind

    let kind: Kind
    /// 1 = lit (changed by this profile or in focus), lower = left alone.
    var opacity: Double = 1

    init(kind: Kind, opacity: Double = 1) {
        self.kind = kind
        self.opacity = opacity
    }

    /// A picture for a speaker's model name: a long soundbar, a pinched oval, a cube sub, a wide box.
    init(modelName: String, opacity: Double = 1) {
        self.init(kind: Self.kind(for: modelName), opacity: opacity)
    }

    static func kind(for modelName: String) -> Kind {
        let name = modelName.lowercased()
        if ["arc", "beam", "ray", "playbar", "playbase", "amp"].contains(where: name.contains) { return .soundbar }
        if name.contains("sub") { return .sub }
        if ["era", "one", "move", "roam"].contains(where: name.contains) { return .spatial }
        return .box
    }

    /// Width : height of the drawing area for a kind.
    static func aspect(_ kind: Kind) -> CGFloat {
        switch kind {
        case .soundbar: 400.0 / 90.0
        case .spatial: 220.0 / 170.0
        case .sub: 1
        case .box: 200.0 / 140.0
        }
    }

    private var size: CGSize {
        switch kind {
        case .soundbar: CGSize(width: 400, height: 90)
        case .spatial: CGSize(width: 220, height: 170)
        case .sub: CGSize(width: 200, height: 200)
        case .box: CGSize(width: 200, height: 140)
        }
    }

    var body: some View {
        let design = size
        Canvas { context, canvasSize in
            let scale = canvasSize.width / design.width
            context.scaleBy(x: scale, y: scale)
            switch kind {
            case .soundbar: Self.drawSoundbar(&context, grille: scale > 0.6)
            case .spatial: Self.drawSpatial(&context, grille: scale > 0.4)
            case .sub: Self.drawSub(&context)
            case .box: Self.drawBox(&context, grille: scale > 0.4)
            }
        }
        .aspectRatio(Self.aspect(kind), contentMode: .fit)
        .opacity(opacity)
        .accessibilityHidden(true)
    }

    // The design lifts the artwork (brightness 1.6) so it reads on the dark wall; the greys below are already lifted.
    private static func grey(_ level: Double, _ alpha: Double = 1) -> Color {
        Color(white: min(1, level / 255 * 1.6), opacity: alpha)
    }

    private static func vertical(_ stops: [(Double, Double)], from y0: Double, to y1: Double, x: Double = 0) -> GraphicsContext.Shading {
        .linearGradient(
            Gradient(stops: stops.map { Gradient.Stop(color: grey($0.1), location: $0.0) }),
            startPoint: CGPoint(x: x, y: y0), endPoint: CGPoint(x: x, y: y1))
    }

    private static func dots(_ context: inout GraphicsContext, in rect: CGRect, pitch: Double, radius: Double, alpha: Double) {
        var path = Path()
        var y = rect.minY + pitch / 2
        while y < rect.maxY {
            var x = rect.minX + pitch / 2
            while x < rect.maxX {
                path.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                x += pitch
            }
            y += pitch
        }
        context.fill(path, with: .color(.black.opacity(alpha)))
    }

    private static func drawSoundbar(_ context: inout GraphicsContext, grille: Bool) {
        context.fill(Path(ellipseIn: CGRect(x: 24, y: 66.5, width: 360, height: 9)), with: .color(.black.opacity(0.25)))
        var body = Path()
        body.move(to: CGPoint(x: 24, y: 15))
        body.addLine(to: CGPoint(x: 367, y: 15))
        body.addCurve(to: CGPoint(x: 388, y: 36), control1: CGPoint(x: 380, y: 15), control2: CGPoint(x: 388, y: 26))
        body.addCurve(to: CGPoint(x: 367, y: 57), control1: CGPoint(x: 388, y: 46), control2: CGPoint(x: 380, y: 57))
        body.addLine(to: CGPoint(x: 24, y: 57))
        body.closeSubpath()
        context.fill(body, with: vertical([(0, 64), (0.16, 43), (0.42, 27), (0.75, 17), (1, 8)], from: 15, to: 57))
        if grille {
            var layer = context
            layer.clip(to: body)
            dots(&layer, in: CGRect(x: 24, y: 23, width: 364, height: 34), pitch: 3.6, radius: 0.7, alpha: 0.5)
        }
        // the open end nearest the viewer
        context.fill(Path(ellipseIn: CGRect(x: 12.5, y: 15, width: 23, height: 42)), with: .color(grey(42)))
        context.fill(
            Path(ellipseIn: CGRect(x: 15.8, y: 18, width: 18, height: 36)),
            with: .radialGradient(
                Gradient(colors: [grey(24), grey(5)]), center: CGPoint(x: 24.8, y: 36), startRadius: 0, endRadius: 22))
        context.fill(Path(roundedRect: CGRect(x: 203, y: 24, width: 4, height: 1.5), cornerRadius: 0.75), with: .color(grey(236)))
    }

    private static func drawSpatial(_ context: inout GraphicsContext, grille: Bool) {
        context.fill(Path(ellipseIn: CGRect(x: 14, y: 135.5, width: 198, height: 11)), with: .color(.black.opacity(0.25)))
        // the body behind the face
        context.fill(Path(ellipseIn: CGRect(x: 58, y: 24, width: 150, height: 96)), with: .color(grey(28)))
        let face = Path(ellipseIn: CGRect(x: 10.6, y: 33.6, width: 163.8, height: 102.8))
        context.fill(Path(ellipseIn: CGRect(x: 9.5, y: 32.5, width: 166, height: 105)), with: .color(grey(48)))
        context.fill(
            face,
            with: .radialGradient(
                Gradient(colors: [grey(42), grey(9)]), center: CGPoint(x: 66, y: 63), startRadius: 0, endRadius: 150))
        if grille {
            var layer = context
            layer.clip(to: face)
            dots(&layer, in: face.boundingRect, pitch: 3.6, radius: 0.7, alpha: 0.6)
        }
    }

    private static func drawSub(_ context: inout GraphicsContext) {
        context.fill(Path(ellipseIn: CGRect(x: 26, y: 178, width: 156, height: 12)), with: .color(.black.opacity(0.25)))
        var side = Path()
        side.move(to: CGPoint(x: 44, y: 56))
        side.addLine(to: CGPoint(x: 58, y: 40))
        side.addLine(to: CGPoint(x: 160, y: 40))
        side.addQuadCurve(to: CGPoint(x: 172, y: 52), control: CGPoint(x: 172, y: 40))
        side.addLine(to: CGPoint(x: 172, y: 146))
        side.addLine(to: CGPoint(x: 152, y: 176))
        side.closeSubpath()
        context.fill(side, with: .color(grey(26)))
        var top = Path()
        top.move(to: CGPoint(x: 38, y: 60))
        top.addLine(to: CGPoint(x: 56, y: 42))
        top.addLine(to: CGPoint(x: 160, y: 40))
        top.addLine(to: CGPoint(x: 166, y: 48))
        top.addLine(to: CGPoint(x: 150, y: 62))
        top.closeSubpath()
        context.fill(top, with: .color(grey(62)))
        let front = Path(roundedRect: CGRect(x: 22, y: 56, width: 132, height: 122), cornerRadius: 20)
        context.fill(front, with: vertical([(0, 43), (1, 12)], from: 56, to: 178))
        // the through-opening
        context.fill(Path(roundedRect: CGRect(x: 73, y: 78, width: 30, height: 80), cornerRadius: 7), with: .color(grey(5)))
        context.stroke(
            Path(roundedRect: CGRect(x: 73, y: 78, width: 30, height: 80), cornerRadius: 7),
            with: .color(grey(58)), lineWidth: 1.2)
        context.fill(Path(ellipseIn: CGRect(x: 38.8, y: 148.8, width: 2.4, height: 2.4)), with: .color(grey(236)))
    }

    private static func drawBox(_ context: inout GraphicsContext, grille: Bool) {
        context.fill(Path(ellipseIn: CGRect(x: 10, y: 121, width: 172, height: 10)), with: .color(.black.opacity(0.25)))
        var top = Path()
        top.move(to: CGPoint(x: 22, y: 34))
        top.addLine(to: CGPoint(x: 36, y: 22))
        top.addLine(to: CGPoint(x: 184, y: 22))
        top.addLine(to: CGPoint(x: 172, y: 34))
        top.closeSubpath()
        context.fill(top, with: vertical([(0, 75), (1, 48)], from: 22, to: 34))
        var side = Path()
        side.move(to: CGPoint(x: 172, y: 34))
        side.addLine(to: CGPoint(x: 184, y: 22))
        side.addLine(to: CGPoint(x: 184, y: 104))
        side.addLine(to: CGPoint(x: 172, y: 118))
        side.closeSubpath()
        context.fill(side, with: .color(grey(40)))
        let front = Path(roundedRect: CGRect(x: 14, y: 34, width: 158, height: 84), cornerRadius: 10)
        context.fill(front, with: vertical([(0, 44), (1, 12)], from: 34, to: 118))
        if grille {
            var layer = context
            layer.clip(to: Path(roundedRect: CGRect(x: 20, y: 40, width: 146, height: 72), cornerRadius: 7))
            dots(&layer, in: CGRect(x: 20, y: 40, width: 146, height: 72), pitch: 4, radius: 0.8, alpha: 0.55)
        }
        context.fill(Path(roundedRect: CGRect(x: 94, y: 25, width: 26, height: 4), cornerRadius: 2), with: .color(grey(96)))
        context.fill(Path(ellipseIn: CGRect(x: 158.8, y: 40.8, width: 2.4, height: 2.4)), with: .color(grey(236)))
    }
}

extension SonosSpeakerArt {
    /// The picture for a profile page: the room's main speaker, sized to its kind.
    static func roomWidth(_ kind: Kind) -> CGFloat {
        switch kind {
        case .soundbar: 1240
        case .spatial: 360
        case .sub: 300
        case .box: 400
        }
    }
}
#endif
