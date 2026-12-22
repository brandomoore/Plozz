#if os(iOS)
import AVFAudio
import Combine
import CoreNetworking
import CoreUI
import SwiftUI

extension EnvironmentValues {
    @Entry public var tabletopLevelsEnabled = false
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
    @Environment(\.layoutDirection) private var direction
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.playerUsesNativeGlass) private var nativeGlass
    @State private var anchor = UIView()
    @State private var brightness: Double?
    @State private var volume: Double?
    @State private var selection: PlayerTouchLevel?
    @State private var value: Double?
    @State private var drag: PlayerTouchLevelDrag?
    @State private var originY: CGFloat?
    @GestureState private var touching = false

    func body(content: Content) -> some View {
        HStack(spacing: 8) {
            side(.brightness)
            content.environment(\.layoutDirection, direction)
            side(.volume)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: selection)
        .environment(\.layoutDirection, .leftToRight)
        .background(LevelAnchor(view: anchor))
        .task(id: phase) {
            if phase == .active { refreshBrightness() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIWindow.didBecomeKeyNotification)) { _ in
            refreshBrightness()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)) { _ in
            refreshBrightness()
        }
        .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume).receive(on: RunLoop.main)) {
            volume = Double($0)
        }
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
                control?.endVolume()
            }
        }
        .onChange(of: phase) { _, phase in if phase != .active { close() } }
        .onDisappear { close() }
    }

    private func side(_ kind: PlayerTouchLevel) -> some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let active = selection == kind && value != nil
            let fill = (level(for: kind) ?? 0) * height
            let icon = Image(systemName: kind.systemImage(at: 1)).font(.title2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            ZStack(alignment: .bottom) {
                PlayerTouchProgressFill(isActive: true)
                    .frame(height: fill)
                    .opacity(active ? 1 : 0.16)
                icon.foregroundStyle(.white)
                icon.foregroundStyle(.black).mask(alignment: .bottom) {
                    Rectangle().frame(height: fill)
                }
                .opacity(active ? 1 : 0)
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.12), value: fill)
            .animation(reduceMotion ? nil : .easeInOut(duration: active ? 0.16 : 0.3), value: active)
            .frame(width: proxy.size.width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .tabletopSurface(nativeGlass: nativeGlass, interactive: false)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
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
                    }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(kind == .brightness ? "Brightness" : "Volume")
            .accessibilityValue(accessibleValue(for: kind))
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier(kind == .brightness ? "tabletop-brightness" : "tabletop-volume")
            .accessibilityAdjustableAction { direction in
                guard let initial = begin(kind) else { return }
                _ = apply(kind, min(1, max(0, initial + (direction == .increment ? 0.05 : -0.05))))
                control?.endVolume()
            }
        }
        .frame(width: selection == kind && value != nil ? 96 : 64)
    }

    private func refreshBrightness() {
        brightness = anchor.window?.windowScene.map { Double($0.screen.brightness) }
    }

    private func level(for kind: PlayerTouchLevel) -> Double? {
        if selection == kind, let value { return value }
        return kind == .brightness ? brightness : volume
    }

    private func accessibleValue(for kind: PlayerTouchLevel) -> Text {
        guard let value = level(for: kind) else { return Text(verbatim: "") }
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
            switch kind {
            case .brightness: brightness = newValue
            case .volume: volume = newValue
            }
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
