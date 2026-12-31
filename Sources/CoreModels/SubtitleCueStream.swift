import Foundation
import CoreGraphics

public enum SubtitleFormat: String, Sendable, Equatable, Codable, CaseIterable {
    case srt
    case webVTT
    case ass
    case ssa
    case pgs
    case dvbSub
    case dvdSub
    case ttml
    case unknown

    public var isASSFamily: Bool { self == .ass || self == .ssa }

    public var isImageBased: Bool { self == .pgs || self == .dvbSub || self == .dvdSub }
}

public struct SubtitleFontAttachment: Sendable, Equatable {
    public var fileName: String
    public var data: Data

    public init(fileName: String, data: Data) {
        self.fileName = fileName
        self.data = data
    }
}

public struct SubtitleStreamMetadata: Sendable, Equatable {
    public var format: SubtitleFormat
    public var language: String?
    public var title: String?  // l10n:content — subtitle track title from the file/provider
    public var sourceTrackID: Int?
    public var isForced: Bool
    public var isHearingImpaired: Bool
    public var assHeader: String?
    public var fontAttachments: [SubtitleFontAttachment]
    public var referenceSize: CGSize?

    public init(
        format: SubtitleFormat,
        language: String? = nil,
        title: String? = nil,  // l10n:content — subtitle track title from the file/provider
        sourceTrackID: Int? = nil,
        isForced: Bool = false,
        isHearingImpaired: Bool = false,
        assHeader: String? = nil,
        fontAttachments: [SubtitleFontAttachment] = [],
        referenceSize: CGSize? = nil
    ) {
        self.format = format
        self.language = language
        self.title = title
        self.sourceTrackID = sourceTrackID
        self.isForced = isForced
        self.isHearingImpaired = isHearingImpaired
        self.assHeader = assHeader
        self.fontAttachments = fontAttachments
        self.referenceSize = referenceSize
    }
}

public struct SubtitleCueStream: Identifiable, Sendable {
    public let id: Int
    public var metadata: SubtitleStreamMetadata
    public var cues: [SubtitleCue]

    public init(id: Int, metadata: SubtitleStreamMetadata, cues: [SubtitleCue]) {
        self.id = id
        self.metadata = metadata
        self.cues = cues
    }

    public var isEmpty: Bool { cues.isEmpty }
}

public extension Array where Element == SubtitleCue {
    func placedInPlaylist(_ ranges: [Range<Double>]) -> [SubtitleCue] {
        var placed: [SubtitleCue] = []
        for range in ranges {
            for cue in self {
                let start = Swift.max(range.lowerBound, range.lowerBound + cue.start)
                let end = Swift.min(range.upperBound, range.lowerBound + cue.end)
                guard start < end else { continue }
                placed.append(SubtitleCue(id: placed.count, start: start, end: end, body: cue.body))
            }
        }
        return placed
    }
}

extension SubtitleCueStream: Equatable {
    public static func == (lhs: SubtitleCueStream, rhs: SubtitleCueStream) -> Bool {
        lhs.id == rhs.id && lhs.metadata == rhs.metadata && lhs.cues == rhs.cues
    }
}
