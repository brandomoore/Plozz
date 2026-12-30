import Foundation

public struct TrickplayManifest: Hashable, Sendable {
    public var thumbnailWidth: Int
    public var thumbnailHeight: Int
    public var tileColumns: Int
    public var tileRows: Int
    public var thumbnailCount: Int
    public var intervalMs: Int
    public var tileResources: [ScrubPreviewResource]

    public init(
        thumbnailWidth: Int,
        thumbnailHeight: Int,
        tileColumns: Int,
        tileRows: Int,
        thumbnailCount: Int,
        intervalMs: Int,
        tileResources: [ScrubPreviewResource]
    ) {
        self.thumbnailWidth = thumbnailWidth
        self.thumbnailHeight = thumbnailHeight
        self.tileColumns = tileColumns
        self.tileRows = tileRows
        self.thumbnailCount = thumbnailCount
        self.intervalMs = intervalMs
        self.tileResources = tileResources
    }

    public var thumbnailsPerTile: Int { max(1, tileColumns * tileRows) }

    public var isUsable: Bool {
        thumbnailCount > 0
            && intervalMs > 0
            && thumbnailWidth > 0
            && thumbnailHeight > 0
            && !tileResources.isEmpty
    }

    public func thumbnailIndex(forSeconds seconds: TimeInterval) -> Int {
        guard intervalMs > 0, thumbnailCount > 0 else { return 0 }
        let ms = max(0, seconds) * 1000
        let index = Int(ms / Double(intervalMs))
        return min(max(0, index), thumbnailCount - 1)
    }

    public func tile(forSeconds seconds: TimeInterval) -> TrickplayTile? {
        guard isUsable else { return nil }
        let thumbnailIndex = thumbnailIndex(forSeconds: seconds)
        let perTile = thumbnailsPerTile
        let tileIndex = thumbnailIndex / perTile
        guard tileResources.indices.contains(tileIndex) else { return nil }
        let indexInTile = thumbnailIndex % perTile
        let column = indexInTile % tileColumns
        let row = indexInTile / tileColumns
        return TrickplayTile(
            resource: tileResources[tileIndex],
            cropX: column * thumbnailWidth,
            cropY: row * thumbnailHeight,
            cropWidth: thumbnailWidth,
            cropHeight: thumbnailHeight
        )
    }
}

public struct TrickplayTile: Hashable, Sendable {
    public var resource: ScrubPreviewResource
    public var cropX: Int
    public var cropY: Int
    public var cropWidth: Int
    public var cropHeight: Int

    public init(
        resource: ScrubPreviewResource,
        cropX: Int,
        cropY: Int,
        cropWidth: Int,
        cropHeight: Int
    ) {
        self.resource = resource
        self.cropX = cropX
        self.cropY = cropY
        self.cropWidth = cropWidth
        self.cropHeight = cropHeight
    }
}
