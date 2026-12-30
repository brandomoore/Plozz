import Observation
import SwiftUI
#if os(iOS) || os(tvOS)
import UIKit
#endif

@MainActor
@Observable
public final class SettingsSearchRequest {
    public let targetID: String
    public var revealed = false
    fileprivate var hasMountedAnchor = false

    public init(targetID: String) { self.targetID = targetID }
}

public struct SettingsSearchLanding<Content: View>: View {
    @State private var request: SettingsSearchRequest
    private let content: () -> Content

    public init(targetID: String, @ViewBuilder content: @escaping () -> Content) {
        _request = State(initialValue: SettingsSearchRequest(targetID: targetID))
        self.content = content
    }

    public var body: some View {
        ScrollViewReader { proxy in
            content()
                .environment(request)
                #if os(iOS)
                .environment(\.settingsSearchRowOwnsHighlight, false)
                #endif
                .environment(\.settingsSearchScroll, { id in proxy.scrollTo(id, anchor: .center) })
                .task {
                    await Task.yield()
                    guard !Task.isCancelled, !request.revealed else { return }
                    #if os(iOS)
                    guard !request.hasMountedAnchor else { return }
                    #endif
                    proxy.scrollTo("settings-search-group", anchor: .center)
                    proxy.scrollTo(request.targetID, anchor: .center)
                }
        }
    }
}

private struct SettingsSearchScrollKey: EnvironmentKey {
    static let defaultValue: (@MainActor (String) -> Void)? = nil
}

private extension EnvironmentValues {
    var settingsSearchScroll: (@MainActor (String) -> Void)? {
        get { self[SettingsSearchScrollKey.self] }
        set { self[SettingsSearchScrollKey.self] = newValue }
    }
}

public extension View {
    func settingsSearchAnchor(
        _ id: String, fallbackFor: [String] = [], clearListRowBackground: Bool = false,
        focusAction: (@MainActor () -> Void)? = nil
    ) -> some View {
        modifier(SettingsSearchAnchor(anchorID: id, fallbackFor: fallbackFor,
                                      clearListRowBackground: clearListRowBackground, focusAction: focusAction))
    }

    func settingsSearchGroup(_ targets: [String]) -> some View {
        modifier(SettingsSearchGroup(targets: targets))
    }
}

private struct SettingsSearchGroup: ViewModifier {
    let targets: [String]
    @Environment(SettingsSearchRequest.self) private var request: SettingsSearchRequest?

    func body(content: Content) -> some View {
        content.id(request.map { targets.contains($0.targetID) } == true
            ? "settings-search-group" : "settings-search-group-\(targets.joined(separator: "-"))")
    }
}

private struct SettingsSearchAnchor: ViewModifier {
    let anchorID: String
    let fallbackFor: [String]
    let clearListRowBackground: Bool
    var focusAction: (@MainActor () -> Void)?
    @Environment(SettingsSearchRequest.self) private var request: SettingsSearchRequest?
    @Environment(\.settingsSearchScroll) private var scroll
    @FocusState private var focused: Bool
    @State private var highlighted = false
    #if os(iOS)
    @Environment(\.settingsSearchRowOwnsHighlight) private var rowOwnsHighlight
    @State private var isNativeListRow = false
    #endif
    #if os(tvOS)
    @Environment(\.settingsPageContext) private var page
    @State private var targetVisible = false
    #endif

    private var id: String {
        guard let target = request?.targetID, fallbackFor.contains(target) else { return anchorID }
        return target
    }

    private var canReveal: Bool {
        #if os(tvOS)
        page?.isCurrent ?? true
        #else
        true
        #endif
    }

    func body(content: Content) -> some View {
        content
            .id(id)
            .onAppear {
                if request?.targetID == id { request?.hasMountedAnchor = true }
            }
            #if os(tvOS)
            .focused($focused)
            #endif
            .background {
                #if os(tvOS)
                if canReveal, let request, request.targetID == id, !request.revealed {
                    // An offscreen menu has a size before it can receive native focus.
                    Color.clear
                        .onGeometryChange(for: Bool.self) { proxy in
                            guard let viewport = proxy.bounds(of: .scrollView) else { return true }
                            return viewport.contains(CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2))
                        } action: { targetVisible = $0 }
                    if targetVisible {
                        SettingsSearchFocusReady {
                            guard canReveal, !request.revealed else { return }
                            if let focusAction { focusAction() }
                            else { focused = true }
                            request.revealed = true
                        }
                    }
                }
                #endif
                #if os(iOS)
                if let request, request.targetID == id, !request.revealed {
                    SettingsSearchNativeReveal { nativeListRow in
                        isNativeListRow = nativeListRow
                        request.revealed = true
                        highlighted = true
                    }
                }
                if highlighted, !rowOwnsHighlight, !isNativeListRow {
                    SettingsSearchGlow(shape: RoundedRectangle(cornerRadius: 8))
                }
                #endif
            }
            #if os(iOS)
            .transformPreference(SettingsSearchHighlightKey.self) { $0 = $0 || highlighted }
            .listRowBackground(
                clearListRowBackground || (request?.targetID == id && !rowOwnsHighlight && (request?.revealed == false || highlighted))
                    ? SettingsSearchNativeRowHighlight(highlighted: $highlighted, isNativeListRow: $isNativeListRow) : nil
            )
            #endif
            .task(id: canReveal) {
                #if os(tvOS)
                guard canReveal, let request, request.targetID == id, !request.revealed else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                scroll?(id)
                #endif
            }
            #if os(iOS)
            .task(id: highlighted) {
                guard highlighted else { return }
                do { try await Task.sleep(for: .seconds(SettingsSearchGlowMotion.lifetime)) } catch { return }
                highlighted = false
            }
            #endif
    }
}

#if os(tvOS)
/// Native menus register their focus targets during layout, after SwiftUI starts the task.
private struct SettingsSearchFocusReady: UIViewRepresentable {
    let onReady: @MainActor () -> Void

    func makeUIView(context: Context) -> ReadyView { ReadyView(onReady: onReady) }
    func updateUIView(_ view: ReadyView, context: Context) {
        view.onReady = onReady
        view.setNeedsLayout()
    }

    final class ReadyView: UIView {
        var onReady: @MainActor () -> Void
        private var scheduled = false

        init(onReady: @escaping @MainActor () -> Void) {
            self.onReady = onReady
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: UIFocusSystem.didUpdateNotification, object: nil)
            if window != nil {
                NotificationCenter.default.addObserver(self, selector: #selector(focusUpdated),
                                                       name: UIFocusSystem.didUpdateNotification, object: nil)
                setNeedsLayout()
            }
        }

        @objc private func focusUpdated() { setNeedsLayout() }

        override func layoutSubviews() {
            super.layoutSubviews()
            // A request made before the page's first focus update can be overwritten by it.
            guard !scheduled, let window, !bounds.isEmpty,
                  UIFocusSystem.focusSystem(for: window)?.focusedItem != nil else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window === window else { return }
                onReady()
            }
        }
    }
}
#endif

#if os(iOS)
private struct SettingsSearchRowOwnsHighlightKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var settingsSearchRowOwnsHighlight: Bool {
        get { self[SettingsSearchRowOwnsHighlightKey.self] }
        set { self[SettingsSearchRowOwnsHighlightKey.self] = newValue }
    }
}

private struct SettingsSearchHighlightKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = nextValue() || value
    }
}

enum SettingsSearchGlowMotion {
    static let delay = 0.35
    static let duration = 3.9
    static let fadeOutDuration = 1.8
    static let lifetime = delay + duration

    static func opacity(at time: Double) -> Double {
        eased(time / 0.16) * eased((duration - time) / fadeOutDuration)
    }

    static func arrivalBoost(at time: Double) -> Double {
        1 - eased((time - 0.16) / 1.6)
    }

    private static func eased(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }

    struct Reflection {
        let center: CGPoint
        let radius: CGFloat
        let strength: Double
    }

    static func falloff(at distance: Double) -> Double {
        let light = 0.5 + 0.5 * cos(.pi * min(1, max(0, distance)))
        return light * light
    }

    static func reflections(at time: Double, phase: Double) -> [Reflection] {
        [
            Reflection(
                center: CGPoint(x: 0.20 + time * 0.10 + 0.04 * sin(phase),
                                y: 0.14 + 0.06 * sin(phase)),
                radius: 0.82, strength: 0.72 + 0.10 * sin(time * 0.9 + phase)
            ),
            Reflection(
                center: CGPoint(x: 0.82 - time * 0.06 + 0.04 * cos(phase),
                                y: 0.90 + 0.06 * cos(phase)),
                radius: 0.62, strength: 0.46 + 0.12 * cos(time * 0.7 + phase)
            )
        ]
    }
}

struct SettingsSearchGlow<Outline: InsettableShape>: View {
    let shape: Outline
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase
    @State private var startedAt = Date()
    @State private var waiting = true
    @State private var finished = false
    @State private var phase: Double

    init(shape: Outline, phase: Double = .random(in: 0..<(2 * .pi))) {
        self.shape = shape
        _phase = State(initialValue: phase)
    }

    private var animates: Bool {
        !reduceMotion && !reduceTransparency && scenePhase == .active
    }

    var body: some View {
        let neutral = palette.primaryText
        Group {
            if animates {
                GeometryReader { geometry in
                    let bounds = CGRect(origin: .zero, size: geometry.size)
                    let surface = shape.path(in: bounds)
                    let outline = shape.inset(by: 1.5).path(in: bounds)
                    let passes: [(mask: Path, opacity: Double, blur: CGFloat)] = [
                        (surface, palette.isLight ? 0.20 : 0.35, 0),
                        (outline.strokedPath(StrokeStyle(lineWidth: 6)), palette.isLight ? 0.28 : 0.45, 3),
                        (outline.strokedPath(StrokeStyle(lineWidth: 1)), palette.isLight ? 0.50 : 0.72, 0.35)
                    ]
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: waiting || finished)) { timeline in
                        let time = finished ? SettingsSearchGlowMotion.duration
                            : timeline.date.timeIntervalSince(startedAt)
                        Canvas { context, _ in
                            let arrival = SettingsSearchGlowMotion.arrivalBoost(at: time)
                            context.opacity = SettingsSearchGlowMotion.opacity(at: time)
                            context.fill(surface, with: .color(neutral.opacity(
                                0.045 + (palette.isLight ? 0.11 : 0.18) * arrival
                            )))
                            let lights = SettingsSearchGlowMotion.reflections(at: time, phase: phase).map { reflection in
                                let gradient = Gradient(stops: (0...24).map { index in
                                    let distance = Double(index) / 24
                                    return .init(
                                        color: neutral.opacity(reflection.strength * SettingsSearchGlowMotion.falloff(at: distance)),
                                        location: distance
                                    )
                                })
                                return (reflection, gradient)
                            }
                            for pass in passes {
                                context.drawLayer { layer in
                                    layer.opacity = pass.opacity * (1 + 0.35 * arrival)
                                    if pass.blur > 0 { layer.addFilter(.blur(radius: pass.blur)) }
                                    layer.clip(to: pass.mask)
                                    layer.scaleBy(x: bounds.width, y: bounds.height)
                                    for (reflection, gradient) in lights {
                                        layer.fill(
                                            Path(CGRect(x: 0, y: 0, width: 1, height: 1)),
                                            with: .radialGradient(gradient, center: reflection.center,
                                                                  startRadius: 0, endRadius: reflection.radius)
                                        )
                                    }
                                }
                            }
                        }
                        .modifier(SettingsSearchGlowHDR(enabled: !palette.isLight))
                    }
                }
            } else {
                shape.fill(neutral.opacity(0.10))
                    .overlay { shape.strokeBorder(neutral.opacity(0.5), lineWidth: 1.5) }
            }
        }
            .opacity(waiting ? 0 : 1)
            .clipShape(shape)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task {
                do { try await Task.sleep(for: .seconds(SettingsSearchGlowMotion.delay)) } catch { return }
                startedAt = Date()
                waiting = false
                do { try await Task.sleep(for: .seconds(SettingsSearchGlowMotion.duration)) } catch { return }
                finished = true
            }
    }
}

struct SettingsSearchGlowHDR: ViewModifier {
    let enabled: Bool

    @available(iOS 26.0, *)
    static var emission: Color {
        Color.white.exposureAdjust(log2(2.25))
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), enabled {
            // Canvas can clip HDR brightness, so use its SDR output as a mask for the
            // HDR fill.
            Rectangle().fill(Self.emission)
                .mask { content }
                .allowedDynamicRange(.high)
        } else {
            content
        }
    }
}

private struct SettingsSearchNativeRowHighlight: View {
    @Binding var highlighted: Bool
    @Binding var isNativeListRow: Bool

    var body: some View {
        Color.clear.overlay {
            if highlighted && isNativeListRow {
                SettingsSearchGlow(shape: Rectangle())
            }
        }
    }
}

struct SettingsSearchRowHighlight: ViewModifier {
    let cornerRadii: RectangleCornerRadii

    func body(content: Content) -> some View {
        content
            .backgroundPreferenceValue(SettingsSearchHighlightKey.self) { highlighted in
                if highlighted {
                    SettingsSearchGlow(shape: UnevenRoundedRectangle(cornerRadii: cornerRadii))
                }
            }
            .transformPreference(SettingsSearchHighlightKey.self) { $0 = false }
    }
}

private struct SettingsSearchNativeReveal: UIViewRepresentable {
    let onReveal: (Bool) -> Void

    func makeUIView(context: Context) -> RevealView { RevealView(onReveal: onReveal) }
    func updateUIView(_ view: RevealView, context: Context) { view.setNeedsLayout() }

    final class RevealView: UIView {
        private let onReveal: (Bool) -> Void
        private var revealed = false
        private var revealScheduled = false

        init(onReveal: @escaping (Bool) -> Void) {
            self.onReveal = onReveal
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { setNeedsLayout() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard !revealed, !revealScheduled, window != nil, bounds.height > 0 else { return }
            revealScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.revealScheduled = false
                self.revealControl()
            }
        }

        private func revealControl() {
            guard !revealed, window != nil, bounds.height > 0 else { return }
            var ancestor = superview
            var nativeListRow = false
            while let view = ancestor {
                if view is UICollectionViewCell || view is UITableViewCell {
                    nativeListRow = true
                }
                if let scroll = view as? UIScrollView {
                    if nativeListRow, !scroll.isScrollEnabled,
                       let parent = scroll.superview,
                       sequence(first: parent, next: \.superview).contains(where: { $0 is UIScrollView }) {
                        ancestor = parent
                        continue
                    }
                    let rect = convert(bounds, to: scroll)
                    let insets = scroll.adjustedContentInset
                    let visibleHeight = scroll.bounds.height - insets.top - insets.bottom
                    let maximum = max(-insets.top, scroll.contentSize.height - scroll.bounds.height + insets.bottom)
                    let offset = min(max(rect.midY - insets.top - visibleHeight / 2, -insets.top), maximum)
                    scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: offset), animated: false)
                    revealed = true
                    DispatchQueue.main.async { [onReveal, nativeListRow] in onReveal(nativeListRow) }
                    return
                }
                ancestor = view.superview
            }
        }
    }
}
#endif
