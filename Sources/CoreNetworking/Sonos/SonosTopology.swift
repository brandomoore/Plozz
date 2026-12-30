import Foundation

/// Parsed device description (`/xml/device_description.xml`).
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

/// A room from `GetZoneGroupState`.
struct SonosTopologyRoom: Equatable {
    struct Satellite: Equatable {
        var uuid: String
        var name: String
        var host: String?
        /// Channel codes from `HTSatChanMapSet`, e.g. `["SW"]`.
        var channels: [String]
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

    /// `ip:port` from a `Location` URL.
    static func host(fromLocation location: String?) -> String? {
        guard let location, let url = URL(string: location), let host = url.host else { return nil }
        return "\(host):\(url.port ?? 1400)"
    }

    /// Parses the (already unescaped) `ZoneGroupState` document into visible rooms.
    static func rooms(fromZoneGroupState xml: String) -> [SonosTopologyRoom] {
        guard let root = SonosXML.parse(xml) else { return [] }
        var rooms: [SonosTopologyRoom] = []
        collect(root, into: &rooms)
        return rooms
    }

    /// Every speaker the household lists: rooms, satellites and hidden members.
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
                let map = channelMap(member.attributes["HTSatChanMapSet"])
                let nested = member.children.filter { $0.name == "Satellite" }
                // Bonded speakers appear either as nested <Satellite> or as invisible members.
                let hidden = members.filter {
                    $0.attributes["Invisible"] == "1" && map[$0.attributes["UUID"] ?? ""] != nil
                }
                let satNodes = nested + (nested.isEmpty ? hidden : [])
                let satellites: [SonosTopologyRoom.Satellite] = satNodes.compactMap { sat in
                    guard let satID = sat.attributes["UUID"], satID != uuid else { return nil }
                    return .init(
                        uuid: satID,
                        name: sat.attributes["ZoneName"] ?? "",
                        host: host(fromLocation: sat.attributes["Location"]),
                        channels: map[satID] ?? []
                    )
                }
                rooms.append(SonosTopologyRoom(
                    uuid: uuid,
                    name: member.attributes["ZoneName"] ?? "",
                    host: host(fromLocation: member.attributes["Location"]),
                    isHomeTheater: !map.isEmpty,
                    satellites: satellites
                ))
            }
            return
        }
        for child in node.children { collect(child, into: &rooms) }
    }

    /// `"RINCON_A:LF,RF;RINCON_B:SW"` → `[A: [LF,RF], B: [SW]]`.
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

    /// Display name for a bonded speaker whose model couldn't be fetched.
    static func fallbackName(channels: [String]) -> String {
        if channels.contains("SW") { return "Sub" }
        if channels.contains("LR") || channels.contains("RR") { return "Surround" }
        return "Speaker"
    }

    /// Maps the `HTAudioIn` value from `GetZoneInfo` to a label. Unknown / idle → `nil`.
    static func formatLabel(htAudioIn: String?) -> String? {
        guard let raw = htAudioIn?.trimmingCharacters(in: .whitespaces), let code = Int(raw) else { return nil }
        switch code {
        case 2: return "Stereo"
        case 7: return "Dolby Digital 2.0"
        case 18: return "Dolby Digital 5.1"
        case 33: return "DTS Digital Surround"
        case 59: return "Dolby Digital Plus"
        case 63: return "Dolby Atmos"
        default: return nil
        }
    }
}
