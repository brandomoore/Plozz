import Foundation

public struct BIFIndex: Equatable, Sendable {
    public struct Frame: Equatable, Sendable {
        public var timestampMs: Int
        public var offset: Int
        public var length: Int

        public init(timestampMs: Int, offset: Int, length: Int) {
            self.timestampMs = timestampMs
            self.offset = offset
            self.length = length
        }

        public var range: Range<Int> { offset..<(offset + length) }
    }

    public var framewiseSeparationMs: Int
    public var frames: [Frame]

    public static let magic: [UInt8] = [0x89, 0x42, 0x49, 0x46, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let headerSize = 64
    private static let indexEntrySize = 8

    public init(framewiseSeparationMs: Int, frames: [Frame]) {
        self.framewiseSeparationMs = framewiseSeparationMs
        self.frames = frames
    }

    public init?(data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= Self.headerSize,
              Array(bytes[0..<8]) == Self.magic else { return nil }

        func u32(_ offset: Int) -> Int {
            Int(UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24))
        }

        let count = u32(0x0C)
        let separation = u32(0x10) == 0 ? 1000 : u32(0x10)
        guard count > 0 else { return nil }

        let indexBytesNeeded = Self.headerSize + (count + 1) * Self.indexEntrySize
        guard bytes.count >= indexBytesNeeded else { return nil }

        var frames: [Frame] = []
        frames.reserveCapacity(count)
        for i in 0..<count {
            let entry = Self.headerSize + i * Self.indexEntrySize
            // BIF separation multiplies the entry timestamp, not the frame number. Plex
            // timestamps can advance by more than one per frame.
            let entryTimestamp = u32(entry)
            let offset = u32(entry + 4)
            let nextOffset = u32(entry + Self.indexEntrySize + 4)
            let length = nextOffset - offset
            guard length > 0, offset >= 0, nextOffset <= bytes.count else { continue }
            let (product, overflow) = entryTimestamp.multipliedReportingOverflow(by: separation)
            let timestampMs = overflow ? Int.max : product
            frames.append(Frame(timestampMs: timestampMs, offset: offset, length: length))
        }
        guard !frames.isEmpty else { return nil }

        self.framewiseSeparationMs = separation
        self.frames = frames
    }

    public func frameIndex(forSeconds seconds: TimeInterval) -> Int? {
        guard !frames.isEmpty else { return nil }
        let ms = Int((max(0, seconds) * 1000).rounded(.down))
        var low = 0
        var high = frames.count - 1
        var result = 0
        while low <= high {
            let mid = (low + high) / 2
            if frames[mid].timestampMs <= ms {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return result
    }

    public func frame(forSeconds seconds: TimeInterval) -> Frame? {
        guard let index = frameIndex(forSeconds: seconds) else { return nil }
        return frames[index]
    }
}
