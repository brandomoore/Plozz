#if os(tvOS)
#if DEBUG && (os(tvOS) || os(iOS))
import FeatureLiveTVCore
import SwiftUI
import UIKit

struct LiveTVGuideOpenObserver {
    var plateAppeared: @MainActor (LiveTVChannel, LiveTVGuideStationMarkRead) -> Void
    var programmeAppeared: @MainActor (LiveTVProgram) -> Void
}

private struct LiveTVGuideOpenObserverKey: EnvironmentKey {
    static let defaultValue: LiveTVGuideOpenObserver? = nil
}

extension EnvironmentValues {
    var liveTVGuideOpenObserver: LiveTVGuideOpenObserver? {
        get { self[LiveTVGuideOpenObserverKey.self] }
        set { self[LiveTVGuideOpenObserverKey.self] = newValue }
    }
}

struct LiveTVGuideViewportObserver {
    struct HostedCell {
        let channelID: String
        let cell: UICollectionViewCell
    }

    let didLayout: @MainActor (UICollectionView, Int, [HostedCell]) -> Void
}

private struct LiveTVGuideViewportObserverKey: EnvironmentKey {
    static let defaultValue: LiveTVGuideViewportObserver? = nil
}

extension EnvironmentValues {
    var liveTVGuideViewportObserver: LiveTVGuideViewportObserver? {
        get { self[LiveTVGuideViewportObserverKey.self] }
        set { self[LiveTVGuideViewportObserverKey.self] = newValue }
    }
}

private struct ObservesGuidePlate: ViewModifier {
    let channel: LiveTVChannel
    @Environment(\.liveTVGuideOpenObserver) private var observer
    @Environment(\.liveTVGuideStationMarks) private var stationMarks

    func body(content: Content) -> some View {
        content.onAppear { observer?.plateAppeared(channel, stationMarks.read(channel)) }
    }
}

private struct ObservesGuideProgramme: ViewModifier {
    let program: LiveTVProgram
    @Environment(\.liveTVGuideOpenObserver) private var observer

    func body(content: Content) -> some View {
        content.onAppear { observer?.programmeAppeared(program) }
    }
}

extension View {
    func observesGuidePlate(_ channel: LiveTVChannel) -> some View {
        modifier(ObservesGuidePlate(channel: channel))
    }

    func observesGuideProgramme(_ program: LiveTVProgram) -> some View {
        modifier(ObservesGuideProgramme(program: program))
    }
}
#endif
#endif
