#if os(tvOS)
import SwiftUI
import UIKit

enum LiveTVSelectHold: Equatable {
    case opensSmartGuide
    case spendsPress
    case ignored

    struct Conditions: Equatable {
        var showsGuide = true
        var isFullScreen = false
        var isCovered = false
        var isSearching = false
        var searchResultsHaveFocus = false
        var isBusy = false
    }

    static func resolve(_ conditions: Conditions, presentation: LiveTVPrototypeGlassPresentation) -> Self {
        guard conditions.showsGuide, !conditions.isFullScreen, !conditions.isCovered,
              !conditions.isSearching || conditions.searchResultsHaveFocus || presentation != .none else { return .ignored }
        switch presentation {
        case .none, .rightPanel: return conditions.isBusy ? .spendsPress : .opensSmartGuide
        case .quickMenu, .filterOptions, .filterMove, .favouriteFilters, .tagPicker, .lineup, .reminderSetup, .rail: return .ignored
        }
    }

    enum Return: Equatable {
        case menuRow(LiveTVMenuRowItem)
        case guideItem
        case searchResults
        case infoPanel(channelID: String)

        static func resolve(
            presentation: LiveTVPrototypeGlassPresentation, guideHasFocus: Bool, menuRowFocus: LiveTVMenuRowItem?, isSearching: Bool
        ) -> Self {
            if case let .rightPanel(channelID) = presentation { return .infoPanel(channelID: channelID) }
            if isSearching { return .searchResults }
            return guideHasFocus ? .guideItem : menuRowFocus.map(Self.menuRow) ?? .guideItem
        }
    }
}

struct LiveTVSelectHoldInput: UIViewRepresentable {
    let resolve: @MainActor () -> LiveTVSelectHold
    let open: @MainActor () -> Void

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        update(view)
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) { update(view) }

    static func dismantleUIView(_ view: AnchorView, coordinator: ()) { view.detach() }

    private func update(_ view: AnchorView) {
        view.resolve = resolve
        view.open = open
    }

    final class AnchorView: UIView, UIGestureRecognizerDelegate {
        static let duration: TimeInterval = 0.45
        var resolve: (@MainActor () -> LiveTVSelectHold)?
        var open: (@MainActor () -> Void)?
        private(set) var recognizer: HoldRecognizer?
        private weak var press: UIPress?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            let recognizer = HoldRecognizer(target: self, action: #selector(held(_:)))
            recognizer.name = "Plozz Live TV hold Select"
            recognizer.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
            recognizer.allowedTouchTypes = []
            recognizer.minimumPressDuration = Self.duration
            recognizer.cancelsTouchesInView = true
            recognizer.delaysTouchesBegan = false
            recognizer.delaysTouchesEnded = false
            recognizer.delegate = self
            window.addGestureRecognizer(recognizer)
            self.recognizer = recognizer
        }

        func detach() {
            if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
            recognizer = nil
        }

        private var outcome: LiveTVSelectHold {
            guard window?.rootViewController?.presentedViewController == nil else { return .ignored }
            return resolve?() ?? .ignored
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
            self.press = press
            return outcome != .ignored
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            outcome != .ignored
        }

        @objc private func held(_ recognizer: UIGestureRecognizer) {
            guard recognizer.state == .began else { return }
            Self.cancel(press?.gestureRecognizers ?? [], except: recognizer)
            if outcome == .opensSmartGuide { open?() }
        }

        static func cancel(_ recognizers: [UIGestureRecognizer], except own: UIGestureRecognizer) {
            for other in recognizers where other !== own && !(other.view is UIWindow) && other.isEnabled {
                other.isEnabled = false
                other.isEnabled = true
            }
        }
    }

    final class HoldRecognizer: UILongPressGestureRecognizer {
        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { true }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    }
}
#endif
