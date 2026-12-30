#if canImport(UIKit)
import CoreGraphics
import Foundation

@MainActor
protocol ScrubThumbnailProviding: AnyObject {
    func thumbnail(forSeconds seconds: TimeInterval) async -> CGImage?

    func cachedThumbnail(forSeconds seconds: TimeInterval) -> CGImage?

    func prefetch()

    func cancelPendingThumbnail()

    var isPermanentlyUnavailable: Bool { get }
}

extension ScrubThumbnailProviding {
    func prefetch() {}
    func cancelPendingThumbnail() {}
    var isPermanentlyUnavailable: Bool { false }
}
#endif
