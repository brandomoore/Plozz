import Foundation

public struct WebDAVEntry: Hashable, Sendable {
    public let resolvedPath: String
    public let isCollection: Bool
    public let contentLength: Int64?
    public let lastModified: Date?
    public let etag: ETag?
    public let contentType: String?
}

public struct PropfindParseLimits: Sendable {
    public let maxResponseBytes: Int
    public let maxEntries: Int

    public init(maxResponseBytes: Int, maxEntries: Int) {
        self.maxResponseBytes = max(0, maxResponseBytes)
        self.maxEntries = max(0, maxEntries)
    }

    public static let `default` = PropfindParseLimits(maxResponseBytes: 8 * 1024 * 1024, maxEntries: 5_000)
}
