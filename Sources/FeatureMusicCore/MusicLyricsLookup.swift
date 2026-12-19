import CoreModels
import Foundation

@MainActor
package enum MusicLyricsLookup {
    package enum Policy {
        /// The Mac setting promises not to send metadata when the server has timed lyrics.
        case serverFirst
        /// The mobile and TV players can only display timed lyrics.
        case parallelSynced(allowTitleOnlyFallback: Bool)
    }

    package struct Resolution: Sendable {
        package let lyrics: Lyrics?
        package let isAuthoritative: Bool
    }

    private enum Event: Sendable {
        case server(Result<Lyrics?, any Error>)
        case online(Lyrics?, reachable: Bool)
        case deadline
        case interrupted(any Error)
    }

    package static func resolve(
        track: MusicTrack,
        policy: Policy,
        isCurrent: @escaping @MainActor () -> Bool,
        allowsFallback: @escaping @MainActor () -> Bool,
        server: @escaping @MainActor () async throws -> Lyrics?,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        fallback: @escaping @MainActor (_ artist: String, _ allowTitleOnlyFallback: Bool) async -> (lyrics: Lyrics?, reachable: Bool)
    ) async throws -> Resolution {
        @MainActor func checkAccess() throws {
            try Task.checkCancellation()
            guard isCurrent() else { throw AppError.accessRestricted }
        }

        try checkAccess()
        let artist = track.artistName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasQuery = !artist.isEmpty && !track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var permitted = allowsFallback()
        let serverFirst: Bool
        let fullLookup: Bool
        switch policy {
        case .serverFirst:
            serverFirst = true
            fullLookup = true
        case .parallelSynced(let allowTitleOnlyFallback):
            serverFirst = false
            fullLookup = allowTitleOnlyFallback
        }

        // A task group would still wait for an uncooperative losing request on exit.
        // Own the requests here so late responses cannot publish after cancellation.
        let (events, output) = AsyncStream<Event>.makeStream()
        let serverTask = Task { @MainActor in
            do {
                try checkAccess()
                let lyrics = try await server()
                output.yield(.server(.success(lyrics)))
            } catch {
                output.yield(.server(.failure(error)))
            }
        }

        @MainActor func startFallback() -> Task<Void, Never>? {
            guard permitted, hasQuery else { return nil }
            return Task { @MainActor in
                guard !Task.isCancelled else { return }
                guard isCurrent() else {
                    output.yield(.interrupted(AppError.accessRestricted))
                    return
                }
                guard allowsFallback() else {
                    output.yield(.online(nil, reachable: false))
                    return
                }
                let result = await fallback(artist, fullLookup)
                output.yield(.online(result.lyrics, reachable: result.reachable))
            }
        }

        var onlineTask = serverFirst ? nil : startFallback()
        var deadline: Task<Void, Never>?
        defer {
            output.finish()
            serverTask.cancel()
            onlineTask?.cancel()
            deadline?.cancel()
        }

        var serverFinished = false
        var serverText: Lyrics?
        var failure: (any Error)?
        var online: Lyrics?
        var onlineReachable: Bool?
        collect: for await event in events {
            try checkAccess()
            permitted = permitted && allowsFallback()
            switch event {
            case .server(let result):
                serverFinished = true
                switch result {
                case .success(let lyrics):
                    if let lyrics, !lyrics.isEmpty {
                        if lyrics.isSynced { return Resolution(lyrics: lyrics, isAuthoritative: true) }
                        if serverFirst { serverText = lyrics }
                    }
                case .failure(let error):
                    let issue = error as? AppError
                    if error is CancellationError || (error as? URLError)?.code == .cancelled ||
                        issue == .cancelled || issue?.deniesLibraryAccess == true { throw error }
                    if issue != .notFound { failure = error }
                }
                if serverFirst { onlineTask = startFallback() }
            case .online(let lyrics, let reachable):
                onlineReachable = reachable
                if let lyrics, !lyrics.isEmpty, permitted {
                    online = lyrics
                    if lyrics.isSynced, !serverFinished {
                        // Start the grace period only once we have a usable alternative.
                        deadline = Task { @MainActor in
                            do {
                                try await sleep(.milliseconds(300))
                                output.yield(.deadline)
                            } catch {
                                output.yield(.interrupted(error))
                            }
                        }
                    }
                }
            case .deadline:
                if permitted { break collect }
            case .interrupted(let error):
                throw error
            }
            if serverFinished && (onlineTask == nil || onlineReachable != nil || !permitted) { break }
        }
        try checkAccess()
        if permitted, let online, online.isSynced { return Resolution(lyrics: online, isAuthoritative: true) }
        if let serverText { return Resolution(lyrics: serverText, isAuthoritative: true) }
        if serverFirst, permitted, let online { return Resolution(lyrics: online, isAuthoritative: true) }
        if permitted, onlineReachable == false { throw AppError.serverUnreachable }
        if let failure { throw failure }
        let authoritative = LyricsNegativeAuthority.isAuthoritative(
            serverReachable: serverFinished,
            lrclibSkippedForMissingArtist: !hasQuery,
            lrclibSkippedForDisabled: !permitted,
            lrclibAvailable: permitted && hasQuery,
            lrclibReachable: onlineReachable == true,
            allowedTitleOnlyFallback: fullLookup,
            hasUsableDuration: (track.duration ?? 0) > 0
        )
        return Resolution(lyrics: nil, isAuthoritative: authoritative)
    }
}

/// An incomplete negative must not suppress a later full lookup or reset the refresh debounce.
package enum LyricsNegativeAuthority {
    package static func isAuthoritative(
        serverReachable: Bool,
        lrclibSkippedForMissingArtist: Bool,
        lrclibSkippedForDisabled: Bool,
        lrclibAvailable: Bool,
        lrclibReachable: Bool,
        allowedTitleOnlyFallback: Bool,
        hasUsableDuration: Bool
    ) -> Bool {
        guard serverReachable, !lrclibSkippedForMissingArtist, !lrclibSkippedForDisabled else { return false }
        if lrclibAvailable {
            guard lrclibReachable, allowedTitleOnlyFallback || !hasUsableDuration else { return false }
        }
        return true
    }
}
