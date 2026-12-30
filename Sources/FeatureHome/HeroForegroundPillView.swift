#if canImport(SwiftUI) && canImport(UIKit)
import UIKit

enum HeroForegroundGlass {
    static func primaryInk() -> UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .light ? .black : .white
        }
    }

    static func descriptionInk() -> UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .light
                ? UIColor(white: 0, alpha: 0.60)
                : UIColor(white: 1, alpha: 0.60)
        }
    }

    static func makeView() -> UIVisualEffectView {
        guard HeroForegroundConfig.useGlass else { return UIVisualEffectView(effect: nil) }
        if #available(tvOS 26.0, *) {
            return UIVisualEffectView(effect: UIGlassEffect(style: .regular))
        }
        return UIVisualEffectView(effect: UIBlurEffect(style: .dark))
    }

    static let fillAlpha: CGFloat = {
        if let raw = ProcessInfo.processInfo.environment["PLZHERO_UIKIT_FILL"],
           let a = Double(raw), a >= 0 {
            return CGFloat(min(1, a))
        }
        return 0.5
    }()

    static func flatFill() -> UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .light
                ? UIColor.white.withAlphaComponent(max(0, fillAlpha - 0.06))
                : UIColor.black.withAlphaComponent(fillAlpha)
        }
    }

    static let borderAlpha: CGFloat = {
        if let raw = ProcessInfo.processInfo.environment["PLZHERO_UIKIT_BORDER"],
           let a = Double(raw), a >= 0 {
            return CGFloat(min(1, a))
        }
        return 0.10
    }()

    static var borderWidth: CGFloat { borderAlpha <= 0 ? 0 : 2 }

    static func flatBorder() -> UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .light
                ? UIColor.black.withAlphaComponent(borderAlpha * 0.9)
                : UIColor.white.withAlphaComponent(borderAlpha)
        }
    }
}

final class HeroForegroundPillView: UIView {
    private let glassView: UIVisualEffectView = HeroForegroundGlass.makeView()
    private let style = HeroForegroundConfig.pillStyle
    private let sheenLayer = CAGradientLayer()
    private let glyphView = UIImageView()
    private let textLabel = UILabel()
    private let progressTrack = UIView()
    private let progressFill = UIView()

    private let hPadding: CGFloat = 30
    static let minimumHeight: CGFloat = 70
    static let labelVerticalInset: CGFloat = 4
    private let glyphTextGap: CGFloat = 12
    private let glyphSize: CGFloat = 30
    private let barWidth: CGFloat = 75
    private let barHeight: CGFloat = 10

    private var pill: HeroForegroundModel.Pill?
    private var selected = false
    private var prominent = false
    private var progressFraction: CGFloat = 0
    var onTextSizeChange: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = false

        glassView.clipsToBounds = true
        glassView.isHidden = (style != .glass)
        addSubview(glassView)

        if style != .glass {
            layer.borderColor = HeroForegroundGlass.flatBorder().cgColor
            layer.borderWidth = HeroForegroundGlass.borderWidth
        }
        if style == .glassish {
            sheenLayer.colors = [
                UIColor.white.withAlphaComponent(0.18).cgColor,
                UIColor.white.withAlphaComponent(0.0).cgColor,
            ]
            sheenLayer.startPoint = CGPoint(x: 0.5, y: 0)
            sheenLayer.endPoint = CGPoint(x: 0.5, y: 0.65)
            layer.addSublayer(sheenLayer)
        }

        glyphView.contentMode = .scaleAspectFit
        glyphView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 28, weight: .semibold)
        updateLabelFont()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: HeroForegroundPillView, _) in
            view.updateLabelFont()
            view.setNeedsLayout()
            view.onTextSizeChange?()
        }
        progressTrack.backgroundColor = UIColor.white.withAlphaComponent(0.3)
        progressFill.backgroundColor = .white
        progressTrack.isHidden = true
        progressTrack.clipsToBounds = true
        for v in [glyphView, textLabel, progressTrack] { addSubview(v) }
        progressTrack.addSubview(progressFill)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func updateLabelFont() {
        textLabel.font = .preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
    }

    func configure(_ pill: HeroForegroundModel.Pill, selected: Bool, locale: Locale = .current) {
        let selectionChanged = self.selected != selected
        self.pill = pill
        self.selected = selected
        prominent = pill.prominent
        let bright = selected

        let tint: UIColor = bright ? .black : HeroForegroundGlass.primaryInk()
        if let symbol = pill.systemImage {
            glyphView.image = UIImage(systemName: symbol)
            glyphView.tintColor = tint
            glyphView.isHidden = false
        } else {
            glyphView.image = nil
            glyphView.isHidden = true
        }
        let displayText: String?
        if var title = pill.localizedTitle {
            title.locale = locale
            displayText = String(localized: title) + (pill.text ?? "") // l10n:content — UIKit presentation boundary, refreshed on environment-locale changes
        } else {
            displayText = pill.text
        }
        if let text = displayText {
            textLabel.text = text
            textLabel.textColor = tint
            textLabel.isHidden = false
        } else {
            textLabel.text = nil
            textLabel.isHidden = true
        }

        if let progress = pill.progress {
            progressTrack.isHidden = false
            let progressTint: UIColor = bright ? .black : HeroForegroundGlass.primaryInk()
            progressFill.backgroundColor = progressTint
            progressTrack.backgroundColor = progressTint.withAlphaComponent(0.3)
            progressFraction = max(0, min(1, progress))
        } else {
            progressTrack.isHidden = true
        }

        applyBackgroundAppearance()
        setNeedsLayout()

        let apply = { self.transform = selected ? CGAffineTransform(scaleX: 1.06, y: 1.06) : .identity }
        if selectionChanged {
            UIView.animate(withDuration: 0.16, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: apply)
        } else {
            apply()
        }
        if selectionChanged, selected {
            HeroFocusDiagnostics.entry("hero-highlight-applied")
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true,
              let pill else { return }
        configure(pill, selected: selected)
    }

    private func applyBackgroundAppearance() {
        if selected {
            glassView.isHidden = true
            sheenLayer.isHidden = true
            layer.borderWidth = 0
            backgroundColor = .white
        } else if style == .glass {
            glassView.isHidden = false
            backgroundColor = .clear
        } else {
            glassView.isHidden = true
            sheenLayer.isHidden = (style != .glassish)
            layer.borderWidth = HeroForegroundGlass.borderWidth
            layer.borderColor = HeroForegroundGlass.flatBorder().resolvedColor(with: traitCollection).cgColor
            backgroundColor = HeroForegroundGlass.flatFill()
        }
    }

    /// Leave room for subpixel rounding or UILabel can ellipsize an exact fit when the focused
    /// pill scales up.
    private func naturalTextWidth() -> CGFloat {
        guard !textLabel.isHidden, !(textLabel.text ?? "").isEmpty else { return 0 }
        let fit = textLabel.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                height: CGFloat.greatestFiniteMagnitude))
        return ceil(fit.width) + 1
    }

    func preferredSize() -> CGSize {
        if textLabel.isHidden && progressTrack.isHidden {
            return CGSize(width: Self.minimumHeight, height: Self.minimumHeight)
        }
        var contentWidth: CGFloat = 0
        if !glyphView.isHidden { contentWidth += glyphSize }
        if !progressTrack.isHidden {
            if contentWidth > 0 { contentWidth += glyphTextGap }
            contentWidth += barWidth
        }
        if !textLabel.isHidden {
            if contentWidth > 0 { contentWidth += glyphTextGap }
            contentWidth += naturalTextWidth()
        }
        let width = contentWidth + hPadding * 2
        let height = max(Self.minimumHeight, ceil(textLabel.font.lineHeight) + 2 * Self.labelVerticalInset)
        return CGSize(width: width, height: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = bounds.height / 2
        layer.cornerRadius = radius
        glassView.frame = bounds
        glassView.layer.cornerRadius = radius
        if sheenLayer.superlayer != nil {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sheenLayer.frame = bounds
            sheenLayer.cornerRadius = radius
            CATransaction.commit()
        }

        if selected {
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.30
            layer.shadowRadius = 14
            layer.shadowOffset = CGSize(width: 0, height: 8)
        } else {
            layer.shadowOpacity = 0
        }

        let midY = bounds.midY
        if !glyphView.isHidden && textLabel.isHidden && progressTrack.isHidden {
            glyphView.frame = CGRect(x: bounds.midX - glyphSize / 2,
                                     y: midY - glyphSize / 2,
                                     width: glyphSize, height: glyphSize)
            return
        }

        var x = hPadding
        if !glyphView.isHidden {
            glyphView.frame = CGRect(x: x, y: midY - glyphSize / 2, width: glyphSize, height: glyphSize)
            x += glyphSize + glyphTextGap
        }
        if !progressTrack.isHidden {
            progressTrack.frame = CGRect(x: x, y: midY - barHeight / 2, width: barWidth, height: barHeight)
            progressTrack.layer.cornerRadius = barHeight / 2
            let floorsFill = pill?.kind == .play
            let fillWidth: CGFloat
            if progressFraction <= 0 {
                fillWidth = 0
            } else if floorsFill {
                fillWidth = min(barWidth, max(barHeight, barWidth * progressFraction))
            } else {
                fillWidth = barWidth * progressFraction
            }
            progressFill.frame = CGRect(x: 0, y: 0, width: fillWidth, height: barHeight)
            progressFill.layer.cornerRadius = barHeight / 2
            x += barWidth + glyphTextGap
        }
        if !textLabel.isHidden {
            let remaining = bounds.width - x - hPadding
            let w = max(naturalTextWidth(), remaining)
            textLabel.frame = CGRect(x: x, y: 0, width: max(0, w), height: bounds.height)
        }
    }
}
#endif
