#if canImport(SwiftUI)
import SwiftUI

public struct CircularFocusHalo<Avatar: View>: View {
    private let isFocused: Bool
    private let isPressed: Bool
    private let diameter: CGFloat
    private let focusPadding: CGFloat
    private let focusScale: CGFloat
    private let avatar: () -> Avatar
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    public init(
        isFocused: Bool,
        isPressed: Bool = false,
        diameter: CGFloat,
        focusPadding: CGFloat,
        focusScale: CGFloat = PlozzTheme.Metrics.mediumFocusedCardScale,
        @ViewBuilder avatar: @escaping () -> Avatar
    ) {
        self.isFocused = isFocused
        self.isPressed = isPressed
        self.diameter = diameter
        self.focusPadding = focusPadding
        self.focusScale = focusScale
        self.avatar = avatar
    }

    private var slot: CGFloat { diameter + focusPadding * 2 }

    private var contentScale: CGFloat {
        guard isFocused else { return 1 }
        return isPressed ? focusScale * 0.97 : focusScale
    }

    public var body: some View {
        if focusStyle.usesSystemEffect {
            avatar()
                .frame(width: diameter, height: diameter)
                .plozzSystemCardProjection(cornerRadius: diameter / 2)
                .frame(width: slot, height: slot)
        } else {
            ZStack {
                Color.clear
                    .frame(width: slot, height: slot)
                    .plozzGlassCard(cornerRadius: slot / 2, isFocused: true)
                    .shadow(color: .black.opacity(0.36), radius: 20, y: 10)
                    .opacity(isFocused ? 1 : 0)

                avatar()
                    .frame(width: diameter, height: diameter)
                    .plozzCardArtworkClip(Circle())
                    .scaleEffect(contentScale)
            }
            .frame(width: slot, height: slot)
            .animation(.easeOut(duration: 0.22), value: isFocused)
            .animation(.easeOut(duration: 0.12), value: isPressed)
        }
    }
}

public struct CircularFocusTile<Avatar: View, Caption: View>: View {
    private let diameter: CGFloat
    private let focusPadding: CGFloat
    private let focusScale: CGFloat
    private let captionSpacing: CGFloat
    private let avatar: () -> Avatar
    private let caption: (Bool) -> Caption
    private let action: () -> Void
    private let onFocusChange: ((Bool) -> Void)?
    private let nativeName: String?

    @PlozzCardFocus private var isFocused: Bool
    #if os(tvOS)
    @State private var nativeArtwork = ArtworkResolutionState()
    @Environment(\.firstCardFocusRequest) private var firstCardFocusRequest
    #endif
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    public init(
        diameter: CGFloat,
        focusPadding: CGFloat,
        focusScale: CGFloat = PlozzTheme.Metrics.mediumFocusedCardScale,
        captionSpacing: CGFloat = 12,
        action: @escaping () -> Void,
        onFocusChange: ((Bool) -> Void)? = nil,
        nativeName: String? = nil,
        @ViewBuilder avatar: @escaping () -> Avatar,
        @ViewBuilder caption: @escaping (Bool) -> Caption
    ) {
        self.diameter = diameter
        self.focusPadding = focusPadding
        self.focusScale = focusScale
        self.captionSpacing = captionSpacing
        self.action = action
        self.onFocusChange = onFocusChange
        self.nativeName = nativeName
        self.avatar = avatar
        self.caption = caption
    }

    private var slot: CGFloat { diameter + focusPadding * 2 }

    public var body: some View {
        let push = metrics.focusCaptionPush(for: focusStyle)
        VStack(spacing: captionSpacing + push) {
            avatarContent.frame(width: slot, height: slot)
            caption(isFocused)
                .offset(y: focusStyle.usesSystemEffect || isFocused ? 0 : -push)
        }
        #if os(tvOS)
        .focusableCard(
            isFocused: $isFocused, cornerRadius: diameter / 2,
            nativeFocusInContent: true, action: action
        )
        .onChange(of: firstCardFocusRequest, initial: true) { _, request in
            if request != nil { $isFocused.requestFocus() }
        }
        #else
        .focusable(true)
        .focused($isFocused.focusState)
        .onTapGesture(perform: action)
        #endif
        .onChange(of: isFocused) { _, focused in onFocusChange?(focused) }
        .accessibilityAddTraits(.isButton)
        .plozzCardFocusTransition(isFocused: isFocused)
        .environment(\.plozzCardStyle, .borderless)
    }

    @ViewBuilder
    private var avatarContent: some View {
        #if os(tvOS)
        if focusStyle.usesSystemEffect {
            NativeTVMonogram(
                image: nativeArtwork.image, name: nativeName,
                diameter: diameter, focus: $isFocused, action: action
            )
            .focused($isFocused.focusState)
            .background {
                avatar()
                    .environment(\.artworkResolutionState, nativeArtwork)
                    .frame(width: diameter, height: diameter)
                    .hidden()
                    .accessibilityHidden(true)
            }
        } else {
            customAvatar
        }
        #else
        customAvatar
        #endif
    }

    private var customAvatar: some View {
        avatar()
            .frame(width: diameter, height: diameter)
            .plozzCardArtworkClip(Circle())
            .plozzFocusHalo(cornerRadius: diameter / 2, focusScale: focusScale, isFocused: isFocused)
    }
}
#endif
