import AetherEngine
import CoreModels
import CoreNetworking
import Foundation

/// Fetches the start of one file before Play, using the address Play will open.
///
/// The download belongs to this object rather than to a page. Pressing Play ends
/// the page's own work, and the engine can take over a download still in progress.
/// Only the latest title is kept, so browsing never holds more than one opening.
@MainActor
public final class PlaybackFileWarmer {
    public static let shared = PlaybackFileWarmer()

    private let fetch: @Sendable (URL) async -> Void
    private let isWarm: (URL) -> Bool
    private let clear: () -> Void
    private var generation = UUID()
    private var current: (id: UUID, url: URL, task: Task<Void, Never>)?

    public convenience init() {
        self.init(
            fetch: { url in
                let report = await AetherEngine.prewarm(url: url)
                PlozzLog.playback.debug("Prepared the start of a file, bytes=\(report.retainedBytes)")
            },
            isWarm: { AetherEngine.isPrewarmed(url: $0) },
            clear: { AetherEngine.discardPrewarmedSources() }
        )
    }

    init(fetch: @escaping @Sendable (URL) async -> Void, isWarm: @escaping (URL) -> Bool, clear: @escaping () -> Void) {
        self.fetch = fetch
        self.isWarm = isWarm
        self.clear = clear
    }

    /// - Parameter isCurrent: Checked again once the address is known, because
    ///   the profile or title can change while the server is being asked.
    public func warm(
        _ locator: AuthenticatedHTTPPlaybackLocator, resolver: any AuthenticatedHTTPResourceResolving,
        isCurrent: () -> Bool = { true }
    ) async {
        let request = UUID()
        generation = request
        let url: URL
        do {
            url = try await resolver.resolve(locator)
        } catch {
            if !(error is CancellationError) {
                PlozzLog.playback.debug("The start of a file could not be prepared.")
            }
            return
        }
        guard generation == request, !Task.isCancelled, isCurrent() else { return }
        if current?.url == url || isWarm(url) { return }
        drop()
        let id = UUID()
        current = (id, url, Task { [weak self, fetch] in
            await fetch(url)
            guard let self, self.current?.id == id else { return }
            self.current = nil
        })
    }

    /// A different video is starting, so leave the connection to it.
    public func playbackWillOpen(_ url: URL) {
        generation = UUID()
        guard let current, current.url != url else { return }
        drop()
    }

    public func discard() {
        generation = UUID()
        drop()
    }

    private func drop() {
        current?.task.cancel()
        current = nil
        clear()
    }
}
