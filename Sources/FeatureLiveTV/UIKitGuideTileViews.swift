#if canImport(UIKit)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit

/// Pure UIKit channel station button shared across tvOS and iOS.
/// Reuses CoreUI's `ChannelLogoUIKitLoader` (HeroLogoMemo + HeroLogoPipeline + ChannelLogoPlate)
/// and constructs context menus lazily only when invoked.
@MainActor
final class UIKitGuideStationButton: UIButton {
    private(set) var target: LiveTVGuideFocusTarget = .channel("", section: .channels)
    private var snapshot: UIKitGuideRowSnapshot?
    private var environment: UIKitGuideEnvironment?
    private var actions: UIKitGuideActions?
    private var isFocusGated = false
    private var isBlockedByFutureScroll = false

    private let focusAccentBackdrop = UIView()
    private let plateView = UIView()
    private let moodTintView = UIView()
    private let logoImageView = UIImageView()
    private let fallbackLabel = UILabel()
    private let wordmarkNameLabel = UILabel()
    private let wordmarkSignatureLabel = UILabel()
    private let checkmarkView = UIImageView()
    private let restingBorderLayer = CAShapeLayer()
    private let focusOuterBorderLayer = CAShapeLayer()
    private let focusInnerBorderLayer = CAShapeLayer()

    private var loadedURL: URL?
    private var loadedPrefersLight = false
    private var resolvedArtwork: ChannelLogoResolvedArtwork?
    private var logoTask: Task<Void, Never>?
    private var plateSize: CGSize = .zero
    private var cornerRadius: CGFloat = PrototypeLayout.rowRadius

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        layer.cornerCurve = .continuous

        focusAccentBackdrop.isUserInteractionEnabled = false
        focusAccentBackdrop.isHidden = true
        addSubview(focusAccentBackdrop)

        plateView.isUserInteractionEnabled = false
        addSubview(plateView)

        moodTintView.isUserInteractionEnabled = false
        moodTintView.isHidden = true
        plateView.addSubview(moodTintView)

        logoImageView.contentMode = .scaleAspectFit
        logoImageView.clipsToBounds = true
        logoImageView.isUserInteractionEnabled = false
        logoImageView.isAccessibilityElement = false
        addSubview(logoImageView)

        fallbackLabel.numberOfLines = 2
        fallbackLabel.textAlignment = .center
        fallbackLabel.adjustsFontSizeToFitWidth = true
        fallbackLabel.minimumScaleFactor = 0.7
        fallbackLabel.isUserInteractionEnabled = false
        fallbackLabel.isAccessibilityElement = false
        addSubview(fallbackLabel)

        wordmarkNameLabel.numberOfLines = 2
        wordmarkNameLabel.adjustsFontSizeToFitWidth = true
        wordmarkNameLabel.minimumScaleFactor = 0.44
        wordmarkNameLabel.isUserInteractionEnabled = false
        wordmarkNameLabel.isAccessibilityElement = false
        wordmarkNameLabel.isHidden = true
        addSubview(wordmarkNameLabel)

        wordmarkSignatureLabel.text = "plozz"
        wordmarkSignatureLabel.numberOfLines = 1
        wordmarkSignatureLabel.isUserInteractionEnabled = false
        wordmarkSignatureLabel.isAccessibilityElement = false
        wordmarkSignatureLabel.isHidden = true
        addSubview(wordmarkSignatureLabel)

        let checkConfig = UIImage.SymbolConfiguration(paletteColors: [.white, UIColor.black.withAlphaComponent(0.8)])
        checkmarkView.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: checkConfig)
        checkmarkView.contentMode = .scaleAspectFit
        checkmarkView.isUserInteractionEnabled = false
        checkmarkView.isHidden = true
        addSubview(checkmarkView)

        for border in [restingBorderLayer, focusOuterBorderLayer, focusInnerBorderLayer] {
            border.fillColor = UIColor.clear.cgColor
            border.isHidden = true
            layer.addSublayer(border)
        }

        addTarget(self, action: #selector(handlePrimaryAction), for: .primaryActionTriggered)
        isContextMenuInteractionEnabled = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    #if os(tvOS)
    override var canBecomeFocused: Bool {
        !isHidden && alpha > 0.01 && isUserInteractionEnabled && isEnabled && !isFocusGated && !isBlockedByFutureScroll
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focusedNow = context.nextFocusedView === self
        let wasFocused = context.previouslyFocusedView === self
        guard focusedNow || wasFocused else { return }
        applyVisualState(isFocusedNow: focusedNow)
        if focusedNow {
            superview?.bringSubviewToFront(self)
        }
        actions?.focusChanged(target, focusedNow)
    }
    #endif

    #if os(iOS)
    override var isHighlighted: Bool {
        didSet {
            alpha = isHighlighted ? 0.82 : 1
        }
    }
    #endif

    func prepareForReuse() {
        logoTask?.cancel()
        logoTask = nil
        loadedURL = nil
        resolvedArtwork = nil
        logoImageView.image = nil
        logoImageView.isHidden = true
        fallbackLabel.isHidden = true
        wordmarkNameLabel.isHidden = true
        wordmarkSignatureLabel.isHidden = true
        checkmarkView.isHidden = true
    }

    func setBlockedByFutureScroll(_ blocked: Bool) {
        #if os(tvOS)
        isBlockedByFutureScroll = blocked
        #endif
    }

    func updateFocusGate(snapshot: UIKitGuideRowSnapshot, environment: UIKitGuideEnvironment) {
        self.snapshot = snapshot
        self.environment = environment
        isEnabled = environment.isEnabled
        isFocusGated = snapshot.isFocusGated(for: target)
        #if os(tvOS)
        isAccessibilityElement = !isFocusGated
        #endif
    }

    func configure(
        snapshot: UIKitGuideRowSnapshot,
        metrics: UIKitGuideMetrics,
        environment: UIKitGuideEnvironment,
        actions: UIKitGuideActions
    ) {
        self.snapshot = snapshot
        self.environment = environment
        self.actions = actions
        self.target = .channel(snapshot.channel.id, section: snapshot.section)
        self.plateSize = CGSize(width: metrics.stationWidth, height: metrics.rowContentHeight)
        self.cornerRadius = metrics.rowRadius
        self.isEnabled = environment.isEnabled
        self.isFocusGated = snapshot.isFocusGated(for: target)

        layer.cornerRadius = cornerRadius

        let channel = snapshot.channel
        let isPlozzWordmark = channel.source == .plozz && channel.logoURL == nil
        checkmarkView.isHidden = !snapshot.selectionMarked

        #if os(tvOS)
        let opensMenuOnSelect = snapshot.selectionAction == nil && actions.selectForPreview == nil
        showsMenuAsPrimaryAction = opensMenuOnSelect
        if opensMenuOnSelect {
            menu = UIMenu(children: [
                UIDeferredMenuElement.uncached { [weak self] completion in
                    guard let self, let currentSnapshot = self.snapshot, let currentActions = self.actions else {
                        completion([])
                        return
                    }
                    let built = UIKitGuideMenuBuilder.menu(
                    for: currentSnapshot,
                    program: nil,
                    actions: currentActions,
                    locale: self.environment?.locale ?? .current
                )
                    completion(built.children)
                }
            ])
        } else {
            menu = nil
        }
        #else
        showsMenuAsPrimaryAction = false
        menu = nil
        #endif

        if isPlozzWordmark {
            logoTask?.cancel()
            logoTask = nil
            loadedURL = nil
            resolvedArtwork = nil
            logoImageView.image = nil
            logoImageView.isHidden = true
            fallbackLabel.isHidden = true
            wordmarkNameLabel.isHidden = false
            wordmarkSignatureLabel.isHidden = false
            moodTintView.isHidden = false
            wordmarkNameLabel.text = channel.name
        } else {
            wordmarkNameLabel.isHidden = true
            wordmarkSignatureLabel.isHidden = true
            moodTintView.isHidden = true
            fallbackLabel.text = channel.name
            configureRemoteLogo(url: channel.logoURL, prefersLight: environment.palette.isLight)
        }

        // Accessibility (matches PrototypeGuideStation identifiers & values for tests/VoiceOver)
        #if os(tvOS)
        isAccessibilityElement = !isFocusGated
        #else
        isAccessibilityElement = true
        #endif
        accessibilityIdentifier = "live-tv-channel-\(snapshot.section.rawValue)-\(channel.number)"
        accessibilityLabel = channel.name
        var traits: UIAccessibilityTraits = [.button]
        if snapshot.playing || snapshot.selectionMarked {
            traits.insert(.selected)
        }
        accessibilityTraits = traits

        applyVisualState(isFocusedNow: isFocused)
        setNeedsLayout()
    }

    // Resolve spoken copy on demand, not for every tile during a guide refresh.
    override var accessibilityValue: String? {
        get {
            guard let snapshot, let environment else { return super.accessibilityValue }
            return UIKitGuideLocalization.resolve("Channel \(snapshot.channel.number)", locale: environment.locale)
        }
        set { super.accessibilityValue = newValue }
    }

    override var accessibilityHint: String? {
        get {
            guard let snapshot, let environment else { return super.accessibilityHint }
            let hint: LocalizedStringResource = actions?.selectForPreview != nil ? "Play channel" : "Channel actions"
            return UIKitGuideLocalization.resolve(snapshot.selectionAction ?? hint, locale: environment.locale)
        }
        set { super.accessibilityHint = newValue }
    }

    private func configureRemoteLogo(url: URL?, prefersLight: Bool) {
        guard let url else {
            logoTask?.cancel()
            logoTask = nil
            loadedURL = nil
            resolvedArtwork = nil
            logoImageView.image = nil
            logoImageView.isHidden = true
            fallbackLabel.isHidden = false
            return
        }

        if loadedURL == url, loadedPrefersLight == prefersLight, resolvedArtwork != nil || logoTask != nil { return }

        logoTask?.cancel()
        logoTask = nil
        loadedURL = url
        loadedPrefersLight = prefersLight

        if let cached = ChannelLogoUIKitLoader.cached(for: url, prefersLight: prefersLight) {
            resolvedArtwork = cached
            applyResolvedLogo()
            return
        }

        resolvedArtwork = nil
        logoImageView.image = nil
        logoImageView.isHidden = true
        fallbackLabel.isHidden = false

        logoTask = Task { [weak self] in
            let loaded = await ChannelLogoUIKitLoader.load(for: url, prefersLight: prefersLight)
            guard !Task.isCancelled, let self, self.loadedURL == url else { return }
            self.logoTask = nil
            self.resolvedArtwork = loaded
            self.applyResolvedLogo()
            self.applyVisualState(isFocusedNow: self.isFocused)
            self.setNeedsLayout()
        }
    }

    private func applyResolvedLogo() {
        guard let resolvedArtwork else {
            logoImageView.image = nil
            logoImageView.isHidden = true
            fallbackLabel.isHidden = false
            return
        }
        fallbackLabel.isHidden = true
        logoImageView.isHidden = false
        if resolvedArtwork.rendersInkLight {
            logoImageView.image = resolvedArtwork.image.withRenderingMode(.alwaysTemplate)
            logoImageView.tintColor = UIColor.white.withAlphaComponent(0.92)
        } else {
            logoImageView.image = resolvedArtwork.image.withRenderingMode(.alwaysOriginal)
            logoImageView.tintColor = nil
        }
    }

    private func applyVisualState(isFocusedNow: Bool) {
        guard let snapshot, let environment else { return }
        let palette = environment.palette
        let usesSystem = environment.usesSystemFocus
        let isPlozzWordmark = snapshot.channel.source == .plozz && snapshot.channel.logoURL == nil

        focusAccentBackdrop.backgroundColor = UIColor(palette.accent)
        focusAccentBackdrop.isHidden = !(usesSystem && isFocusedNow)
        let needsSolidPlate = environment.reduceTransparency || environment.contrast == .increased
        let restingAlpha: CGFloat = needsSolidPlate ? 1 : (resolvedArtwork?.plate.isLight == true ? 0.82 : 0.30)
        plateView.alpha = (usesSystem && isFocusedNow) ? 0.72 : restingAlpha

        if isPlozzWordmark {
            plateView.backgroundColor = UIColor(palette.cardOpaqueSurface)
            let mood = snapshot.channel.plozzChannelMood ?? .neutral
            moodTintView.backgroundColor = mood.uiKitTintColor.withAlphaComponent(palette.isLight ? 0.14 : 0.24)
            wordmarkNameLabel.textColor = UIColor(palette.primaryText)
            wordmarkSignatureLabel.textColor = UIColor(palette.primaryText)
                .withAlphaComponent(environment.contrast == .increased ? 1 : 0.65)
            restingBorderLayer.strokeColor = UIColor(palette.primaryText)
                .withAlphaComponent(environment.contrast == .increased ? 0.4 : 0.12).cgColor
        } else {
            let plate = resolvedArtwork?.plate ?? ChannelLogoUIKitLoader.defaultPlate(prefersLight: palette.isLight)
            plateView.backgroundColor = plate.uiColor
            fallbackLabel.textColor = plate.isLight ? .black : .white
            restingBorderLayer.strokeColor = (plate.isLight ? UIColor.black : UIColor.white)
                .withAlphaComponent(environment.contrast == .increased ? 0.4 : 0.14).cgColor
        }

        restingBorderLayer.lineWidth = environment.contrast == .increased ? 2 : 1
        restingBorderLayer.isHidden = usesSystem

        let showsCustomFocus = isFocusedNow && !usesSystem
        focusOuterBorderLayer.isHidden = !showsCustomFocus
        focusInnerBorderLayer.isHidden = !showsCustomFocus
        if showsCustomFocus {
            let lineWidth: CGFloat = environment.contrast == .increased ? 4 : 3.5
            focusOuterBorderLayer.strokeColor = UIColor.black.withAlphaComponent(0.9).cgColor
            focusOuterBorderLayer.lineWidth = lineWidth * 2
            focusInnerBorderLayer.strokeColor = UIColor.white.cgColor
            focusInnerBorderLayer.lineWidth = lineWidth
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        guard b.width > 0, b.height > 0 else { return }

        focusAccentBackdrop.frame = b
        plateView.frame = b
        moodTintView.frame = b

        let borderPath = UIBezierPath(roundedRect: b, cornerRadius: cornerRadius).cgPath
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        restingBorderLayer.frame = b
        restingBorderLayer.path = borderPath
        focusOuterBorderLayer.frame = b
        focusOuterBorderLayer.path = borderPath
        focusInnerBorderLayer.frame = b
        focusInnerBorderLayer.path = borderPath
        CATransaction.commit()

        let isRTL = environment?.isRTL ?? false

        if !wordmarkNameLabel.isHidden {
            let scale = b.height / 128
            let hPad = b.width * 0.12
            let vPad = 22 * scale
            let contentW = max(1, b.width - hPad * 2)
            let sigH = max(12, 16 * scale)
            let gap = 8 * scale
            wordmarkNameLabel.font = .systemFont(ofSize: max(10, 34 * scale), weight: .bold)
            wordmarkNameLabel.textAlignment = isRTL ? .right : .left
            wordmarkNameLabel.frame = CGRect(
                x: hPad, y: vPad, width: contentW, height: max(1, b.height - vPad * 2 - sigH - gap)
            )
            wordmarkSignatureLabel.font = .systemFont(ofSize: max(8, 11 * scale), weight: .semibold)
            wordmarkSignatureLabel.textAlignment = isRTL ? .right : .left
            wordmarkSignatureLabel.frame = CGRect(
                x: hPad, y: b.height - vPad - sigH, width: contentW, height: sigH
            )
        } else {
            let artworkInset = PrototypeLayout.guideStationArtworkInset
            let horizontalInset = PrototypeLayout.guideStationHorizontalArtworkInset
            let inset: CGFloat
            if horizontalInset != nil, let art = resolvedArtwork, art.hasSourcePlate,
               art.image.size.width <= art.image.size.height * 1.1 {
                inset = max(artworkInset, b.height / 6)
            } else if resolvedArtwork?.isTile == true {
                inset = min(artworkInset, max(4, b.height * 8 / 128))
            } else {
                inset = artworkInset
            }

            let availH = max(1, b.height - inset * 2)
            let baseW = max(1, b.width - (horizontalInset ?? inset) * 2)
            let fittedW: CGFloat
            if horizontalInset != nil, let img = resolvedArtwork?.image, img.size.height > 0 {
                let aspect = img.size.width / img.size.height
                fittedW = min(baseW, availH * max(1, aspect).squareRoot())
            } else {
                fittedW = baseW
            }

            let contentFrame = CGRect(
                x: (b.width - fittedW) / 2,
                y: (b.height - availH) / 2,
                width: fittedW,
                height: availH
            )
            logoImageView.frame = contentFrame
            if resolvedArtwork?.isTile == true {
                logoImageView.layer.cornerRadius = max(4, availH * 0.08)
                logoImageView.layer.cornerCurve = .continuous
            } else {
                logoImageView.layer.cornerRadius = 0
            }

            fallbackLabel.font = .systemFont(ofSize: max(10, b.height * 0.22), weight: .semibold)
            fallbackLabel.frame = contentFrame
        }

        if !checkmarkView.isHidden {
            let iconSize: CGFloat = 22
            let x = isRTL ? 10 : b.width - iconSize - 10
            checkmarkView.frame = CGRect(x: x, y: 10, width: iconSize, height: iconSize)
        }
    }

    @objc private func handlePrimaryAction() {
        guard let snapshot, let actions else { return }
        #if os(iOS)
        actions.focusChanged(target, true)
        if snapshot.selectionAction != nil {
            actions.tune(snapshot.rowID)
        } else if let preview = actions.selectForPreview {
            preview(snapshot.rowID)
        } else {
            actions.tune(snapshot.rowID)
        }
        #else
        if snapshot.selectionAction != nil {
            actions.tune(snapshot.rowID)
        } else if let preview = actions.selectForPreview {
            actions.focusChanged(target, true)
            preview(snapshot.rowID)
        }
        #endif
    }
    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        if showsMenuAsPrimaryAction, menu != nil {
            return super.contextMenuInteraction(interaction, configurationForMenuAtLocation: location)
        }
        guard let snapshot, let actions else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIKitGuideMenuBuilder.menu(
                for: snapshot,
                program: nil,
                actions: actions,
                locale: self.environment?.locale ?? .current
            )
        }
    }
}

/// Pure UIKit reusable guide tile for BOTH programme slots and unscheduled/gap rows.
/// Uses a plain UIView for elapsed progress shading (no GeometryReader) and builds
/// context menus lazily on long-press.
@MainActor
final class UIKitGuideTileButton: UIButton {
    enum Kind: Equatable {
        case program(LiveTVPrototypeProgram)
        case gap(slotID: String?, followsTimeline: Bool)
    }

    private(set) var target: LiveTVGuideFocusTarget = .channelContent("", slotID: nil, section: .channels)
    private var kind: Kind = .gap(slotID: nil, followsTimeline: false)
    private var snapshot: UIKitGuideRowSnapshot?
    private var environment: UIKitGuideEnvironment?
    private var actions: UIKitGuideActions?

    private var baseElapsedWidth: CGFloat = 0
    private var timelineOffsetDelta: CGFloat = 0
    private var cornerRadius: CGFloat = PrototypeLayout.programRadius
    private var isTouchSelected = false
    private var isFocusGated = false
    private var continuesBeforeStart = false
    private var minimumTitleWidth: CGFloat = 0
    private var visibleTitleRange: Range<CGFloat>?

    private let fillView = UIView()
    private let progressClipView = UIView()
    private let progressBarView = UIView()
    private let titleLabelView = UILabel()
    private let touchSelectionBorderLayer = CAShapeLayer()
    private let focusOuterBorderLayer = CAShapeLayer()
    private let focusInnerBorderLayer = CAShapeLayer()

    private static let accessibilityTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    override var accessibilityValue: String? {
        get {
            guard let snapshot, let environment else { return super.accessibilityValue }
            switch kind {
            case .program(let program):
                let formatter = Self.accessibilityTimeFormatter
                formatter.locale = environment.locale
                formatter.calendar = environment.calendar
                formatter.timeZone = environment.timeZone
                let startStr = formatter.string(from: program.start)
                let endStr = formatter.string(from: program.end)
                return UIKitGuideLocalization.resolve("\(startStr) to \(endStr)", locale: environment.locale)
            case .gap:
                let gap = snapshot.gapState
                if gap == .loading || gap == .unrequested || gap == .failed { return "" }
                return UIKitGuideLocalization.resolve(gap.title, locale: environment.locale)
            }
        }
        set { super.accessibilityValue = newValue }
    }

    override var accessibilityHint: String? {
        get {
            guard case .gap = kind, let snapshot, let environment else { return nil }
            return UIKitGuideLocalization.resolve(snapshot.selectionAction ?? "Play channel", locale: environment.locale)
        }
        set { super.accessibilityHint = newValue }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true
        layer.cornerCurve = .continuous

        fillView.isUserInteractionEnabled = false
        fillView.layer.cornerCurve = .continuous
        addSubview(fillView)

        progressClipView.isUserInteractionEnabled = false
        progressClipView.clipsToBounds = true
        progressClipView.layer.cornerCurve = .continuous
        addSubview(progressClipView)

        progressBarView.isUserInteractionEnabled = false
        progressClipView.addSubview(progressBarView)

        titleLabelView.isUserInteractionEnabled = false
        titleLabelView.isAccessibilityElement = false
        titleLabelView.lineBreakMode = .byTruncatingTail
        addSubview(titleLabelView)

        for border in [touchSelectionBorderLayer, focusOuterBorderLayer, focusInnerBorderLayer] {
            border.fillColor = UIColor.clear.cgColor
            border.isHidden = true
            layer.addSublayer(border)
        }

        addTarget(self, action: #selector(handlePrimaryAction), for: .primaryActionTriggered)
        isContextMenuInteractionEnabled = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    #if os(tvOS)
    override var canBecomeFocused: Bool {
        !isHidden && alpha > 0.01 && isUserInteractionEnabled && isEnabled && !isFocusGated
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let focusedNow = context.nextFocusedView === self
        let wasFocused = context.previouslyFocusedView === self
        guard focusedNow || wasFocused else { return }
        applyVisualState(isFocusedNow: focusedNow)
        layoutProgressBar(isFocusedNow: focusedNow)
        if focusedNow {
            superview?.bringSubviewToFront(self)
        }
        actions?.focusChanged(target, focusedNow)
    }
    #endif

    #if os(iOS)
    override var isHighlighted: Bool {
        didSet {
            alpha = isHighlighted ? 0.8 : 1
        }
    }
    #endif

    func updateFocusGate(snapshot: UIKitGuideRowSnapshot, environment: UIKitGuideEnvironment) {
        self.snapshot = snapshot
        self.environment = environment
        isEnabled = environment.isEnabled
        isFocusGated = snapshot.isFocusGated(for: target)
        #if os(tvOS)
        isAccessibilityElement = !isFocusGated
        #endif
    }

    func updateTouchSelection(_ selected: Bool) {
        guard isTouchSelected != selected else { return }
        isTouchSelected = selected
        applyVisualState(isFocusedNow: isFocused)
    }

    func updateTimelineOffset(_ offset: CGFloat) {
        guard case .gap(_, true) = kind else { return }
        guard abs(timelineOffsetDelta - offset) >= 0.25 else { return }
        timelineOffsetDelta = offset
        layoutProgressBar(isFocusedNow: isFocused)
    }

    func configure(
        kind: Kind,
        target: LiveTVGuideFocusTarget,
        continuesBeforeStart: Bool = false,
        elapsedWidth: CGFloat,
        timelineOffset: CGFloat,
        snapshot: UIKitGuideRowSnapshot,
        metrics: UIKitGuideMetrics,
        environment: UIKitGuideEnvironment,
        actions: UIKitGuideActions
    ) {
        self.kind = kind
        self.target = target
        self.snapshot = snapshot
        self.environment = environment
        self.actions = actions
        self.baseElapsedWidth = elapsedWidth
        self.timelineOffsetDelta = timelineOffset
        self.isEnabled = environment.isEnabled
        self.isFocusGated = snapshot.isFocusGated(for: target)
        self.continuesBeforeStart = continuesBeforeStart
        let font = UIFont.systemFont(ofSize: metrics.scaledGuideFontSize, weight: .regular)

        #if os(iOS)
        self.isTouchSelected = snapshot.selectedTarget == target
        #else
        self.isTouchSelected = false
        #endif

        switch kind {
        case .program(let program):
            cornerRadius = metrics.programRadius
            if titleLabelView.text != program.title || titleLabelView.font != font || titleLabelView.numberOfLines != 1 {
                minimumTitleWidth = Self.readableTitleWidth(program.title, font: font)
            }
            titleLabelView.text = program.title
            titleLabelView.numberOfLines = 1
            accessibilityIdentifier = "live-tv-program-\(snapshot.section.rawValue)-\(snapshot.channel.number)-\(program.id)"
            accessibilityLabel = program.title

        case .gap(let slotID, _):
            cornerRadius = metrics.rowRadius
            titleLabelView.text = snapshot.channel.name
            titleLabelView.numberOfLines = 2
            accessibilityIdentifier = "live-tv-channel-content-\(snapshot.section.rawValue)-\(snapshot.channel.number)-\(slotID ?? "whole")"
            accessibilityLabel = snapshot.channel.name
        }

        layer.cornerRadius = continuesBeforeStart ? 0 : cornerRadius
        fillView.layer.cornerRadius = cornerRadius
        progressClipView.layer.cornerRadius = cornerRadius

        #if os(tvOS)
        isAccessibilityElement = !isFocusGated
        #else
        isAccessibilityElement = true
        #endif

        var traits: UIAccessibilityTraits = [.button]
        if snapshot.selectionMarked || isTouchSelected {
            traits.insert(.selected)
        }
        accessibilityTraits = traits

        titleLabelView.font = font
        titleLabelView.textAlignment = environment.isRTL ? .right : .left

        applyVisualState(isFocusedNow: isFocused)
        setNeedsLayout()
    }

    private func applyVisualState(isFocusedNow: Bool) {
        guard let environment else { return }
        let palette = environment.palette
        let isProgram: Bool
        if case .program = kind { isProgram = true } else { isProgram = false }
        let usesSystem = environment.usesSystemFocus
        let highContrast = environment.contrast == .increased

        if usesSystem {
            // tvOS System card focus: direct bright accent highlight + contrasting text, zero animation lag
            if isFocusedNow {
                fillView.backgroundColor = UIColor(palette.accent)
                titleLabelView.textColor = UIColor(palette.onAccent)
            } else {
                if isProgram {
                    let alpha: CGFloat = (environment.reduceTransparency || highContrast) ? 1.0 : 0.45
                    fillView.backgroundColor = UIColor(palette.fillSubtle.opacity(alpha))
                } else {
                    fillView.backgroundColor = .clear
                }
                titleLabelView.textColor = UIColor(palette.primaryText)
            }
            focusOuterBorderLayer.isHidden = true
            focusInnerBorderLayer.isHidden = true
            touchSelectionBorderLayer.isHidden = true
        } else {
            // Custom tvOS outlined focus & iOS touch surface
            let solidFocus = isFocusedNow && (environment.reduceTransparency || highContrast)
            if solidFocus {
                fillView.backgroundColor = UIColor(palette.accent)
                titleLabelView.textColor = UIColor(palette.onAccent)
            } else if isFocusedNow || isTouchSelected {
                fillView.backgroundColor = UIColor(palette.fill)
                titleLabelView.textColor = UIColor(palette.primaryText)
            } else {
                if isProgram {
                    let alpha: CGFloat = (environment.reduceTransparency || highContrast) ? 1.0 : 0.45
                    fillView.backgroundColor = UIColor(palette.fillSubtle.opacity(alpha))
                    titleLabelView.textColor = UIColor(palette.primaryText)
                } else {
                    fillView.backgroundColor = .clear
                    #if os(tvOS)
                    titleLabelView.textColor = UIColor(palette.primaryText)
                    #else
                    titleLabelView.textColor = UIColor(palette.primaryText).withAlphaComponent(0.8)
                    #endif
                }
            }

            let showsOutline = (isFocusedNow || isTouchSelected) && !solidFocus
            focusOuterBorderLayer.isHidden = !showsOutline
            focusInnerBorderLayer.isHidden = !showsOutline
            if showsOutline {
                let lineWidth: CGFloat = highContrast ? 4 : 3.5
                focusOuterBorderLayer.strokeColor = UIColor.black.withAlphaComponent(0.9).cgColor
                focusOuterBorderLayer.lineWidth = lineWidth * 2
                focusInnerBorderLayer.strokeColor = UIColor(palette.primaryText).cgColor
                focusInnerBorderLayer.lineWidth = lineWidth
            }
            touchSelectionBorderLayer.isHidden = !(isTouchSelected && !isFocusedNow && !showsOutline)
            if !touchSelectionBorderLayer.isHidden {
                touchSelectionBorderLayer.strokeColor = UIColor(palette.accent).withAlphaComponent(0.35).cgColor
                touchSelectionBorderLayer.lineWidth = 1
            }
        }
    }

    private func layoutProgressBar(isFocusedNow: Bool) {
        guard let environment else { return }
        let b = bounds
        guard b.width > 0, b.height > 0 else {
            progressBarView.isHidden = true
            return
        }

        let effectiveElapsed: CGFloat
        if case .gap(_, true) = kind {
            effectiveElapsed = baseElapsedWidth - timelineOffsetDelta
        } else {
            effectiveElapsed = baseElapsedWidth
        }

        let clamped = min(b.width, max(0, effectiveElapsed))
        guard clamped > 0.5 else {
            progressBarView.isHidden = true
            return
        }

        let highContrast = environment.contrast == .increased
        let dimsRemaining = environment.usesSystemFocus && isFocusedNow
        let isRTL = environment.isRTL

        progressBarView.isHidden = false
        if dimsRemaining {
            progressBarView.backgroundColor = UIColor.black.withAlphaComponent(highContrast ? 0.30 : 0.22)
            let remW = b.width - clamped
            let x = isRTL ? 0 : clamped
            progressBarView.frame = CGRect(x: x - progressClipView.frame.minX, y: 0, width: max(0, remW), height: b.height)
        } else {
            progressBarView.backgroundColor = UIColor(environment.palette.primaryText)
                .withAlphaComponent(highContrast ? 0.16 : 0.08)
            let x = isRTL ? b.width - clamped : 0
            progressBarView.frame = CGRect(x: x - progressClipView.frame.minX, y: 0, width: clamped, height: b.height)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        guard b.width > 0, b.height > 0 else { return }

        // Clip the end of a normal rounded tile, rather than rounding both ends of a sliver.
        let extensionWidth = continuesBeforeStart ? 2 * cornerRadius : 0
        let shape = CGRect(x: environment?.isRTL == true ? 0 : -extensionWidth, y: 0,
                           width: b.width + extensionWidth, height: b.height)
        fillView.frame = shape
        progressClipView.frame = shape
        layoutProgressBar(isFocusedNow: isFocused)

        let borderPath = UIBezierPath(roundedRect: shape, cornerRadius: cornerRadius).cgPath
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        touchSelectionBorderLayer.frame = b
        touchSelectionBorderLayer.path = borderPath
        focusOuterBorderLayer.frame = b
        focusOuterBorderLayer.path = borderPath
        focusInnerBorderLayer.frame = b
        focusInnerBorderLayer.path = borderPath
        CATransaction.commit()

        layoutTitle()
    }

    private static func readableTitleWidth(_ title: String, font: UIFont) -> CGFloat {
        // A complete short title is useful. Otherwise require two whole words before truncation.
        var words = 0
        var end = title.endIndex
        title.enumerateSubstrings(in: title.startIndex..<title.endIndex, options: [.byWords, .substringNotRequired]) {
            _, range, _, stop in
            words += 1
            if words == 2 {
                end = range.upperBound
                stop = true
            }
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let full = (title as NSString).size(withAttributes: attributes).width
        guard end < title.endIndex else { return ceil(full) }
        let prefix = String(title[..<end]) + "…"
        return ceil(min(full, (prefix as NSString).size(withAttributes: attributes).width))
    }

    func updateTitleViewport(_ viewport: CGRect) {
        guard case .program = kind else { return }
        let left = min(bounds.width, max(0, viewport.minX - frame.minX))
        let right = max(left, min(bounds.width, viewport.maxX - frame.minX))
        let range = left..<right
        guard visibleTitleRange != range else { return }
        visibleTitleRange = range
        layoutTitle()
    }

    private func layoutTitle() {
        let isProgram: Bool
        if case .program = kind { isProgram = true } else { isProgram = false }
        let range = (isProgram ? visibleTitleRange : nil) ?? 0..<bounds.width
        let width = range.upperBound - range.lowerBound
        let inset = isProgram ? min(PrototypeLayout.rowInset, width / 4) : PrototypeLayout.rowInset
        let available = max(0, width - 2 * inset)
        titleLabelView.isHidden = isProgram && available < minimumTitleWidth
        if !titleLabelView.isHidden {
            titleLabelView.frame = CGRect(x: range.lowerBound + inset, y: 0, width: available, height: bounds.height)
        }
    }

    @objc private func handlePrimaryAction() {
        guard let snapshot, let actions else { return }
        switch kind {
        case .program(let program):
            if snapshot.canOfferReplay, program.end <= snapshot.now,
               let replay = actions.replay, snapshot.channel.canReplay(program, at: snapshot.now) {
                replay(program)
                return
            }
            #if os(iOS)
            if snapshot.selectionAction == nil {
                actions.focusChanged(target, true)
                actions.selectForPreview?(snapshot.rowID)
                return
            }
            #endif
            if snapshot.selectionAction != nil || (program.start <= snapshot.now && snapshot.now < program.end) {
                actions.tune(snapshot.rowID)
            } else {
                actions.details(program)
            }

        case .gap:
            #if os(iOS)
            actions.focusChanged(target, true)
            if snapshot.selectionAction != nil {
                actions.tune(snapshot.rowID)
            } else if let preview = actions.selectForPreview {
                preview(snapshot.rowID)
            } else {
                actions.tune(snapshot.rowID)
            }
            #else
            actions.tune(snapshot.rowID)
            #endif
        }
    }
    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let snapshot, let actions else { return nil }
        let program: LiveTVPrototypeProgram?
        if case .program(let value) = kind { program = value } else { program = nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIKitGuideMenuBuilder.menu(
                for: snapshot,
                program: program,
                actions: actions,
                locale: self.environment?.locale ?? .current
            )
        }
    }
}
#endif
