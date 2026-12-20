#if os(macOS)
import Foundation
import Observation
import SwiftUI

@MainActor @Observable
final class MacResumeChoice {
    struct Prompt: Identifiable {
        let id: UUID
        let position: TimeInterval
    }

    private(set) var prompt: Prompt?
    @ObservationIgnored private var answer: CheckedContinuation<Bool, Error>?

    func startOver(at position: TimeInterval) async throws -> Bool {
        guard answer == nil else { throw CancellationError() }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                answer = continuation
                prompt = Prompt(id: id, position: position)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.choose(nil, id: id) }
        }
    }

    func choose(_ restart: Bool?, id: UUID) {
        guard prompt?.id == id, let answer else { return }
        prompt = nil
        self.answer = nil
        if let restart { answer.resume(returning: restart) }
        else { answer.resume(throwing: CancellationError()) }
    }
}

struct MacResumePrompt: ViewModifier {
    let choice: MacResumeChoice

    func body(content: Content) -> some View {
        let prompt = choice.prompt
        content.alert("Resume playback?", isPresented: Binding(
            get: { choice.prompt != nil },
            set: { if !$0, let prompt { choice.choose(nil, id: prompt.id) } }
        ), presenting: prompt) { prompt in
            Button("Resume") { choice.choose(false, id: prompt.id) }
            Button("Start Over") { choice.choose(true, id: prompt.id) }
            Button("Cancel", role: .cancel) { choice.choose(nil, id: prompt.id) }
        } message: { prompt in
            Text("Resume at \(Duration.seconds(prompt.position).formatted(.time(pattern: .hourMinuteSecond))) or start over.")
        }
    }
}
#endif
