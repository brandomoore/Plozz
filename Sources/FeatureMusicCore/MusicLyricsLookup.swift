import CoreModels
import Foundation

/// A timed result drives the player. Keep server text when no timed copy is available.
@MainActor
package enum MusicLyricsLookup {
    package static func resolve(
        track: MusicTrack,
        isCurrent: @MainActor () -> Bool,
        allowsFallback: @MainActor () -> Bool,
        server: @MainActor () async throws -> Lyrics?,
        fallback: @MainActor (_ artist: String) async -> (lyrics: Lyrics?, reachable: Bool)
    ) async throws -> Lyrics? {
        @MainActor func checkAccess() throws {
            try Task.checkCancellation()
            guard isCurrent() else { throw AppError.accessRestricted }
        }

        try checkAccess()
        var plain: Lyrics?
        var failure: (any Error)?
        do {
            let result = try await server()
            try checkAccess()
            if let result, !result.isEmpty {
                if result.isSynced { return result }
                plain = result
            }
        } catch {
            try checkAccess()
            let issue = error as? AppError
            if error is CancellationError || (error as? URLError)?.code == .cancelled || issue == .cancelled ||
                issue?.deniesLibraryAccess == true { throw error }
            if issue != .notFound { failure = error }
        }

        if allowsFallback(), let artist = track.artistName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !artist.isEmpty, !track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let result = await fallback(artist)
            try checkAccess()
            if allowsFallback() {
                if let lyrics = result.lyrics, !lyrics.isEmpty, lyrics.isSynced || plain == nil { return lyrics }
                if !result.reachable, plain == nil { throw AppError.serverUnreachable }
            }
        }
        if let failure { throw failure }
        return plain
    }
}
