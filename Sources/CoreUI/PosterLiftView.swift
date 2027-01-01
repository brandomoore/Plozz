#if os(tvOS)
import CoreModels
import UIKit

final class PosterLiftView: UIView {
    enum Effect {
        case full
        case zoom
        case outline

        static func suited(
            to tier: HardwarePerformanceTier, model: String = DiagnosticsReport.machineIdentifier
        ) -> Effect {
            if tier.isLegacy { return .outline }
            return model == "AppleTV11,1" ? .zoom : .full
        }
    }

    let picture = UIImageView()
    let marks = UIImageView()
    let effect: Effect
    private(set) var isLifted = false
    let raised = UIView()
    private var shadow: UIImageView?
    private var sheen: UIImageView?
    private var outline: UIView?

    var outlineColor: UIColor = .white {
        didSet { outline?.layer.borderColor = outlineColor.cgColor }
    }

    static let growth: CGFloat = 1.1227
    private static let restingRadius: CGFloat = 12
    private static let liftedRadius: CGFloat = 19.6

    init(effect: Effect) {
        self.effect = effect
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        for view in [picture, marks] {
            view.layer.cornerRadius = Self.restingRadius
            view.clipsToBounds = true
        }
        marks.isHidden = true
        raised.addSubview(picture)
        raised.addSubview(marks)
        if effect == .outline {
            addSubview(raised)
            let outline = UIView()
            outline.isHidden = true
            outline.layer.borderWidth = Self.outlineWidth
            outline.layer.borderColor = outlineColor.cgColor
            outline.layer.cornerRadius = Self.restingRadius + Self.outlineWidth
            addSubview(outline)
            self.outline = outline
            return
        }
        let shadow = UIImageView(image: Self.shadowImage)
        shadow.layer.opacity = 0
        addSubview(shadow)
        self.shadow = shadow
        addSubview(raised)
        if effect == .full {
            var perspective = CATransform3DIdentity
            perspective.m34 = -1 / 1_200
            layer.sublayerTransform = perspective
            let sheen = UIImageView()
            sheen.layer.opacity = 0
            raised.addSubview(sheen)
            self.sheen = sheen
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        raised.bounds = CGRect(origin: .zero, size: bounds.size)
        raised.center = center
        for view in [picture, marks] { view.frame = raised.bounds }
        if let shadow {
            let reach = Self.shadowMargin - Self.shadowInset
            shadow.bounds = CGRect(x: 0, y: 0, width: bounds.width + reach * 2, height: bounds.height + reach * 2)
            shadow.center = CGPoint(x: center.x, y: center.y + Self.shadowDrop)
        }
        if let sheen {
            sheen.frame = raised.bounds.insetBy(dx: -Self.rimWidth, dy: -Self.rimWidth)
            sheen.image = bounds.isEmpty ? nil : Self.sheenImage(for: bounds.size, scale: traitCollection.displayScale)
        }
        outline?.frame = bounds.insetBy(dx: -Self.outlineWidth, dy: -Self.outlineWidth)
    }

    func setMarks(_ image: UIImage?) {
        if marks.image !== image { marks.image = image }
        marks.isHidden = image == nil
    }

    func setLifted(_ lifted: Bool, with coordinator: UIFocusAnimationCoordinator?) {
        guard lifted != isLifted else { return }
        isLifted = lifted
        if effect == .outline {
            outline?.isHidden = !lifted
            return
        }
        if lifted, effect == .full, !raised.motionEffects.contains(leaning) {
            raised.addMotionEffect(leaning)
        }
        let move = { [self] in
            let size = lifted ? CATransform3DMakeScale(Self.growth, Self.growth, 1) : CATransform3DIdentity
            raised.layer.transform = size
            for view in [picture, marks] {
                view.layer.cornerRadius = lifted ? Self.liftedRadius : Self.restingRadius
            }
            shadow?.layer.transform = size
            shadow?.layer.opacity = lifted ? 1 : 0
            sheen?.layer.opacity = lifted ? 1 : 0
        }
        let settle = { [self] in
            guard !isLifted, effect == .full else { return }
            raised.removeMotionEffect(leaning)
        }
        if let coordinator {
            coordinator.addCoordinatedAnimations(move) { settle() }
        } else {
            move()
            settle()
        }
    }

    private lazy var leaning: UIMotionEffect = Self.makeLeaning()

    private static func makeLeaning() -> UIMotionEffect {
        func effect(_ keyPath: String, _ axis: UIInterpolatingMotionEffect.EffectType, _ reach: CGFloat) -> UIMotionEffect {
            let effect = UIInterpolatingMotionEffect(keyPath: keyPath, type: axis)
            effect.minimumRelativeValue = -reach
            effect.maximumRelativeValue = reach
            return effect
        }
        let group = UIMotionEffectGroup()
        group.motionEffects = [
            effect("layer.transform.rotation.y", .tiltAlongHorizontalAxis, 0.1),
            effect("layer.transform.rotation.x", .tiltAlongVerticalAxis, -0.1),
            effect("center.x", .tiltAlongHorizontalAxis, 7),
            effect("center.y", .tiltAlongVerticalAxis, 7),
        ]
        return group
    }

    private static let outlineWidth: CGFloat = 5
    private static let rimWidth: CGFloat = 1.34
    private static let shadowMargin: CGFloat = 60
    private static let shadowInset: CGFloat = 13
    private static let shadowDrop: CGFloat = 48

    private static func format(scale: CGFloat) -> UIGraphicsImageRendererFormat {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.preferredRange = .standard
        return format
    }

    private static let shadowImage: UIImage = {
        let core: CGFloat = 80, side = core + shadowMargin * 2, middle = side / 2 - 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format(scale: 1)).image { context in
            context.cgContext.setShadow(
                offset: CGSize(width: 0, height: side * 2), blur: 50, color: UIColor.black.withAlphaComponent(0.3).cgColor
            )
            UIColor.black.setFill()
            UIBezierPath(
                roundedRect: CGRect(x: shadowMargin, y: shadowMargin - side * 2, width: core, height: core),
                cornerRadius: liftedRadius
            ).fill()
        }.resizableImage(
            withCapInsets: UIEdgeInsets(top: middle, left: middle, bottom: middle, right: middle), resizingMode: .stretch
        )
    }()

    private static var sheens: [CGSize: UIImage] = [:]

    private static func sheenImage(for size: CGSize, scale: CGFloat) -> UIImage {
        if let image = sheens[size] { return image }
        let canvas = CGRect(x: 0, y: 0, width: size.width + rimWidth * 2, height: size.height + rimWidth * 2)
        let poster = canvas.insetBy(dx: rimWidth, dy: rimWidth)
        let shape = UIBezierPath(roundedRect: poster, cornerRadius: liftedRadius)
        let space = CGColorSpaceCreateDeviceRGB()
        func gradient(_ stops: [(CGFloat, CGFloat)]) -> CGGradient? {
            CGGradient(
                colorsSpace: space, colors: stops.map { UIColor(white: 1, alpha: $0.1).cgColor } as CFArray,
                locations: stops.map(\.0)
            )
        }
        let image = UIGraphicsImageRenderer(bounds: canvas, format: format(scale: scale)).image { context in
            let cg = context.cgContext
            let top = CGPoint(x: poster.midX, y: poster.minY), bottom = CGPoint(x: poster.midX, y: poster.maxY)
            cg.saveGState()
            shape.addClip()
            if let light = gradient([
                (0, 0.18), (0.1, 0.165), (0.18, 0.133), (0.26, 0.098), (0.34, 0.059), (0.42, 0.031), (0.5, 0.012), (0.62, 0),
            ]) {
                cg.drawLinearGradient(light, start: top, end: bottom, options: [])
            }
            cg.setBlendMode(.destinationOut)
            if let sides = gradient([(0, 0.36), (0.2, 0.13), (0.5, 0), (0.8, 0.13), (1, 0.36)]) {
                cg.drawLinearGradient(
                    sides, start: CGPoint(x: poster.minX, y: 0), end: CGPoint(x: poster.maxX, y: 0), options: []
                )
            }
            cg.setBlendMode(.normal)
            let around = UIBezierPath(rect: canvas.insetBy(dx: -60, dy: -60))
            around.append(shape)
            around.usesEvenOddFillRule = true
            cg.setShadow(offset: .zero, blur: 13, color: UIColor(white: 1, alpha: 0.27).cgColor)
            UIColor.white.setFill()
            around.fill()
            cg.restoreGState()

            cg.saveGState()
            cg.addPath(UIBezierPath(
                roundedRect: poster.insetBy(dx: -rimWidth / 2, dy: -rimWidth / 2), cornerRadius: liftedRadius + rimWidth / 2
            ).cgPath)
            cg.setLineWidth(rimWidth)
            cg.replacePathWithStrokedPath()
            cg.clip()
            if let rim = gradient([(0, 0.42), (0.03, 0.2), (0.1, 0.13), (1, 0.1)]) {
                cg.drawLinearGradient(
                    rim, start: CGPoint(x: poster.midX, y: canvas.minY), end: CGPoint(x: poster.midX, y: canvas.maxY), options: []
                )
            }
            cg.restoreGState()
        }
        if sheens.count >= 8 { sheens.removeAll(keepingCapacity: true) }
        sheens[size] = image
        return image
    }
}
#endif
