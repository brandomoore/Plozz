#if canImport(UIKit)
import UIKit

@MainActor
public final class GuideChannelLogoView: UIView {
    public struct Content: Equatable {
        public var name: String
        public var identity: ThemedChannelLogoIdentity
        public var size: CGSize
        public var qualityBadge: String?
        public var regionLabel: String?
        public var isLightTheme: Bool

        public init(
            name: String, identity: ThemedChannelLogoIdentity, size: CGSize,
            qualityBadge: String?, regionLabel: String?, isLightTheme: Bool
        ) {
            self.name = name
            self.identity = identity
            self.size = size
            self.qualityBadge = qualityBadge
            self.regionLabel = regionLabel
            self.isLightTheme = isLightTheme
        }
    }

    private let imageView = UIImageView()
    private var badge: UILabel?
    private var label: UILabel?
    private(set) var content: Content?
    private var drawnImage: UIImage?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @discardableResult
    public func apply(_ content: Content, cache: ThemedChannelLogoArtworkCache = .shared) -> Bool {
        let theme: ChannelLogoExtraction.Theme = content.isLightTheme ? .light : .dark
        let prepared = cache.prepared(for: content.identity, theme: theme)
        guard content != self.content || prepared?.image !== drawnImage else { return prepared != nil }
        self.content = content
        drawnImage = prepared?.image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        badge?.isHidden = true
        label?.isHidden = true
        imageView.isHidden = true
        guard let prepared else { return false }
        let size = content.size
        if prepared.needsTextFallback, !content.name.isEmpty {
            drawName(content.name, size: size, theme: theme)
            return true
        }
        let aspect = Self.drawnAspect(of: prepared.image, fallback: prepared.aspect)
        if let region = content.regionLabel, content.qualityBadge == nil {
            let box = ChannelLogoExtraction.GuideGeometry(cellSize: size).box
            let layout = ChannelLogoExtraction.labelledLayout(
                aspect: aspect, inkFill: prepared.inkFill, box: box, cell: size
            ) { ChannelLogoExtraction.labelInk(region, font: $0) }
            showLogo(prepared, in: layout.logo)
            let font = UIFont.systemFont(ofSize: layout.fontSize, weight: .medium)
            let colour = ChannelLogoExtraction.RegionLabelStyle.colour(for: theme)
            let text = makeLabel()
            text.numberOfLines = 1
            text.textAlignment = .center
            text.font = font
            text.text = region
            text.textColor = UIColor(
                red: colour.rgb.0 / 255, green: colour.rgb.1 / 255, blue: colour.rgb.2 / 255, alpha: colour.opacity)
            text.frame = CGRect(x: layout.inkShiftX, y: layout.baseline - font.ascender, width: size.width, height: font.lineHeight)
            text.isHidden = false
            return true
        }
        let geometry = ChannelLogoExtraction.GuideGeometry(cellSize: size)
        let layout = geometry.layout(aspect: aspect, badge: content.qualityBadge, inkFill: prepared.inkFill)
        let origin = CGPoint(x: (size.width - geometry.box.width) / 2, y: (size.height - geometry.box.height) / 2)
        showLogo(prepared, in: layout.logo.offsetBy(dx: origin.x, dy: origin.y))
        if let text = content.qualityBadge, let frame = layout.badge {
            let badge = makeBadge()
            Self.styleBadge(badge, text: text, fontSize: geometry.badgeFontSize)
            badge.frame = frame.offsetBy(dx: origin.x, dy: origin.y)
            badge.isHidden = false
        }
        return true
    }

    private func showLogo(_ prepared: ChannelLogoExtraction.Prepared, in rect: CGRect) {
        if prepared.isDark {
            imageView.image = prepared.image.withRenderingMode(.alwaysTemplate)
            imageView.tintColor = UIColor.white.withAlphaComponent(0.9)
        } else {
            imageView.image = prepared.image.withRenderingMode(.alwaysOriginal)
        }
        imageView.frame = rect
        imageView.isHidden = false
    }

    private func drawName(_ name: String, size: CGSize, theme: ChannelLogoExtraction.Theme) {
        let box = ChannelLogoExtraction.GuideGeometry(cellSize: size).box
        let fontSize = box.height * 0.36
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let layout = ChannelLogoExtraction.nameLayout(name, maxWidth: box.width) {
            ($0 as NSString).size(withAttributes: [.font: font]).width
        }
        let text = makeLabel()
        text.numberOfLines = layout.lines.count
        text.textAlignment = .center
        text.lineBreakMode = .byTruncatingTail
        text.font = UIFont.systemFont(ofSize: fontSize * layout.scale, weight: .semibold)
        text.textColor = theme == .light ? UIColor(white: 0.1, alpha: 1) : .white
        text.text = layout.lines.joined(separator: "\n")
        text.frame = CGRect(x: (size.width - box.width) / 2, y: (size.height - box.height) / 2, width: box.width, height: box.height)
        text.isHidden = false
    }

    private func makeLabel() -> UILabel {
        if let label { return label }
        let made = UILabel()
        made.isUserInteractionEnabled = false
        addSubview(made)
        label = made
        return made
    }

    private func makeBadge() -> UILabel {
        if let badge { return badge }
        let made = UILabel()
        made.isUserInteractionEnabled = false
        addSubview(made)
        badge = made
        return made
    }

    public static func styleBadge(_ label: UILabel, text: String, fontSize: CGFloat) {
        let scale = fontSize / 15
        label.attributedText = NSAttributedString(string: text, attributes: [
            .font: PorcelainBadgeFont.uiFont(size: 15 * scale, weight: 650),
            .kern: -0.2 * scale,
            .foregroundColor: UIColor.black
        ])
        label.textAlignment = .center
        label.backgroundColor = .white
        label.layer.cornerRadius = 6 * scale
        label.layer.cornerCurve = .continuous
        label.layer.masksToBounds = true
        label.layer.shadowOpacity = 0
        label.layer.shouldRasterize = false
    }

    public nonisolated static func badgeSize(_ text: String, fontSize: CGFloat) -> CGSize {
        let scale = fontSize / 15
        let width = (text as NSString).size(withAttributes: [
            .font: PorcelainBadgeFont.uiFont(size: 15 * scale, weight: 650), .kern: -0.2 * scale
        ]).width
        return CGSize(width: ceil(width + 12 * scale), height: ceil(22 * scale))
    }

    static func drawnAspect(of image: UIImage, fallback: Double) -> Double {
        guard image.size.width > 0, image.size.height > 0 else { return fallback }
        return Double(image.size.width / image.size.height)
    }
}
#endif
