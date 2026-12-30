import Foundation

public enum ArtworkImageVariant: String, Sendable, CaseIterable {
    case original
    case posterPreview
    case posterCard
    case landscapeCard
    case heroPreview
    case heroBackdrop
    case musicThumbnail
    case personHeadshot
    case serviceLogo

    public var maxPixelSize: Int? {
        switch self {
        case .original: return nil
        case .musicThumbnail: return 256
        case .serviceLogo: return 192
        case .personHeadshot: return 400
        case .posterPreview: return 320
        case .posterCard: return 960
        case .landscapeCard: return 1_200
        case .heroPreview: return 768
        case .heroBackdrop: return 2_000
        }
    }

    public func requestURL(for sourceURL: URL) -> URL {
        guard let maxPixelSize else { return sourceURL }
        if let jellyfin = resizedJellyfinURL(sourceURL, maxPixelSize: maxPixelSize) {
            return jellyfin
        }
        if let plex = resizedPlexURL(sourceURL, maxPixelSize: maxPixelSize) {
            return plex
        }
        if let tmdb = resizedTMDbURL(sourceURL, maxPixelSize: maxPixelSize) {
            return tmdb
        }
        return sourceURL
    }

    public func hasDistinctRequestURL(
        from other: ArtworkImageVariant,
        for sourceURL: URL
    ) -> Bool {
        requestURL(for: sourceURL) != other.requestURL(for: sourceURL)
    }

    public func cacheKey(for url: URL) -> String {
        "\(rawValue)|\(url.absoluteString)"
    }

    private func resizedJellyfinURL(_ url: URL, maxPixelSize: Int) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.path.localizedCaseInsensitiveContains("/images/"),
              var queryItems = components.queryItems,
              let index = queryItems.firstIndex(where: { $0.name.lowercased() == "maxwidth" }),
              let value = queryItems[index].value,
              let currentWidth = Int(value),
              currentWidth > maxPixelSize
        else {
            return nil
        }
        queryItems[index].value = String(maxPixelSize)
        components.queryItems = queryItems
        return components.url
    }

    private func resizedPlexURL(_ url: URL, maxPixelSize: Int) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.path.hasSuffix("/photo/:/transcode"),
              var queryItems = components.percentEncodedQueryItems,
              let widthIndex = queryItems.firstIndex(where: { $0.name == "width" }),
              let widthValue = queryItems[widthIndex].value,
              let currentWidth = Int(widthValue),
              currentWidth > 0
        else {
            return nil
        }

        func set(_ name: String, _ value: Int) {
            if let index = queryItems.firstIndex(where: { $0.name == name }) {
                queryItems[index].value = String(value)
            } else {
                queryItems.append(URLQueryItem(name: name, value: String(value)))
            }
        }
        let currentHeight = queryItems.first(where: { $0.name == "height" })?.value.flatMap(Int.init)
        set("width", min(currentWidth, maxPixelSize))
        set("height", min(max(1, currentHeight ?? maxPixelSize), maxPixelSize))
        // Plex minSize=1 fills the box, so a landscape image can exceed the requested width
        // when the box is portrait.
        set("minSize", 0)
        set("upscale", 0)
        components.percentEncodedQueryItems = queryItems
        return components.url
    }

    private func resizedTMDbURL(_ url: URL, maxPixelSize: Int) -> URL? {
        guard url.host?.lowercased() == "image.tmdb.org" else { return nil }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        guard var pathParts = components?.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init),
              pathParts.count >= 4,
              pathParts[0] == "t",
              pathParts[1] == "p"
        else {
            return nil
        }

        let currentSize = pathParts[2]
        let currentWidth = currentSize.first == "w" ? Int(currentSize.dropFirst()) : nil
        let widths = [92, 154, 185, 342, 500, 780, 1_280]
        guard let requestedWidth = widths.first(where: { $0 >= maxPixelSize }),
              currentSize == "original" || (currentWidth.map { $0 > requestedWidth } ?? false)
        else {
            return nil
        }

        pathParts[2] = "w\(requestedWidth)"
        components?.path = "/" + pathParts.joined(separator: "/")
        return components?.url
    }
}
