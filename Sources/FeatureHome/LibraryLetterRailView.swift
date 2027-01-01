#if os(tvOS)
import CoreModels
import CoreUI
import SwiftUI
import UIKit

struct LibraryLetterRailView: View {
    let entries: [LibraryLetterIndexEntry]
    let currentLetter: String?
    let layoutLetter: String?
    let isLoading: Bool
    @Binding var focusedLetter: String?
    let onScrollToLetter: (LibraryLetterIndexEntry) -> Void

    var body: some View {
        Letters(
            entries: entries, currentLetter: currentLetter, layoutLetter: layoutLetter, isLoading: isLoading,
            onFocus: { focusedLetter = $0 }, onScrollToLetter: onScrollToLetter
        )
        .overlay {
            if isLoading, let currentLetter, let index = entries.firstIndex(where: { $0.letter == currentLetter }) {
                let layout = LibraryLetterRailLayout(
                    count: entries.count, active: index, isFocused: focusedLetter != nil
                )
                ProgressView()
                    .scaleEffect(0.45)
                    .frame(width: 14, height: 14)
                    .offset(x: LibraryLetterRailLayout.letterWidth / 2 + 17, y: layout.slots[index].center)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: 64)
        .overlay(alignment: .leading) {
            if isLoading, currentLetter == nil {
                ProgressView()
                    .accessibilityLabel("Loading titles")
                    .frame(width: 24, height: 24)
                    .padding(10)
                    .plozzSurface(.overlay, cornerRadius: 22)
                    .offset(x: -48)
                    .allowsHitTesting(false)
            }
        }
        .focusSection()
    }

    private struct Letters: UIViewRepresentable {
        let entries: [LibraryLetterIndexEntry]
        let currentLetter: String?
        let layoutLetter: String?
        let isLoading: Bool
        let onFocus: (String?) -> Void
        let onScrollToLetter: (LibraryLetterIndexEntry) -> Void

        func makeUIView(context: Context) -> LibraryLetterRailControl { LibraryLetterRailControl() }

        func updateUIView(_ rail: LibraryLetterRailControl, context: Context) {
            let environment = context.environment
            rail.onFocus = onFocus
            rail.onScrollToLetter = onScrollToLetter
            rail.update(.init(
                entries: entries, currentLetter: currentLetter, layoutLetter: layoutLetter, isLoading: isLoading,
                loadingText: String(localized: "Loading", locale: environment.locale), // l10n:content — UIKit boundary, resolved on every update
                primary: environment.themePalette.primaryText, secondary: environment.themePalette.secondaryText,
                surface: environment.themePalette.cardSurface,
                isOpaque: environment.plozzReduceTransparency,
                reduceMotion: environment.accessibilityReduceMotion
            ))
        }
    }
}

struct LibraryLetterRailLayout: Equatable {
    struct Slot: Equatable {
        var center: CGFloat
        var height: CGFloat
        var magnification: CGFloat
        var opacity: CGFloat
    }

    static let letterWidth: CGFloat = 56
    private static let letterHeight: CGFloat = 37
    private static let spacing: CGFloat = 2
    private static let base: CGFloat = 0.8
    private static let spread: CGFloat = 3.5

    let slots: [Slot]

    init(count: Int, active: Int?, isFocused: Bool) {
        let peak: CGFloat = isFocused ? 1.3 : 0.9
        var top: CGFloat = 0
        var slots: [Slot] = []
        slots.reserveCapacity(count)
        for index in 0..<count {
            var swell: CGFloat = 0
            if let active {
                let near = max(0, 1 - CGFloat(abs(index - active)) / Self.spread)
                swell = near * near * (3 - 2 * near)
            }
            let magnification = Self.base + peak * swell
            let height = Self.letterHeight * magnification
            slots.append(Slot(
                center: top + height / 2, height: height, magnification: magnification,
                opacity: active == nil ? 1 : 0.75 + 0.25 * swell
            ))
            top += height + Self.spacing
        }
        let middle = max(0, top - Self.spacing) / 2
        self.slots = slots.map {
            var slot = $0
            slot.center -= middle
            return slot
        }
    }
}

final class LibraryLetterRailControl: UIView {
    struct Content: Equatable {
        var entries: [LibraryLetterIndexEntry]
        var currentLetter: String?
        var layoutLetter: String?
        var isLoading: Bool
        var loadingText: String
        var primary: Color
        var secondary: Color
        var surface: Color
        var isOpaque: Bool
        var reduceMotion: Bool
    }

    var onFocus: ((String?) -> Void)?
    var onScrollToLetter: ((LibraryLetterIndexEntry) -> Void)?
    private var content: Content?
    private var letters: [Letter] = []
    private var bubble: Bubble?
    private var heldLetter: String?
    private var pendingJump: Task<Void, Never>?

    func update(_ content: Content) {
        guard content != self.content else { return }
        let previous = self.content
        self.content = content
        if previous?.entries.map(\.letter) != content.entries.map(\.letter) { makeLetters() }
        if previous?.isOpaque != content.isOpaque || previous?.surface != content.surface { makeBubble() }
        let moves = previous != nil && previous?.entries.count == content.entries.count && window != nil
        arrange(animated: moves, duration: heldLetter == nil ? 0.2 : 0.32)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        UIView.performWithoutAnimation { place() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { pendingJump?.cancel() }
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        let letter = letters.first(where: \.isFocused)?.text
        guard letter != heldLetter else { return }
        let entersOrLeaves = letter == nil || heldLetter == nil
        heldLetter = letter
        arrange(animated: true, duration: entersOrLeaves ? 0.26 : 0.32, bounce: entersOrLeaves ? 0.27 : 0)
        onFocus?(letter)
        pendingJump?.cancel()
        guard let letter, let entry = content?.entries.first(where: { $0.letter == letter }) else { return }
        if entry.startIndex != nil {
            onScrollToLetter?(entry)
        } else {
            pendingJump = Task { [weak self] in
                do { try await LiveTVTimer.sleep(for: .milliseconds(200)) } catch { return }
                self?.onScrollToLetter?(entry)
            }
        }
    }

    private func makeLetters() {
        letters.forEach { $0.removeFromSuperview() }
        letters = (content?.entries ?? []).map { entry in
            let letter = Letter(text: entry.letter)
            letter.addAction(UIAction { [weak self] _ in
                guard let self, let entry = content?.entries.first(where: { $0.letter == entry.letter }) else { return }
                onScrollToLetter?(entry)
            }, for: .primaryActionTriggered)
            addSubview(letter)
            return letter
        }
    }

    private func makeBubble() {
        bubble?.removeFromSuperview()
        guard let content else { return }
        let bubble = Bubble(isOpaque: content.isOpaque, surface: UIColor(content.surface))
        insertSubview(bubble, at: 0)
        self.bubble = bubble
    }

    private var active: String? { heldLetter ?? content?.currentLetter }

    private func arrange(animated: Bool, duration: TimeInterval, bounce: CGFloat = 0) {
        guard let content else { return }
        let primary = UIColor(content.primary), secondary = UIColor(content.secondary)
        for letter in letters {
            let isActive = letter.text == active
            letter.show(isActive: isActive, color: isActive ? primary : secondary)
            letter.accessibilityValue = isActive && content.isLoading ? content.loadingText : nil
        }
        guard animated, !content.reduceMotion, !UIAccessibility.isReduceMotionEnabled else {
            return UIView.performWithoutAnimation { place() }
        }
        UIView.animate(springDuration: duration, bounce: bounce, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.place()
        }
    }

    private func place() {
        guard let content, bounds.height > 0 else { return }
        let cursor = heldLetter ?? content.layoutLetter
        let layout = LibraryLetterRailLayout(
            count: letters.count, active: letters.firstIndex { $0.text == cursor }, isFocused: heldLetter != nil
        )
        for (letter, slot) in zip(letters, layout.slots) {
            letter.place(
                slot, magnifies: active != nil, center: CGPoint(x: bounds.midX, y: bounds.midY + slot.center)
            )
        }
        guard let bubble else { return }
        let index = letters.firstIndex { $0.text == active }
        if let index {
            let slot = layout.slots[index]
            let size = CGSize(width: LibraryLetterRailLayout.letterWidth + 18, height: slot.height + 10)
            let center = CGPoint(x: bounds.midX, y: bounds.midY + slot.center)
            if bubble.isHidden {
                bubble.isHidden = false
                UIView.performWithoutAnimation { bubble.place(size: size, center: center) }
            } else {
                bubble.place(size: size, center: center)
            }
        } else {
            bubble.isHidden = true
        }
    }

    private final class Letter: UIControl {
        let text: String
        private let label = UILabel()
        private var slot: LibraryLetterRailLayout.Slot?
        private var isActive: Bool?

        init(text: String) {
            self.text = text
            super.init(frame: .zero)
            label.text = text
            label.textAlignment = .center
            addSubview(label)
            isAccessibilityElement = true
            accessibilityLabel = text
            accessibilityTraits = .button
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var canBecomeFocused: Bool { isEnabled }

        func show(isActive: Bool, color: UIColor) {
            if self.isActive != isActive {
                self.isActive = isActive
                label.font = .systemFont(ofSize: 26, weight: isActive ? .heavy : .bold)
                let size = label.intrinsicContentSize
                label.bounds = CGRect(x: 0, y: 0, width: ceil(size.width) + 4, height: ceil(size.height))
            }
            if label.textColor != color { label.textColor = color }
        }

        func place(_ slot: LibraryLetterRailLayout.Slot, magnifies: Bool, center: CGPoint) {
            let scale = magnifies ? slot.magnification : 1
            guard slot != self.slot || self.center != center || label.transform.a != scale else { return }
            self.slot = slot
            bounds = CGRect(x: 0, y: 0, width: LibraryLetterRailLayout.letterWidth, height: slot.height)
            self.center = center
            label.center = CGPoint(x: bounds.midX, y: bounds.midY)
            label.transform = CGAffineTransform(scaleX: scale, y: scale)
            alpha = magnifies ? slot.opacity : 1
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { label.contentScaleFactor = window.screen.scale * 2.1 }
        }
    }

    private final class Bubble: UIView {
        private let glass: UIView
        private let shadow = UIImageView(image: Bubble.shadowImage)

        init(isOpaque: Bool, surface: UIColor) {
            if isOpaque {
                glass = UIView()
                glass.backgroundColor = surface
            } else if #available(tvOS 26.0, *) {
                let view = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
                view.cornerConfiguration = .capsule()
                glass = view
            } else {
                glass = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
            }
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isHidden = true
            addSubview(shadow)
            addSubview(glass)
            if isOpaque || !(ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 26, minorVersion: 0, patchVersion: 0))) {
                glass.clipsToBounds = true
                glass.layer.cornerCurve = .continuous
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func place(size: CGSize, center: CGPoint) {
            bounds = CGRect(origin: .zero, size: size)
            self.center = center
            glass.frame = bounds
            if glass.clipsToBounds { glass.layer.cornerRadius = min(size.width, size.height) / 2 }
            shadow.frame = bounds.insetBy(dx: -Self.shadowMargin, dy: -Self.shadowMargin)
        }

        private static let shadowMargin: CGFloat = 24

        private static let shadowImage: UIImage = {
            let core: CGFloat = 74, side = core + shadowMargin * 2, cap = side / 2 - 0.5
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
                let pill = UIBezierPath(ovalIn: CGRect(x: shadowMargin, y: shadowMargin, width: core, height: core))
                context.cgContext.setShadow(
                    offset: CGSize(width: 0, height: 4), blur: 16, color: UIColor.black.withAlphaComponent(0.22).cgColor
                )
                UIColor.black.setFill()
                pill.fill()
                context.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
                pill.fill(with: .clear, alpha: 1)
            }.resizableImage(withCapInsets: UIEdgeInsets(top: cap, left: cap, bottom: cap, right: cap), resizingMode: .stretch)
        }()
    }
}
#endif
