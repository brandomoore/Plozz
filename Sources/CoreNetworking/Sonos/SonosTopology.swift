import Foundation

struct SonosDeviceDescription: Equatable {
    var uuid: String
    var roomName: String
    var modelName: String

    init?(data: Data) {
        guard let root = SonosXML.parse(data), let device = root.first("device"),
              let udn = device.childText("UDN") else { return nil }
        uuid = udn.hasPrefix("uuid:") ? String(udn.dropFirst(5)) : udn
        roomName = device.childText("roomName") ?? device.childText("friendlyName") ?? ""
        var model = device.childText("displayName") ?? device.childText("modelName") ?? "Sonos"
        if model.hasPrefix("Sonos "), model.count > 6 { model = String(model.dropFirst(6)) }
        modelName = model
    }
}

struct SonosTopologyRoom: Equatable {
    enum SatelliteRole: Sendable, Equatable {
        case sub
        case surround
        case stereoPair
        case speaker

        init(channels: [String]) {
            if channels.contains("SW") {
                self = .sub
            } else if channels.contains("LR") || channels.contains("RR") {
                self = .surround
            } else if channels.contains("LF") || channels.contains("RF") {
                self = .stereoPair
            } else {
                self = .speaker
            }
        }
    }

    struct Satellite: Equatable {
        var uuid: String
        var name: String
        var host: String?
        var channels: [String]
        var role: SatelliteRole { SatelliteRole(channels: channels) }
    }

    var uuid: String
    var name: String
    var host: String?
    var isHomeTheater: Bool
    var satellites: [Satellite]
}

enum SonosTopology {
    static let homeTheaterModelMarkers = ["beam", "arc", "ray", "playbar", "playbase"]

    static func looksLikeSoundbar(model: String) -> Bool {
        let lower = model.lowercased()
        return homeTheaterModelMarkers.contains { lower.contains($0) }
    }

    static func host(fromLocation location: String?) -> String? {
        SonosNetworkPolicy.validatedHost(fromLocation: location)
    }

    static func rooms(fromZoneGroupState xml: String) -> [SonosTopologyRoom] {
        guard let root = SonosXML.parse(xml) else { return [] }
        var rooms: [SonosTopologyRoom] = []
        collect(root, into: &rooms)
        return rooms
    }

    static func memberUUIDs(inZoneGroupState xml: String) -> Set<String> {
        guard let root = SonosXML.parse(xml) else { return [] }
        var uuids = Set<String>()
        func visit(_ node: SonosXMLNode) {
            if node.name == "ZoneGroupMember" || node.name == "Satellite", let uuid = node.attributes["UUID"] { uuids.insert(uuid) }
            node.children.forEach(visit)
        }
        visit(root)
        return uuids
    }

    private static func collect(_ node: SonosXMLNode, into rooms: inout [SonosTopologyRoom]) {
        if node.name == "ZoneGroup" {
            let members = node.children.filter { $0.name == "ZoneGroupMember" }
            for member in members where member.attributes["Invisible"] != "1" {
                guard let uuid = member.attributes["UUID"] else { continue }
                let htMap = channelMap(member.attributes["HTSatChanMapSet"])
                let stereoMap = channelMap(member.attributes["ChannelMapSet"])
                let combinedMap = htMap.isEmpty ? stereoMap : htMap
                let nested = member.children.filter { $0.name == "Satellite" }
                let hidden = members.filter {
                    $0.attributes["Invisible"] == "1" && combinedMap[$0.attributes["UUID"] ?? ""] != nil
                }
                let satNodes = nested + (nested.isEmpty ? hidden : [])
                let satellites: [SonosTopologyRoom.Satellite] = satNodes.compactMap { sat in
                    guard let satID = sat.attributes["UUID"], satID != uuid else { return nil }
                    return .init(
                        uuid: satID,
                        name: sat.attributes["ZoneName"] ?? "",
                        host: host(fromLocation: sat.attributes["Location"]),
                        channels: combinedMap[satID] ?? []
                    )
                }
                let hasHomeTheaterChannels = !htMap.isEmpty && (
                    htMap.values.contains { $0.contains("SW") || $0.contains("LR") || $0.contains("RR") || $0.contains("C") }
                        || satellites.contains { $0.role == .sub || $0.role == .surround }
                )
                rooms.append(SonosTopologyRoom(
                    uuid: uuid,
                    name: member.attributes["ZoneName"] ?? "",
                    host: host(fromLocation: member.attributes["Location"]),
                    isHomeTheater: hasHomeTheaterChannels,
                    satellites: satellites
                ))
            }
            return
        }
        for child in node.children { collect(child, into: &rooms) }
    }

    static func channelMap(_ value: String?) -> [String: [String]] {
        guard let value, !value.isEmpty else { return [:] }
        var result: [String: [String]] = [:]
        for entry in value.split(separator: ";") {
            let parts = entry.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            result[String(parts[0])] = parts[1].split(separator: ",").map(String.init)
        }
        return result
    }

    static func fallbackName(role: SonosTopologyRoom.SatelliteRole) -> String {
        switch role {
        case .sub: "Sub"
        case .surround: "Surround"
        case .stereoPair, .speaker: "Speaker"
        }
    }

    static func fallbackName(channels: [String]) -> String {
        fallbackName(role: SonosTopologyRoom.SatelliteRole(channels: channels))
    }

    static func formatLabel(htAudioIn: String?) -> String? {
        guard let raw = htAudioIn?.trimmingCharacters(in: .whitespaces), let code = Int(raw) else { return nil }
        switch code {
        case 2: return "Stereo"
        case 7: return "Dolby Digital 2.0"
        case 18: return "Dolby Digital 5.1"
        case 22: return "Dolby Digital 2.0"
        case 33: return "DTS Digital Surround"
        case 51: return "Dolby Digital Plus 2.0"
        case 52: return "Dolby Digital Plus 5.1"
        case 58, 62: return "Dolby TrueHD"
        case 59: return "Dolby Digital Plus"
        case 60: return "Multichannel PCM 5.1"
        case 61: return "Multichannel PCM 7.1"
        case 63: return "Dolby Atmos"
        case 64: return "Dolby Atmos (MAT)"
        case 33554434: return "Stereo PCM"
        case 33554450: return "Multichannel PCM 5.1"
        case 33554454: return "Multichannel PCM 7.1"
        case 33554491: return "Dolby Atmos (DD+)"
        case 33554494: return "Dolby TrueHD"
        case 33554495: return "Dolby Atmos (TrueHD)"
        case 33554496: return "Dolby Atmos (MAT)"
        default: return nil
        }
    }
}
