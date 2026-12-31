#if canImport(SwiftUI) && canImport(UIKit)
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI

private enum SonosMetrics {
    #if os(tvOS)
    static let line: CGFloat = 25
    static let number: CGFloat = 29
    static let fine: CGFloat = 20
    static let icon: CGFloat = 28
    static let bar: CGFloat = 250
    static let barHeight: CGFloat = 8
    static let tickHeight: CGFloat = 20
    static let toastRadius: CGFloat = 32
    static let toastInsets = EdgeInsets(top: 16, leading: 26, bottom: 15, trailing: 30)
    static let rowIcon: CGFloat = 28
    static let rowText: CGFloat = 29
    static let rowMark: CGFloat = 30
    static let rowIconWidth: CGFloat = 30
    static let rowMinHeight: CGFloat = 56
    static let tipFont: CGFloat = 24
    static let tipHeight: CGFloat = 54
    static let toastBottomClear: CGFloat = 96
    static let toastBottomAboveTransport: CGFloat = 262
    #else
    static let line: CGFloat = 15
    static let number: CGFloat = 17
    static let fine: CGFloat = 12
    static let icon: CGFloat = 17
    static let bar: CGFloat = 150
    static let barHeight: CGFloat = 5
    static let tickHeight: CGFloat = 13
    static let toastRadius: CGFloat = 20
    static let toastInsets = EdgeInsets(top: 10, leading: 16, bottom: 9, trailing: 18)
    static let rowIcon: CGFloat = 17
    static let rowText: CGFloat = 17
    static let rowMark: CGFloat = 18
    static let rowIconWidth: CGFloat = 22
    static let rowMinHeight: CGFloat = 44
    static let tipFont: CGFloat = 15
    static let tipHeight: CGFloat = 34
    static let toastBottomClear: CGFloat = 24
    static let toastBottomAboveTransport: CGFloat = 120
    #endif
}

private struct SonosGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var systemReduces
    @Environment(\.plozzReduceTransparency) private var appReduces

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, .dark)
            .background {
                if systemReduces || appReduces {
                    shape.fill(Color.black.opacity(0.88))
                        .overlay { shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 1) }
                } else if #available(iOS 26.0, tvOS 26.0, macOS 26.0, *) {
                    Color.clear.glassEffect(.regular, in: shape)
                } else {
                    shape.fill(.regularMaterial)
                }
            }
    }
}

struct SonosLevelBar: View {
    let level: Int
    var limit: Int?
    var speakerScale: Int?

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let scale = SonosBarScale(speakerScale)
            let end = width * scale.maximum
            ZStack(alignment: .leading) {
                if scale.maximum < 1 {
                    Capsule().fill(Color.white.opacity(0.09))
                        .frame(width: max(0, width - end - 5), height: SonosMetrics.barHeight)
                        .offset(x: end + 5)
                    Capsule().fill(Color.white.opacity(0.8))
                        .frame(width: 3, height: SonosMetrics.tickHeight)
                        .offset(x: end - 1.5)
                }
                Capsule().fill(Color.white.opacity(0.22)).frame(width: end, height: SonosMetrics.barHeight)
                Capsule().fill(Color.white)
                    .frame(width: width * scale.position(level), height: SonosMetrics.barHeight)
                if let limit {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.white.opacity(0.85))
                        .frame(width: 3, height: SonosMetrics.tickHeight)
                        .offset(x: width * scale.position(limit) - 1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .frame(height: SonosMetrics.tickHeight)
        .accessibilityHidden(true)
    }
}

public struct SonosVolumeToast: View {
    private let toast: SonosToast
    private let speakerScale: Int?

    public init(_ toast: SonosToast, speakerScale: Int? = nil) {
        self.toast = toast
        self.speakerScale = speakerScale
    }

    public var body: some View {
        VStack(spacing: 10) {
            firstLine
            if case let .volume(_, _, _, badges, _, _) = toast, !badges.isEmpty {
                HStack(spacing: 12) {
                    ForEach(badges) { MediaBadgeChip(badge: $0) }
                }
                .environment(\.metadataTextScale, 1)
                .environment(\.mediaBadgeScale, SonosMetrics.line / 12.5)
                .fixedSize()
            }
            secondLine
        }
        .multilineTextAlignment(.center)
        .padding(SonosMetrics.toastInsets)
        .modifier(SonosGlassSurface(shape: RoundedRectangle(cornerRadius: SonosMetrics.toastRadius, style: .continuous)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .allowsHitTesting(false)
    }

    @ViewBuilder private var firstLine: some View {
        switch toast {
        case let .volume(room, level, isMuted, _, nightLimit, _):
            HStack(spacing: 14) {
                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(PlozzTypography.font(size: SonosMetrics.icon, weight: .regular))
                Text(verbatim: room)
                    .font(PlozzTypography.font(size: SonosMetrics.line, weight: .semibold))
                SonosLevelBar(level: level, limit: nightLimit, speakerScale: speakerScale)
                    .frame(width: SonosMetrics.bar)
                Text(verbatim: String(level))
                    .font(PlozzTypography.font(size: SonosMetrics.number, weight: .bold))
                    .monospacedDigit()
                if nightLimit != nil {
                    Image(systemName: "moon.fill")
                        .font(PlozzTypography.font(size: SonosMetrics.icon, weight: .regular))
                }
            }
            .lineLimit(1)
        case let .nightOn(until, _, _, _):
            HStack(spacing: 14) {
                Image(systemName: "moon.fill")
                    .font(PlozzTypography.font(size: SonosMetrics.icon, weight: .regular))
                Text("Night on").fontWeight(.semibold)
                Text("until \(until)", comment: "Sonos Night toast suffix naming the clock time Night turns off.")
                    .fontWeight(.medium)
                    .foregroundStyle(Color.white.opacity(0.7))
            }
            .font(PlozzTypography.font(size: SonosMetrics.line, weight: .regular))
            .lineLimit(1)
        }
    }

    @ViewBuilder private var secondLine: some View {
        if let line = fineParts.joined(separator: Text(verbatim: " · ")) {
            line
                .font(PlozzTypography.font(size: SonosMetrics.fine, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private var fineParts: [Text] {
        switch toast {
        case let .volume(_, _, _, _, nightLimit, nightUntil):
            var parts: [Text] = []
            if let nightLimit, let nightUntil {
                parts.append(Text(
                    "Night until \(nightUntil), starts at volume \(nightLimit, format: .number) or lower",
                    comment: "Sonos Night toast. First argument is end time, second is highest starting volume."
                ))
            }
            return parts
        case let .nightOn(_, nightSound, subLevel, volumeLimit):
            var parts: [Text] = []
            if nightSound { parts.append(Text("Night sound on")) }
            if let subLevel {
                parts.append(Text(
                    "Sub \(Self.signed(subLevel))",
                    comment: "Sonos Night toast detail showing the subwoofer level offset (e.g. Sub −4)."
                ))
            }
            if let volumeLimit {
                parts.append(Text(
                    "starts at volume \(volumeLimit, format: .number) or lower",
                    comment: "Sonos Night toast detail naming the highest starting volume level."
                ))
            }
            return parts
        }
    }

    private var accessibilityText: Text {
        switch toast {
        case let .volume(room, level, isMuted, badges, nightLimit, _):
            var base = isMuted ? Text(
                "\(room), muted, volume \(level, format: .number)",
                comment: "VoiceOver label for a muted Sonos speaker. First argument is room name, second is volume."
            ) : sonosRoomVolumeLabel(room: room, level: level)
            for badge in badges {
                base = base + Text(verbatim: ", " + [badge.label, badge.detail].compactMap { $0 }.joined(separator: " "))
            }
            if let nightLimit {
                return base + Text(verbatim: ", ") + Text(
                    "Night starts at volume \(nightLimit, format: .number) or lower",
                    comment: "VoiceOver detail appended to Sonos volume status naming the highest starting volume."
                )
            }
            return base
        case let .nightOn(until, _, _, _):
            return Text("Night on until \(until)", comment: "VoiceOver label when Sonos Night turns on until a clock time.")
        }
    }

    static func signed(_ value: Int) -> String {
        value > 0 ? "+\(value)" : value < 0 ? "\u{2212}\(-value)" : "0"
    }
}

private func sonosRoomVolumeLabel(room: String, level: Int) -> Text {
    Text(
        "\(room), volume \(level, format: .number)",
        comment: "VoiceOver label for a Sonos speaker. First argument is room name, second is volume."
    )
}

private extension [Text] {
    func joined(separator: Text) -> Text? {
        guard var result = first else { return nil }
        for part in dropFirst() { result = result + separator + part }
        return result
    }
}

public struct SonosToastHost: View {
    private let session: SonosPlaybackSession
    private let transportVisible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(session: SonosPlaybackSession, transportVisible: Bool) {
        self.session = session
        self.transportVisible = transportVisible
    }

    public var body: some View {
        VStack {
            Spacer(minLength: 0)
            if let toast = session.toast {
                SonosVolumeToast(toast, speakerScale: session.speakerScale)
                    .padding(.bottom, transportVisible
                        ? SonosMetrics.toastBottomAboveTransport : SonosMetrics.toastBottomClear)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: session.toast)
        .allowsHitTesting(false)
    }
}

public struct SonosVolumeLine: View {
    private let room: String
    private let level: Int
    private let nightLimit: Int?
    private let speakerScale: Int?

    public init(room: String, level: Int, nightLimit: Int? = nil, speakerScale: Int? = nil) {
        self.speakerScale = speakerScale
        self.room = room
        self.level = level
        self.nightLimit = nightLimit
    }

    public var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.wave.2")
                .font(PlozzTypography.font(size: SonosMetrics.rowIcon, weight: .regular))
                .frame(width: SonosMetrics.rowIconWidth)
            Text(verbatim: room)
                .font(PlozzTypography.font(size: SonosMetrics.line, weight: .semibold))
                .lineLimit(1)
            SonosLevelBar(level: level, limit: nightLimit, speakerScale: speakerScale)
            Text(verbatim: String(level))
                .font(PlozzTypography.font(size: SonosMetrics.number, weight: .bold))
                .monospacedDigit()
                .frame(minWidth: 36, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sonosRoomVolumeLabel(room: room, level: level))
    }
}

struct SonosNightRow: View {
    let isOn: Bool
    let until: String
    let slot: Int
    let palette: ThemePalette
    @FocusState.Binding var focus: PlayerControls.FocusSlot?
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 10) {
                Image(systemName: isOn ? "moon.fill" : "moon")
                    .font(PlozzTypography.font(size: SonosMetrics.rowIcon, weight: .regular))
                    .frame(width: SonosMetrics.rowIconWidth)
                Text("Night").font(PlozzTypography.font(size: SonosMetrics.rowText, weight: .regular))
                Spacer(minLength: 8)
                Group {
                    if isOn {
                        Text("Until \(until)", comment: "Audio menu Night row status naming the end time.")
                    } else {
                        Text("Off")
                    }
                }
                .font(PlozzTypography.font(size: SonosMetrics.rowText, weight: .regular))
                .lineLimit(1)
                .playerMenuRowSecondary()
                SonosNightMark(isOn: isOn)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: SonosMetrics.rowMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlayerMenuRowButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: .row(slot))
        .accessibilityLabel(Text("Night"))
        .accessibilityValue(isOn
            ? Text("On, until \(until)", comment: "VoiceOver value for the Sonos Night row when active.")
            : Text("Off"))
        .accessibilityIdentifier("player-sonos-night-row")
    }
}

private struct SonosNightMark: View {
    let isOn: Bool
    @Environment(\.playerMenuRowIsFocused) private var focused
    @Environment(\.playerMenuRowFocusForeground) private var focusForeground

    var body: some View {
        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
            .font(PlozzTypography.font(size: SonosMetrics.rowMark, weight: .regular))
            .foregroundStyle(color)
            .accessibilityHidden(true)
    }

    private var color: Color {
        if isOn { return focused ? Color(red: 0.102, green: 0.435, blue: 0.878) : Color(red: 0.290, green: 0.639, blue: 1) }
        return focused ? focusForeground : Color.white.opacity(0.9)
    }
}

struct SonosAudioMenuSection: View {
    private let session: SonosPlaybackSession
    private let slot: Int
    private let palette: ThemePalette
    private let focus: FocusState<PlayerControls.FocusSlot?>.Binding

    init(
        session: SonosPlaybackSession, slot: Int, palette: ThemePalette,
        focus: FocusState<PlayerControls.FocusSlot?>.Binding
    ) {
        self.session = session
        self.slot = slot
        self.palette = palette
        self.focus = focus
    }

    var body: some View {
        VStack(spacing: 0) {
            if let live = session.live {
                SonosVolumeLine(
                    room: session.player.roomName, level: live.volume,
                    nightLimit: session.isNightOn
                        ? session.nightChanges.first { $0.setting == .volume }?.value : nil,
                    speakerScale: session.speakerScale
                )
            }
            SonosNightRow(
                isOn: session.isNightOn, until: session.nightEnds, slot: slot, palette: palette,
                focus: focus
            ) {
                Task { await session.toggleNight() }
            }
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 1)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .accessibilityHidden(true)
        }
    }
}

public struct SonosNightButton: View {
    private let isOn: Bool
    private let identifier: String
    private let action: () -> Void

    public init(isOn: Bool, identifier: String = "player-sonos-night", action: @escaping () -> Void) {
        self.isOn = isOn
        self.identifier = identifier
        self.action = action
    }

    public var body: some View {
        Group {
            #if os(tvOS)
            PlayerControlButton("Night", systemImage: isOn ? "moon.fill" : "moon", prominent: isOn, action: action)
            #else
            Button(action: action) {
                Image(systemName: isOn ? "moon.fill" : "moon")
                    .font(.title3)
                    .imageScale(.large)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlayerGlassCircleButtonStyle(diameter: 44))
            .accessibilityLabel(Text("Night"))
            #endif
        }
        .accessibilityValue(isOn ? Text("On") : Text("Off"))
        .accessibilityIdentifier(identifier)
    }
}

public struct SonosNightTip: View {
    private let isOn: Bool
    private let until: String

    public init(isOn: Bool, until: String) {
        self.isOn = isOn
        self.until = until
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "moon")
            Text("Night").fontWeight(.semibold)
            Group {
                if isOn {
                    Text("Select: turn off")
                } else {
                    Text("Select: on until \(until)", comment: "Tooltip above the Sonos Night button naming the end time.")
                }
            }
            .fontWeight(.medium)
            .foregroundStyle(Color.white.opacity(0.7))
        }
        .font(PlozzTypography.font(size: SonosMetrics.tipFont, weight: .regular))
        .lineLimit(1)
        .padding(.horizontal, 22)
        .frame(height: SonosMetrics.tipHeight)
        .modifier(SonosGlassSurface(shape: Capsule(style: .continuous)))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
#endif
