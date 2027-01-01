import CoreModels
import Foundation

public enum LiveTVChannelRegion {
    public static func places(for channel: LiveTVChannel, country: String? = nil) -> [String] {
        let groups = channel.groups ?? [channel.category]
        let resolved = country ?? inferredCountry(channel: channel, groups: groups)
        return places(name: channel.name, groups: groups, country: resolved)
    }

    public static func region(for channel: LiveTVChannel) -> String? {
        label(for: places(for: channel))
    }

    public static func label(for places: [String]) -> String? {
        places.isEmpty ? nil : places.joined(separator: "-")
    }

    public static func places(name: String, groups: [String], country: String? = nil) -> [String] {
        let resolved = country ?? inferredCountry(name: name, groups: groups)
        let places = LiveTVRegionParser.places(inRawName: name, country: resolved)
        guard !places.isEmpty else { return [] }
        switch LiveTVChannelKind.classify(name: name, groups: groups) {
        case .linear, .fast:
            return places
        case .sectionMarker, .event, .radio, .showLoop:
            return []
        }
    }

    private static func inferredCountry(channel: LiveTVChannel, groups: [String]) -> String? {
        if let code = channel.country.flatMap({ LiveTVChannel.metadataValues($0).first })?.uppercased(), !code.isEmpty {
            return code == "UK" ? "GB" : code
        }
        if let tagCode = channel.tags.lazy.compactMap(\.country).first?.uppercased() {
            return tagCode == "UK" ? "GB" : tagCode
        }
        return inferredCountry(name: channel.name, groups: groups)
    }

    private static func inferredCountry(name: String, groups: [String]) -> String? {
        for group in groups {
            if let bar = group.firstIndex(of: "|") {
                let raw = group[..<bar].trimmingCharacters(in: .whitespaces).uppercased()
                let code = raw == "UK" ? "GB" : raw
                if code == "CA" || code == "US" || LiveTVPlaceNames.countryTables[code] != nil {
                    return code
                }
            }
        }
        if let code = IPTVChannelName.split(name).tags.lazy.compactMap(\.country).first?.uppercased() {
            return code == "UK" ? "GB" : code
        }
        return nil
    }
}
