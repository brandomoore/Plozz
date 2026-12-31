#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit
import Observation
import CoreModels
import CoreUI

@MainActor
@Observable
final class HeroForegroundRatingsState {
    var textScale: CGFloat = 1
    private(set) var ratings: [ExternalRating] = []
    private(set) var familyGuidanceAge: Double?

    func update(_ ratings: [ExternalRating], familyGuidanceAge: Double? = nil) {
        if self.ratings != ratings { self.ratings = ratings }
        if self.familyGuidanceAge != familyGuidanceAge { self.familyGuidanceAge = familyGuidanceAge }
    }
}

private struct HeroForegroundRatingsView: View {
    let state: HeroForegroundRatingsState

    var body: some View {
        RatingsBadgeRow(ratings: state.ratings, familyGuidanceAge: state.familyGuidanceAge)
            .environment(\.metadataTextScale, state.textScale)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

final class HeroForegroundUIView: UIView {
    // MARK: Subviews
    private let logoImageView = UIImageView()
    private let titleLabel = UILabel()
    private let ratingLabel = PaddedLabel()
    private let metadataLabel = UILabel()
    private let overviewLabel = UILabel()
    private let scheduleLabel = PaddedLabel()
    private let ratingsState = HeroForegroundRatingsState()
    private lazy var ratingsHost = UIHostingController(
        rootView: HeroForegroundRatingsView(state: ratingsState)
    )
    private let pillsContainer = UIView()
    var contentLocale: Locale = .current
    var logoSize: HeroLogoSize = .default {
        didSet {
            if oldValue != logoSize { setNeedsLayout() }
        }
    }
    var textSize: HeroTextSize = .default {
        didSet {
            guard oldValue != textSize else { return }
            applyTextSizing()
            setNeedsLayout()
        }
    }
    var appTextScale: CGFloat = 1 {
        didSet {
            guard oldValue != appTextScale else { return }
            applyTextSizing()
            setNeedsLayout()
        }
    }
    private var textScale: CGFloat { PlozzTypography.scale(local: textSize.scale, app: appTextScale) }
    private var metadataScale: CGFloat { PlozzTypography.heroMetadataScale(local: textSize.scale, app: appTextScale) }
    private let dotsContainer = UIVisualEffectView(effect: nil)
    private let useGauge = HeroForegroundConfig.useGauge

    private var pillViews: [HeroForegroundPillView] = []
    private var dotViewsByIndex: [Int: HeroPagingDotView] = [:]
    private var currentDotLayout: [HeroPagingDots.Dot] = []
    private var activeDotIndex: Int?
    private var enteringDotIndices: Set<Int> = []
    private var lastDotsSignature: [Int] = []


    private var currentItemID: String?
    private var model: HeroForegroundModel?
    private var currentLogo: HeroUIKitLogo?

    private var lastDotsIndex: Int?
    private var animateDotsMorph = false
    private var dotsScrollForward = true
    private let dotsMorphDuration: CFTimeInterval = 0.3
    private let dotEnterStartAlpha: CGFloat = 0.3
    private let logoArrivalFade: TimeInterval = 0.3

    // MARK: Metrics (mirror the SwiftUI hero)
    private let columnSpacing: CGFloat = 12
    private let logoBottomSpacing: CGFloat = 14
    private let pillsTopPadding: CGFloat = 16
    private let buttonsToDotsGap: CGFloat = 40
    private let pillSpacing: CGFloat = 24
    private let dotSize: CGFloat = 10
    private let activeDotWidth: CGFloat = 30
    private let dotSpacing: CGFloat = 12
    private let dotsGlassHPad: CGFloat = 0
    private let dotsGlassVPad: CGFloat = 0
    private let bottomMargin: CGFloat = 24

    private var dotsGlassHeight: CGFloat { dotSize + dotsGlassVPad * 2 }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = false

        logoImageView.contentMode = .scaleAspectFit
        logoImageView.isHidden = true
        logoImageView.layer.masksToBounds = false

        titleLabel.numberOfLines = 2

        ratingLabel.textAlignment = .center
        ratingLabel.lineBreakMode = .byTruncatingTail
        ratingLabel.isHidden = true

        scheduleLabel.textAlignment = .center
        scheduleLabel.layer.cornerCurve = .continuous
        scheduleLabel.clipsToBounds = true
        scheduleLabel.isHidden = true

        applyTextSizing()
        ratingsHost.view!.backgroundColor = .clear
        ratingsHost.view!.isUserInteractionEnabled = false

        for label in [titleLabel, ratingLabel, metadataLabel, overviewLabel] {
            label.layer.shadowOpacity = 0.32
            label.layer.shadowRadius = 7
            label.layer.shadowOffset = CGSize(width: 0, height: 2)
        }
        applyThemeColors()

        for v in [logoImageView, titleLabel, ratingLabel, metadataLabel,
                  overviewLabel, scheduleLabel, ratingsHost.view!, pillsContainer, dotsContainer] {
            addSubview(v)
        }
        dotsContainer.clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func applyTextSizing() {
        let scale = metadataScale
        metadataLabel.numberOfLines = scale > 1 ? 2 : 1
        overviewLabel.numberOfLines = textSize.descriptionLineLimit(base: 3)
        titleLabel.font = .systemFont(ofSize: PlozzTypography.heroFallbackTitle.scaled(by: textScale).pointSize, weight: .bold)
        metadataLabel.font = .systemFont(ofSize: PlozzTypography.heroMetadata.scaled(by: scale).pointSize, weight: .medium)
        overviewLabel.font = .systemFont(ofSize: PlozzTypography.heroDescription.scaled(by: textScale).pointSize)
        applyOverviewText()
        ratingLabel.font = UIFont(name: "Bungee-Regular", size: 18 * scale)
            ?? .systemFont(ofSize: 18 * scale, weight: .semibold)
        ratingLabel.layer.borderWidth = 3 * scale
        ratingLabel.layer.cornerRadius = 6 * scale
        ratingLabel.insets = UIEdgeInsets(top: 0, left: 11 * scale, bottom: 0, right: 11 * scale)
        ratingLabel.fixedHeight = 36 * scale
        ratingLabel.invalidateIntrinsicContentSize()
        scheduleLabel.font = .systemFont(ofSize: PlozzTypography.heroSchedule.scaled(by: scale).pointSize, weight: .semibold)
        scheduleLabel.insets = UIEdgeInsets(top: 0, left: 18 * scale, bottom: 0, right: 18 * scale)
        scheduleLabel.fixedHeight = 52 * scale
        scheduleLabel.layer.cornerRadius = 14 * scale
        scheduleLabel.layer.borderWidth = HeroForegroundGlass.borderWidth * scale
        scheduleLabel.invalidateIntrinsicContentSize()
        ratingsState.textScale = scale
    }

    private func applyOverviewText() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = PlozzTypography.heroDescription.scaled(by: textScale).lineSpacing
        paragraph.lineBreakMode = .byTruncatingTail
        overviewLabel.attributedText = model?.overview.map {
            NSAttributedString(string: $0, attributes: [.paragraphStyle: paragraph])
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { stopContinuousUpdates() }
    }

    func stopContinuousUpdates() {
        stopDotsGauge()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.hasDifferentColorAppearance(comparedTo: traitCollection) == true {
            applyThemeColors()
            setNeedsLayout()
        }
    }

    private func applyThemeColors() {
        let primary = HeroForegroundGlass.primaryInk()
        titleLabel.textColor = primary
        ratingLabel.textColor = primary
        metadataLabel.textColor = primary
        overviewLabel.textColor = HeroForegroundGlass.descriptionInk()

        scheduleLabel.textColor = primary
        scheduleLabel.backgroundColor = HeroForegroundGlass.flatFill()
        let resolvedPrimary = primary.resolvedColor(with: traitCollection)
        ratingLabel.layer.borderColor = resolvedPrimary.withAlphaComponent(0.65).cgColor
        scheduleLabel.layer.borderColor = HeroForegroundGlass.flatBorder()
            .resolvedColor(with: traitCollection).cgColor
        let shadow = traitCollection.userInterfaceStyle == .light ? UIColor.white : UIColor.black
        for label in [titleLabel, ratingLabel, metadataLabel, overviewLabel] {
            label.layer.shadowColor = shadow.cgColor
        }
        applyLogoTintAndHalo()
    }

    // MARK: - Imperative apply

    func apply(_ model: HeroForegroundModel, logo: HeroUIKitLogo?, metadataVisible: Bool, slideChanged: Bool) {
        self.model = model
        currentItemID = model.itemID

        if let logo {
            configureLogoImage(logo)
            logoImageView.isHidden = false
            titleLabel.isHidden = true
        } else {
            if currentLogo != nil {
                currentLogo = nil
                titleLabel.layer.removeAnimation(forKey: "opacity")
                titleLabel.alpha = metadataVisible ? 1 : 0
            }
            logoImageView.image = nil
            logoImageView.layer.shadowOpacity = 0
            logoImageView.isHidden = true
            titleLabel.isHidden = false
            titleLabel.text = model.title
        }

        if let rating = model.ratingBadgeText, !rating.isEmpty {
            ratingLabel.text = ContentRatingPresentation(rating).text
            ratingLabel.accessibilityLabel = rating
            ratingLabel.isHidden = false
        } else {
            ratingLabel.isHidden = true
        }

        metadataLabel.text = model.metadataText
        metadataLabel.isHidden = (model.metadataText ?? "").isEmpty

        scheduleLabel.text = model.scheduleLine
        scheduleLabel.isHidden = (model.scheduleLine ?? "").isEmpty

        applyOverviewText()
        overviewLabel.isHidden = (model.overview ?? "").isEmpty
        ratingsState.update(model.ratings, familyGuidanceAge: model.familyGuidanceAge)
        ratingsHost.view!.isHidden = model.ratings.isEmpty && model.familyGuidanceAge == nil

        applyPills(model)
        applyDots(model)
        setNeedsLayout()
        layoutIfNeeded()
        applyFade(metadataVisible: metadataVisible, slideChanged: slideChanged)
    }

    func setLogo(_ logo: HeroUIKitLogo, for itemID: String) {
        guard itemID == currentItemID else { return }
        crossfadeToLogo(logo)
        setNeedsLayout()
    }

    private func crossfadeToLogo(_ logo: HeroUIKitLogo) {
        let onScreen = !isHidden && logoImageView.alpha > 0.01
        configureLogoImage(logo)
        logoImageView.isHidden = false
        guard onScreen else {
            titleLabel.isHidden = true
            return
        }
        // Lay out the image at its final size before starting the dissolve or UIKit
        // animates the frame along with the opacity.
        logoImageView.alpha = 0
        setNeedsLayout()
        layoutIfNeeded()
        UIView.animate(withDuration: logoArrivalFade, delay: 0,
                       options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState]) {
            self.logoImageView.alpha = 1
            self.titleLabel.alpha = 0
        } completion: { _ in
            guard self.currentLogo != nil else { return }
            self.titleLabel.isHidden = true
            self.titleLabel.alpha = 1
        }
    }

    private func configureLogoImage(_ logo: HeroUIKitLogo) {
        currentLogo = logo
        logoImageView.image = logo.image.withRenderingMode(
            logo.isMonochrome ? .alwaysTemplate : .alwaysOriginal
        )
        applyLogoTintAndHalo()
    }

    private func applyLogoTintAndHalo() {
        guard let logo = currentLogo else {
            logoImageView.layer.shadowOpacity = 0
            return
        }
        if logo.isMonochrome {
            logoImageView.tintColor = traitCollection.userInterfaceStyle == .light ? .black : .white
            logoImageView.layer.shadowOpacity = 0
            return
        }
        guard logo.needsHalo else {
            logoImageView.layer.shadowOpacity = 0
            return
        }
        if logo.isDark {
            logoImageView.layer.shadowColor = UIColor.black.cgColor
            logoImageView.layer.shadowOpacity = 0.42
            logoImageView.layer.shadowRadius = 12
        } else if traitCollection.userInterfaceStyle == .light {
            logoImageView.layer.shadowColor = UIColor.black.cgColor
            logoImageView.layer.shadowOpacity = 0.26
            logoImageView.layer.shadowRadius = 15
        } else {
            logoImageView.layer.shadowColor = UIColor.black.cgColor
            logoImageView.layer.shadowOpacity = 0.42
            logoImageView.layer.shadowRadius = 12
        }
        logoImageView.layer.shadowOffset = .zero
    }

    // MARK: Pills

    private func applyPills(_ model: HeroForegroundModel) {
        while pillViews.count < model.pills.count {
            let pill = HeroForegroundPillView()
            pill.onTextSizeChange = { [weak self] in self?.setNeedsLayout() }
            pillViews.append(pill)
            pillsContainer.addSubview(pill)
        }
        for (i, pillView) in pillViews.enumerated() {
            if i < model.pills.count {
                let selected = model.heroFocused && i == model.selectedIndex
                pillView.configure(model.pills[i], selected: selected, locale: contentLocale)
                pillView.isHidden = false
            } else {
                pillView.isHidden = true
            }
        }
    }

    // MARK: Dots

    private func applyDots(_ model: HeroForegroundModel) {
        guard let dots = model.dots else {
            dotViewsByIndex.values.forEach { $0.removeFromSuperview() }
            dotViewsByIndex.removeAll()
            currentDotLayout = []
            activeDotIndex = nil
            enteringDotIndices.removeAll()
            lastDotsSignature = []
            dotsContainer.isHidden = true
            stopDotsGauge()
            lastDotsIndex = nil
            return
        }
        if let last = lastDotsIndex, last != dots.index {
            animateDotsMorph = true
            if last == dots.count - 1, dots.index == 0 {
                dotsScrollForward = true
            } else if last == 0, dots.index == dots.count - 1 {
                dotsScrollForward = false
            } else {
                dotsScrollForward = dots.index > last
            }
        } else {
            animateDotsMorph = false
        }
        lastDotsIndex = dots.index

        let layout = HeroPagingDots.layout(count: dots.count, index: dots.index)
        currentDotLayout = layout
        activeDotIndex = dots.index
        enteringDotIndices.removeAll()

        for d in layout {
            let view: HeroPagingDotView
            if let existing = dotViewsByIndex[d.index] {
                view = existing
            } else {
                view = HeroPagingDotView()
                dotViewsByIndex[d.index] = view
                dotsContainer.contentView.addSubview(view)
                if animateDotsMorph {
                    enteringDotIndices.insert(d.index)
                    view.alpha = dotEnterStartAlpha
                }
            }
            let scale: CGFloat
            switch d.size {
            case .full: scale = 1.0
            case .medium: scale = 0.78
            case .small: scale = 0.55
            }
            view.configure(
                active: d.index == dots.index,
                tint: HeroForegroundGlass.primaryInk(),
                scale: scale
            )
            view.isHidden = false
        }
        refreshDotsGauge(dots)
    }

    // MARK: Auto-advance gauge

    private var activeDotView: HeroPagingDotView? {
        guard let activeDotIndex else { return nil }
        return dotViewsByIndex[activeDotIndex]
    }

    private func refreshDotsGauge(_ dots: HeroForegroundModel.Dots) {
        guard let active = activeDotView else {
            stopDotsGauge()
            return
        }
        guard dots.autoAdvance, useGauge, let start = dots.dwellStart, dots.dwellDuration > 0 else {
            stopDotsGauge()
            active.setFillFraction(1)
            return
        }
        if let paused = dots.pausedAt {
            stopDotsGauge()
            active.setFillFraction(gaugeFraction(start: start, duration: dots.dwellDuration, now: paused))
            return
        }
        activeDwellStart = start
        activeDwellDuration = dots.dwellDuration
        stopDotsGauge()
        let now = Date()
        active.runGauge(
            from: gaugeFraction(start: start, duration: dots.dwellDuration, now: now),
            remaining: max(0, dots.dwellDuration - now.timeIntervalSince(start))
        )
    }

    private var activeDwellStart: Date?
    private var activeDwellDuration: Double = 0

    private func gaugeFraction(start: Date, duration: Double, now: Date) -> CGFloat {
        guard duration > 0 else { return 1 }
        return CGFloat(min(1, max(0, now.timeIntervalSince(start) / duration)))
    }

    private func stopDotsGauge() {
        activeDwellStart = nil
        activeDwellDuration = 0
    }

    // MARK: Fade (metadataVisible)

    private var fadeViews: [UIView] {
        [logoImageView, titleLabel, ratingLabel, metadataLabel,
         overviewLabel, scheduleLabel, ratingsHost.view!, pillsContainer]
    }

    private func applyFade(metadataVisible: Bool, slideChanged: Bool) {
        let target: CGFloat = metadataVisible ? 1 : 0
        if !metadataVisible {
            fadeViews.forEach { $0.layer.removeAllAnimations(); $0.alpha = 0 }
        } else {
            let animate = fadeViews.contains { $0.alpha < 1 }
            if animate {
                UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
                    self.fadeViews.forEach { $0.alpha = target }
                }
            } else {
                fadeViews.forEach { $0.alpha = target }
            }
        }
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        // The SwiftUI host already applies the leading gutter; adding it here indents the
        // hero twice.
        let leading: CGFloat = 0
        let trailing: CGFloat = 60
        let availableWidth = bounds.width - leading - trailing
        let maxWidth = HeroLogoSizing.homeTextWidth(
            for: .television, logoSize: logoSize, availableWidth: availableWidth
        )

        var y = bounds.height - bottomMargin

        if model?.dots != nil {
            layoutDots(bottom: y + buttonsToDotsGap, leading: leading)
            dotsContainer.isHidden = false
            y -= dotsGlassHeight + columnSpacing
        } else {
            dotsContainer.isHidden = true
        }

        let pillsHeight = layoutPills(bottom: y, leading: leading)
        y -= pillsHeight + columnSpacing + pillsTopPadding

        if !ratingsHost.view!.isHidden {
            let size = ratingsHost.sizeThatFits(
                in: CGSize(width: maxWidth, height: .greatestFiniteMagnitude)
            )
            let h = max(size.height, 36 * metadataScale)
            ratingsHost.view!.frame = CGRect(
                x: leading,
                y: y - h,
                width: maxWidth,
                height: h
            )
            y -= h + columnSpacing
        }

        if !overviewLabel.isHidden {
            let size = overviewLabel.sizeThatFits(CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
            let style = PlozzTypography.heroDescription.scaled(by: textScale)
            let h = min(size.height, ceil(style.height(
                lineHeight: overviewLabel.font.lineHeight, lines: overviewLabel.numberOfLines
            )))
            overviewLabel.frame = CGRect(x: leading, y: y - h, width: maxWidth, height: h)
            y -= h + columnSpacing
        }

        if !metadataLabel.isHidden || !ratingLabel.isHidden {
            let scale = metadataScale
            let rowWidth = min(availableWidth, maxWidth * max(1, scale))
            let ratingWidth = ratingLabel.isHidden ? 0 : min(ratingLabel.intrinsicContentSize.width, 240 * scale, rowWidth)
            let textStart = ratingLabel.isHidden ? 0 : ratingWidth + 16 * scale
            let textWidth = max(0, rowWidth - textStart)
            let labelHeight = metadataLabel.isHidden ? 0 : metadataLabel.sizeThatFits(
                CGSize(width: textWidth, height: .greatestFiniteMagnitude)
            ).height
            let h = max(36 * scale, ceil(labelHeight))
            if !ratingLabel.isHidden {
                let ratingHeight = ratingLabel.intrinsicContentSize.height
                ratingLabel.frame = CGRect(x: leading, y: y - (h + ratingHeight) / 2, width: ratingWidth, height: ratingHeight)
            }
            if !metadataLabel.isHidden {
                metadataLabel.frame = CGRect(x: leading + textStart, y: y - h, width: textWidth, height: h)
            }
            y -= h + columnSpacing
        }

        y -= logoBottomSpacing

        var logoTop = y
        if !logoImageView.isHidden, let image = logoImageView.image, image.size.width > 0 {
            let box = HeroLogoLayout.box(size: logoSize, availableWidth: availableWidth)
            let fitted = HeroLogoFit.fittedSize(
                for: image.size,
                maxWidth: box.width,
                maxHeight: box.height,
                coverage: currentLogo?.coverage ?? 1
            )
            let (w, h) = (fitted.width, fitted.height)
            logoImageView.frame = CGRect(x: leading, y: y - h, width: w, height: h)
            logoTop = y - h
        } else if !titleLabel.isHidden {
            let size = titleLabel.sizeThatFits(CGSize(width: min(maxWidth, 1000), height: .greatestFiniteMagnitude))
            let h = min(size.height, ceil(titleLabel.font.lineHeight * 2))
            titleLabel.frame = CGRect(x: leading, y: y - h, width: min(maxWidth, 1000), height: h)
            logoTop = y - h
        }

        if !scheduleLabel.isHidden {
            let size = scheduleLabel.intrinsicContentSize
            scheduleLabel.frame = CGRect(
                x: leading,
                y: logoTop - columnSpacing - size.height,
                width: min(size.width, maxWidth),
                height: size.height
            )
        }
    }

    @discardableResult
    private func layoutPills(bottom: CGFloat, leading: CGFloat) -> CGFloat {
        let visible = pillViews.filter { !$0.isHidden }
        guard !visible.isEmpty else {
            pillsContainer.frame = CGRect(x: leading, y: bottom, width: 0, height: 0)
            return 0
        }
        let sizes = visible.map { $0.preferredSize() }
        let height = sizes.map(\.height).max() ?? 0
        let totalWidth = sizes.reduce(0) { $0 + $1.width } + pillSpacing * CGFloat(visible.count - 1)
        pillsContainer.frame = CGRect(x: leading, y: bottom - height, width: totalWidth, height: height)
        var x: CGFloat = 0
        for (pill, size) in zip(visible, sizes) {
            // Setting frame on a scaled pill shrinks its bounds and shifts the contents
            // on focus. Bounds and center are independent of the transform.
            pill.bounds = CGRect(origin: .zero, size: size)
            pill.center = CGPoint(x: x + size.width / 2, y: height / 2)
            pill.layoutIfNeeded()
            x += size.width + pillSpacing
        }
        return height
    }

    private func layoutDots(bottom: CGFloat, leading: CGFloat) {
        guard !currentDotLayout.isEmpty else {
            dotsContainer.isHidden = true
            return
        }
        dotsContainer.isHidden = false

        let slotWidths: [CGFloat] = currentDotLayout.map {
            $0.index == activeDotIndex ? activeDotWidth : dotSize
        }
        var rowWidth: CGFloat = 0
        for (i, w) in slotWidths.enumerated() {
            rowWidth += w
            if i < slotWidths.count - 1 { rowWidth += dotSpacing }
        }
        let glassWidth = rowWidth + dotsGlassHPad * 2
        let glassHeight = dotsGlassHeight
        let glassX = (bounds.width - glassWidth) / 2
        dotsContainer.frame = CGRect(x: glassX, y: bottom - glassHeight, width: glassWidth, height: glassHeight)
        dotsContainer.layer.cornerRadius = 0

        let morph = animateDotsMorph
        animateDotsMorph = false

        // Repositioning unchanged dots during a selection or metadata update snaps them to
        // their final frames and cancels the page animation.
        let signature = [activeDotIndex ?? -1]
            + currentDotLayout.flatMap { [$0.index, $0.size.rank] }
        if !morph && signature == lastDotsSignature { return }
        lastDotsSignature = signature

        var slotX: [Int: CGFloat] = [:]
        var cursor = dotsGlassHPad
        for (i, d) in currentDotLayout.enumerated() {
            slotX[d.index] = cursor
            cursor += slotWidths[i] + dotSpacing
        }
        let windowStart = currentDotLayout.first!.index
        let windowEnd = currentDotLayout.last!.index
        let glassH = glassHeight
        let cy = glassH / 2

        let enterEdgeX = dotsScrollForward
            ? glassWidth - dotsGlassHPad + dotSpacing   // just past the right inner edge
            : dotsGlassHPad - dotSize - dotSpacing        // just past the left inner edge
        let replacesWholeWindow = enteringDotIndices.count > 1
        for idx in enteringDotIndices {
            guard let view = dotViewsByIndex[idx] else { continue }
            let draw = dotSize * view.currentScale
            view.bounds = CGRect(x: 0, y: 0, width: draw, height: draw)
            if replacesWholeWindow, let sx = slotX[idx] {
                view.center = CGPoint(x: sx + dotSize / 2, y: cy)
            } else {
                view.center = CGPoint(x: enterEdgeX + dotSize / 2, y: cy)
            }
            view.alpha = dotEnterStartAlpha
        }
        enteringDotIndices.removeAll()

        // Recheck membership when the fade completes because reverse paging can bring a
        // departing dot back into the window.
        let leaving = dotViewsByIndex.filter { $0.key < windowStart || $0.key > windowEnd }

        let positionDots = { [self] in
            for d in currentDotLayout {
                guard let view = dotViewsByIndex[d.index] else { continue }
                view.alpha = 1
                if d.index == activeDotIndex {
                    view.bounds = CGRect(x: 0, y: 0, width: activeDotWidth, height: dotSize)
                    view.center = CGPoint(x: slotX[d.index]! + activeDotWidth / 2, y: cy)
                } else {
                    let draw = dotSize * view.currentScale
                    view.bounds = CGRect(x: 0, y: 0, width: draw, height: draw)
                    view.center = CGPoint(x: slotX[d.index]! + dotSize / 2, y: cy)
                }
                view.layoutIfNeeded()
            }
            for (_, view) in leaving {
                view.alpha = 0
            }
        }
        let cleanup = { [self] in
            for (idx, view) in leaving {
                let start = currentDotLayout.first?.index ?? 0
                let end = currentDotLayout.last?.index ?? -1
                if idx < start || idx > end {
                    view.removeFromSuperview()
                    dotViewsByIndex[idx] = nil
                }
            }
        }
        if morph {
            UIView.animate(withDuration: dotsMorphDuration, delay: 0,
                           options: [.curveEaseInOut, .beginFromCurrentState],
                           animations: positionDots,
                           completion: { _ in cleanup() })
        } else {
            positionDots()
            cleanup()
        }
    }
}

private extension HeroPagingDots.Size {
    var rank: Int {
        switch self {
        case .full: return 0
        case .medium: return 1
        case .small: return 2
        }
    }
}

private final class HeroPagingDotView: UIView {
    private(set) var isActive = false
    private(set) var currentScale: CGFloat = 1
    private let fill = UIView()
    private var fraction: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        fill.isHidden = true
        addSubview(fill)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(active: Bool, tint: UIColor, scale: CGFloat) {
        let becameActive = active && !isActive
        isActive = active
        currentScale = scale
        backgroundColor = tint.withAlphaComponent(0.28)
        fill.backgroundColor = tint
        fill.isHidden = !active
        if becameActive, bounds.height > 0 {
            // Without an initial frame, the first layout animates the fill from the
            // top-left corner of its parent.
            let height = bounds.height
            UIView.performWithoutAnimation {
                fill.bounds = CGRect(x: 0, y: 0, width: height, height: height)
                fill.center = CGPoint(x: height / 2, y: bounds.midY)
                fill.layer.cornerRadius = height / 2
            }
        }
        setNeedsLayout()
    }

    func setFillFraction(_ f: CGFloat) {
        fraction = max(0, min(1, f))
        runningGauge = nil
        HeroPagingGauge.setStatic(
            fill.layer,
            fraction: fraction,
            trackWidth: bounds.width,
            height: bounds.height
        )
        setNeedsLayout()
    }

    func runGauge(from f: CGFloat, remaining: TimeInterval) {
        fraction = max(0, min(1, f))
        runningGauge = (fraction, remaining)
        guard bounds.height > 0 else { return }
        HeroPagingGauge.animate(
            fill.layer,
            from: fraction,
            remaining: remaining,
            trackWidth: bounds.width,
            height: bounds.height
        )
    }

    private var runningGauge: (fraction: CGFloat, remaining: TimeInterval)?

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        guard isActive, bounds.height > 0 else { return }
        HeroPagingGauge.prepare(
            fill.layer,
            height: bounds.height,
            midY: bounds.midY
        )
        if let runningGauge {
            HeroPagingGauge.animate(
                fill.layer,
                from: runningGauge.fraction,
                remaining: runningGauge.remaining,
                trackWidth: bounds.width,
                height: bounds.height
            )
        } else {
            HeroPagingGauge.setStatic(
                fill.layer,
                fraction: fraction,
                trackWidth: bounds.width,
                height: bounds.height
            )
        }
    }
}

private final class PaddedLabel: UILabel {
    var insets = UIEdgeInsets.zero
    var fixedHeight: CGFloat?
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }
    override var intrinsicContentSize: CGSize {
        let s = super.intrinsicContentSize
        return CGSize(
            width: s.width + insets.left + insets.right,
            height: fixedHeight ?? (s.height + insets.top + insets.bottom)
        )
    }
}
#endif
