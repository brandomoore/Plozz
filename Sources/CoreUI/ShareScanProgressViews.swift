#if canImport(SwiftUI)
import CoreModels
import SwiftUI

// MARK: - Progress bar

public struct ShareScanProgressBar: View {
    private let fraction: Double?
    private let height: CGFloat

    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    public init(fraction: Double?, height: CGFloat = 6) {
        self.fraction = fraction
        self.height = height
    }

    public var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(palette.fill)

                Capsule(style: .continuous)
                    .fill(fillGradient)
                    .frame(width: determinateWidth(in: width))
                    .opacity(fraction == nil ? 0 : 1)
                    .animation(.easeOut(duration: 0.35), value: fraction)

                Capsule(style: .continuous)
                    .fill(fillGradient)
                    .frame(width: width * 0.45)
                    .opacity(fraction == nil && reduceMotion ? 0.65 : 0)

                if fraction == nil && !reduceMotion && scenePhase == .active {
                    IndeterminateSweepCapsule(width: width, gradient: sweepGradient)
                }
            }
            .clipShape(Capsule(style: .continuous))
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    private var tint: Color { ThemePalette.brandBlue }

    private func determinateWidth(in width: CGFloat) -> CGFloat {
        guard let fraction else { return height }
        return max(height, width * CGFloat(min(max(fraction, 0), 1)))
    }

    private var fillGradient: LinearGradient {
        LinearGradient(
            colors: [tint, tint.opacity(0.62)],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private var sweepGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: tint.opacity(0.0), location: 0),
                .init(color: tint.opacity(0.9), location: 0.5),
                .init(color: tint.opacity(0.0), location: 1)
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

private struct IndeterminateSweepCapsule: View {
    let width: CGFloat
    let gradient: LinearGradient
    @State private var sweep = false

    var body: some View {
        Capsule(style: .continuous)
            .fill(gradient)
            .frame(width: width * 0.45)
            .offset(x: sweep ? width * 0.55 : -width * 0.45)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                    sweep = true
                }
            }
    }
}

// MARK: - Settings row

public struct ShareScanStatusRow: View {
    private let state: ShareScanState

    public init(state: ShareScanState) {
        self.state = state
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                displayName
                    .font(titleFont)
                    .plozzForeground(.primary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Text(
                    state.fraction ?? 0,
                    format: .percent.precision(.fractionLength(0))
                )
                    .font(valueFont)
                    .monospacedDigit()
                    .plozzForeground(.secondary)
                    .opacity(state.fraction == nil ? 0 : 1)
                    .accessibilityHidden(state.fraction == nil)
            }

            ShareScanProgressBar(fraction: state.fraction, height: barHeight)

            detailLine
                .font(detailFont)
                .monospacedDigit()
                .plozzForeground(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            displayName + Text(verbatim: ", ") + detailLine
        )
    }

    private var detailLine: Text {
        guard let phase = state.phase else { return Text(verbatim: "") }
        guard let progress = state.progressDetail else { return Text(phase) }
        return Text(phase)
            + Text(verbatim: " · ")
            + scanProgressDetailText(progress)
    }

    private var displayName: Text {
        state.name.isEmpty ? Text("Media library") : Text(verbatim: state.name)
    }

    #if os(tvOS)
    private var barHeight: CGFloat { 8 }
    private var titleFont: Font { .system(size: 30, weight: .semibold) }
    private var valueFont: Font { .system(size: 26, weight: .semibold) }
    private var detailFont: Font { .system(size: 24) }
    #else
    private var barHeight: CGFloat { 6 }
    private var titleFont: Font { .subheadline.weight(.semibold) }
    private var valueFont: Font { .subheadline.weight(.semibold) }
    private var detailFont: Font { .caption }
    #endif
}

// MARK: - Settings card

public struct ShareScanStatusCard: View {
    private let states: [ShareScanState]

    @Environment(\.themePalette) private var palette

    public init(states: [ShareScanState]) {
        self.states = states
    }

    public var body: some View {
        if states.isEmpty {
            EmptyView()
        } else {
            #if os(tvOS)
            VStack(alignment: .leading, spacing: 22) {
                Text(headerTitle)
                    .font(.system(size: 24, weight: .semibold))
                    .plozzForeground(.secondary)
                    .textCase(.uppercase)

                VStack(alignment: .leading, spacing: 24) {
                    ForEach(states) { state in
                        if state.id != states.first?.id {
                            Rectangle()
                                .fill(palette.separator)
                                .frame(height: 1)
                        }
                        ShareScanStatusRow(state: state)
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .plozzFocusableCard(cornerRadius: PlozzTheme.Metrics.mediumCardCornerRadius)
            #else
            SettingsSectionGroup(headerTitle) {
                ForEach(states) { state in
                    ShareScanStatusRow(state: state)
                        #if os(iOS)
                        .settingsRowInsets(horizontal: MobileSettingsMetrics.rowInset, vertical: MobileSettingsMetrics.rowVerticalInset)
                        #endif
                }
            } footer: {
                Text("Your libraries stay usable while this finishes — titles and artwork keep filling in.")
            }
            #endif
        }
    }

    private var headerTitle: LocalizedStringResource {
        "Updating \(states.count) libraries"
    }
}

public struct ShareScanStatusHeader: View {
    private let status: ShareScanStatusModel?
    private let shareIDs: Set<String>

    public init(status: ShareScanStatusModel?, shareIDs: Set<String>) {
        self.status = status
        self.shareIDs = shareIDs
    }

    public var body: some View {
        ShareScanStatusCard(states: states)
    }

    private var states: [ShareScanState] {
        guard let status, !shareIDs.isEmpty else { return [] }
        return status.busyStates(forShareIDs: shareIDs)
    }
}

// MARK: - Library page banner

public struct ShareScanProgressBanner: View {
    private let status: ShareScanStatusModel?
    private let shareID: String?

    public init(status: ShareScanStatusModel?, shareID: String?) {
        self.status = status
        self.shareID = shareID
    }

    public var body: some View {
        ZStack {
            if let state {
                ShareScanStatusRow(state: state)
                    .padding(rowInset)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .plozzFocusableCard(
                        cornerRadius: PlozzTheme.Metrics.mediumCardCornerRadius
                    )
            }
        }
        .transaction { transaction in
            transaction.animation = nil
        }
    }

    private var state: ShareScanState? {
        guard let shareID, let status,
              let state = status.state(forShareID: shareID),
              state.isBusy
        else { return nil }
        return state
    }

    #if os(tvOS)
    private var rowInset: CGFloat { 28 }
    #else
    private var rowInset: CGFloat { 16 }
    #endif
}
#endif
