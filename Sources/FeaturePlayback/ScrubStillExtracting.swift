import CoreGraphics
import Foundation

@MainActor
public protocol ScrubStillExtracting: AnyObject {
    func thumbnail(atSeconds seconds: TimeInterval, maxWidth: Int) async -> CGImage?
}

#if canImport(UIKit)
@MainActor
final class GeneratedScrubThumbnailLoader: ScrubThumbnailProviding {
    static let gridSeconds: TimeInterval = 2
    static let maxWidth = 480

    private let extractor: any ScrubStillExtracting
    private var decoded: [Int: CGImage] = [:]
    private var decodeOrder: [Int] = []
    private let maxDecodedFrames = 90
    private var pending: (cell: Int, id: UUID, task: Task<CGImage?, Never>)?

    init(extractor: any ScrubStillExtracting) {
        self.extractor = extractor
    }

    func thumbnail(forSeconds seconds: TimeInterval) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let cell = Self.cell(forSeconds: seconds)
        if let cached = decoded[cell] { return cached }
        if let pending {
            if pending.cell == cell, !pending.task.isCancelled {
                return await pending.task.value
            }
            pending.task.cancel()
            _ = await pending.task.value
            if self.pending?.id == pending.id { self.pending = nil }
            // Cancellation can return before the decoder releases its extraction work.
            // Wait for that work to finish before starting another decode.
            return await thumbnail(forSeconds: seconds)
        }
        let id = UUID()
        let task = Task { [extractor] in
            guard !Task.isCancelled else { return nil as CGImage? }
            let image = await extractor.thumbnail(
                atSeconds: Double(cell) * Self.gridSeconds,
                maxWidth: Self.maxWidth
            )
            return Task.isCancelled ? nil : image
        }
        pending = (cell, id, task)
        let image = await task.value
        guard pending?.id == id else { return nil }
        pending = nil
        guard let image else { return nil }
        store(image, at: cell)
        return image
    }

    func cancelPendingThumbnail() {
        pending?.task.cancel()
    }

    func cachedThumbnail(forSeconds seconds: TimeInterval) -> CGImage? {
        decoded[Self.cell(forSeconds: seconds)]
    }

    static func cell(forSeconds seconds: TimeInterval) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int(seconds / gridSeconds)
    }

    private func store(_ image: CGImage, at cell: Int) {
        if decoded[cell] == nil { decodeOrder.append(cell) }
        decoded[cell] = image
        if decodeOrder.count > maxDecodedFrames {
            decoded[decodeOrder.removeFirst()] = nil
        }
    }
}

/// Plex can still advertise BIF indexes after the preview files are deleted.
@MainActor
final class FallbackScrubThumbnailLoader: ScrubThumbnailProviding {
    private let primary: any ScrubThumbnailProviding
    private let fallback: any ScrubThumbnailProviding

    init(primary: any ScrubThumbnailProviding, fallback: any ScrubThumbnailProviding) {
        self.primary = primary
        self.fallback = fallback
    }

    private var active: any ScrubThumbnailProviding {
        primary.isPermanentlyUnavailable ? fallback : primary
    }

    var isPermanentlyUnavailable: Bool {
        primary.isPermanentlyUnavailable && fallback.isPermanentlyUnavailable
    }

    func thumbnail(forSeconds seconds: TimeInterval) async -> CGImage? {
        if !primary.isPermanentlyUnavailable {
            if let image = await primary.thumbnail(forSeconds: seconds) { return image }
            guard primary.isPermanentlyUnavailable else { return nil }
        }
        return await fallback.thumbnail(forSeconds: seconds)
    }

    func cachedThumbnail(forSeconds seconds: TimeInterval) -> CGImage? {
        active.cachedThumbnail(forSeconds: seconds)
    }

    func prefetch() {
        primary.prefetch()
    }

    func cancelPendingThumbnail() {
        primary.cancelPendingThumbnail()
        fallback.cancelPendingThumbnail()
    }
}
#endif
