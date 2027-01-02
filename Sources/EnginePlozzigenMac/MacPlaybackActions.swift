#if os(macOS)
import AetherEngine
import Combine
import CoreModels
import CoreNetworking
import SwiftUI

package struct MacNextVideo {
    let label: LocalizedStringResource
    let play: @MainActor () -> Void

    package init(label: LocalizedStringResource, play: @escaping @MainActor () -> Void) {
        self.label = label
        self.play = play
    }
}

struct MacPlaybackActions: View {
    let player: MacPlayer
    @Binding var upNextHeight: CGFloat
    @State private var marker: MediaSegment?
    @State private var deadline: TimeInterval?
    @State private var skipped: MediaSegment?
    @State private var nearEnd = false
    @State private var dismissed = false
    @State private var next: MacNextVideo?

    var body: some View {
        VStack(alignment: .trailing) {
            if let marker {
                HStack {
                    if deadline != nil {
                        Button("Cancel automatic skip") { deadline = nil }
                    }
                    Button { skip(marker) } label: { Text(marker.kind.skipActionLabel) }
                }
            }
            if nearEnd, !dismissed, let next {
                HStack {
                    Button(action: next.play) { Label { Text(next.label) } icon: { Image(systemName: "forward.end.fill") } }
                        .accessibilityIdentifier("play-up-next")
                    Button { dismissed = true } label: { Label("Dismiss", systemImage: "xmark") }
                        .labelStyle(.iconOnly)
                }
                .disabled(!player.canChangeStream)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { upNextHeight = $0 }
                .onDisappear { upNextHeight = 0 }
            }
        }
        .controlSize(.large)
        .modifier(MacPlayerRollover())
        .onReceive(player.engine.clock.$sourceTime, perform: update)
        .task(id: nearEnd && !dismissed) {
            next = nil
            guard nearEnd, !dismissed, let resolve = player.upNext else { return }
            do {
                let result = try await resolve()
                try Task.checkCancellation()
                next = result
            } catch {
                if !Task.isCancelled { PlozzLog.playback.error("Couldn’t load the next video.") }
            }
        }
    }

    private func skip(_ segment: MediaSegment) {
        guard player.seek(segment.end) != nil else { return }
        skipped = segment
        marker = nil
        deadline = nil
    }

    private func update(_ position: TimeInterval) {
        guard player.pendingPosition == nil, !player.scrubbing, position.isFinite else { return }
        let settings = player.panelSettings
        let credits = player.segments.last { $0.kind == .credits }
        let duration = player.engine.duration
        let shouldOffer = settings.showUpNextCard && player.upNext != nil &&
            duration.isFinite && position > 0 && position < duration &&
            (duration - position <= Double(settings.upNextLeadSeconds) || credits.map { position >= $0.start } == true)
        if nearEnd != shouldOffer { nearEnd = shouldOffer }
        if let skipped, !skipped.contains(position) { self.skipped = nil }
        let modes = settings.skipMarkerModes(for: player.category)
        let current = player.segments.activeSkippable(at: position)
        if marker != nil, marker != current { marker = nil; deadline = nil }
        guard let current, current != skipped else { return }
        let landing = player.lastSeekTarget.flatMap { current.contains($0) ? $0 : nil }
        if let landing {
            if deadline != nil { deadline = nil }
            if landing - current.start > MediaSegment.seekGraceWindow {
                if marker != nil { marker = nil }
                return
            }
        }
        switch SkipPresentationDecision.action(
            skipMode: modes.mode(for: current.kind), wasSeekEntered: landing != nil, presentingButton: marker != nil,
            focusIsSurface: player.panel == nil, isScrubbing: !player.playing || player.panel != nil,
            autoDelayDeadlineReached: deadline.map { position >= $0 } ?? false
        ) {
        case .autoInstant, .fireAutoDelay: skip(current)
        case .beginAutoDelay:
            marker = current
            deadline = position + modes.delay(for: current.kind)
        case .presentManual: marker = current
        case .tearDownIfPresenting: marker = nil; deadline = nil
        case .none: break
        }
    }
}
#endif
