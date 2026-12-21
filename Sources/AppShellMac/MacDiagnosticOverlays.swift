#if os(macOS)
import Combine
import CoreModels
import EnginePlozzigenMac
import SharedRendering
import SwiftUI

private extension MacSession {
    var diagnosticControls: DiagnosticsSettingsModel? {
        guard let viewer, viewer.profileID == profileID, activeProfile?.isKids == false,
              canManageProfiles else { return nil }
        return viewer.diagnostics
    }
}

struct MacDiagnosticControls: View {
    @Environment(MacSession.self) private var session

    var body: some View {
        if let model = session.diagnosticControls {
            @Bindable var diagnostics = model
            Toggle("Playback Diagnostics Overlay", isOn: $diagnostics.settings.isEnabled)
                .macSetting("mac-playback-diagnostics-overlay")
            Toggle("Home Performance Overlay", isOn: $diagnostics.settings.homePerformanceOverlayEnabled)
                .macSetting("mac-home-performance-overlay")
        }
    }
}

struct MacHomeDiagnostics: View {
    @Environment(MacSession.self) private var session
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if phase == .active, let model = session.diagnosticControls, model.settings.homePerformanceOverlayEnabled,
           !session.busy, !session.importing, !session.choosingServer, session.cinema.player == nil,
           session.player?.isMusic != false, session.musicPanel == nil {
            MacHomeMetrics()
                .id(ObjectIdentifier(model))
        }
    }
}

private struct MacHomeMetrics: View {
    @State private var pacing: MacHomePacing.Sample?

    var body: some View {
        MacDiagnosticPanel {
            if let pacing {
                Text("Display link: \(pacing.fps, format: .number.precision(.fractionLength(1))) fps")
                Text("Late callbacks: \(pacing.lateCallbacks, format: .number)")
                Text("Longest gap: \(pacing.worstMilliseconds, format: .number.precision(.fractionLength(1))) ms")
            } else {
                Text("Gathering metrics…")
            }
            if let level = PlaybackDiagnostics.ThermalLevel(rawValue: ProcessInfo.processInfo.thermalState.rawValue) {
                Text("Thermal: \(Text(level.displayName))")
            }
        }
        .background { MacHomeDisplayLink(sample: $pacing) }
        .allowsHitTesting(false)
    }
}

struct MacPlaybackDiagnostics: View {
    let player: MacPlayer
    @Environment(MacSession.self) private var session
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if phase == .active, let model = session.diagnosticControls, model.settings.isEnabled,
           player === session.player, player.canShowDiagnostics {
            MacPlaybackMetrics(samples: player.diagnosticSnapshots)
                .id(ObjectIdentifier(model))
                .padding(.top, 56) // Clear the player header even as the controls auto-hide.
        }
    }
}

struct MacPlaybackMetrics: View {
    let samples: AnyPublisher<PlaybackDiagnostics, Never>
    @State private var latest: PlaybackDiagnostics?

    var body: some View {
        MacDiagnosticPanel {
            if let latest {
                HStack {
                    if let provider = latest.sourceProvider { Text(verbatim: provider.displayName) }
                    Text(latest.mode.displayName)
                    Text(verbatim: PlaybackDiagnostics.formatTimecode(latest.positionSeconds))
                }.fontWeight(.semibold)
                Text("Video: \(latest.videoLineText)")
                if latest.audioCodec != nil { Text("Audio: \(latest.audioLineText)") }
                if latest.indicatedBitrate != nil {
                    Text("Declared bitrate: \(latest.indicatedBitrateText)")
                } else {
                    Text("Media bitrate: \(PlaybackDiagnostics.formatBitrate(latest.engineStatistics?.recentBitrate))")
                }
                Text("Buffer: \(PlaybackDiagnostics.formatBuffer(latest.bufferedSecondsAhead ?? latest.engineBufferedSecondsAhead))")
                if let cache = PlaybackDiagnostics.formatBytes(latest.engineStatistics?.cachedBytes) {
                    Text("Cache: \(cache)")
                }
                if latest.observedFps != nil { Text("Rendered: \(latest.observedFpsText)") }
                if latest.droppedVideoFrames != nil { Text("Dropped frames: \(latest.droppedFramesText)") }
            } else {
                Text("Gathering metrics…")
            }
        }
        .onReceive(samples) { latest = $0 }
    }
}

private struct MacDiagnosticPanel<Metrics: View>: View {
    @ViewBuilder let metrics: Metrics
    @Environment(\.macReduceTransparency) private var opaque

    var body: some View {
        VStack(alignment: .leading) {
            metrics
            if let memory = PlaybackDiagnostics.formatBytes(PlaybackInstrumentation.memoryFootprintBytes()) {
                Text("Memory: \(memory)")
            }
        }
        .font(.callout.monospacedDigit())
        .foregroundStyle(.white)
        .padding(CardGeometry.inset)
        .background(.black.opacity(opaque ? 1 : 0.8), in: CardGeometry.content)
        .padding()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
