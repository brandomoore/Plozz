import CoreModels
import CoreUI
import SwiftUI

extension View {
    func playbackPresentation<Player: View>(
        playRequest: Binding<PlayRequest?>,
        resumePrompt: Binding<PlaybackResumeIntent?>,
        onResume: @escaping (PlaybackResumeIntent, TimeInterval) -> Void,
        @ViewBuilder player: @escaping (PlayRequest) -> Player
    ) -> some View {
        modifier(PlaybackPresentationHost(
            playRequest: playRequest, resumePrompt: resumePrompt,
            onResume: onResume, player: player
        ))
    }
}

private struct PlaybackPresentationHost<Player: View>: ViewModifier {
    @Binding var playRequest: PlayRequest?
    @Binding var resumePrompt: PlaybackResumeIntent?
    let onResume: (PlaybackResumeIntent, TimeInterval) -> Void
    let player: (PlayRequest) -> Player
    @State private var presentedRequest: PlayRequest?
    // Retained until UIKit's dismissal completes, including interactive dismissal.
    @State private var presentedTraceID: UUID?

    private struct Intent: Equatable {
        let traceID: UUID?
        let resumeID: UUID?
    }

    func body(content: Content) -> some View {
        let promptID = resumePrompt?.id
        content
            .fullScreenCover(item: $presentedRequest, onDismiss: didDismiss) { request in
                player(request).id(request.traceID)
            }
            .resumePrompt(request: Binding(
                get: { presentedTraceID == nil && resumePrompt?.isAuthorized == true ? resumePrompt : nil },
                set: { if resumePrompt?.id == promptID { resumePrompt = $0 } }
            ), mediaItem: \.item, onChoose: { intent, position in
                guard intent.isAuthorized, playRequest == nil,
                      resumePrompt == nil || resumePrompt?.id == intent.id else { return }
                onResume(intent, position)
            })
            .onChange(of: resumePrompt?.isAuthorized) { _, authorized in
                if authorized == false, resumePrompt?.id == promptID { resumePrompt = nil }
            }
            .onChange(of: Intent(traceID: playRequest?.traceID, resumeID: promptID), initial: true) {
                reconcile()
            }
    }

    private func reconcile() {
        if let presentedTraceID {
            if playRequest?.traceID != presentedTraceID || resumePrompt != nil {
                presentedRequest = nil
            }
            return
        }
        guard resumePrompt == nil, let playRequest else { return }
        presentedTraceID = playRequest.traceID
        presentedRequest = playRequest
    }

    private func didDismiss() {
        HandoffDiagnostics.emit("presentation DISMISSED trace=\(presentedTraceID.map { String($0.uuidString.prefix(8)) } ?? "none")")
        // A dismissed cover owns only its request, never a newer queued link.
        if playRequest?.traceID == presentedTraceID { playRequest = nil }
        presentedTraceID = nil
        reconcile()
    }
}
