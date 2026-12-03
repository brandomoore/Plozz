import CoreModels
import SwiftUI
@testable import AppShell

@MainActor
struct DeepLinkResumeFixture: View {
    @State private var playRequest: PlayRequest?
    @State private var resumePrompt: PlaybackResumeIntent?
    @State private var started = false

    var body: some View {
        Button {
            playFirst()
        } label: {
            Text(verbatim: "Play first")
        }
        .accessibilityIdentifier("deep-link-play-first")
        .playbackPresentation(
            playRequest: $playRequest,
            resumePrompt: $resumePrompt,
            onResume: { intent, position in
                resumePrompt = nil
                playRequest = intent.request(at: position)
            }
        ) { request in
            VStack {
                Text(verbatim: "\(request.item.id):\(Int(request.startPosition))" +
                    (request.linkAuthorization == nil ? "" : ":\(request.item.selectedVersionID ?? "missing")"))
                    .accessibilityIdentifier("deep-link-playing")
                Button(action: sendResumedTitle) {
                    Text(verbatim: "Send resumed title")
                }
                .accessibilityIdentifier("deep-link-send-resumed")
            }
        }
        .task {
            guard !started else { return }
            started = true
            playFirst()
        }
    }

    private func sendResumedTitle() {
        var item = MediaItem(id: "resumed", title: "Resumed movie", kind: .movie)
        item.resumePosition = 3
        let intent: PlaybackResumeIntent
        if ProcessInfo.processInfo.arguments.contains("--linked-file") {
            item = item.taggingSource("fixture")
            item.selectedVersionID = "file-two"
            item.explicitSourceSelection = true
            item.explicitVersionSelection = true
            intent = PlaybackResumeIntent(item, linkAuthorization: { true })
        } else {
            intent = PlaybackResumeIntent(item)
        }
        intent.present(settings: PlaybackSettings(askBeforeResuming: true),
                       playRequest: $playRequest, resumePrompt: $resumePrompt)
    }

    private func playFirst() {
        resumePrompt = nil
        playRequest = PlayRequest(
            item: MediaItem(id: "first", title: "First movie", kind: .movie),
            startPosition: 0
        )
    }
}
