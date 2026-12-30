#if canImport(SwiftUI)
import SwiftUI

public enum MediaDownloadBadgeState: Equatable, Sendable {
    case completed
    case inProgress(fraction: Double?)
    case paused(fraction: Double?)
    case failed
}

public struct MediaDownloadBadge: View {
    public static let completedSystemImage = "arrow.down.circle.fill"

    private let state: MediaDownloadBadgeState
    private let size: CGFloat

    public init(state: MediaDownloadBadgeState, size: CGFloat) {
        self.state = state
        self.size = size
    }

    public var body: some View {
        content
            .frame(width: size, height: size)
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .completed:
            Image(systemName: Self.completedSystemImage)
                .font(.system(size: size))
                .foregroundStyle(.white.opacity(0.85))
                .accessibilityLabel("Downloaded")
        case .inProgress(let fraction):
            progress(fraction: fraction)
                .accessibilityLabel("Downloading")
        case .paused(let fraction):
            progress(fraction: fraction, dimmed: true)
                .accessibilityLabel("Download paused")
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: size))
                .foregroundStyle(.orange)
                .accessibilityLabel("Download failed")
        }
    }

    @ViewBuilder
    private func progress(fraction: Double?, dimmed: Bool = false) -> some View {
        if let fraction {
            ring(fraction: fraction, dimmed: dimmed)
        } else if dimmed {
            Image(systemName: "pause.circle.fill")
                .font(.system(size: size))
                .foregroundStyle(.white.opacity(0.6))
        } else {
            ProgressView()
                .controlSize(size >= 24 ? .regular : .small)
                .tint(.white)
        }
    }

    private func ring(fraction: Double, dimmed: Bool = false) -> some View {
        let diameter = size * 0.86
        let lineWidth = max(size * 0.18, 2)
        return ZStack {
            Circle()
                .stroke(Color.white.opacity(0.28), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.02, fraction))
                .stroke(
                    Color.white.opacity(dimmed ? 0.5 : 1),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.25), value: fraction)
        }
        .frame(width: diameter, height: diameter)
    }
}
#endif
