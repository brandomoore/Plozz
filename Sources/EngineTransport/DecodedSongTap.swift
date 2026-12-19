import AetherEngine
import SongRecognitionKit

package enum DecodedSongTap {
    @MainActor
    package static func install(on engine: AetherEngine) -> AsyncStream<SongTapChunk>? {
        // Remote HLS would fetch the server's segments a second time, which
        // can interrupt playback on Plex transcodes. Only use local decoders.
        guard engine.videoRoute == .loopback || engine.videoRoute == .software else { return nil }
        #if os(tvOS)
        // HDMI passthrough must not start a second decoder just for song recognition.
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

    /// One consumer pulls directly from Aether's bounded stream. No forwarding task,
    /// second PCM queue, or main-actor hop is needed for each audio buffer.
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
