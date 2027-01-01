import Foundation

public struct PlayedStreamFacts: Codable, Hashable, Sendable {
    public var probe: ProbedStreamFacts
    public var audioLanguage: String?
    public var audioLanguages: [String]

    public init(probe: ProbedStreamFacts, audioLanguage: String? = nil, audioLanguages: [String] = []) {
        self.probe = probe
        self.audioLanguage = Self.language(audioLanguage)
        var seen = Set<String>()
        self.audioLanguages = audioLanguages.compactMap(Self.language).filter { seen.insert($0).inserted }
    }

    public init?(engine facts: EngineProbedSourceFacts, audioTracks: [MediaTrack]) {
        guard let width = facts.videoWidth, let height = facts.videoHeight, width > 0, height > 0 else { return nil }
        self.init(
            probe: ProbedStreamFacts(
                videoWidth: width,
                videoHeight: height,
                videoRangeType: facts.range.map(Self.rangeType),
                audioCodec: facts.audioCodec?.lowercased(),
                audioChannels: facts.audioChannels.flatMap { $0 > 0 ? $0 : nil },
                audioIsAtmos: facts.audioIsAtmos
            ),
            audioLanguage: facts.activeAudioTrack?.language,
            audioLanguages: audioTracks.filter { $0.kind == .audio }.compactMap(\.language)
        )
    }

    private static func language(_ raw: String?) -> String? {
        guard let code = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !code.isEmpty, !["und", "unk", "unknown", "zxx", "mis", "mul"].contains(code) else { return nil }
        return code
    }

    private static func rangeType(_ range: SourceDynamicRange) -> String {
        switch range {
        case .sdr: "SDR"
        case .hlg: "HLG"
        case .hdr10: "HDR10"
        case .hdr10Plus: "HDR10Plus"
        case .dolbyVision: "DOVI"
        }
    }
}

public protocol PlayedStreamFactsRecording: Sendable {
    func recordPlayedStreamFacts(_ facts: PlayedStreamFacts, itemID: String) async
}

public extension MediaItem {
    func applyingPlayedStreamFacts(_ played: PlayedStreamFacts) -> MediaItem {
        var copy = applyingSupplementalStreamFacts(played.probe)
        guard var info = copy.mediaInfo else { return copy }
        if info.video?.width != nil || info.video?.height != nil { info.declaredResolution = nil }
        if info.audio != nil, info.audio?.language == nil { info.audio?.language = played.audioLanguage }
        if info.audioLanguages?.isEmpty != false, !played.audioLanguages.isEmpty {
            info.audioLanguages = played.audioLanguages
        }
        copy.mediaInfo = info
        return copy
    }
}
