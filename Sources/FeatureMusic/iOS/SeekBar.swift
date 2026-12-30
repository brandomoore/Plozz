// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
#if os(iOS)
import CoreModels
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct SeekBar: View {
    let elapsed: Double
    let duration: Double
    let trackID: String?
    let quality: PlaybackQuality?
    let onSeek: (Double) -> Void

    // MARK: Tunables
    private let restHeight: CGFloat = 10
    private let seekHeight: CGFloat = 20
    private let seekScale: CGFloat = 1.015
    private let restFillOpacity: CGFloat = 0.82
    private let restTrackOpacity: CGFloat = 0.30
    private let seekTrackOpacity: CGFloat = 0.42
    private let restLabelOpacity: CGFloat = 0.5
    private let seekLabelScale: CGFloat = 1.14
    private let labelSpacing: CGFloat = 10
    private let anim: Animation = .smooth(duration: 0.34)

    @State private var scrubbing = false
    @State private var scrubValue = 0.0
    @State private var settlingValue: Double?
    @State private var settleGeneration = 0

    private var current: Double {
        if scrubbing { return scrubValue }
        return settlingValue ?? elapsed
    }
    private var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(current / duration, 0), 1)
    }
    private var remaining: Double { max(duration - current, 0) }

    var body: some View {
        VStack(spacing: labelSpacing) {
            bar
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Playback position")
                .accessibilityValue("\(Int(current)) of \(Int(max(0, duration))) seconds")
                .accessibilityAdjustableAction { direction in
                    let step: Double = direction == .increment ? 10 : -10
                    onSeek(min(max(0, elapsed + step), duration))
                }
            labels
        }
        .onChange(of: elapsed) { _, newElapsed in
            guard let settlingValue,
                  abs(newElapsed - settlingValue) <= 1 else { return }
            settleGeneration &+= 1
            self.settlingValue = nil
        }
        .onChange(of: trackID) { _, _ in
            settleGeneration &+= 1
            settlingValue = nil
            scrubbing = false
        }
    }

    // MARK: Bar

    private var bar: some View {
        GeometryReader { geo in
            let h = scrubbing ? seekHeight : restHeight
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.primary.opacity(scrubbing ? seekTrackOpacity : restTrackOpacity))
                Capsule()
                    .fill(.primary.opacity(scrubbing ? 1 : restFillOpacity))
                    .frame(width: min(w, max(h, w * progress)))
            }
            .frame(width: w, height: h)
            .scaleEffect(scrubbing ? seekScale : 1)
            .frame(width: w, height: geo.size.height, alignment: .center)
            .overlay {
                Color.clear
                    .frame(height: 44)
                    .contentShape(Rectangle())
                    .gesture(seekGesture(width: w))
            }
            .animation(anim, value: scrubbing)
        }
        .frame(height: seekHeight)
    }

    private func seekGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !scrubbing {
                    settleGeneration &+= 1
                    settlingValue = nil
                    scrubbing = true
                    impact()
                }
                scrubValue = time(atX: value.location.x, width: width)
            }
            .onEnded { value in
                let target = time(atX: value.location.x, width: width)
                scrubValue = target
                settleGeneration &+= 1
                let generation = settleGeneration
                settlingValue = target
                onSeek(target)
                scrubbing = false
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard settleGeneration == generation else { return }
                    settlingValue = nil
                }
            }
    }

    private func time(atX x: CGFloat, width: CGFloat) -> Double {
        guard width > 0, duration > 0 else { return 0 }
        return min(max(x / width, 0), 1) * duration
    }

    // MARK: Labels

    private var labels: some View {
        HStack(spacing: 8) {
            timeLabel(Format.duration(current))
                .scaleEffect(scrubbing ? seekLabelScale : 1, anchor: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let quality {
                MusicFormatBadge(quality: quality)
            }
            timeLabel("\u{2212}" + Format.duration(remaining))
                .scaleEffect(scrubbing ? seekLabelScale : 1, anchor: .trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .animation(anim, value: scrubbing)
    }

    private func timeLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption.monospacedDigit())
            .fontWeight(scrubbing ? .semibold : .regular)
            .foregroundStyle(.primary.opacity(scrubbing ? 1 : restLabelOpacity))
            .lineLimit(1)
            .accessibilityHidden(true)
    }

    // MARK: Haptics

    private func impact() {
#if canImport(UIKit)
        let generator = UIImpactFeedbackGenerator(style: .soft)
        generator.impactOccurred(intensity: 0.7)
#endif
    }
}

#endif
