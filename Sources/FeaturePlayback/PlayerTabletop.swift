#if os(iOS)
import SwiftUI
import CoreUI

public struct PlayerTabletop: Equatable {
    public var isActive: Bool { reflectionHeight > 0 }
    public let controlsInset: CGFloat
    public fileprivate(set) var reflectionHeight: CGFloat
    let horizontalFoldY: CGFloat?

    public init(size: CGSize = .zero, division: CGRect? = nil, isActive: Bool = true) {
        guard let division, division.width > division.height,
              division.minY > 0, division.maxY < size.height,
              division.minX <= 0, division.maxX >= size.width else {
            controlsInset = 0
            reflectionHeight = 0
            horizontalFoldY = nil
            return
        }
        horizontalFoldY = division.midY
        controlsInset = isActive ? division.maxY : 0
        reflectionHeight = isActive ? size.height - division.midY : 0
    }
}

extension EnvironmentValues {
    @Entry var playerTabletopLayout = PlayerTabletop()
    @Entry var tabletopRoutesWidth: CGFloat = 0
}

public extension View {
    func playerUtilityTile() -> some View {
        modifier(PlayerUtilityTile())
    }

    func tabletopTransportLayout(enabled: Bool, scrubbing: Bool, dismiss: @escaping () -> Void) -> some View {
        modifier(TabletopTransportLayout(enabled: enabled, scrubbing: enabled && scrubbing, dismiss: dismiss))
    }

    @ViewBuilder func playerTimelineTile(tabletop: Bool, scrubbing: Bool) -> some View {
        if tabletop {
            padding(.horizontal, 16)
                .frame(height: scrubbing ? 72 : 52)
                .playerPanelBackground(cornerRadius: 14)
                .padding(.vertical, 8)
        } else {
            frame(height: PlayerTouchLayout.timelineRowHeight)
        }
    }

    func tabletopPicture(_ layout: PlayerTabletop) -> some View {
        modifier(TabletopPicture(layout: layout))
    }

    func tabletopControls(_ layout: PlayerTabletop) -> some View {
        environment(\.playerTabletopControls, layout.isActive)
            .padding(.top, layout.controlsInset)
            .ignoresSafeArea(edges: layout.controlsInset > 0 ? .all : [])
    }

    @ViewBuilder
    func playerTransportButton(diameter: CGFloat, tiled: Bool) -> some View {
        if tiled {
            buttonStyle(PlayerTabletopButtonStyle())
        } else {
            buttonStyle(PlayerGlassCircleButtonStyle(diameter: diameter))
        }
    }

    @ViewBuilder
    func observePlayerTabletop(_ layout: Binding<PlayerTabletop>) -> some View {
        #if canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            self.background {
                Color.clear
                    .onGeometryChange(for: PlayerTabletop.self) { geometry in
                        // Observe the hinge before activation, but only an active division moves controls.
                        let division = geometry.reservedRegions(kind: .division, options: .includeInactive).first
                        return PlayerTabletop(size: geometry.size, division: division?.frame,
                                              isActive: division?.isActive == true)
                    } action: { layout.wrappedValue = $0 }
                    .ignoresSafeArea()
            }
        } else {
            self
        }
        #else
        self
        #endif
    }
}

private struct TabletopTransportLayout: ViewModifier {
    let enabled: Bool
    let scrubbing: Bool
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .environment(\.playerTabletopScrubbing, scrubbing)
            .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: scrubbing)
            .padding(.bottom, enabled ? 44 : 0)
            .overlay(alignment: .bottom) {
                if enabled {
                    Color.clear.frame(height: 44)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: dismiss)
                        .accessibilityHidden(true)
                }
            }
    }
}

private struct TabletopPicture: ViewModifier {
    let layout: PlayerTabletop
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .modifier(TabletopPlacement(layout: layout))
            .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: layout.isActive)
    }
}

// Keep the decoder viewport and the mirror inset on the same animation frame.
private struct TabletopPlacement: ViewModifier, Animatable {
    var layout: PlayerTabletop

    var animatableData: CGFloat {
        get { layout.reflectionHeight }
        set { layout.reflectionHeight = max(0, newValue) }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.playerTabletopLayout, layout)
            .padding(.bottom, layout.reflectionHeight)
            .ignoresSafeArea(edges: layout.isActive ? .all : [])
    }
}

extension View {
    // Allow native lift on both sides of an 8-point gutter without touching the next tile.
    @ViewBuilder func tabletopPressBounds(cornerRadius: CGFloat, enabled: Bool = true) -> some View {
        if enabled {
            clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).inset(by: -3))
        } else {
            self
        }
    }

    @ViewBuilder func tabletopSurface(nativeGlass: Bool, interactive: Bool) -> some View {
        if nativeGlass, #available(iOS 26, *) {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            glassEffect(.clear.interactive(interactive), in: shape)
                .tabletopPressBounds(cornerRadius: 14, enabled: interactive)
        } else {
            playerPanelBackground(cornerRadius: 14)
        }
    }
}

private struct PlayerUtilityTile: ViewModifier {
    @Environment(\.playerTabletopControls) private var tabletop
    @Environment(\.playerUsesNativeGlass) private var nativeGlass

    func body(content: Content) -> some View {
        if tabletop {
            content.frame(width: 64, height: 54)
                .tabletopSurface(nativeGlass: nativeGlass, interactive: true)
        } else {
            content.frame(width: 44, height: 44)
        }
    }
}

public struct PlayerTabletopButtonStyle: ButtonStyle {
    @Environment(\.playerControlForeground) private var foreground
    @Environment(\.playerUsesNativeGlass) private var nativeGlass

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let label = configuration.label
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: .infinity)
            .contentShape(shape)
        if nativeGlass, #available(iOS 26, *) {
            label.glassEffect(.clear.interactive(), in: shape)
                .tabletopPressBounds(cornerRadius: 16)
        } else {
            label.plozzFrostedBackground(shape).plozzFrostedBorder(shape)
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
        }
    }
}
#endif
