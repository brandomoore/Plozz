import Foundation

public struct WebDAVRoot: Sendable, Equatable {
    public let origin: TransportOrigin
    public let path: String

    public init?(origin: TransportOrigin, rawPath: String) {
        guard let normalized = WebDAVPathPolicy.normalizedPath(rawPath) else { return nil }
        self.origin = origin
        self.path = normalized
    }

    init(origin: TransportOrigin, normalizedPath: String) {
        self.origin = origin
        self.path = normalizedPath
    }
}

public enum WebDAVPathPolicy {
    public static func normalizedPath(_ rawPath: String) -> String? {
        let withoutQuery = rawPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let withoutFragment = withoutQuery.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let raw = String(withoutFragment)

        let hadTrailingSlash = raw.count > 1 && raw.hasSuffix("/")
        let rawSegments = raw.split(separator: "/", omittingEmptySubsequences: true)

        var decodedSegments: [String] = []
        decodedSegments.reserveCapacity(rawSegments.count)
        for segment in rawSegments {
            guard let decoded = segment.removingPercentEncoding else { return nil }
            if decoded == "." { continue }
            if decoded == ".." { return nil } // traversal — reject, never resolve away.
            guard !decoded.contains("/"),
                  !decoded.contains("\\"),
                  !decoded.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
                return nil
            }
            decodedSegments.append(decoded)
        }

        let joined = "/" + decodedSegments.joined(separator: "/")
        if decodedSegments.isEmpty { return "/" }
        return hadTrailingSlash ? joined + "/" : joined
    }

    public static func isNormalizedDecodedPath(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        let hadTrailingSlash = path.count > 1 && path.hasSuffix("/")
        let segments = path.split(separator: "/", omittingEmptySubsequences: true)
        for segment in segments {
            let value = String(segment)
            guard value != ".",
                  value != "..",
                  !value.contains("\\"),
                  !value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
                return false
            }
        }
        let rebuilt = "/" + segments.joined(separator: "/") + (hadTrailingSlash ? "/" : "")
        return rebuilt == path
    }

    public static func resolve(href rawHref: String, root: WebDAVRoot, requestPath: String) throws -> String {  // l10n:content — throw-reason text is a developer diagnostic. Onboarding-probe callers (SFTPOnboardingProbe/FTPOnboardingProbe.classify) now log the raw reason via PlozzLog and show generic translated copy instead of displaying it — see PlozziOSAddSFTPShareView/PlozziOSAddFTPShareView/UnifiedAddShareModel.
        guard !rawHref.isEmpty else {
            throw TransportError.malformedMultistatus(reason: "response href is empty")
        }

        guard let base = root.origin.url(path: requestPath),
              let resolved = URL(string: rawHref, relativeTo: base)?.absoluteURL,
              let hrefOrigin = TransportOrigin(url: resolved),
              hrefOrigin == root.origin else {
            throw TransportError.pathEscapesRoot
        }
        guard let candidatePath = percentEncodedPath(of: resolved),
              let normalized = normalizedPath(candidatePath) else {
            throw TransportError.pathEscapesRoot
        }
        guard isWithinRoot(normalized, root: root.path) else {
            throw TransportError.pathEscapesRoot
        }
        return normalized
    }

    /// Foundation's `URL.path` can drop the trailing slash that distinguishes a WebDAV
    /// collection from a member.
    static func normalizedPath(of url: URL) -> String? {
        guard let encodedPath = percentEncodedPath(of: url) else { return nil }
        return normalizedPath(encodedPath)
    }

    private static func percentEncodedPath(of url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            return nil
        }
        return components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
    }

    public static func isWithinRoot(_ path: String, root rootPath: String) -> Bool {
        let trimmedRoot = rootPath.hasSuffix("/") && rootPath != "/" ? String(rootPath.dropLast()) : rootPath
        if trimmedRoot == "/" { return true }
        if path == trimmedRoot { return true }
        return path.hasPrefix(trimmedRoot + "/")
    }

    public static func isSelfEntry(resolvedPath: String, requestPath: String) -> Bool {
        func trimTrailingSlash(_ value: String) -> String {
            value.count > 1 && value.hasSuffix("/") ? String(value.dropLast()) : value
        }
        return trimTrailingSlash(resolvedPath) == trimTrailingSlash(requestPath)
    }
}
