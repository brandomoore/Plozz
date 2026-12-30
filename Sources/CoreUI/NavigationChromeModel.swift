#if canImport(SwiftUI)
import SwiftUI
import Observation

@MainActor
@Observable
public final class NavigationChromeModel {
    public private(set) var stackDepth = 0
    public private(set) var transitionSuppressesFocus = false
    private var transitionHidesRail = false
    private var detailPresentations: Set<UUID> = []

    public var isChromeHidden: Bool {
        stackDepth > 0 || transitionHidesRail || !detailPresentations.isEmpty
    }

    public init() {}

    public func setStackDepth(_ depth: Int) {
        guard stackDepth != depth else { return }
        stackDepth = depth
    }

    func updateTransitionInput(suppressesFocus: Bool, hidesRail: Bool) {
        if transitionSuppressesFocus != suppressesFocus { transitionSuppressesFocus = suppressesFocus }
        if transitionHidesRail != hidesRail { transitionHidesRail = hidesRail }
    }

    func detailAppeared(_ token: UUID) {
        guard !detailPresentations.contains(token) else { return }
        detailPresentations.insert(token)
    }

    func detailDisappeared(_ token: UUID) {
        guard detailPresentations.contains(token) else { return }
        detailPresentations.remove(token)
    }

    public func resetForDestinationChange() {
        detailPresentations.removeAll()
        setStackDepth(0)
    }
}

public extension View {
    func reportsNavigationDepth(_ depth: Int, to chrome: NavigationChromeModel?) -> some View {
        onChange(of: depth, initial: true) { _, newDepth in
            chrome?.setStackDepth(newDepth)
        }
    }
}

#if os(tvOS)
import UIKit

public struct NavigationChromeTransitionAnchor: UIViewRepresentable {
    let chrome: NavigationChromeModel

    public init(chrome: NavigationChromeModel) { self.chrome = chrome }

    public func makeUIView(context: Context) -> UIView {
        let view = Marker()
        view.isUserInteractionEnabled = false
        return view
    }

    public func updateUIView(_ uiView: UIView, context: Context) {
        guard let marker = uiView as? Marker else { return }
        marker.chrome = chrome
        marker.connect()
    }

    public static func dismantleUIView(_ uiView: UIView, coordinator: ()) {
        (uiView as? Marker)?.disconnect()
    }

    private final class Marker: UIView {
        weak var chrome: NavigationChromeModel?
        private weak var registeredWindow: UIWindow?
        private let token = UUID()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            connect()
        }

        func connect() {
            guard let window, let chrome else {
                disconnect()
                return
            }
            if registeredWindow !== window { disconnect() }
            registeredWindow = window
            DetailTransitionNavigation.registerChrome(chrome, in: window, token: token)
        }

        func disconnect() {
            if let registeredWindow {
                DetailTransitionNavigation.unregisterChrome(in: registeredWindow, token: token)
            }
            registeredWindow = nil
        }
    }
}
#endif
#endif
