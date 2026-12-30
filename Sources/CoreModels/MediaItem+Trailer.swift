import Foundation

public extension MediaItem {
    func markingAsTrailer() -> MediaItem {
        var copy = self
        copy.isTrailer = true
        copy.isExtra = true
        return copy
    }

    static let youTubeTrailerProviderKey = "YouTubeTrailer"

    var youTubeTrailerVideoID: String? {
        guard let id = providerIDs[Self.youTubeTrailerProviderKey], !id.isEmpty else { return nil }
        return id
    }

    var isYouTubeTrailer: Bool { youTubeTrailerVideoID != nil }

    var youTubeTrailerWatchURL: URL? {
        guard let id = youTubeTrailerVideoID,
              Self.youTubeVideoID(fromURL: id) == id else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/watch"
        components.queryItems = [URLQueryItem(name: "v", value: id)]
        return components.url
    }

    var youTubeTrailerAppURL: URL? {
        guard let watch = youTubeTrailerWatchURL,
              var components = URLComponents(url: watch, resolvingAgainstBaseURL: false) else { return nil }
        // tvOS needs the full YouTube watch URL with only the scheme changed;
        // youtube://watch?v= does not select the video.
        components.scheme = "youtube"
        return components.url
    }

    var trailerActionTitle: LocalizedStringResource {
        isYouTubeTrailer
            ? LocalizedStringResource("Watch on YouTube", comment: "Trailer action that leaves Plozz and opens the video on YouTube.")
            : LocalizedStringResource("Trailer")
    }

    var alternativeTrailerSearchSubject: MediaItem {
        let parent = parentTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = (parent?.isEmpty == false ? parent! : Self.strippingTrailerSuffix(from: title))
        return MediaItem(id: id, title: base, kind: .movie, productionYear: productionYear)
    }

    static func strippingTrailerSuffix(from title: String) -> String {  // l10n:content — `title` is a media title (provider content); the return value trims a punctuation/whitespace CharacterSet, not prose
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        for token in ["trailer", "teaser"] where lowered.hasSuffix(token) {
            let stripped = String(trimmed.dropLast(token.count))
            return stripped.trimmingCharacters(in: CharacterSet(charactersIn: " \t—–-:|·"))
        }
        return trimmed
    }

    static func youTubeTrailer(
        videoID: String,
        title: String,  // l10n:content — media title (MediaItem.title)
        parentTitle: String? = nil,
        runtime: TimeInterval? = nil,
        posterURL: URL? = nil
    ) -> MediaItem {
        MediaItem(
            id: videoID,
            title: title,
            kind: .video,
            isTrailer: true,
            parentTitle: parentTitle,
            runtime: runtime,
            posterURL: posterURL,
            providerIDs: [youTubeTrailerProviderKey: videoID]
        )
    }

    static func youTubeTrailer(
        fromURL urlString: String,
        title: String,  // l10n:content — media title (MediaItem.title)
        parentTitle: String? = nil,
        posterURL: URL? = nil
    ) -> MediaItem? {
        guard let videoID = youTubeVideoID(fromURL: urlString) else { return nil }
        return youTubeTrailer(videoID: videoID, title: title, parentTitle: parentTitle, posterURL: posterURL)
    }

    static func youTubeVideoID(fromURL urlString: String) -> String? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        func validID(_ candidate: Substring?) -> String? {
            guard let candidate else { return nil }
            let id = String(candidate)
            guard id.count == 11,
                  id.utf8.allSatisfy({
                      (65...90).contains($0) || (97...122).contains($0)
                          || (48...57).contains($0) || $0 == 95 || $0 == 45
                  })
            else { return nil }
            return id
        }

        if !trimmed.contains("/"), let bare = validID(Substring(trimmed)) {
            return bare
        }

        guard let components = URLComponents(string: trimmed) else { return nil }
        let host = (components.host ?? "").lowercased()

        if host == "youtu.be" || host.hasSuffix(".youtu.be") {
            let path = components.path.drop(while: { $0 == "/" })
            return validID(path.prefix(while: { $0 != "/" }))
        }

        guard host == "youtube.com" || host.hasSuffix(".youtube.com")
                || host == "youtube-nocookie.com" || host.hasSuffix(".youtube-nocookie.com") else {
            return nil
        }

        if let v = components.queryItems?.first(where: { $0.name == "v" })?.value {
            return validID(Substring(v))
        }

        let segments = components.path.split(separator: "/")
        if let marker = segments.firstIndex(where: { $0 == "embed" || $0 == "shorts" || $0 == "v" }),
           segments.index(after: marker) < segments.endIndex {
            return validID(segments[segments.index(after: marker)])
        }
        return nil
    }
}
