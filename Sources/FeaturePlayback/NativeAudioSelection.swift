#if canImport(AVFoundation)
import AVFoundation
import AudioToolbox
import CoreModels

/// The audible group's options are the selectable identities. A provider ID,
/// MP4 track ID, and position in that group are not interchangeable.
struct NativeAudioSelection {
    struct Choice {
        let option: AVMediaSelectionOption
        let track: MediaTrack
        let facts: MediaSourceMetadata.AudioStream
    }

    let group: AVMediaSelectionGroup
    let choices: [Choice]

    func preferredChoice(for request: PlaybackRequest) -> Choice? {
        // A joined option keeps its verified provider ID, but AVFoundation may
        // have filled in fields that weren't in the saved provider signature.
        if let source = request.preferredAudioTrack(in: request.audioTracks),
           let joined = choices.first(where: { $0.track.id == source.id }) { return joined }
        guard let native = request.preferredAudioTrack(in: choices.map(\.track)) else { return nil }
        return choices.first { $0.track.id == native.id }
    }

    static func read(group: AVMediaSelectionGroup, asset: AVAsset, provider: [MediaTrack]) async -> Self {
        let options = group.options.filter(\.isPlayable)
        guard !options.isEmpty else { return Self(group: group, choices: []) }
        var records: [MediaTrack] = []
        for (index, option) in options.enumerated() {
            let metadata = option.commonMetadata + option.availableMetadataFormats.flatMap { option.metadata(forFormat: $0) }
            let name = await sourceName(in: metadata)
            let codecs = Set(option.mediaSubTypes.map { NativeStreamDetailsReader.audioCodec($0.uint32Value) })
            records.append(MediaTrack(
                id: index, kind: .audio, displayTitle: name ?? option.displayName,
                sourceTitle: name, language: option.extendedLanguageTag ?? option.locale?.identifier,
                codec: codecs.count == 1 ? codecs.first : nil,
                isDefault: group.defaultOption == option,
                isVisualImpaired: option.hasMediaCharacteristic(.describesVideoForAccessibility)
            ))
        }

        var assetRecords: [MediaTrack] = []
        var assetFacts: [MediaSourceMetadata.AudioStream] = []
        for track in (try? await asset.loadTracks(withMediaType: .audio)) ?? [] {
            guard !Task.isCancelled else { break }
            let name = await sourceName(in: (try? await track.load(.metadata)) ?? [])
            let language = try? await track.load(.extendedLanguageTag)
            var facts = MediaSourceMetadata.AudioStream()
            if let description = try? await track.load(.formatDescriptions).first {
                facts = NativeStreamDetailsReader.audioStream(description)
                facts.channelLayout = layoutName(description)
            }
            if let rate = try? await track.load(.estimatedDataRate), rate.isFinite, rate > 0, rate < Float(Int.max) {
                facts.bitrate = Int(rate.rounded())
            }
            assetRecords.append(MediaTrack(
                id: Int(track.trackID), kind: .audio, displayTitle: name ?? "", sourceTitle: name,
                language: language, codec: facts.codec, channels: facts.channels
            ))
            assetFacts.append(facts)
        }

        let facts = records.indices.map { index in
            // isEnabled can still describe the previous soundtrack after a
            // confirmed paused switch. Never use it to identify an option.
            if let match = counterpart(index, in: records, other: assetRecords) { return assetFacts[match] }
            return .init(codec: records[index].codec)
        }
        for index in records.indices { records[index].channels = facts[index].channels }

        var nextID = 0
        let reserved = Set(provider.map(\.id))
        let choices = records.indices.map { index in
            var row = records[index]
            if let match = counterpart(index, in: records, other: provider),
               provider.filter({ $0.id == provider[match].id }).count == 1 {
                row = provider[match]
                row.sourceTitle = row.sourceTitle ?? records[index].sourceTitle
                row.language = row.language ?? records[index].language
                row.codec = row.codec ?? facts[index].codec
                row.channels = row.channels ?? facts[index].channels
            } else {
                while reserved.contains(nextID) { nextID += 1 }
                row.id = nextID
                nextID += 1
            }
            return Choice(option: options[index], track: row, facts: facts[index])
        }
        return Self(group: group, choices: choices)
    }

    /// Only join inventories when the evidence identifies one row in both
    /// directions. Otherwise keep a native menu row instead of guessing order.
    private static func counterpart(_ index: Int, in rows: [MediaTrack], other: [MediaTrack]) -> Int? {
        func match(_ row: MediaTrack, in list: [MediaTrack]) -> Int? {
            let compatible = list.indices.filter {
                let candidate = list[$0]
                if let title = row.sourceTitle, let otherTitle = candidate.sourceTitle,
                   title.caseInsensitiveCompare(otherTitle) != .orderedSame { return false }
                return (row.language == nil || candidate.language == nil || LanguageMatch.matches(row.language, candidate.language))
                    && (row.codec == nil || candidate.codec == nil || row.codec?.lowercased() == candidate.codec?.lowercased())
                    && (row.channels == nil || candidate.channels == nil || row.channels == candidate.channels)
            }
            let names = Set([row.sourceTitle, row.displayTitle].compactMap { $0?.lowercased() }.filter { !$0.isEmpty })
            let named = compatible.filter { i in
                [list[i].sourceTitle, list[i].displayTitle].contains { $0.map { names.contains($0.lowercased()) } == true }
            }
            if named.count == 1 { return named[0] }
            guard compatible.count == 1 else { return nil }
            let index = compatible[0]
            let candidate = list[index]
            guard LanguageMatch.matches(row.language, candidate.language)
                    || (row.codec != nil && candidate.codec != nil)
                    || (row.channels != nil && candidate.channels != nil) else { return nil }
            return index
        }
        guard let i = match(rows[index], in: other), match(other[i], in: rows) == index else { return nil }
        return i
    }

    private static func sourceName(in metadata: [AVMetadataItem]) async -> String? {
        for entry in metadata {
            guard entry.commonKey == .commonKeyTitle || entry.identifier == .quickTimeUserDataTrackName
                    || entry.identifier?.rawValue == "uiso/name" || entry.identifier?.rawValue == "m3u8/NAME" else { continue }
            if let value = try? await entry.load(.stringValue), !value.isEmpty { return value }
            // MP4 user-data names can be exposed as bytes rather than a string.
            if let data = try? await entry.load(.dataValue), let value = String(data: data, encoding: .utf8), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private static func layoutName(_ description: CMFormatDescription) -> String? {
        var size = 0
        guard let layout = CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &size),
              let layoutSize = UInt32(exactly: size) else { return nil }
        var name: Unmanaged<CFString>?
        var nameSize = UInt32(MemoryLayout.size(ofValue: name))
        guard AudioFormatGetProperty(kAudioFormatProperty_ChannelLayoutSimpleName,
                                     layoutSize, layout, &nameSize, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }
}
#endif
