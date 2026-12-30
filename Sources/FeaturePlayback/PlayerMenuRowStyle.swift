#if canImport(SwiftUI)
import SwiftUI
import CoreUI

struct PlayerMenuRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PlayerMenuRowBody(configuration: configuration)
    }
}

private struct PlayerMenuRowBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let focusFill = colorScheme == .dark ? Color.white : Color.black
        let focusForeground = colorScheme == .dark ? Color.black : Color.white
        configuration.label
            .environment(\.playerMenuRowIsFocused, isFocused)
            .environment(\.playerMenuRowFocusForeground, focusForeground)
            .foregroundStyle(isFocused ? AnyShapeStyle(focusForeground) : AnyShapeStyle(.primary))
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isFocused ? focusFill : Color.clear)
                    .padding(.horizontal, 4)
            )
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(nil, value: isFocused)
    }
}

// MARK: - Focus-aware leaf helpers

private struct PlayerMenuRowIsFocusedKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PlayerMenuRowFocusForegroundKey: EnvironmentKey {
    static let defaultValue = Color.black
}

extension EnvironmentValues {
    var playerMenuRowIsFocused: Bool {
        get { self[PlayerMenuRowIsFocusedKey.self] }
        set { self[PlayerMenuRowIsFocusedKey.self] = newValue }
    }
    var playerMenuRowFocusForeground: Color {
        get { self[PlayerMenuRowFocusForegroundKey.self] }
        set { self[PlayerMenuRowFocusForegroundKey.self] = newValue }
    }
}

private struct PlayerMenuRowSecondaryStyle: ViewModifier {
    @Environment(\.playerMenuRowIsFocused) private var focused
    @Environment(\.playerMenuRowFocusForeground) private var focusForeground
    func body(content: Content) -> some View {
        content.foregroundStyle(focused ? focusForeground.opacity(0.6) : Color.secondary)
    }
}

private struct PlayerMenuRowMarkStyle: ViewModifier {
    let isSelected: Bool
    let accent: Color
    @Environment(\.playerMenuRowIsFocused) private var focused
    @Environment(\.playerMenuRowFocusForeground) private var focusForeground
    func body(content: Content) -> some View {
        let color: Color = {
            if focused { return isSelected ? focusForeground : focusForeground.opacity(0.45) }
            return isSelected ? accent : Color.secondary
        }()
        return content.foregroundStyle(color)
    }
}

extension View {
    func playerMenuRowSecondary() -> some View { modifier(PlayerMenuRowSecondaryStyle()) }
    func playerMenuRowMark(isSelected: Bool, accent: Color) -> some View {
        modifier(PlayerMenuRowMarkStyle(isSelected: isSelected, accent: accent))
    }
}

struct ExternalSubtitleBadge: View {
    @Environment(\.playerMenuRowIsFocused) private var focused
    @Environment(\.playerMenuRowFocusForeground) private var focusForeground

    var body: some View {
        let fill = focused ? focusForeground.opacity(0.62) : Color.primary.opacity(0.6)
        Text("EXTERNAL")
            .modifier(SubtitleBadgeStyle(fill: fill))
            .accessibilityLabel("External subtitle")
    }
}

public struct SubtitleFileMatchBadge: View {
    private let isHashMatch: Bool
    @Environment(\.playerMenuRowIsFocused) private var focused
    @Environment(\.playerMenuRowFocusForeground) private var focusForeground

    #if os(tvOS)
    private static let fontSize: CGFloat = 14
    #else
    private static let fontSize: CGFloat = 11
    #endif

    public init(isHashMatch: Bool) {
        self.isHashMatch = isHashMatch
    }

    @ViewBuilder
    public var body: some View {
        if isHashMatch {
            Label {
                Text("File match", comment: "Subtitle search result badge: the server confirms a hash match to the current video file, not merely a title or language match.")
            } icon: {
                Image(systemName: "checkmark.seal.fill")
            }
            #if os(tvOS)
            .labelStyle(CompactSubtitleBadgeLabelStyle())
            #endif
            .modifier(SubtitleBadgeStyle(
                fill: focused ? focusForeground.opacity(0.62) : Color.primary.opacity(0.6),
                fontSize: Self.fontSize
            ))
            .fixedSize()
            .accessibilityLabel(Text(
                "Matched to this video file",
                comment: "Accessibility label for a subtitle search result whose video-file hash match was confirmed by the server. It does not guarantee perfect subtitle timing."
            ))
        }
    }
}

#if os(tvOS)
private struct CompactSubtitleBadgeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            configuration.title
        }
    }
}
#endif

private struct SubtitleBadgeStyle: ViewModifier {
    let fill: Color
    var fontSize: CGFloat = 11

    func body(content: Content) -> some View {
        content
            .font(.system(size: fontSize, weight: .heavy))
            .tracking(0.4)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .blendMode(.destinationOut)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(fill))
            .compositingGroup()
    }
}
struct MarqueeText: View {
    let text: Text
    let font: Font
    let isFocused: Bool
    var restingAlignment: Alignment = .leading

    init(text: String, font: Font = .body, isFocused: Bool, restingAlignment: Alignment = .leading) {
        self.init(text: Text(verbatim: text), font: font, isFocused: isFocused, restingAlignment: restingAlignment)
    }

    init(text: Text, font: Font = .body, isFocused: Bool, restingAlignment: Alignment = .leading) {
        self.text = text
        self.font = font
        self.isFocused = isFocused
        self.restingAlignment = restingAlignment
    }

    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    private var overflow: CGFloat { max(0, textWidth - containerWidth) }

    private static let fade: CGFloat = 16

    var body: some View {
        FocusedMarqueeMotion(text: text, distance: containerWidth > 0 && overflow > 1 ? overflow : 0,
                             isFocused: isFocused, style: .player) { progress in
            line(scrolled: progress)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
    }

    private func line(scrolled: CGFloat) -> some View {
        text
            .font(font)
            .lineLimit(1)
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: overflows ? .leading : restingAlignment) {
                text
                    .font(font)
                    .lineLimit(1)
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                    .offset(x: -overflow * scrolled)
            }
            .mask { fadeMask(scrolled: scrolled) }
    }

    private var overflows: Bool {
        textWidth - containerWidth > 1 && containerWidth > Self.fade * 2
    }

    @ViewBuilder
    private func fadeMask(scrolled: CGFloat) -> some View {
        if overflows {
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: Self.fade * scrolled)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: Self.fade * (1 - scrolled))
            }
        } else {
            Color.black
        }
    }
}
#endif
