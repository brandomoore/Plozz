import CoreGraphics
import Foundation

package struct MatroskaPicture: Sendable {
    package let size: CGSize
    package let area: CGRect
    private let displayMatchesRaster: Bool
    package static let prefixLength = 64 * 1024

    package init?(prefix: Data) {
        guard prefix.starts(with: [0x1a, 0x45, 0xdf, 0xa3]) else { return nil }
        let bytes = Array(prefix.prefix(Self.prefixLength))
        guard let segment = Element.find(0x18538067, in: bytes[...]),
              let tracks = Element.find(0x1654ae6b, in: segment) else { return nil }
        var entries = tracks
        while let entry = Element.read(&entries) {
            guard entry.id == 0xae, Element.find(0x83, in: entry.payload).flatMap(Self.number) == 1,
                  var video = Element.find(0xe0, in: entry.payload) else { continue }
            var fields: [Int: Int] = [:]
            while !video.isEmpty {
                guard let field = Element.read(&video), field.complete else { return nil }
                switch field.id {
                case 0xb0, 0xba, 0x54aa, 0x54bb, 0x54cc, 0x54dd, 0x54b0, 0x54ba, 0x54b2:
                    guard let value = Self.number(field.payload), fields[field.id] == nil else { return nil }
                    fields[field.id] = value
                default: break
                }
            }
            guard let width = fields[0xb0], let height = fields[0xba], width > 0, height > 0 else { return nil }
            let top = fields[0x54bb] ?? 0, bottom = fields[0x54aa] ?? 0
            let left = fields[0x54cc] ?? 0, right = fields[0x54dd] ?? 0
            guard top + bottom + left + right > 0, top + bottom <= height / 2, left + right <= width / 2 else {
                return nil
            }
            size = CGSize(width: width, height: height)
            displayMatchesRaster = fields[0x54b0] == width && fields[0x54ba] == height && (fields[0x54b2] ?? 0) == 0
            area = CGRect(x: CGFloat(left) / size.width, y: CGFloat(top) / size.height,
                          width: CGFloat(width - left - right) / size.width,
                          height: CGFloat(height - top - bottom) / size.height)
            return
        }
        return nil
    }

    package func aspectRatio(pixelAspect: Double) -> Double {
        let cropped = size.width * area.width / (size.height * area.height)
        // Some muxers leave DisplayWidth/Height at the uncropped HD raster. FFmpeg then
        // invents exactly the pixel aspect that would stretch the crop back to that shape.
        if displayMatchesRaster, size.width >= 1280, abs(pixelAspect - area.height / area.width) < 0.0001 {
            return cropped
        }
        return cropped * pixelAspect
    }

    private static func number(_ data: ArraySlice<UInt8>) -> Int? {
        guard (1...8).contains(data.count) else { return nil }
        let value = data.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return value <= UInt32.max ? Int(value) : nil
    }

    private struct Element {
        let id: Int
        let payload: ArraySlice<UInt8>
        let complete: Bool

        static func find(_ id: Int, in bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8>? {
            var rest = bytes
            while let field = read(&rest) {
                if field.id == id {
                    guard field.complete || id == 0x18538067 || id == 0x1654ae6b else { return nil }
                    return field.payload
                }
            }
            return nil
        }

        static func read(_ bytes: inout ArraySlice<UInt8>) -> Element? {
            guard let id = vint(&bytes, identifier: true), let count = vint(&bytes, identifier: false) else { return nil }
            let payload = bytes.prefix(count)
            bytes = bytes.dropFirst(payload.count)
            return Element(id: id, payload: payload, complete: payload.count == count)
        }

        private static func vint(_ bytes: inout ArraySlice<UInt8>, identifier: Bool) -> Int? {
            guard let first = bytes.popFirst(), first != 0 else { return nil }
            let extra = first.leadingZeroBitCount
            guard (!identifier || extra < 4), extra <= bytes.count else { return nil }
            var value = Int(identifier ? first : first & (0x7f >> extra))
            for _ in 0..<extra { value = (value << 8) | Int(bytes.removeFirst()) }
            return value
        }
    }
}
