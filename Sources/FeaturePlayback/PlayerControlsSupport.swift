#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import CoreUI
import CoreModels

struct ControlsHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct TransportHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// A closing panel keeps reporting its height during the transition. Key measurements by category
/// so it cannot size the incoming panel.
struct PanelBodyHeightKey: PreferenceKey {
    static let defaultValue: [PlayerControls.Category: CGFloat] = [:]
    static func reduce(
        value: inout [PlayerControls.Category: CGFloat],
        nextValue: () -> [PlayerControls.Category: CGFloat]
    ) {
        value.merge(nextValue()) { max($0, $1) }
    }
}

struct ScrubBar: View {
    private static let restingBarHeight: CGFloat = 12
    private static let focusedBarHeight: CGFloat = 20
    let model: PlayerControlsModel
    let palette: ThemePalette
    var leadingInset: CGFloat = 0
    var trailingInset: CGFloat = 0

    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let knobX = width * CGFloat(model.progressFraction)
            let focused = (model.controlsVisible || model.showsJumpTimeline) && (!model.controlBarVisible || model.controlBar.infoCardOpen)
            let barHeight = focused ? Self.focusedBarHeight : Self.restingBarHeight
            let knobWidth: CGFloat = focused ? 8 : 4
            let knobHeight: CGFloat = focused ? (model.isScrubbing ? 40 : 32) : barHeight

            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    PlayerScrubTrackSurface(height: barHeight)
                    Capsule()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: width * CGFloat(model.bufferedFraction), height: barHeight)
                    UnevenRoundedRectangle(
                        topLeadingRadius: 10,
                        bottomLeadingRadius: 10,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: 0,
                        style: .continuous
                    )
                        .fill(Color.white.opacity(focused ? 0.62 : 0.32))
                        .frame(width: knobX, height: barHeight)
                }
                .mask {
                    PlayerSkipMarkerTrack(
                        segments: model.skipSegments.segments, duration: model.timelineDuration, height: barHeight,
                        clipDurations: model.timelineClipDurations,
                        minimumSectionWidth: Self.focusedBarHeight,
                        restingHeight: Self.restingBarHeight
                    )
                    .equatable()
                }
                RoundedRectangle(cornerRadius: focused ? knobWidth / 2 : 0, style: .continuous)
                    .fill(Color.white)
                    .frame(width: knobWidth, height: knobHeight)
                    .offset(x: knobX - knobWidth / 2)
                    .shadow(radius: 4)

                if model.isScrubbing && model.hasPreviewFrame && model.currentClipTime(at: model.scrubSeconds) != nil {
                    thumbnailPreview(width: width, knobX: knobX)
                        .transition(.thumbnailDismiss)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
            .animation(.easeOut(duration: 0.12), value: model.isScrubbing)
            .animation(.easeOut(duration: 0.2), value: model.controlBarVisible)
            .animation(.easeOut(duration: 0.2), value: model.controlsVisible)
        }
    }


    @ViewBuilder
    private func thumbnailPreview(width: CGFloat, knobX: CGFloat) -> some View {
        if let image = model.previewImage {
            let thumbWidth: CGFloat = 483
            let aspect = previewAspect
            let thumbHeight = thumbWidth / aspect
            let corner: CGFloat = 18
            let border: CGFloat = 12
            let visualWidth = thumbWidth + 2 * border
            let minX = visualWidth / 2
            let edgeMargin: CGFloat = 16
            let maxX = width + trailingInset - visualWidth / 2 - edgeMargin
            let clampedX = min(max(minX, knobX), max(minX, maxX))

            let content = Image(decorative: image, scale: 1, orientation: .up)
                .resizable()
                .interpolation(.medium)
                .aspectRatio(contentMode: .fill)
                .frame(width: thumbWidth, height: thumbHeight)
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))

            let thumbnailLift: CGFloat = 34
            Group {
                if #available(iOS 26.0, tvOS 26.0, *), !reducePanelGlass {
                    content
                        .padding(border)
                        .background {
                            PlayerNativeGlassSurface(RoundedRectangle(
                                cornerRadius: corner + border, style: .continuous
                            ))
                        }
                } else {
                    content
                        .overlay(
                            RoundedRectangle(cornerRadius: corner, style: .continuous)
                                .stroke(.white.opacity(0.85), lineWidth: border)
                        )
                }
            }
            .position(x: clampedX, y: -(thumbnailLift + thumbHeight / 2))
        }
    }

    private var previewAspect: CGFloat {
        guard let image = model.previewImage, image.height > 0 else { return 16.0 / 9.0 }
        return CGFloat(image.width) / CGFloat(image.height)
    }
}

/// SwiftUI mirrors timeline geometry in right-to-left layouts, but the Siri Remote pan stays
/// physical. Keep the timeline left to right so the playhead follows the swipe.
struct PlayerTimeline: View {
    let model: PlayerControlsModel
    let palette: ThemePalette
    let leadingInset: CGFloat
    let trailingInset: CGFloat

    var body: some View {
        VStack(spacing: 8) {
            ScrubBar(
                model: model,
                palette: palette,
                leadingInset: leadingInset,
                trailingInset: trailingInset
            )
                .frame(height: 44)
                .frame(maxWidth: .infinity)
            PlayerTimelineTimes(model: model)
                .frame(height: 30)
                .frame(maxWidth: .infinity)
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}

struct PlayerTimelineTimes: View {
    let model: PlayerControlsModel

    var body: some View {
        PlayerClockTimeline(
            model: model, enabled: model.timelineClock.isEnabled && !model.isScrubbing && !model.showsJumpTimeline,
            paused: !model.controlsVisible
        ) { clock in
            labels(clock: clock)
        }
    }

    private func labels(clock: PlayerClockTimes?) -> some View {
        PlayerTimelineLabels(
            model: model,
            curLabel: clock?.current ?? PlayerControls.timeLabel(model.displaySeconds),
            remLabel: clock.map { $0.endTime ?? "--:--" }
                ?? ("-" + PlayerControls.timeLabel(max(0, model.timelineDuration - model.displaySeconds))),
            showsClock: clock != nil
        )
        .equatable()
    }
}

struct PlayerTimelineLabels: View, Equatable {
    let model: PlayerControlsModel
    let curLabel: String
    let remLabel: String
    let showsClock: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.curLabel == rhs.curLabel
            && lhs.remLabel == rhs.remLabel && lhs.showsClock == rhs.showsClock
    }

    var body: some View {
        let _ = dynamicTypeSize
        let fadeGap: CGFloat = 16
        let curW = PlayerControls.measuredTimeWidth(curLabel)
        let remW = PlayerControls.measuredTimeWidth(remLabel)
        return GeometryReader { geo in
            let width = geo.size.width
            let midY = geo.size.height / 2
            let knobX = width * CGFloat(model.progressFraction)
            let halfCur = curW / 2
            let scanLevel = model.isScrubbing ? model.skipGesture.scanLevel : 0
            let scanBackward = scanLevel < 0
            let glyphWidth: CGFloat = abs(scanLevel) >= 2 ? 60 : 30
            let glyphShown = scanLevel != 0 || (!model.isScrubbing
                && (model.skipGesture.hintVisible || (model.isPaused && model.intendsPause) || model.isSeeking))
            let glyphReach: CGFloat = glyphShown ? glyphWidth + 10 : 0
            let leftInset = halfCur + (scanBackward ? glyphReach : 0)
            let rightInset = halfCur + (scanLevel > 0 ? glyphReach : 0)
            let centerX = min(max(knobX, leftInset), max(leftInset, width - rightInset))
            let currentRightEdge = centerX + halfCur
            let remainingLeftEdge = width - remW
            let remainingHidden = currentRightEdge + (scanBackward ? 0 : glyphReach) + fadeGap >= remainingLeftEdge

            Text(curLabel)
                .accessibilityIdentifier("player-timeline-current-time")
                .accessibilityLabel(showsClock ? Text("Current time") : Text("Elapsed time"))
                .accessibilityValue(Text(verbatim: curLabel))
                .monospacedDigit()
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .fixedSize()
                .shadow(radius: 3)
                .overlay(alignment: scanBackward ? .leading : .trailing) {
                    statusGlyph
                        .frame(width: glyphWidth, height: 30)
                        .offset(x: scanBackward ? -glyphReach : glyphReach)
                        .opacity(model.isScrubbing && scanLevel == 0 ? 0 : 1)
                        .animation(
                            PlayerControls.transportFadeAnimation(scrubbing: model.isScrubbing),
                            value: model.isScrubbing
                        )
                }
                .environment(\.layoutDirection, .leftToRight)
                .position(x: centerX, y: midY)

            Text(remLabel)
                .accessibilityIdentifier("player-timeline-end-time")
                .accessibilityLabel(showsClock ? Text("Estimated end time") : Text("Remaining time"))
                .accessibilityValue(Text(verbatim: remLabel))
                .monospacedDigit()
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
                .fixedSize()
                .shadow(radius: 3)
                .opacity(remainingHidden ? 0 : 1)
                .animation(.easeOut(duration: 0.15), value: remainingHidden)
                .frame(width: width, alignment: .trailing)
                .position(x: width / 2, y: midY)
        }
    }

    @ViewBuilder private var statusGlyph: some View {
        if model.isScrubbing, model.skipGesture.scanLevel != 0 {
            let level = model.skipGesture.scanLevel
            HStack(spacing: 8) {
                if level <= -2 { Text(verbatim: String(abs(level))) }
                Image(systemName: level < 0 ? "backward.circle" : "forward.circle")
                if level >= 2 { Text(verbatim: String(level)) }
            }
            .font(.system(size: 24, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .fixedSize()
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("player-remote-scan-level")
        } else if model.skipGesture.hintVisible {
            Image(systemName: model.skipGesture.hintForward
                ? model.skipGesture.forwardInterval.forwardSymbol
                : model.skipGesture.backwardInterval.backwardSymbol)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
        } else if model.isSeeking {
            ProgressView()
                .tint(.white)
                .controlSize(.small)
        } else if model.isPaused && model.intendsPause && !model.isScrubbing {
            Image(systemName: "pause.circle.fill")
                .font(.system(size: 24))
                .foregroundStyle(.white)
        }
    }
}

struct InfoActionButtonStyle: ButtonStyle {
    var focused: Bool? = nil
    let prominent: Bool
    var hPadding: CGFloat = 22
    var vPadding: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        ActionBody(
            configuration: configuration, focused: focused, prominent: prominent,
            hPadding: hPadding, vPadding: vPadding
        )
    }

    private struct ActionBody: View {
        let configuration: ButtonStyle.Configuration
        let focused: Bool?
        let prominent: Bool
        let hPadding: CGFloat
        let vPadding: CGFloat
        @Environment(\.isFocused) private var nativeFocus
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            let hasFocus = focused ?? nativeFocus
            let foreground: Color = colorScheme == .light ? .black : .white
            let fill = hasFocus ? foreground : foreground.opacity(prominent ? 0.24 : 0.12)
            return configuration.label
                .foregroundStyle(hasFocus ? (colorScheme == .light ? Color.white : .black) : foreground)
                .padding(.horizontal, hPadding)
                .padding(.vertical, vPadding)
                .background(Capsule(style: .continuous).fill(fill))
                .clipShape(Capsule(style: .continuous))
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .animation(nil, value: hasFocus)
        }
    }
}

public struct PlayerScrubTrackSurface: View {
    public let height: CGFloat
    static let flatFillOpacity = PlozzFrostedSurface.transportOpacity
    static let glassBackingOpacity = 0.10

    @Environment(\.playerUsesNativeGlass) private var usesNativeGlass
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    public init(height: CGFloat) {
        self.height = height
    }

    public var body: some View {
        if #available(iOS 26.0, tvOS 26.0, *), usesNativeGlass {
            #if os(iOS)
            PlayerNativeGlassSurface(Capsule(), glass: .clear)
                .frame(height: height)
            #else
            PlayerNativeGlassSurface(Capsule())
                .frame(height: height)
                .background {
                    Capsule().fill(.white.opacity(Self.glassBackingOpacity))
                }
            #endif
        } else {
            #if os(tvOS)
            Capsule()
                .fill(PlozzFrostedSurface.playerFill(reduceTransparency: reduceTransparency))
                .frame(height: height)
            #else
            Capsule()
                .fill(.white.opacity(Self.flatFillOpacity))
                .frame(height: height)
            #endif
        }
    }
}

public struct PlayerGlassCircleSurface: View {
    @Environment(\.playerControlsGrouped) private var grouped
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    public init() {}

    public var body: some View {
        let shape = Circle()
        if grouped {
            Color.clear
        } else if #available(iOS 26.0, tvOS 26.0, *), !reducePanelGlass, !reduceTransparency {
            #if os(iOS)
            PlayerNativeGlassSurface(shape, glass: .clear)
            #else
            PlayerNativeGlassSurface(shape)
            #endif
        } else {
            #if os(tvOS)
            shape.fill(PlozzFrostedSurface.playerFill(reduceTransparency: reduceTransparency))
            #else
            shape.fill(.clear).plozzFrostedBackground(shape).plozzFrostedBorder(shape)
            #endif
        }
    }
}

public struct PlayerGlassCircleButtonStyle: ButtonStyle {
    @Environment(\.playerTabletopControls) private var tabletop
    public let diameter: CGFloat
    @Environment(\.playerControlsGrouped) private var grouped
    @Environment(\.playerUsesNativeGlass) private var nativeGlass
    @Environment(\.playerControlForeground) private var foreground

    public init(diameter: CGFloat) {
        self.diameter = diameter
    }

    public func makeBody(configuration: Configuration) -> some View {
        #if os(iOS)
        if tabletop && diameter == PlayerTouchLayout.utilityDiameter {
            configuration.label
                .foregroundStyle(foreground)
                .playerUtilityTile()
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .scaleEffect(!nativeGlass && configuration.isPressed ? 0.98 : 1)
        } else {
            circle(configuration)
        }
        #else
        circle(configuration)
        #endif
    }

    private func circle(_ configuration: Configuration) -> some View {
        Group {
            if grouped {
                label(configuration)
            } else {
                #if os(iOS)
                if nativeGlass, #available(iOS 26.0, *) {
                    label(configuration)
                        .glassEffect(.clear.interactive(), in: Circle())
                } else {
                    label(configuration)
                        .background { PlayerGlassCircleSurface() }
                        .clipShape(Circle())
                }
                #else
                label(configuration)
                    .background { PlayerGlassCircleSurface() }
                    .clipShape(Circle())
                #endif
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: tabletop ? 14 : grouped ? 0 : diameter / 2))
        .scaleEffect(configuration.isPressed ? 0.94 : 1)
        .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private func label(_ configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(foreground)
            .frame(width: diameter, height: diameter)
    }

}

struct PlayerTabButtonStyle: ButtonStyle {
    let focused: Bool
    var selected: Bool = false

    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.plozzPrefersFlatCompositing) private var flatCompositing

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.semibold))
            .foregroundStyle(focused ? (colorScheme == .light ? Color.white : .black) : .primary)
            .opacity(focused || selected || reducePanelGlass ? 1 : 0.86)
            .padding(.horizontal, 26)
            .padding(.vertical, 14)
            .background { background }
            .clipShape(Capsule(style: .continuous))
            .animation(nil, value: focused)
            .scaleEffect(configuration.isPressed ? 1.02 : (focused ? 1.08 : 1))
            .animation(flatCompositing ? nil : .easeOut(duration: 0.15), value: focused)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    @ViewBuilder
    private var background: some View {
        let shape = Capsule(style: .continuous)
        if focused {
            shape.fill(Color.primary)
        } else if #available(iOS 26.0, tvOS 26.0, *), !reducePanelGlass, !reduceTransparency {
            #if os(tvOS)
            PlayerNativeGlassSurface(shape, glass: selected ? .regular.tint(.white.opacity(0.30)) : .regular)
            #else
            PlayerNativeGlassSurface(shape)
            #endif
        } else {
            #if os(tvOS)
            shape.fill(PlozzFrostedSurface.playerFill(raised: selected, reduceTransparency: reduceTransparency))
            #else
            shape.fill(.clear)
                .plozzFrostedBackground(shape, raised: selected)
                .plozzFrostedBorder(shape)
            #endif
        }
    }
}

struct ThumbnailTransitionModifier: ViewModifier {
    var progress: CGFloat

    func body(content: Content) -> some View {
        content
            .blur(radius: 9 * progress)
            .offset(y: 13 * progress)
            .opacity(Double(max(0, 1 - progress * 4.5)))
    }
}

extension AnyTransition {
    static var thumbnailDismiss: AnyTransition {
        .asymmetric(
            insertion: .identity,
            removal: .modifier(
                active: ThumbnailTransitionModifier(progress: 1),
                identity: ThumbnailTransitionModifier(progress: 0)
            )
        )
    }
}

typealias PlozzMoveCommandDirection = SettingsMoveCommandDirection

public extension View {
    func playerPanelBackground(cornerRadius: CGFloat = 32) -> some View {
        modifier(PanelGlassBackground(cornerRadius: cornerRadius))
    }
}

struct PanelGlassBackground: ViewModifier {
    var cornerRadius: CGFloat = 32
    var mediaGlass = false
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous) }

    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26.0, tvOS 26.0, *), !reducePanelGlass, !reduceTransparency {
                #if os(iOS)
                content.background { PlayerNativeGlassSurface(shape, glass: mediaGlass ? .clear : .regular) }
                #else
                content
                    .background { PlayerNativeGlassSurface(shape) }
                    .overlay(shape.stroke(.white.opacity(0.12), lineWidth: 1))
                #endif
            } else {
                content
                    #if os(tvOS)
                    .background { shape.fill(PlozzFrostedSurface.playerFill(reduceTransparency: reduceTransparency)) }
                    #else
                    .plozzFrostedBackground(shape)
                    #endif
                    .plozzFrostedBorder(shape)
            }
        }
        .playerPlatformAppearance()
    }
}

struct ControlsBottomKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct TrackControlsTopKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

#endif

extension View {
    @ViewBuilder
    func plozzFocusSection() -> some View {
        #if os(tvOS)
        focusSection()
        #else
        self
        #endif
    }

    @ViewBuilder
    func plozzRemoteCommands(
        onExit: @escaping () -> Void,
        onPlayPause: @escaping () -> Void,
        onMove: @escaping (PlozzMoveCommandDirection) -> Void
    ) -> some View {
        #if os(tvOS)
        self
            .onExitCommand(perform: onExit)
            .onPlayPauseCommand(perform: onPlayPause)
            .onMoveCommand { direction in
                switch direction {
                case .up: onMove(.up)
                case .down: onMove(.down)
                case .left: onMove(.left)
                case .right: onMove(.right)
                @unknown default: break
                }
            }
        #else
        self
        #endif
    }

    @ViewBuilder
    func plozzMoveCommand(
        perform action: @escaping (PlozzMoveCommandDirection) -> Void
    ) -> some View {
        #if os(tvOS)
        onMoveCommand { direction in
            switch direction {
            case .up: action(.up)
            case .down: action(.down)
            case .left: action(.left)
            case .right: action(.right)
            @unknown default: break
            }
        }
        #else
        self
        #endif
    }
}
