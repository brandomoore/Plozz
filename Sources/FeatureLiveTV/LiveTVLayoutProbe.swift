#if DEBUG
import SwiftUI
import UIKit

struct LiveTVBrowseBoundsKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

struct LiveTVBrowseLayoutObservation: ViewModifier {
    let element: String

    func body(content: Content) -> some View {
        content.anchorPreference(key: LiveTVBrowseBoundsKey.self, value: .bounds) { [element: $0] }
    }
}

struct LiveTVHeroBoundsKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

extension EnvironmentValues {
    @Entry var observesLiveTVLayout = false
}

struct LiveTVHeroLayoutObservation: ViewModifier {
    let phase: String
    @Environment(\.observesLiveTVLayout) private var observesLayout

    func body(content: Content) -> some View {
        content
            .anchorPreference(key: LiveTVHeroBoundsKey.self, value: .bounds) { [phase: $0] }
            .background {
                if observesLayout { LiveTVHeroLayoutMarker(phase: phase) }
            }
    }
}

private struct LiveTVHeroLayoutMarker: UIViewRepresentable {
    let phase: String
    func makeUIView(context: Context) -> LiveTVHeroLayoutView {
        let view = LiveTVHeroLayoutView()
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: LiveTVHeroLayoutView, context: Context) { view.phase = phase }
}

final class LiveTVHeroLayoutView: UIView {
    var phase = ""
}
#endif
