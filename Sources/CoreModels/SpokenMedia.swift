import Foundation

public enum SpokenPlaybackCommand: String, Sendable {
    case pause, resume, stop, next, previous, restart, skipForward, skipBack
    case shuffle, unshuffle, repeatOne, repeatAll, repeatOff, clearUpNext
    case lyrics, queue, nowPlaying, minimize
}

package enum SpokenMedia {
    package static func term(_ input: String) throws -> String {
        let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, term.utf8.count <= 512 else { throw AppError.notFound }
        return term
    }

    @MainActor
    package static func chooseMatch<Value>(_ matches: [Value],
                                           choose: (@MainActor ([String]) async throws -> String)?,
                                           label: (Value) -> String) async throws -> Value {
        guard let first = matches.first else { throw AppError.notFound }
        if matches.count == 1 { return first }
        let labels = matches.map(label)
        guard let choose, Set(labels).count == labels.count else { throw AppError.conflict }
        let selected = try await choose(labels)
        guard let index = labels.firstIndex(of: selected) else { throw AppError.cancelled }
        return matches[index]
    }
}
