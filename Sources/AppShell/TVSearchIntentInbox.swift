import Foundation
import Observation

/// tvOS may deliver dictated text before the signed-in scene is ready.
/// Keep only the latest submission in memory; never carry it to a different viewer.
@MainActor @Observable
public final class TVSearchIntentInbox {
    struct Submission: Identifiable {
        let id = UUID()
        let term: String
    }

    private(set) var pending: Submission?
    @ObservationIgnored private var profileID: String?

    public init() {}

    public func submit(_ input: String) {
        let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        pending = Submission(term: term)
    }

    func bind(to id: String) {
        if let profileID, profileID != id { pending = nil }
        profileID = id
    }

    func take(id: UUID, for profileID: String) -> String? {
        bind(to: profileID)
        guard let pending, pending.id == id else { return nil }
        self.pending = nil
        return pending.term
    }
}
