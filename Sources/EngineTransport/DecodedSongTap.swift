import AetherEngine
import SongRecognitionKit

package enum DecodedSongTap {
    @MainActor
    package static func install(on engine: AetherEngine) -> AsyncStream<SongTapChunk>? {
        // A second fetch of remote HLS segments for song recognition can interrupt Plex
        // transcode playback.
        guard engine.videoRoute == .loopback || engine.videoRoute == .software else { return nil }
        #if os(tvOS)
        guard engine.videoRoute != .software || engine.audioDelivery != .streamCopy else { return nil }
        #endif
        let tap = engine.installAudioTap(channels: .downmix)
        guard engine.audioTapHasDeliverySource else {
            engine.removeAudioTap()
            return nil
        }
        let iterator = SongTapIterator(tap)
        return AsyncStream(unfolding: { await iterator.next() })
    }

    private final class SongTapIterator: @unchecked Sendable {
        private var iterator: AsyncStream<AudioTapBuffer>.Iterator

        init(_ stream: AsyncStream<AudioTapBuffer>) {
            iterator = stream.makeAsyncIterator()
        }

        func next() async -> SongTapChunk? {
            guard let chunk = await iterator.next() else { return nil }
            return SongTapChunk(
                buffer: chunk.buffer, sourceTime: chunk.sourceTime, discontinuity: chunk.discontinuity
            )
        }
    }
}
