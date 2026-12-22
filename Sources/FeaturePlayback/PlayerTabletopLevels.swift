#if os(iOS)
import CoreNetworking
import CoreUI
import SwiftUI

extension EnvironmentValues {
    @Entry var tabletopLevelsEnabled = false
}

public struct PlayerTabletopLevelActive: PreferenceKey {
    public static let defaultValue = false
    public static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = nextValue() || value
    }
}

public extension View {
    @ViewBuilder func tabletopLevels(enabled: Bool) -> some View {
        if enabled {
            modifier(TabletopLevels())
        } else {
            self
        }
    }
}

private struct TabletopLevels: ViewModifier {
    @Environment(\.playerTouchLevelControl) private var control
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var anchor = UIView()
    @State private var selection: PlayerTouchLevel?
    @State private var value: Double?
    @State private var drag: PlayerTouchLevelDrag?
    @State private var originY: CGFloat?
    @State private var overshoot = 0.0
    @GestureState private var touching = false

    func body(content: Content) -> some View {
        HStack(spacing: 10) {
            side(.brightness)
            content
            side(.volume)
        }
        .environment(\.layoutDirection, .leftToRight)
        .background(LevelAnchor(view: anchor))
        .overlay {
            if let selection, value == nil {
                Text(selection == .brightness ? "Brightness unavailable" : "Volume unavailable")
                    .padding().background(.regularMaterial, in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .preference(key: PlayerTabletopLevelActive.self, value: selection != nil)
        .task(id: touching ? nil : selection) {
            guard !touching, selection != nil else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            close()
        }
        .onChange(of: touching) { _, active in
            if !active {
                drag = nil
                originY = nil
                overshoot = 0
                control?.endVolume()
            }
        }
        .onChange(of: phase) { _, phase in if phase != .active { close() } }
        .onDisappear { close() }
    }

    private func side(_ kind: PlayerTouchLevel) -> some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            ZStack {
                if selection == kind, let value {
                    PlayerTouchLevelMeter(
                        kind: kind, value: value, overshoot: overshoot, isDragging: touching,
                        isDirectInteraction: true, reduceMotion: reduceMotion, onFrameChange: { _ in },
                        trackHeight: height
                    )
                } else {
                    Image(systemName: kind.systemImage(at: 1))
                        .font(.title2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .playerPanelBackground(cornerRadius: 18)
                }
            }
            .frame(width: proxy.size.width, height: height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, active, _ in active = true }
                    .onChanged { event in
                        if originY == nil {
                            // First contact adjusts relatively, without jumping. A second
                            // touch on the visible meter maps directly to its fill.
                            let direct = selection == kind && value != nil
                            originY = direct ? 0 : event.startLocation.y
                            guard let initial = begin(kind) else { return }
                            drag = PlayerTouchLevelDrag(
                                kind: kind, startValue: direct ? 1 : initial, height: height,
                                initialFeedbackValue: initial
                            )
                        }
                        guard var current = drag, current.kind == kind, let originY else { return }
                        let y = event.location.y - originY
                        guard let adjustment = current.adjustment(translationY: y) else { return }
                        if adjustment.value != value, apply(kind, adjustment.value) {
                            if let feedback = current.feedback(afterApplying: adjustment.value) {
                                TouchFeedback.shared.emit(feedback == .limit ? .impact : .selection)
                            }
                            drag = current
                        }
                        overshoot = adjustment.overshoot
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(kind == .brightness ? "Brightness" : "Volume")
            .accessibilityValue(accessibleValue(for: kind))
            .accessibilityIdentifier(kind == .brightness ? "tabletop-brightness" : "tabletop-volume")
            .accessibilityAdjustableAction { direction in
                guard let initial = begin(kind) else { return }
                _ = apply(kind, min(1, max(0, initial + (direction == .increment ? 0.05 : -0.05))))
                control?.endVolume()
            }
        }
        .frame(width: 60)
    }

    private func accessibleValue(for kind: PlayerTouchLevel) -> Text {
        guard selection == kind, let value else { return Text(verbatim: "") }
        return Text(value, format: .percent.precision(.fractionLength(0)))
    }

    private func begin(_ kind: PlayerTouchLevel) -> Double? {
        selection = kind
        do {
            guard let control else { throw PlayerTouchLevelControl.Failure.unavailable }
            value = try control.begin(kind, in: anchor)
            return value
        } catch {
            fail()
            return nil
        }
    }

    private func apply(_ kind: PlayerTouchLevel, _ newValue: Double) -> Bool {
        do {
            guard let control else { throw PlayerTouchLevelControl.Failure.unavailable }
            try control.set(kind, value: newValue, in: anchor)
            value = newValue
            return true
        } catch {
            fail()
            return false
        }
    }

    private func fail() {
        PlozzLog.playback.error("The tabletop player could not adjust the device output.")
        value = nil
        drag = nil
        control?.endVolume()
    }

    private func close() {
        guard selection != nil else { return }
        control?.endVolume()
        selection = nil
        drag = nil
        originY = nil
        value = nil
    }

    private struct LevelAnchor: UIViewRepresentable {
        let view: UIView
        func makeUIView(context: Context) -> UIView { view }
        func updateUIView(_ uiView: UIView, context: Context) {}
    }
}
#endif
