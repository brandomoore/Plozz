#if os(iOS)
import UIKit

@MainActor
public enum MacPlayback {
    static var available: Bool { ProcessInfo.processInfo.isiOSAppOnMac }
    private(set) static var fullScreenMenu: UIMenu?

    public static func updateMainMenu(with builder: UIMenuBuilder) {
        guard available, builder.system === UIMenuSystem.main else { return }
        fullScreenMenu = builder.menu(for: .fullscreen)
    }

    // Use only the host's unambiguous Full Screen action. Never infer a selector
    // from a localized title or keep a window target across scene changes.
    static func fullScreenAction(in menu: UIMenu?, from responder: UIResponder) -> (() -> Void)? {
        guard let menu, menu.identifier == .fullscreen, menu.children.count == 1,
              let item = menu.children.first else { return nil }
        if let action = item as? UIAction {
            guard action.attributes.isDisjoint(with: [.hidden, .disabled]) else { return nil }
            return { UIControl().sendAction(action) }
        }
        guard let command = item as? UICommand,
              command.attributes.isDisjoint(with: [.hidden, .disabled]),
              let target = responder.target(forAction: command.action, withSender: command) else { return nil }
        return {
            UIApplication.shared.sendAction(command.action, to: target, from: command, for: nil)
        }
    }
}
#endif
