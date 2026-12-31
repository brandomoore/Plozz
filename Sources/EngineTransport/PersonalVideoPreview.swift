import AetherEngine
import CoreGraphics
import Foundation
import ImageIO
import MediaTransportCore
import UniformTypeIdentifiers

package enum PersonalVideoPreview {
    private static let probeQueue = DispatchQueue(label: "com.plozz.video-preview", qos: .utility)

    package static func image(
        from cursor: MediaTransportSourceCursor,
        acceptsCover: @Sendable (Data) -> Bool,
        permitted: @escaping @Sendable () async -> Bool
    ) async throws -> Data {
        let source = PreviewSource(cursor: cursor, permitted: permitted)
        let reader = TransportIOReader(source: source, readAheadWindow: 256 * 1024,
                                       maximumReadAheadSize: 256 * 1024, discImageProbeEnabled: false)
        defer { reader.closeAllReaders() }
        let cancellation = ProbeCancellation()
        let probe: SourceProbe = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                probeQueue.async {
                    continuation.resume(with: Result {
                        try AetherEngine.probe(source: .custom(reader, formatHint: nil),
                                               limits: ProbeLimits(maxInputBytes: 4 << 20, timeBudget: 3),
                                               cancellation: cancellation)
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
        try Task.checkCancellation()
        if let cover = probe.metadata.artworkData, acceptsCover(cover) { return cover }
        let duration = probe.durationSeconds
        let times = duration.isFinite && duration > 0 ? [duration * 0.1, duration * 0.5] : [1, 0]
        var fallback: CGImage?
        for seconds in times {
            try Task.checkCancellation()
            guard await permitted(), let clone = reader.makeIndependentReader() else { throw CancellationError() }
            let extractor = FrameExtractor(reader: clone)
            let snapshotCancellation = ProbeCancellation()
            let frame = await withTaskCancellationHandler {
                await extractor.boundedSnapshot(
                    at: seconds, maxSize: CGSize(width: 640, height: 640),
                    limits: ProbeLimits(maxPackets: 512, maxPacketBytes: 4 << 20, timeBudget: 4),
                    cancellation: snapshotCancellation
                )
            } onCancel: {
                snapshotCancellation.cancel()
            }
            await extractor.shutdown()
            guard let image = frame?.image else { continue }
            fallback = image
            if !isBlank(image) { break }
        }
        try Task.checkCancellation()
        let data = NSMutableData()
        guard let fallback,
              let output = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw MediaTransportError.unsupportedCapability("video preview") }
        CGImageDestinationAddImage(output, fallback, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(output) else { throw MediaTransportError.protocolViolation(reason: "preview encoding") }
        return data as Data
    }

    private static func isBlank(_ image: CGImage) -> Bool {
        guard let context = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 16,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 256)
        return (samples.max() ?? 0) - (samples.min() ?? 0) < 16
    }
}

// Engine limits count demuxer input, not transport read-ahead. Share one network budget across all passes.
private actor PreviewSource: MediaTransportByteSource {
    nonisolated let byteSize: Int64
    private let cursor: MediaTransportSourceCursor
    private let permitted: @Sendable () async -> Bool
    private var remaining = 16 << 20

    init(cursor: MediaTransportSourceCursor, permitted: @escaping @Sendable () async -> Bool) {
        self.cursor = cursor
        self.byteSize = cursor.byteSize
        self.permitted = permitted
    }

    func read(at offset: Int64, length: Int) async throws -> Data {
        guard await permitted(), remaining >= length else { throw CancellationError() }
        remaining -= length
        return try await cursor.read(at: offset, length: length)
    }

    func shutdown() async { cursor.close() }
}
