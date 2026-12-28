import CoreModels
import CoreNetworking
import Foundation

extension JellyfinProvider {
    public func cinemaFeatureLibraryID(for itemID: String) async throws -> String? {
        guard Self.validCinemaID(itemID), Self.validCinemaID(session.userID) else { return nil }
        let views = Set(try await client.userViews(userID: session.userID).map(\.Id))
        return try await cinemaAncestor(of: itemID, views: views)
    }

    private func cinemaAncestor(of id: String, views: Set<String>) async throws -> String? {
        try Task.checkCancellation()
        let ancestors = try await client.ancestorIDs(of: id, userID: session.userID)
        let matches = views.intersection(ancestors)
        guard matches.count == 1, let library = matches.first, !library.isEmpty else { return nil }
        return library
    }

    public func cinemaPreviews(
        for item: MediaItem, trailerCount _: Int, requiresLibraryID: Bool
    ) async throws -> [CinemaPreview] {
        try Task.checkCancellation()
        guard item.kind == .movie || item.kind == .episode, !item.isExtra, !item.isTrailer,
              item.locallyValidatedPlayableSource, item.sourceAccountID == nil || item.sourceAccountID == accountID,
              item.selectedSourceAccountID == nil || item.selectedSourceAccountID == accountID,
              Self.validCinemaID(item.id), Self.validCinemaID(session.userID) else { return [] }

        let intros = try await client.cinemaIntros(userID: session.userID, id: item.id)
        try Task.checkCancellation()
        var clips: [(clip: MediaItem, parentID: String?)] = []
        for intro in intros {
            if intro.Id.caseInsensitiveCompare(item.id) == .orderedSame { break }
            guard Self.validCinemaID(intro.Id), intro.isLocalCinemaVideo else { continue }
            var clip = map(item: intro).taggingSource(accountID)
            clip.isExtra = true
            clip.allowsTitleBasedMetadataMatching = false
            let parent = intro.ParentId.flatMap { id in
                clip.isTrailer && id != clip.id && Self.validCinemaID(id) ? id : nil
            }
            clips.append((clip, parent))
        }

        PlozzLog.playback.debug("Cinema intros returned=\(intros.count) eligible=\(clips.count)")
        // ParentId can also identify a physical folder. Only an exact, readable
        // movie record can supply the trailer's actions, never the clip's title.
        let parentIDs = clips.compactMap(\.parentID).prefix(50)
        let movies: [MediaItem]
        do {
            movies = try await cinemaMovies(ids: Array(parentIDs), requiresLibraryID: requiresLibraryID)
        } catch AppError.notFound, AppError.invalidResponse, AppError.decoding {
            movies = []
        }
        try Task.checkCancellation()
        return clips.map { clip, parentID in
            // A viewer-visible virtual movie can identify a missing title for
            // requests, but it must never acquire a playable library target.
            let advertised = movies.first {
                $0.id == parentID && $0.kind == .movie && !$0.isExtra
                    && ($0.locallyValidatedPlayableSource || $0.requestTMDbID != nil)
            }
            return CinemaPreview(clip: clip, advertised: advertised?.taggingSource(accountID), isTrailer: clip.isTrailer)
        }
    }

    private func cinemaMovies(ids: [String], requiresLibraryID: Bool) async throws -> [MediaItem] {
        guard requiresLibraryID, !ids.isEmpty else { return try await libraryItems(ids: ids) }
        let records = try await client.libraryItems(userID: session.userID, ids: ids)
        let views = Set(try await client.userViews(userID: session.userID).map(\.Id))
        var movies: [MediaItem] = []
        for record in records where record.Type == "Movie" && ids.contains(record.Id) {
            try Task.checkCancellation()
            // ParentId may identify a physical folder rather than a user view.
            // Only a unique viewer-visible ancestor can grant library access.
            if let parent = record.ParentId, views.contains(parent) {
                movies.append(map(item: record).taggingLibrary(parent))
                continue
            }
            do {
                if let library = try await cinemaAncestor(of: record.Id, views: views) {
                    movies.append(map(item: record).taggingLibrary(library))
                }
            } catch AppError.notFound { continue }
        }
        return movies
    }

    static func validCinemaID(_ id: String) -> Bool {
        id.utf8.count <= 256 && id.contains(where: { $0.isLetter || ($0.isNumber && $0 != "0") }) && id.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
        }
    }
}

extension BaseItemDto {
    var isLocalCinemaVideo: Bool {
        guard `Type` == "Video" || `Type` == "Trailer",
              MediaType == nil || MediaType == "Video", IsFolder != true, IsPlaceHolder != true,
              PlayAccess == nil || PlayAccess == "Full", SourceType == nil || SourceType == "Library",
              LocationType == nil || LocationType == "FileSystem",
              MediaStreams?.isEmpty != false || MediaStreams?.contains(where: { $0.Type == "Video" }) == true,
              isLocalCinemaPath(Path), Container?.lowercased() != "strm" else { return false }
        // The intros projection can omit the inventory. PlaybackInfo negotiates
        // the clip on demand; never open a playback session just to build a list.
        guard let sources = MediaSources else { return true }
        if sources.isEmpty {
            // An empty projection is not a playback decision. Require positive
            // local evidence here and still check the negotiated source at play.
            return LocationType == "FileSystem" && MediaType == "Video"
        }
        return sources.allSatisfy(\.isLocalCinemaSource)
    }
}

extension MediaSourceInfo {
    var isLocalCinemaSource: Bool {
        IsRemote != true && IsInfiniteStream != true && RequiresOpening != true
            && (`Protocol` == nil || `Protocol` == "File")
            && isLocalCinemaPath(Path) && Container?.lowercased() != "strm"
            && (MediaStreams?.isEmpty != false || MediaStreams?.contains(where: { $0.Type == "Video" }) == true)
            && !(SupportsDirectPlay == false && SupportsDirectStream == false && SupportsTranscoding == false)
    }
}

private func isLocalCinemaPath(_ path: String?) -> Bool {
    guard let path else { return true }
    return !path.contains("://") && !path.lowercased().hasSuffix(".strm")
}
