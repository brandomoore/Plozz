#if canImport(UIKit)
import CoreGraphics
import CoreModels
import CoreNetworking
import FeaturePlayback
import Foundation
@preconcurrency import AetherEngine

@MainActor
public final class PlozzigenScrubStillExtractor: ScrubStillExtracting {
    private let source: PlaybackSource
    private let activeEngine: @MainActor () -> (any VideoEngine)?
    private let authenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)?
    private var extractor: FrameExtractor?
    private var openTask: Task<FrameExtractor?, Never>?
    private var isInvalidated = false

    public init(
        source: PlaybackSource,
        activeEngine: @escaping @MainActor () -> (any VideoEngine)?,
        authenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)?
    ) {
        self.source = source
        self.activeEngine = activeEngine
        self.authenticatedHTTPResolver = authenticatedHTTPResolver
    }

    public func thumbnail(atSeconds seconds: TimeInterval, maxWidth: Int) async -> CGImage? {
        guard !isInvalidated else { return nil }
        guard let extractor = await openExtractor() else { return nil }
        let image = await extractor.thumbnail(at: seconds, maxWidth: maxWidth)
        return isInvalidated ? nil : image
    }

    deinit {
        openTask?.cancel()
        if let extractor {
            Task { await extractor.shutdown() }
        }
    }

    func invalidate() {
        isInvalidated = true
        openTask?.cancel()
        openTask = nil
        if let extractor {
            self.extractor = nil
            Task { await extractor.shutdown() }
        }
    }

    /// A network share can't clone its reader until the engine loads, so an early open failure
    /// must remain retryable.
    private func openExtractor() async -> FrameExtractor? {
        if let extractor { return extractor }
        if let openTask { return await openTask.value }
        let task = Task { await self.makeExtractor() }
        openTask = task
        let opened = await task.value
        openTask = nil
        guard !isInvalidated else {
            await opened?.shutdown()
            return nil
        }
        extractor = opened
        return opened
    }

    private func makeExtractor() async -> FrameExtractor? {
        let plozzigen = activeEngine() as? PlozzigenVideoEngine
        plozzigen?.registerScrubStillExtractor(self)
        let url: URL
        switch source {
        case .networkFile, .networkDisc:
            return plozzigen?.makeLoadedSourceFrameExtractor()
        case .publicURL(let publicSource):
            url = publicSource.url
        case .authenticatedHTTP(let locator):
            guard let authenticatedHTTPResolver else { return nil }
            do {
                url = try await authenticatedHTTPResolver.resolve(locator)
            } catch {
                PlozzLog.playback.debug("Scrub still source resolution failed.")
                return nil
            }
        case .dlnaResource:
            return nil
        }
        guard !isInvalidated, !Task.isCancelled else { return nil }
        if let plozzigen {
            return plozzigen.makeScrubFrameExtractor(url: url)
        }
        return FrameExtractor(url: url)
    }
}
#endif
