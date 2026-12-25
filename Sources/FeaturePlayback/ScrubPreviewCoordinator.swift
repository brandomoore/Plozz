#if canImport(UIKit)
import CoreGraphics
import CoreModels
import CoreNetworking
import Foundation
import Observation

/// Shared presentation coordinator for Jellyfin/Emby trickplay tiles, Plex BIF
/// previews, and on-device stills for servers with neither. Platform-specific
/// controls only provide the scrub position.
@MainActor
@Observable
public final class ScrubPreviewCoordinator {
    public private(set) var image: CGImage?
    /// `false` once the source has proven it can never yield previews, so hosts
    /// can drop the preview frame instead of showing an endless spinner.
    public private(set) var isAvailable = true

    @ObservationIgnored
    private let loader: any ScrubThumbnailProviding
    @ObservationIgnored
    private var thumbnailTask: Task<Void, Never>?
    @ObservationIgnored
    private var pendingRequest: (seconds: TimeInterval, revision: UInt64)?
    @ObservationIgnored
    private var revision: UInt64 = 0
    @ObservationIgnored
    private var publicationFloor: UInt64 = 0
    @ObservationIgnored
    private var previousSeconds: TimeInterval?
    @ObservationIgnored
    private var direction = 0
    /// The playhead position the published `image` was loaded for.
    @ObservationIgnored
    private var imageSeconds: TimeInterval?
    @ObservationIgnored
    var onImageChange: ((CGImage?) -> Void)?

    public init?(
        source: ScrubPreviewSource?,
        authenticatedHTTPResolver:
            (any AuthenticatedHTTPResourceResolving)? = nil,
        generatedStills: (any ScrubStillExtracting)? = nil
    ) {
        switch source {
        case .tiled(let manifest) where manifest.isUsable:
            loader = TrickplayThumbnailLoader(
                manifest: manifest,
                authenticatedHTTPResolver: authenticatedHTTPResolver
            )
        case .plexBIF(let resource):
            let bif = PlexBIFThumbnailLoader(
                resource: resource,
                authenticatedHTTPResolver: authenticatedHTTPResolver
            )
            if let generatedStills {
                loader = FallbackScrubThumbnailLoader(
                    primary: bif,
                    fallback: GeneratedScrubThumbnailLoader(extractor: generatedStills)
                )
            } else {
                loader = bif
            }
        default:
            // Server-generated previews always win; on-device stills are only
            // the fallback for a server that has none.
            guard let generatedStills else { return nil }
            loader = GeneratedScrubThumbnailLoader(extractor: generatedStills)
        }
    }

    public func prefetch() {
        loader.prefetch()
    }

    /// Updates the visible frame and returns whether it was already in memory.
    @discardableResult
    public func update(for seconds: TimeInterval) -> Bool {
        revision &+= 1
        // A new session opens on the frame the last one landed on, unless the
        // playhead has since moved somewhere that frame no longer describes.
        if previousSeconds == nil, let imageSeconds, abs(seconds - imageSeconds) > Self.reuseWindow {
            setImage(nil)
        }
        if let previousSeconds, seconds != previousSeconds {
            let nextDirection = seconds > previousSeconds ? 1 : -1
            if direction != 0, nextDirection != direction { publicationFloor = revision }
            direction = nextDirection
        }
        previousSeconds = seconds
        if let cached = loader.cachedThumbnail(forSeconds: seconds) {
            pendingRequest = nil
            publicationFloor = revision
            setImage(cached, forSeconds: seconds)
            return true
        }

        pendingRequest = (seconds, revision)
        guard thumbnailTask == nil else { return false }
        thumbnailTask = Task { [weak self, loader] in
            while !Task.isCancelled, let request = self?.pendingRequest {
                self?.pendingRequest = nil
                let requestedImage = await loader.thumbnail(forSeconds: request.seconds)
                guard !Task.isCancelled, let self else { return }
                isAvailable = !loader.isPermanentlyUnavailable
                // Finish useful work during motion, but never overwrite a newer
                // cache hit or move the preview back across a direction change.
                if request.revision >= publicationFloor {
                    if let requestedImage { setImage(requestedImage, forSeconds: request.seconds) }
                    else if !isAvailable { setImage(nil) }
                }
            }
            if !Task.isCancelled { self?.thumbnailTask = nil }
        }
        return false
    }

    /// Stops loading at the end of a scrub that landed, but keeps the last frame.
    ///
    /// The next swipe starts from the position this one committed, so that frame is
    /// the right one to show the moment the thumbnail comes back. Clearing it made
    /// the thumbnail vanish between swipes whenever the next position wasn't in
    /// memory yet, which on a paused video reads as flicker.
    public func endSession() {
        thumbnailTask?.cancel()
        thumbnailTask = nil
        pendingRequest = nil
        previousSeconds = nil
        direction = 0
        loader.cancelPendingThumbnail()
    }

    public func clear() {
        endSession()
        setImage(nil)
    }

    /// How far (seconds) the playhead may move between sessions before the kept
    /// frame stops describing it. Past this, the next session starts blank.
    static let reuseWindow: TimeInterval = 10

    private func setImage(_ image: CGImage?, forSeconds seconds: TimeInterval? = nil) {
        imageSeconds = image == nil ? nil : seconds ?? imageSeconds
        guard image !== self.image else { return }
        self.image = image
        onImageChange?(image)
    }
}
#endif
