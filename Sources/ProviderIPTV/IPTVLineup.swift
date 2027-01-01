import CoreModels
import Foundation

struct IPTVLineupEntry: Equatable, Sendable {
    var id: String
    var title: String
    var channelNumber: Int?
    var posterURL: URL?
    var tags: [String]
    var guideID: String?
    var guideName: String?
    var guideCountry: String?
    var guideLanguage: String?
    var replayAvailability: LiveTVReplayAvailability?
    var isAdult: Bool

    init(_ record: IPTVRecord) {
        id = record.item.id
        title = record.item.title
        channelNumber = record.channelNumber
        posterURL = record.item.posterURL
        tags = record.item.tags
        guideID = record.guideID
        guideName = record.guideName
        guideCountry = record.guideCountry
        guideLanguage = record.guideLanguage
        replayAvailability = record.replay?.availability
        isAdult = record.item.officialRating == "18+"
    }

    private init(
        id: String, title: String, channelNumber: Int?, posterURL: URL?, tags: [String],
        guideID: String?, guideName: String?, guideCountry: String?, guideLanguage: String?,
        replayAvailability: LiveTVReplayAvailability?, isAdult: Bool = false
    ) {
        self.id = id
        self.title = title
        self.channelNumber = channelNumber
        self.posterURL = posterURL
        self.tags = tags
        self.guideID = guideID
        self.guideName = guideName
        self.guideCountry = guideCountry
        self.guideLanguage = guideLanguage
        self.replayAvailability = replayAvailability
        self.isAdult = isAdult
    }

    private static let version: UInt8 = 5
    private static let absent = UInt32.max

    static func encode(_ entries: [IPTVLineupEntry]) -> Data? {
        guard entries.count < Int(absent) else { return nil }
        var tagTable: [String] = []
        var tagIndices: [String: UInt32] = [:]
        var encodedTags: [[UInt32]] = []
        encodedTags.reserveCapacity(entries.count)
        for entry in entries {
            guard entry.tags.count < Int(absent) else { return nil }
            var indices: [UInt32] = []
            indices.reserveCapacity(entry.tags.count)
            for tag in entry.tags {
                if let existing = tagIndices[tag] {
                    indices.append(existing)
                } else {
                    guard tagTable.count < Int(absent), tag.utf8.count < Int(absent) else { return nil }
                    let idx = UInt32(tagTable.count)
                    tagTable.append(tag)
                    tagIndices[tag] = idx
                    indices.append(idx)
                }
            }
            encodedTags.append(indices)
        }

        var bytes: [UInt8] = [version]
        bytes.reserveCapacity(entries.count * 96 + tagTable.count * 24)
        func append(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }
        func append(_ text: String?) -> Bool {
            guard let text else { append(absent); return true }
            let utf8 = text.utf8
            guard utf8.count < Int(absent) else { return false }
            append(UInt32(utf8.count))
            bytes.append(contentsOf: utf8)
            return true
        }

        append(UInt32(tagTable.count))
        for tag in tagTable { guard append(tag) else { return nil } }

        append(UInt32(entries.count))
        for (offset, entry) in entries.enumerated() {
            let number: UInt32
            if let channelNumber = entry.channelNumber {
                guard let valid = UInt32(exactly: channelNumber), valid != absent else { return nil }
                number = valid
            } else {
                number = absent
            }
            guard append(entry.id), append(entry.title) else { return nil }
            append(number)
            guard append(entry.posterURL?.absoluteString),
                  append(entry.guideID), append(entry.guideName), append(entry.guideCountry),
                  append(entry.guideLanguage) else { return nil }
            let indices = encodedTags[offset]
            append(UInt32(indices.count))
            for idx in indices { append(idx) }
            append(entry.replayAvailability.map { UInt32($0.retentionDays) } ?? absent)
            guard append(entry.replayAvailability?.xtreamTimeZoneID) else { return nil }
            bytes.append(entry.isAdult ? 1 : 0)
        }
        return Data(bytes)
    }

    static func decode(_ data: Data, includePosterURLs: Bool = true) -> [IPTVLineupEntry]? {
        data.withUnsafeBytes { buffer -> [IPTVLineupEntry]? in
            var offset = 0
            func integer() -> UInt32? {
                guard buffer.count - offset >= 4 else { return nil }
                defer { offset += 4 }
                return UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            func text() -> String?? {
                guard let length = integer() else { return nil }
                if length == absent { return .some(nil) }
                guard buffer.count - offset >= Int(length) else { return nil }
                defer { offset += Int(length) }
                let slice = UnsafeRawBufferPointer(rebasing: buffer[offset..<offset + Int(length)])
                return .some(String(decoding: slice, as: UTF8.self))
            }
            func skipText() -> Bool {
                guard let length = integer() else { return false }
                if length == absent { return true }
                guard buffer.count - offset >= Int(length) else { return false }
                offset += Int(length)
                return true
            }
            guard let storedVersion = buffer.first,
                  storedVersion == version || storedVersion == 4 || storedVersion == 3 || storedVersion == 1 else { return nil }
            offset = 1
            var tagTable: [String] = []
            if storedVersion >= 4 {
                guard let tableCount = integer(),
                      Int(tableCount) <= (buffer.count - offset) / 4 else { return nil }
                tagTable.reserveCapacity(Int(tableCount))
                for _ in 0..<tableCount {
                    guard case .some(.some(let tag)) = text() else { return nil }
                    tagTable.append(tag)
                }
            }
            guard let count = integer() else { return nil }
            var entries: [IPTVLineupEntry] = []
            let minEntryBytes = storedVersion >= 5 ? 41 : storedVersion >= 4 ? 40 : 32
            guard Int(count) <= (buffer.count - offset) / minEntryBytes else { return nil }
            entries.reserveCapacity(Int(count))
            for _ in 0..<count {
                guard case .some(.some(let id)) = text(), case .some(.some(let title)) = text() else { return nil }
                let channelNumber: Int?
                if storedVersion >= 4 {
                    guard let rawNumber = integer() else { return nil }
                    channelNumber = rawNumber == absent ? nil : Int(rawNumber)
                } else {
                    guard let number = text() else { return nil }
                    if let number {
                        guard let value = Int(number) else { return nil }
                        channelNumber = value
                    } else {
                        channelNumber = nil
                    }
                }
                let posterURL: URL?
                if includePosterURLs {
                    guard let poster = text() else { return nil }
                    if let poster {
                        guard let value = URL(string: poster) else { return nil }
                        posterURL = value
                    } else {
                        posterURL = nil
                    }
                } else {
                    guard skipText() else { return nil }
                    posterURL = nil
                }
                guard let guideID = text(), let guideName = text(), let guideCountry = text() else { return nil }
                let guideLanguage: String?
                if storedVersion >= 3 {
                    guard let language = text() else { return nil }
                    guideLanguage = language
                } else { guideLanguage = nil }
                guard let tagCount = integer(),
                      Int(tagCount) <= (buffer.count - offset) / 4 else { return nil }
                var tags: [String] = []
                tags.reserveCapacity(Int(tagCount))
                if storedVersion >= 4 {
                    for _ in 0..<tagCount {
                        guard let idx = integer(), Int(idx) < tagTable.count else { return nil }
                        tags.append(tagTable[Int(idx)])
                    }
                } else {
                    for _ in 0..<tagCount {
                        guard case .some(.some(let tag)) = text() else { return nil }
                        tags.append(tag)
                    }
                }
                var availability: LiveTVReplayAvailability?
                if storedVersion >= 3 {
                    guard let days = integer(), let zone = text() else { return nil }
                    if days != absent {
                        guard let valid = LiveTVReplayAvailability(retentionDays: Int(days), xtreamTimeZoneID: zone)
                        else { return nil }
                        availability = valid
                    } else if zone != nil { return nil }
                }
                var isAdult = false
                if storedVersion >= 5 {
                    guard offset < buffer.count else { return nil }
                    let flag = buffer[offset]
                    guard flag == 0 || flag == 1 else { return nil }
                    offset += 1
                    isAdult = flag == 1
                }
                entries.append(IPTVLineupEntry(
                    id: id, title: title, channelNumber: channelNumber, posterURL: posterURL, tags: tags,
                    guideID: guideID, guideName: guideName, guideCountry: guideCountry, guideLanguage: guideLanguage,
                    replayAvailability: availability, isAdult: isAdult
                ))
            }
            return offset == buffer.count ? entries : nil
        }
    }
}
