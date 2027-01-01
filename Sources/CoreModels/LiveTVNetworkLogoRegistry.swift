import Foundation

public final class LiveTVNetworkLogoRegistry: @unchecked Sendable {
    public static let shared = LiveTVNetworkLogoRegistry()

    private let lock = NSLock()
    private var variantsByDefaultURL: [URL: [URL]] = [:]

    public init() {}

    public func register(defaultURL: URL, variants: [URL]) {
        lock.withLock {
            var ordered = [defaultURL]
            for url in variants where !ordered.contains(url) { ordered.append(url) }
            variantsByDefaultURL[defaultURL] = ordered
        }
    }

    public func variants(for url: URL) -> [URL]? { lock.withLock { variantsByDefaultURL[url] } }

    public func removeAll() { lock.withLock { variantsByDefaultURL.removeAll() } }
}
