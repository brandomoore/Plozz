// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
#if os(iOS)
import SwiftUI
import CoreModels
import CoreUI

struct PlayerLyricsPanel<Card: View>: View {
    var controller: LyricsController
    var lyricsP: CGFloat
    var bodyP: CGFloat
    var bodyRise: CGFloat = 0
    var chromeReclaim: CGFloat = 0
    var cardReserve: CGFloat
    var cardInset: CGFloat
    var bodyOpacity: Double = 1
    var immersive: Bool
    var onInteract: () -> Void
    var onSeekToLine: (Int) -> Void
    @ViewBuilder var card: () -> Card

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showLoadingChrome = false
    @State private var appeared = false

    private static var loadingChromeDelay: Duration { .milliseconds(500) }

    // MARK: Tunables

    private let focusAnchor: CGFloat = 0.34
    private let lineSpacing: CGFloat = 26
    private let lineFontSize: CGFloat = 29

    var body: some View {
        GeometryReader { geo in
            let restingHeight = max(0, geo.size.height - cardReserve)
            let grown = restingHeight + (immersive ? chromeReclaim : 0)
            VStack(spacing: 0) {
                card()
                    .padding(.horizontal, cardInset)
                column(restingHeight: restingHeight, visibleHeight: grown)
                    .modifier(LyricsBodyRise(progress: bodyP, distance: bodyRise))
                    .modifier(LyricsBodyFade(progress: bodyP))
                    .opacity(bodyOpacity)
            }
            .frame(height: cardReserve + grown, alignment: .top)
            .opacity(lyricsP)
            .clipped()
            .background {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { onInteract() }
            }
            .onAppear { controller.setVisible(true) }
            .onDisappear { controller.setVisible(false) }
        }
        .task(id: controller.state.isResolving) {
            guard controller.state.isResolving else {
                showLoadingChrome = false
                return
            }
            showLoadingChrome = false
            try? await Task.sleep(for: Self.loadingChromeDelay)
            guard !Task.isCancelled else { return }
            showLoadingChrome = true
        }
    }

    // MARK: Column

    @ViewBuilder
    private func column(restingHeight: CGFloat, visibleHeight: CGFloat) -> some View {
        switch controller.state {
        case .idle, .loading, .silent:
            placeholder {
                if showLoadingChrome {
                    VStack(spacing: 14) {
                        ProgressView()
                        Text("Searching for lyrics…")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: showLoadingChrome)

        case .unavailable:
            placeholder {
                VStack(spacing: 8) {
                    AppIcon.lyrics.styled(size: 30)
                        .foregroundStyle(.tertiary)
                    Text("No lyrics found")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
            }

        case let .loaded(lyrics):
            lines(lyrics, restingHeight: restingHeight, visibleHeight: visibleHeight)
        }
    }

    private func placeholder<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack {
            Spacer(minLength: 0)
            content()
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func lines(_ lyrics: Lyrics, restingHeight: CGFloat, visibleHeight: CGFloat) -> some View {
        let active = controller.activeIndex
        let focus = focusIndex(in: lyrics, active: active)
        let advance: Animation = reduceMotion
            ? .linear(duration: 0.01)
            : LyricLineAppearance.advance

        let focusOffset = restingHeight * focusAnchor
        let leadPad = max(0, focusOffset - lineFontSize)
        let tailPad = max(0, restingHeight + chromeReclaim - focusOffset)
        // scrollTo interprets its anchor as a fraction of the visible height. Recompute
        // that fraction to keep the sung line at the same offset when the controls
        // disappear.
        let anchorY = visibleHeight > 0 ? min(1, focusOffset / visibleHeight) : focusAnchor

        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: lineSpacing) {
                    Color.clear.frame(height: leadPad)
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                        lineView(line, index: index, active: active, isSynced: lyrics.isSynced)
                            .id(index)
                            .animation(advance, value: active)
                    }
                    if let source = lyrics.source {
                        Text(source.displayName)
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 12)
                    }
                    Color.clear.frame(height: tailPad)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, cardInset)
            }
            .scrollClipDisabled()
            // An overlay that catches taps between lines also intercepts scrolling,
            // which is the only way to advance unsynced lyrics.
            .simultaneousGesture(TapGesture().onEnded { onInteract() })
            .mask(edgeFade)
            .opacity(appeared ? 1 : 0)
            .onChange(of: active) { _, newIndex in
                guard let newIndex else { return }
                withAnimation(advance) { proxy.scrollTo(newIndex, anchor: .init(x: 0, y: anchorY)) }
            }
            .onAppear {
                proxy.scrollTo(focus, anchor: .init(x: 0, y: anchorY))
                withAnimation(.easeOut(duration: 0.45)) { appeared = true }
            }
        }
    }

    @ViewBuilder
    private func lineView(_ line: LyricLine, index: Int, active: Int?, isSynced: Bool) -> some View {
        let appearance = LyricLineAppearance(index: index, active: active)
        Text(line.text.isEmpty ? " " : line.text)
            .font(.system(size: lineFontSize, weight: .bold))
            .foregroundStyle(.primary)
            .opacity(appearance.opacity)
            .blur(radius: appearance.blur)
            .scaleEffect(appearance.scale, anchor: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                if immersive || !isSynced {
                    onInteract()
                } else {
                    onSeekToLine(index)
                }
            }
    }

    private func focusIndex(in lyrics: Lyrics, active: Int?) -> Int {
        if let active { return active }
        guard lyrics.isSynced else { return 0 }
        let now = controller.estimatedElapsed
        return lyrics.lines.firstIndex { ($0.start ?? .infinity) > now } ?? 0
    }

    private var edgeFade: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 56)
            Rectangle().fill(Color.black)
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 72)
        }
    }
}

// MARK: - Entrance modifiers

private struct LyricsBodyRise: ViewModifier, Animatable {
    var progress: CGFloat
    var distance: CGFloat
    var start: CGFloat = 0.4
    var ease: CGFloat = 2.2

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let span = max(0.0001, 1 - start)
        let t = min(1, max(0, (progress - start) / span))
        let remaining = CGFloat(pow(Double(1 - t), Double(ease)))
        return content.offset(y: remaining * distance)
    }
}

private struct LyricsBodyFade: ViewModifier, Animatable {
    var progress: CGFloat
    var start: CGFloat = 0.4

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let span = max(0.0001, 1 - start)
        return content.opacity(Double(min(1, max(0, (progress - start) / span))))
    }
}

#endif
