#if os(iOS)
import CoreModels
import CoreUI
import SwiftUI
import UIKit

@MainActor
final class PlayerOverflowOrigin {
    weak var surface: UIView?
}

struct PlayerOverflowSurface: UIViewRepresentable {
    let origin: PlayerOverflowOrigin

    func makeUIView(context: Context) -> UIView {
        let surface = UIView()
        surface.isAccessibilityElement = false
        origin.surface = surface
        return surface
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// Builds a native menu only when opened, not on the player's clock updates.
public struct PlayerOptionsMenuButton: UIViewRepresentable {
    public enum Kind {
        case playbackOptions, settings, audio, subtitles, video

        var symbol: String {
            switch self {
            case .playbackOptions, .settings: "ellipsis"
            case .audio: PlayerControls.Category.audio.icon
            case .subtitles: PlayerControls.Category.subtitles.icon
            case .video: PlayerControls.Category.playback.icon
            }
        }

        var label: LocalizedStringResource {
            switch self {
            case .playbackOptions: "Playback options"
            case .settings: "Playback settings"
            case .audio: "Audio"
            case .subtitles: "Subtitles"
            case .video: "Video"
            }
        }

        var identifier: String {
            switch self {
            case .playbackOptions: "player-playback-options"
            case .settings: "player-settings"
            case .audio: "player-audio"
            case .subtitles: "player-subtitles"
            case .video: "player-video"
            }
        }
    }

    private let kind: Kind
    private var overflowOrigin: PlayerOverflowOrigin?
    private var circadianSettings: NightShiftSettings?
    private var volumeBoost: VolumeBoostMenuState?
    private var needsSpatialChoice = false
    private let accessibilityIdentifier: String
    private let makeMenu: @MainActor (UIButton) -> UIMenu?
    private let onPresentationChange: @MainActor (UUID, Bool) -> Void
    @Environment(\.locale) private var locale

    public init(
        kind: Kind = .playbackOptions,
        accessibilityIdentifier: String? = nil,
        makeMenu: @escaping @MainActor () -> UIMenu?,
        onPresentationChange: @escaping @MainActor (Bool) -> Void
    ) {
        self.kind = kind
        self.accessibilityIdentifier = accessibilityIdentifier ?? kind.identifier
        self.makeMenu = { _ in makeMenu() }
        self.onPresentationChange = { _, presented in onPresentationChange(presented) }
    }

    public init(
        kind: Kind = .playbackOptions,
        accessibilityIdentifier: String? = nil,
        makeMenu: @escaping @MainActor (UIButton) -> UIMenu?,
        onPresentationChange: @escaping @MainActor (UUID, Bool) -> Void
    ) {
        self.kind = kind
        self.accessibilityIdentifier = accessibilityIdentifier ?? kind.identifier
        self.makeMenu = makeMenu
        self.onPresentationChange = onPresentationChange
    }

    func anchorOverflow(at origin: PlayerOverflowOrigin?) -> Self {
        var copy = self
        copy.overflowOrigin = origin
        return copy
    }

    func refreshingOptions(circadian: NightShiftSettings?, audio: PlayerControlsModel?) -> Self {
        var copy = self
        copy.circadianSettings = circadian
        copy.volumeBoost = audio.flatMap { VolumeBoostMenuState($0) }
        copy.needsSpatialChoice = audio?.audioEffects.spatialBoostPrompt != nil
        return copy
    }

    public func makeUIView(context: Context) -> UIButton {
        let button = PlayerOptionsMenuControl(type: .system)
        button.setImage(UIImage(systemName: kind.symbol,
                                withConfiguration: UIImage.SymbolConfiguration(textStyle: .title3)), for: .normal)
        button.tintColor = context.environment.playerControlTint
        // Scope the native media menu's light labels to its owner, never the player or sheets.
        button.overrideUserInterfaceStyle = .dark
        button.showsMenuAsPrimaryAction = true
        button.isContextMenuInteractionEnabled = true
        button.preferredMenuElementOrder = .fixed
        if let overflowOrigin { button.anchorOverflow(at: overflowOrigin) }
        button.accessibilityIdentifier = accessibilityIdentifier
        return button
    }

    public func updateUIView(_ uiView: UIButton, context: Context) {
        guard let button = uiView as? PlayerOptionsMenuControl else { return }
        button.tintColor = context.environment.playerControlTint
        if context.environment.playerTabletopControls {
            button.configureTile(nativeGlass: context.environment.playerUsesNativeGlass)
        }
        button.menuProvider = { [weak button] in
            guard let button else { return nil }
            return makeMenu(button)
        }
        if needsSpatialChoice, button.presentedMenu != nil {
            button.presentationInteraction?.dismissMenu()
        } else {
            button.updateOptions(circadian: circadianSettings, volumeBoost: volumeBoost)
        }
        let owner = button.presentationOwner
        button.onPresentationChange = { onPresentationChange(owner, $0) }
        var label = kind.label
        label.locale = locale
        button.accessibilityLabel = String(localized: label) // l10n:content - UIKit accessibility boundary; updated with the current environment locale.
    }

    public static func dismantleUIView(_ uiView: UIButton, coordinator: ()) {
        guard let button = uiView as? PlayerOptionsMenuControl else { return }
        let wasPresented = button.presentedMenu != nil
        let notify = button.onPresentationChange
        button.onPresentationChange = nil
        button.menuProvider = nil
        button.presentationInteraction?.dismissMenu()
        button.removeOverflowAnchor()
        if wasPresented {
            DispatchQueue.main.async { notify?(false) }
        }
    }
}

final class PlayerOptionsMenuControl: UIButton {
    private var usesNativeTile: Bool?

    // UIKit must present the menu from the entire tile, not just the symbol.
    func configureTile(nativeGlass: Bool) {
        guard usesNativeTile != nativeGlass else { return }
        usesNativeTile = nativeGlass
        var tile: UIButton.Configuration
        if nativeGlass, #available(iOS 26, *) {
            tile = .glass()
        } else {
            tile = .gray()
        }
        tile.image = configuration?.image ?? image(for: .normal)
        tile.cornerStyle = .fixed
        tile.background.cornerRadius = 14
        tile.contentInsets = .zero
        configuration = tile
    }

    private var overflowAnchor: PlayerOptionsMenuControl?
    var presentationInteraction: UIContextMenuInteraction? { overflowAnchor?.contextMenuInteraction ?? contextMenuInteraction }

    func anchorOverflow(at origin: PlayerOverflowOrigin) {
        let anchor = PlayerOptionsMenuControl(type: .custom)
        anchor.isAccessibilityElement = false
        anchor.accessibilityElementsHidden = true
        anchor.showsMenuAsPrimaryAction = true
        anchor.isContextMenuInteractionEnabled = true
        anchor.overrideUserInterfaceStyle = .dark
        anchor.preferredMenuElementOrder = .fixed
        anchor.menuProvider = { [weak self] in self?.menuProvider?() }
        anchor.onPresentationChange = { [weak self, weak anchor] presented in
            self?.onPresentationChange?(presented)
            if !presented { anchor?.removeFromSuperview() }
        }
        overflowAnchor = anchor
        showsMenuAsPrimaryAction = false
        isContextMenuInteractionEnabled = false
        addAction(UIAction { [weak self] _ in
            guard let self, let anchor = overflowAnchor, let surface = origin.surface else { return }
            anchor.frame = surface.bounds
            surface.addSubview(anchor)
            anchor.performPrimaryAction()
        }, for: .primaryActionTriggered)
    }

    func removeOverflowAnchor() { overflowAnchor?.removeFromSuperview() }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: max(44, size.width), height: max(44, size.height))
    }

    let presentationOwner = UUID()
    var menuProvider: (@MainActor () -> UIMenu?)?
    var onPresentationChange: (@MainActor (Bool) -> Void)?
    private var snapshot: UIMenu?
    var presentedMenu: UIMenu? { overflowAnchor?.presentedMenu ?? snapshot }
    private var circadianSettings: NightShiftSettings?
    private var volumeBoost: VolumeBoostMenuState?

    func updateOptions(circadian: NightShiftSettings?, volumeBoost: VolumeBoostMenuState?) {
        guard circadian != circadianSettings || volumeBoost != self.volumeBoost else { return }
        circadianSettings = circadian
        self.volumeBoost = volumeBoost
        let owner = overflowAnchor ?? self
        guard owner.snapshot != nil, let menu = menuProvider?() else { return }
        owner.snapshot = menu
        // UIKit asks separately for the root and every open submenu. Replacing
        // each by its stable ID keeps the active submenu open through adjustments.
        func replacement(for visible: UIMenu, in candidate: UIMenu) -> UIMenu? {
            if candidate.identifier == visible.identifier { return candidate }
            for case let child as UIMenu in candidate.children {
                if let match = replacement(for: visible, in: child) { return match }
            }
            return nil
        }
        owner.contextMenuInteraction?.updateVisibleMenu { replacement(for: $0, in: menu) ?? $0 }
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        let menu: UIMenu
        if let presentedMenu {
            menu = presentedMenu
        } else {
            guard let provided = menuProvider?(), !provided.children.isEmpty else { return nil }
            menu = provided
            snapshot = menu
            onPresentationChange?(true)
        }
        let configuration = UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
        // This custom configuration must also preserve top-to-bottom order when opening upward.
        configuration.preferredMenuElementOrder = .fixed
        return configuration
    }

    override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        let finish: () -> Void = { [weak self] in
            self?.snapshot = nil
            self?.onPresentationChange?(false)
        }
        if let animator { animator.addCompletion(finish) } else { finish() }
    }
}
#endif
