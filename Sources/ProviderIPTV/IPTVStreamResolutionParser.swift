import Foundation

struct IPTVStreamDimensions: Equatable, Sendable {
    let width: Int
    let height: Int
}

enum IPTVStreamResolutionParser {
    private enum VideoCodec {
        case h264
        case hevc
        case mpeg2
    }

    static func parseTransportStream(_ data: Data) -> IPTVStreamDimensions? {
        let bytes = [UInt8](data)
        guard let (startOffset, stride, tsOffset) = findSync(in: bytes) else { return nil }

        var pmtPID: UInt16?
        var videoPID: UInt16?
        var videoCodec: VideoCodec?
        var pesBuffer = Data()
        pesBuffer.reserveCapacity(8_192)

        var pos = startOffset
        while pos + stride <= bytes.count {
            let p = pos + tsOffset
            guard bytes[p] == 0x47 else {
                pos += 1
                continue
            }
            let payloadUnitStart = (bytes[p + 1] & 0x40) != 0
            let pid = (UInt16(bytes[p + 1] & 0x1F) << 8) | UInt16(bytes[p + 2])
            let adaptationControl = (bytes[p + 3] >> 4) & 0x03
            var payloadStart = p + 4
            if adaptationControl == 2 || adaptationControl == 3 {
                guard payloadStart < p + 188 else { pos += stride; continue }
                let adaptationLength = Int(bytes[payloadStart])
                payloadStart += 1 + adaptationLength
            }
            let hasPayload = adaptationControl == 1 || adaptationControl == 3
            if hasPayload, payloadStart < p + 188 {
                let payloadEnd = p + 188
                if pid == 0x0000, pmtPID == nil {
                    pmtPID = parsePAT(bytes, start: payloadStart, end: payloadEnd, payloadUnitStart: payloadUnitStart)
                } else if let targetPMT = pmtPID, pid == targetPMT, videoPID == nil {
                    if let found = parsePMT(bytes, start: payloadStart, end: payloadEnd, payloadUnitStart: payloadUnitStart) {
                        videoPID = found.pid
                        videoCodec = found.codec
                    }
                } else if let targetVideo = videoPID, let codec = videoCodec, pid == targetVideo {
                    if payloadUnitStart {
                        if !pesBuffer.isEmpty, let dims = parseElementaryStream(pesBuffer, codec: codec) {
                            return dims
                        }
                        pesBuffer.removeAll(keepingCapacity: true)
                        if let esStart = stripPESHeader(bytes, start: payloadStart, end: payloadEnd) {
                            pesBuffer.append(contentsOf: bytes[esStart..<payloadEnd])
                        }
                    } else if !pesBuffer.isEmpty {
                        pesBuffer.append(contentsOf: bytes[payloadStart..<payloadEnd])
                    }
                    if pesBuffer.count >= 64, let dims = parseElementaryStream(pesBuffer, codec: codec) {
                        return dims
                    }
                    if pesBuffer.count > 262_144 {
                        pesBuffer.removeAll(keepingCapacity: true)
                    }
                }
            }
            pos += stride
        }
        if let codec = videoCodec, !pesBuffer.isEmpty {
            return parseElementaryStream(pesBuffer, codec: codec)
        }
        return nil
    }

    static func parseTransportStreamBitrateKbps(_ data: Data) -> Int? {
        let bytes = [UInt8](data)
        guard let (startOffset, stride, tsOffset) = findSync(in: bytes) else { return nil }
        var pcrPID: UInt16?
        var firstSample: (offset: Int, pcr90k: UInt64)?
        var lastSample: (offset: Int, pcr90k: UInt64)?

        var pos = startOffset
        while pos + stride <= bytes.count {
            let p = pos + tsOffset
            guard bytes[p] == 0x47 else {
                pos += 1
                continue
            }
            let pid = (UInt16(bytes[p + 1] & 0x1F) << 8) | UInt16(bytes[p + 2])
            let afc = (bytes[p + 3] >> 4) & 0x03
            if (afc == 2 || afc == 3) && p + 12 <= bytes.count {
                let afLen = Int(bytes[p + 4])
                if afLen >= 7, (bytes[p + 5] & 0x10) != 0 {
                    if pcrPID == nil { pcrPID = pid }
                    if pcrPID == pid {
                        let pcrBase = (UInt64(bytes[p + 6]) << 25)
                            | (UInt64(bytes[p + 7]) << 17)
                            | (UInt64(bytes[p + 8]) << 9)
                            | (UInt64(bytes[p + 9]) << 1)
                            | (UInt64(bytes[p + 10]) >> 7)
                        let sample = (offset: pos, pcr90k: pcrBase)
                        if firstSample == nil {
                            firstSample = sample
                        } else {
                            lastSample = sample
                        }
                    }
                }
            }
            pos += stride
        }

        guard let first = firstSample, let last = lastSample, last.offset > first.offset else { return nil }
        let pcrModulus: UInt64 = 1 << 33
        let deltaTicks = last.pcr90k >= first.pcr90k
            ? (last.pcr90k - first.pcr90k)
            : (pcrModulus - first.pcr90k + last.pcr90k)
        let deltaSeconds = Double(deltaTicks) / 90_000.0
        guard deltaSeconds >= 0.12, deltaSeconds < 30 else { return nil }
        let bits = Double((last.offset - first.offset) * 8)
        let kbps = Int((bits / deltaSeconds / 1_000.0).rounded())
        guard kbps >= 50, kbps <= 200_000 else { return nil }
        return kbps
    }

    struct HLSPlaylistFacts: Equatable, Sendable {
        let isMaster: Bool
        let hasEndList: Bool
        let declaredResolution: IPTVStreamDimensions?
        let declaredBitrateKbps: Int?
        let targetURL: URL?
    }

    static func parseHLSPlaylist(_ text: String, baseURL: URL) -> HLSPlaylistFacts? {
        let lines = text.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        guard lines.first?.hasPrefix("#EXTM3U") == true else { return nil }

        var isMaster = false
        var hasEndList = false
        var bestVariant: (bandwidth: Int, dimensions: IPTVStreamDimensions?, url: URL)?
        var pendingStreamInf: (bandwidth: Int, dimensions: IPTVStreamDimensions?)?
        var lastSegmentURL: URL?
        var expectSegmentURI = false

        for line in lines {
            if line == "#EXT-X-ENDLIST" {
                hasEndList = true
            } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
                isMaster = true
                let attrs = String(line.dropFirst("#EXT-X-STREAM-INF:".count))
                let bandwidth = parseIntegerAttribute("BANDWIDTH", in: attrs) ?? 0
                let dims = parseResolutionAttribute(in: attrs)
                pendingStreamInf = (bandwidth, dims)
            } else if line.hasPrefix("#EXTINF:") {
                expectSegmentURI = true
            } else if line.hasPrefix("#") {
                continue
            } else if let info = pendingStreamInf {
                pendingStreamInf = nil
                if let resolved = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                    let currentBest = bestVariant
                    let better: Bool
                    if let currentBest {
                        let newHeight = info.dimensions?.height ?? 0
                        let oldHeight = currentBest.dimensions?.height ?? 0
                        better = newHeight > oldHeight || (newHeight == oldHeight && info.bandwidth > currentBest.bandwidth)
                    } else {
                        better = true
                    }
                    if better {
                        bestVariant = (info.bandwidth, info.dimensions, resolved)
                    }
                }
            } else if expectSegmentURI {
                expectSegmentURI = false
                if let resolved = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                    lastSegmentURL = resolved
                }
            }
        }
        let kbps = (bestVariant?.bandwidth ?? 0) > 0 ? max(1, (bestVariant?.bandwidth ?? 0) / 1_000) : nil
        return HLSPlaylistFacts(
            isMaster: isMaster,
            hasEndList: hasEndList,
            declaredResolution: bestVariant?.dimensions,
            declaredBitrateKbps: kbps,
            targetURL: isMaster ? bestVariant?.url : lastSegmentURL
        )
    }

    private static func parseIntegerAttribute(_ name: String, in attributes: String) -> Int? {
        let token = "\(name)="
        guard let range = attributes.range(of: token) else { return nil }
        let suffix = attributes[range.upperBound...]
        let value = suffix.prefix { $0.isNumber }
        return Int(value)
    }

    private static func parseResolutionAttribute(in attributes: String) -> IPTVStreamDimensions? {
        guard let range = attributes.range(of: "RESOLUTION=") else { return nil }
        let suffix = attributes[range.upperBound...]
        let token = suffix.prefix { $0 != "," && !$0.isWhitespace }
        let parts = token.split(separator: "x")
        guard parts.count == 2,
              let width = Int(parts[0]), let height = Int(parts[1]),
              width > 0, height > 0 else { return nil }
        return IPTVStreamDimensions(width: width, height: height)
    }

    private static func findSync(in bytes: [UInt8]) -> (start: Int, stride: Int, tsOffset: Int)? {
        if bytes.count >= 377, bytes[0] == 0x47, bytes[188] == 0x47, bytes[376] == 0x47 {
            return (0, 188, 0)
        }
        if bytes.count >= 389, bytes[4] == 0x47, bytes[196] == 0x47, bytes[388] == 0x47 {
            return (0, 192, 4)
        }
        let searchLimit = min(bytes.count, 192)
        for i in 0..<searchLimit where bytes[i] == 0x47 {
            if i + 376 < bytes.count, bytes[i + 188] == 0x47, bytes[i + 376] == 0x47 {
                return (i, 188, 0)
            }
            if i >= 4, i + 384 < bytes.count, bytes[i + 192] == 0x47, bytes[i + 384] == 0x47 {
                return (i - 4, 192, 4)
            }
        }
        return nil
    }

    private static func parsePAT(_ bytes: [UInt8], start: Int, end: Int, payloadUnitStart: Bool) -> UInt16? {
        guard payloadUnitStart, start < end else { return nil }
        let pointer = Int(bytes[start])
        let tableStart = start + 1 + pointer
        guard tableStart + 8 <= end, bytes[tableStart] == 0x00 else { return nil }
        let sectionLength = (Int(bytes[tableStart + 1] & 0x0F) << 8) | Int(bytes[tableStart + 2])
        let sectionEnd = min(end, tableStart + 3 + sectionLength - 4)
        var offset = tableStart + 8
        while offset + 4 <= sectionEnd {
            let programNumber = (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
            let pid = (UInt16(bytes[offset + 2] & 0x1F) << 8) | UInt16(bytes[offset + 3])
            if programNumber != 0, pid != 0 {
                return pid
            }
            offset += 4
        }
        return nil
    }

    private static func parsePMT(_ bytes: [UInt8], start: Int, end: Int, payloadUnitStart: Bool) -> (pid: UInt16, codec: VideoCodec)? {
        guard payloadUnitStart, start < end else { return nil }
        let pointer = Int(bytes[start])
        let tableStart = start + 1 + pointer
        guard tableStart + 12 <= end, bytes[tableStart] == 0x02 else { return nil }
        let sectionLength = (Int(bytes[tableStart + 1] & 0x0F) << 8) | Int(bytes[tableStart + 2])
        let programInfoLength = (Int(bytes[tableStart + 10] & 0x0F) << 8) | Int(bytes[tableStart + 11])
        let sectionEnd = min(end, tableStart + 3 + sectionLength - 4)
        var offset = tableStart + 12 + programInfoLength
        while offset + 5 <= sectionEnd {
            let streamType = bytes[offset]
            let elemPID = (UInt16(bytes[offset + 1] & 0x1F) << 8) | UInt16(bytes[offset + 2])
            let esInfoLength = (Int(bytes[offset + 3] & 0x0F) << 8) | Int(bytes[offset + 4])
            switch streamType {
            case 0x1B: return (elemPID, .h264)
            case 0x24: return (elemPID, .hevc)
            case 0x02: return (elemPID, .mpeg2)
            default: break
            }
            offset += 5 + esInfoLength
        }
        return nil
    }

    private static func stripPESHeader(_ bytes: [UInt8], start: Int, end: Int) -> Int? {
        guard start + 9 <= end,
              bytes[start] == 0x00, bytes[start + 1] == 0x00, bytes[start + 2] == 0x01 else {
            return nil
        }
        let headerDataLength = Int(bytes[start + 8])
        let esStart = start + 9 + headerDataLength
        return esStart <= end ? esStart : nil
    }

    private static func parseElementaryStream(_ data: Data, codec: VideoCodec) -> IPTVStreamDimensions? {
        let bytes = [UInt8](data)
        switch codec {
        case .mpeg2:
            return parseMPEG2SequenceHeader(bytes)
        case .h264:
            for nal in extractAnnexBNALUnits(bytes) {
                guard let header = nal.first, (header & 0x1F) == 7 else { continue }
                if let dims = parseH264SPS(Array(nal.dropFirst())) { return dims }
            }
            return nil
        case .hevc:
            for nal in extractAnnexBNALUnits(bytes) {
                guard nal.count >= 2, ((nal[0] >> 1) & 0x3F) == 33 else { continue }
                if let dims = parseHEVCSPS(Array(nal.dropFirst(2))) { return dims }
            }
            return nil
        }
    }

    private static func parseMPEG2SequenceHeader(_ bytes: [UInt8]) -> IPTVStreamDimensions? {
        guard bytes.count >= 7 else { return nil }
        for i in 0...(bytes.count - 7) {
            if bytes[i] == 0x00, bytes[i + 1] == 0x00, bytes[i + 2] == 0x01, bytes[i + 3] == 0xB3 {
                let width = (Int(bytes[i + 4]) << 4) | Int(bytes[i + 5] >> 4)
                let height = (Int(bytes[i + 5] & 0x0F) << 8) | Int(bytes[i + 6])
                if width > 0, height > 0 {
                    return IPTVStreamDimensions(width: width, height: height)
                }
            }
        }
        return nil
    }

    private static func extractAnnexBNALUnits(_ bytes: [UInt8]) -> [[UInt8]] {
        var units: [[UInt8]] = []
        var nalStart: Int?
        var i = 0
        while i + 2 < bytes.count {
            let startCodeLen: Int
            if bytes[i] == 0x00, bytes[i + 1] == 0x00, bytes[i + 2] == 0x01 {
                startCodeLen = 3
            } else if i + 3 < bytes.count, bytes[i] == 0x00, bytes[i + 1] == 0x00, bytes[i + 2] == 0x00, bytes[i + 3] == 0x01 {
                startCodeLen = 4
            } else {
                i += 1
                continue
            }
            if let start = nalStart, i > start {
                units.append(Array(bytes[start..<i]))
            }
            nalStart = i + startCodeLen
            i += startCodeLen
        }
        if let start = nalStart, start < bytes.count {
            units.append(Array(bytes[start..<bytes.count]))
        }
        return units
    }

    private static func removeEmulationPreventionBytes(_ nalPayload: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(nalPayload.count)
        var zeroCount = 0
        for b in nalPayload {
            if zeroCount == 2, b == 0x03 {
                zeroCount = 0
                continue
            }
            out.append(b)
            zeroCount = (b == 0x00) ? (zeroCount + 1) : 0
        }
        return out
    }

    static func parseH264SPS(_ payload: [UInt8]) -> IPTVStreamDimensions? {
        let rbsp = removeEmulationPreventionBytes(payload)
        var reader = BitReader(rbsp)
        guard let profileIDC = reader.readBits(8),
              reader.skipBits(8),
              reader.skipBits(8),
              reader.readUE() != nil
        else { return nil }

        var chromaFormatIDC: UInt32 = 1
        var separateColourPlane = false
        let highProfiles: Set<UInt32> = [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135]
        if highProfiles.contains(profileIDC) {
            guard let chroma = reader.readUE() else { return nil }
            chromaFormatIDC = chroma
            if chromaFormatIDC == 3 {
                guard let sep = reader.readBit() else { return nil }
                separateColourPlane = sep == 1
            }
            guard reader.readUE() != nil,
                  reader.readUE() != nil,
                  reader.skipBits(1),
                  let seqScalingPresent = reader.readBit()
            else { return nil }
            if seqScalingPresent == 1 {
                let listCount = chromaFormatIDC != 3 ? 8 : 12
                for i in 0..<listCount {
                    guard let present = reader.readBit() else { return nil }
                    if present == 1 {
                        let sizeOfList = i < 6 ? 16 : 64
                        var lastScale: Int32 = 8
                        var nextScale: Int32 = 8
                        for _ in 0..<sizeOfList {
                            if nextScale != 0 {
                                guard let delta = reader.readSE(), (-128...127).contains(delta) else { return nil }
                                nextScale = (lastScale + delta + 256) % 256
                            }
                            lastScale = (nextScale == 0) ? lastScale : nextScale
                        }
                    }
                }
            }
        }

        guard reader.readUE() != nil,
              let picOrderCntType = reader.readUE()
        else { return nil }
        if picOrderCntType == 0 {
            guard reader.readUE() != nil else { return nil }
        } else if picOrderCntType == 1 {
            guard reader.skipBits(1),
                  reader.readSE() != nil,
                  reader.readSE() != nil,
                  let count = reader.readUE(), count <= 256 else { return nil }
            for _ in 0..<count {
                guard reader.readSE() != nil else { return nil }
            }
        }

        guard reader.readUE() != nil,
              reader.skipBits(1),
              let picWidthInMbsMinus1 = reader.readUE(),
              let picHeightInMapUnitsMinus1 = reader.readUE(),
              let frameMbsOnly = reader.readBit()
        else { return nil }
        if frameMbsOnly == 0 {
            guard reader.skipBits(1) else { return nil }
        }
        guard reader.skipBits(1),
              let croppingFlag = reader.readBit()
        else { return nil }

        var cropLeft: UInt32 = 0, cropRight: UInt32 = 0, cropTop: UInt32 = 0, cropBottom: UInt32 = 0
        if croppingFlag == 1 {
            guard let l = reader.readUE(), let r = reader.readUE(),
                  let t = reader.readUE(), let b = reader.readUE() else { return nil }
            cropLeft = l; cropRight = r; cropTop = t; cropBottom = b
        }

        let chromaArrayType = separateColourPlane ? 0 : chromaFormatIDC
        let cropUnitX: Int
        let cropUnitY: Int
        switch chromaArrayType {
        case 0:
            cropUnitX = 1
            cropUnitY = 2 - Int(frameMbsOnly)
        case 1:
            cropUnitX = 2
            cropUnitY = 2 * (2 - Int(frameMbsOnly))
        case 2:
            cropUnitX = 2
            cropUnitY = 2 - Int(frameMbsOnly)
        default:
            cropUnitX = 1
            cropUnitY = 2 - Int(frameMbsOnly)
        }

        let rawWidth = (Int(picWidthInMbsMinus1) + 1) * 16
        let rawHeight = (2 - Int(frameMbsOnly)) * (Int(picHeightInMapUnitsMinus1) + 1) * 16
        let width = rawWidth - (Int(cropLeft) + Int(cropRight)) * cropUnitX
        let height = rawHeight - (Int(cropTop) + Int(cropBottom)) * cropUnitY
        guard width > 0, height > 0, width <= 16_384, height <= 16_384 else { return nil }
        return IPTVStreamDimensions(width: width, height: height)
    }

    static func parseHEVCSPS(_ payload: [UInt8]) -> IPTVStreamDimensions? {
        let rbsp = removeEmulationPreventionBytes(payload)
        var reader = BitReader(rbsp)
        guard reader.skipBits(4),
              let maxSubLayersMinus1 = reader.readBits(3),
              reader.skipBits(1)
        else { return nil }

        guard reader.skipBits(2 + 1 + 5 + 32 + 48 + 8) else { return nil }
        var subLayerProfilePresent: [Bool] = []
        var subLayerLevelPresent: [Bool] = []
        for _ in 0..<Int(maxSubLayersMinus1) {
            guard let pp = reader.readBit(), let lp = reader.readBit() else { return nil }
            subLayerProfilePresent.append(pp == 1)
            subLayerLevelPresent.append(lp == 1)
        }
        if maxSubLayersMinus1 > 0 {
            for _ in Int(maxSubLayersMinus1)..<8 {
                guard reader.skipBits(2) else { return nil }
            }
        }
        for i in 0..<Int(maxSubLayersMinus1) {
            if subLayerProfilePresent[i] {
                guard reader.skipBits(2 + 1 + 5 + 32 + 48) else { return nil }
            }
            if subLayerLevelPresent[i] {
                guard reader.skipBits(8) else { return nil }
            }
        }

        guard reader.readUE() != nil,
              let chromaFormatIDC = reader.readUE()
        else { return nil }
        if chromaFormatIDC == 3 {
            guard reader.skipBits(1) else { return nil }
        }
        guard let picWidth = reader.readUE(),
              let picHeight = reader.readUE(),
              let conformanceWindow = reader.readBit()
        else { return nil }

        var cropLeft: UInt32 = 0, cropRight: UInt32 = 0, cropTop: UInt32 = 0, cropBottom: UInt32 = 0
        if conformanceWindow == 1 {
            guard let l = reader.readUE(), let r = reader.readUE(),
                  let t = reader.readUE(), let b = reader.readUE() else { return nil }
            cropLeft = l; cropRight = r; cropTop = t; cropBottom = b
        }

        let subWidthC = (chromaFormatIDC == 1 || chromaFormatIDC == 2) ? 2 : 1
        let subHeightC = (chromaFormatIDC == 1) ? 2 : 1
        let width = Int(picWidth) - (Int(cropLeft) + Int(cropRight)) * subWidthC
        let height = Int(picHeight) - (Int(cropTop) + Int(cropBottom)) * subHeightC
        guard width > 0, height > 0, width <= 16_384, height <= 16_384 else { return nil }
        return IPTVStreamDimensions(width: width, height: height)
    }

    private struct BitReader {
        let bytes: [UInt8]
        var bitOffset = 0

        init(_ bytes: [UInt8]) { self.bytes = bytes }

        mutating func readBit() -> UInt32? {
            let byteIndex = bitOffset >> 3
            guard byteIndex < bytes.count else { return nil }
            let shift = 7 - (bitOffset & 7)
            bitOffset += 1
            return UInt32((bytes[byteIndex] >> shift) & 1)
        }

        mutating func readBits(_ count: Int) -> UInt32? {
            guard count >= 0, count <= 32, bitOffset + count <= bytes.count * 8 else { return nil }
            var value: UInt32 = 0
            for _ in 0..<count {
                guard let bit = readBit() else { return nil }
                value = (value << 1) | bit
            }
            return value
        }

        mutating func skipBits(_ count: Int) -> Bool {
            guard count >= 0, bitOffset + count <= bytes.count * 8 else { return false }
            bitOffset += count
            return true
        }

        mutating func readUE() -> UInt32? {
            var leadingZeros = 0
            while true {
                guard let bit = readBit() else { return nil }
                if bit == 1 { break }
                leadingZeros += 1
                if leadingZeros > 31 { return nil }
            }
            if leadingZeros == 0 { return 0 }
            guard let suffix = readBits(leadingZeros) else { return nil }
            return ((1 as UInt32) << leadingZeros) - 1 + suffix
        }

        mutating func readSE() -> Int32? {
            guard let code = readUE() else { return nil }
            let magnitude = Int32((code + 1) >> 1)
            return (code & 1) == 1 ? magnitude : -magnitude
        }
    }
}
