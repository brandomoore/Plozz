#if os(iOS)
import SwiftUI
import CoreUI

public struct PlayerTabletop: Equatable {
    public var isActive: Bool { reflectionHeight > 0 }
    public let controlsInset: CGFloat
    public let reflectionHeight: CGFloat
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

    @ViewBuilder func playerTimelineTile(tabletop: Bool) -> some View {
        if tabletop {
            padding(.horizontal, 16)
                .frame(height: 52)
                .playerPanelBackground(cornerRadius: 14)
                .padding(.vertical, 8)
        } else {
            frame(height: PlayerTouchLayout.timelineRowHeight)
        }
    }

    func tabletopPicture(_ layout: PlayerTabletop) -> some View {
        environment(\.playerTabletopLayout, layout)
            .padding(.bottom, layout.reflectionHeight)
            .ignoresSafeArea(edges: layout.reflectionHeight > 0 ? .all : [])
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

extension View {
    @ViewBuilder func tabletopInteractiveSurface(nativeGlass: Bool) -> some View {
        if nativeGlass, #available(iOS 26, *) {
            glassEffect(.clear.interactive(), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
                .tabletopInteractiveSurface(nativeGlass: nativeGlass)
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
        } else {
            label.plozzFrostedBackground(shape).plozzFrostedBorder(shape)
                .opacity(configuration.isPressed ? 0.65 : 1)
        }
    }
}
#endif
