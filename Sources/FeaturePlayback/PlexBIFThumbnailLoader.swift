#if canImport(UIKit)
import UIKit
import CoreModels
import CoreNetworking

/// `@unchecked Sendable` wrapper is safe for handing an off-main decode back to
private struct SendableCGImage: @unchecked Sendable {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}

@MainActor
final class PlexBIFThumbnailLoader: ScrubThumbnailProviding {
    private let resource: ScrubPreviewResource
    private let authenticatedHTTPResolver:
        (any AuthenticatedHTTPResourceResolving)?
    private let session: URLSession

    private var blob: Data?
    private var index: BIFIndex?
    private var loadTask: Task<Bool, Never>?
    /// Plex can still advertise indexes after deleting the preview files. Treat a 404 as
    /// permanent rather than retrying on each scrub sample.
    private(set) var isPermanentlyUnavailable = false

    private var decoded: [Int: CGImage] = [:]
    private var decodeOrder: [Int] = []
    private let maxDecodedFrames = 90

    init(
        resource: ScrubPreviewResource,
        authenticatedHTTPResolver:
            (any AuthenticatedHTTPResourceResolving)? = nil,
        session: URLSession = .shared
    ) {
        self.resource = resource
        self.authenticatedHTTPResolver = authenticatedHTTPResolver
        self.session = session
    }

    func thumbnail(forSeconds seconds: TimeInterval) async -> CGImage? {
        if index == nil {
            _ = await ensureLoaded()
        }
        guard let frameIndex = index?.frameIndex(forSeconds: seconds) else { return nil }
        if let cached = decoded[frameIndex] { return cached }
        guard let jpeg = jpegData(atFrameIndex: frameIndex) else { return nil }
        guard let image = await Self.decodeJPEG(jpeg) else { return nil }
        store(image, at: frameIndex)
        return image
    }

    func cachedThumbnail(forSeconds seconds: TimeInterval) -> CGImage? {
        guard let frameIndex = index?.frameIndex(forSeconds: seconds) else { return nil }
        return decoded[frameIndex]
    }

    func prefetch() {
        Task { _ = await ensureLoaded() }
    }

    private func jpegData(atFrameIndex frameIndex: Int) -> Data? {
        guard let index, let blob, index.frames.indices.contains(frameIndex) else { return nil }
        let frame = index.frames[frameIndex]
        guard frame.offset >= 0, frame.length > 0, frame.offset + frame.length <= blob.count else {
            PlozzLog.playback.debug("Plex BIF frame out of bounds index=\(frameIndex)")
            return nil
        }
        return blob.subdata(in: frame.range)
    }

    /// to the main actor inside an `@unchecked Sendable` box.
    private static func decodeJPEG(_ data: Data) async -> CGImage? {
        await Task.detached(priority: .userInitiated) { () -> SendableCGImage? in
            guard let cgImage = UIImage(data: data)?.cgImage else { return nil }
            return SendableCGImage(cgImage)
        }.value?.image
    }

    private func store(_ image: CGImage, at frameIndex: Int) {
        decoded[frameIndex] = image
        decodeOrder.append(frameIndex)
        if decodeOrder.count > maxDecodedFrames {
            let evicted = decodeOrder.removeFirst()
            if !decodeOrder.contains(evicted) { decoded[evicted] = nil }
        }
    }

    private func ensureLoaded() async -> Bool {
        if index != nil { return true }
        if isPermanentlyUnavailable { return false }
        if let existing = loadTask { return await existing.value }
        let task = Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            do {
                let url: URL
                switch self.resource {
                case .publicURL(let source):
                    url = source.url
                case .authenticatedHTTP(let locator):
                    guard let resolver = self.authenticatedHTTPResolver else {
                        return false
                    }
                    url = try await resolver.resolve(locator)
                }
                let (data, response) = try await self.session.data(from: url)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    PlozzLog.playback.debug(
                        "Plex BIF request failed status=\(http.statusCode) url=\(PlozzLog.redact(url: url))"
                    )
                    if http.statusCode == 404 || http.statusCode == 410 {
                        self.isPermanentlyUnavailable = true
                    }
                    return false
                }
                guard let parsed = BIFIndex(data: data) else {
                    PlozzLog.playback.debug(
                        "Plex BIF parse failed url=\(PlozzLog.redact(url: url)) size=\(data.count)"
                    )
                    self.isPermanentlyUnavailable = true
                    return false
                }
                self.blob = data
                self.index = parsed
                self.decoded.removeAll(keepingCapacity: true)
                self.decodeOrder.removeAll(keepingCapacity: true)
                return true
            } catch {
                let error = error as NSError
                PlozzLog.playback.debug(
                    "Plex BIF request failed domain=\(error.domain) code=\(error.code)"
                )
                return false
            }
        }
        loadTask = task
        let ok = await task.value
        loadTask = nil
        return ok
    }
}
#endif
