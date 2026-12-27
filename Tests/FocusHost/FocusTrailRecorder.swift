import SwiftUI
import UIKit

/// Records the window frame of every natively focused item in a label drawn by its own
/// top-level window, so remote tests can read focus history even under full-screen covers.
/// Enabled with `--focus-trail`.
@MainActor
final class FocusTrailRecorder {
    static let shared = FocusTrailRecorder()
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("--focus-trail") }

    private var window: UIWindow?
    private let label = UILabel()
    private var trail: [String] = []
    private var observer: NSObjectProtocol?
    private let movieTrail = ProcessInfo.processInfo.arguments.contains("--showcase-focus-trail")
    private let startTime = CACurrentMediaTime()

    func start() {
        guard Self.isEnabled, window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.isUserInteractionEnabled = false
        window.backgroundColor = .clear
        let root = UIViewController()
        root.view.isUserInteractionEnabled = false
        label.font = .systemFont(ofSize: 12)
        label.textColor = .white
        label.numberOfLines = 0
        label.accessibilityIdentifier = "focus-trail"
        label.frame = CGRect(x: 0, y: 0, width: 1920, height: 40)
        root.view.addSubview(label)
        window.rootViewController = root
        window.isHidden = false
        self.window = window
        observer = NotificationCenter.default.addObserver(
            forName: UIFocusSystem.didUpdateNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey]
                    as? UIFocusUpdateContext else { return }
            MainActor.assumeIsolated { self?.record(context.nextFocusedItem) }
        }
        record(nil)
    }

    private func record(_ item: (any UIFocusItem)?) {
        if movieTrail {
            guard let title = (item as? NSObject)?.accessibilityLabel else { return }
            let id: String
            if title.hasPrefix("Fixture movie "), let number = Int(title.dropFirst("Fixture movie ".count)) {
                id = String(number)
            } else if title.hasPrefix("Fixture library ") {
                id = "L"
            } else {
                return
            }
            let time = Int((CACurrentMediaTime() - startTime) * 1000)
            trail.append("\(id):\(time)")
            label.text = "\(trail.count)#" + trail.suffix(24).joined(separator: "|")
            return
        }
        trail.append(item.map { NSCoder.string(for: Self.frame(of: $0)) } ?? "none")
        // The count lets a test address entries after a known point.
        label.text = "\(trail.count)#" + trail.suffix(16).joined(separator: "|")
        label.accessibilityLabel = label.text
    }

    private static func frame(of item: any UIFocusItem) -> CGRect {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows).first(where: \.isKeyWindow) else { return .zero }
        if let view = item as? UIView { return view.convert(view.bounds, to: window) }
        var parent = item.parentFocusEnvironment
        while let current = parent {
            if let container = current.focusItemContainer {
                return container.coordinateSpace.convert(item.frame, to: window)
            }
            parent = current.parentFocusEnvironment
        }
        return .zero
    }
}
