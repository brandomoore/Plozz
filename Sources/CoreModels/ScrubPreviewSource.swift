import Foundation

public enum ScrubPreviewResource: Hashable, Sendable {
    case publicURL(SecretFreeURLSource)
    case authenticatedHTTP(AuthenticatedHTTPPlaybackLocator)

    public var immediateURL: URL? {
        guard case .publicURL(let source) = self else { return nil }
        return source.url
    }
}

public enum ScrubPreviewSource: Hashable, Sendable {
    case tiled(TrickplayManifest)
    case plexBIF(resource: ScrubPreviewResource)

    public var isUsable: Bool {
        switch self {
        case .tiled(let manifest): return manifest.isUsable
        case .plexBIF: return true
        }
    }

    public var tiledManifest: TrickplayManifest? {
        if case .tiled(let manifest) = self { return manifest }
        return nil
    }

    public var plexBIFResource: ScrubPreviewResource? {
        if case .plexBIF(let resource) = self { return resource }
        return nil
    }
}
