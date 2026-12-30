import Foundation
import CoreModels

/// Finds Sonos rooms on the LAN and reads / writes their settings over UPnP SOAP.
///
/// Discovery: SSDP `ZonePlayer` search; if multicast is unavailable (no
/// entitlement / blocked) it falls back to probing the local subnet on port 1400.
public struct SonosClient: SonosDiscovering, SonosControlling {
    typealias SSDPSearch = @Sendable (TimeInterval) async -> [String]
    typealias SubnetHosts = @Sendable () -> [String]

    private let soap: SonosSOAP
    private let ssdp: SSDPSearch
    private let subnetHosts: SubnetHosts

    public init(session: URLSession = .shared) {
        self.init(
            transport: URLSessionSonosTransport(session: session),
            ssdp: { timeout in
                await Task.detached(priority: .utility) { SonosSSDP.search(timeout: timeout) }.value
            },
            subnetHosts: { LocalSubnetScanner.allHostAddresses().map { "\($0):1400" } }
        )
    }

    init(transport: SonosHTTPTransport, ssdp: @escaping SSDPSearch, subnetHosts: @escaping SubnetHosts) {
        self.soap = SonosSOAP(transport: transport)
        self.ssdp = ssdp
        self.subnetHosts = subnetHosts
    }

    // MARK: Discovery

    public func discover(timeout: Duration) async throws -> [SonosPlayer] {
        let seconds = max(0.5, Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18)
        var hosts = await ssdp(seconds)
        var described = await describe(hosts: hosts)
        if described.isEmpty {
            try Task.checkCancellation()
            hosts = subnetHosts()
            described = await describe(hosts: hosts, probeTimeout: 0.8, maxConcurrent: 64)
        }
        try Task.checkCancellation()
        guard !described.isEmpty else { return [] }

        // A home can hold more than one Sonos household (a Kitchen on its own system beside the Living Room's home
        // theater), and a speaker's topology lists only its own household: ask one speaker of every household.
        var rooms: [SonosTopologyRoom] = []
        var listed = Set<String>()
        for entry in described where !listed.contains(entry.description.uuid) {
            let household = await topology(from: entry.host)
            for room in household.rooms where !rooms.contains(where: { $0.uuid == room.uuid }) { rooms.append(room) }
            listed.formUnion(household.members)
        }
        // A room that missed the search is still listed, with its address, by another speaker of its household.
        let missed = rooms.filter { room in !described.contains { $0.description.uuid == room.uuid } }
        described += await describe(hosts: missed.compactMap(\.host))
        return await players(from: described, rooms: rooms, listed: listed)
    }

    private func describe(
        hosts: [String],
        probeTimeout: TimeInterval? = nil,
        maxConcurrent: Int = 16
    ) async -> [(host: String, description: SonosDeviceDescription)] {
        let soap = self.soap
        var results: [(String, SonosDeviceDescription)] = []
        for start in stride(from: 0, to: hosts.count, by: max(1, maxConcurrent)) {
            let chunk = hosts[start..<min(start + max(1, maxConcurrent), hosts.count)]
            await withTaskGroup(of: (String, SonosDeviceDescription)?.self) { group in
                for host in chunk {
                    group.addTask {
                        guard let data = try? await soap.fetchDescription(host: host, timeout: probeTimeout),
                              let description = SonosDeviceDescription(data: data) else { return nil }
                        return (host, description)
                    }
                }
                for await result in group {
                    if let result { results.append(result) }
                }
            }
        }
        var seen = Set<String>()
        return results
            .filter { seen.insert($0.1.uuid).inserted }
            .sorted { $0.0 < $1.0 }
            .map { (host: $0.0, description: $0.1) }
    }

    /// The visible rooms of the speaker's household, and every speaker it lists (rooms, satellites, hidden members).
    private func topology(from host: String) async -> (rooms: [SonosTopologyRoom], members: Set<String>) {
        guard let output = try? await soap.call(host: host, service: .zoneGroupTopology, action: "GetZoneGroupState"),
              let state = output["ZoneGroupState"] else { return ([], []) }
        return (SonosTopology.rooms(fromZoneGroupState: state), SonosTopology.memberUUIDs(inZoneGroupState: state))
    }

    private func players(
        from described: [(host: String, description: SonosDeviceDescription)],
        rooms: [SonosTopologyRoom],
        listed: Set<String>
    ) async -> [SonosPlayer] {
        var players: [SonosPlayer] = []
        for entry in described {
            let description = entry.description
            let room = rooms.first { $0.uuid == description.uuid }
            // Listed by its household but not a visible room → a bonded satellite or hidden member. A speaker whose
            // household's topology couldn't be read stays as a room of its own.
            if listed.contains(description.uuid), room == nil { continue }

            var members: [String] = []
            for satellite in room?.satellites ?? [] {
                var name: String?
                if let host = satellite.host,
                   let data = try? await soap.fetchDescription(host: host),
                   let satelliteDescription = SonosDeviceDescription(data: data) {
                    name = satelliteDescription.modelName
                }
                members.append(name ?? SonosTopology.fallbackName(channels: satellite.channels))
            }
            let isHomeTheater = (room?.isHomeTheater ?? false)
                || !members.isEmpty
                || SonosTopology.looksLikeSoundbar(model: description.modelName)
            let roomName = room.map(\.name).flatMap { $0.isEmpty ? nil : $0 } ?? description.roomName
            players.append(SonosPlayer(
                id: description.uuid,
                roomName: roomName,
                modelName: description.modelName,
                host: entry.host,
                isHomeTheater: isHomeTheater,
                groupMembers: members
            ))
        }
        return players.sorted {
            if $0.isHomeTheater != $1.isHomeTheater { return $0.isHomeTheater }
            return $0.roomName.localizedStandardCompare($1.roomName) == .orderedAscending
        }
    }

    // MARK: Control

    public func isPresent(_ player: SonosPlayer) async -> Bool {
        guard let data = try? await soap.fetchDescription(host: player.host) else { return false }
        return SonosDeviceDescription(data: data)?.uuid == player.id
    }

    public func volume(of player: SonosPlayer) async throws -> SonosVolumeReading {
        async let volumeOutput = soap.call(
            host: player.host, service: .renderingControl, action: "GetVolume",
            arguments: [("InstanceID", "0"), ("Channel", "Master")]
        )
        async let muteOutput = try? soap.call(
            host: player.host, service: .renderingControl, action: "GetMute",
            arguments: [("InstanceID", "0"), ("Channel", "Master")]
        )
        guard let volume = (try await volumeOutput)["CurrentVolume"].flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }) else {
            throw SonosError.badResponse
        }
        let muted = await muteOutput?["CurrentMute"]?.trimmingCharacters(in: .whitespaces) == "1"
        return SonosVolumeReading(volume: volume, isMuted: muted)
    }

    public func state(of player: SonosPlayer) async throws -> SonosLiveState {
        async let volumeOutput = soap.call(
            host: player.host, service: .renderingControl, action: "GetVolume",
            arguments: [("InstanceID", "0"), ("Channel", "Master")]
        )
        async let muteOutput = try? soap.call(
            host: player.host, service: .renderingControl, action: "GetMute",
            arguments: [("InstanceID", "0"), ("Channel", "Master")]
        )
        async let night = eq("NightMode", on: player)
        async let dialog = eq("DialogLevel", on: player)
        async let surround = eq("SurroundLevel", on: player)
        async let musicSurround = eq("MusicSurroundLevel", on: player)
        async let sub = eq("SubGain", on: player)
        async let sync = eq("AudioDelay", on: player)
        async let bass = tone("GetBass", output: "CurrentBass", on: player)
        async let treble = tone("GetTreble", output: "CurrentTreble", on: player)
        async let loudness = tone("GetLoudness", output: "CurrentLoudness", extra: [("Channel", "Master")], on: player)
        async let height = eq("HeightChannelLevel", on: player)
        async let musicMode = eq("SurroundMode", on: player)
        async let calibration = try? soap.call(
            host: player.host, service: .renderingControl, action: "GetRoomCalibrationStatus",
            arguments: [("InstanceID", "0")])
        async let zoneInfo = try? soap.call(host: player.host, service: .deviceProperties, action: "GetZoneInfo")

        guard let volume = (try await volumeOutput)["CurrentVolume"].flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }) else {
            throw SonosError.badResponse
        }
        let mute = await muteOutput
        let muted = mute?["CurrentMute"]?.trimmingCharacters(in: .whitespaces) == "1"
        let info = await zoneInfo
        let dialogValue = await dialog
        let calibrationState = await calibration
        let trueplayOn = calibrationState?["RoomCalibrationEnabled"].map { $0.trimmingCharacters(in: .whitespaces) == "1" }
        let trueplayTuned = calibrationState?["RoomCalibrationAvailable"].map { $0.trimmingCharacters(in: .whitespaces) == "1" }
        return SonosLiveState(
            volume: volume,
            isMuted: muted,
            nightMode: await night.map { $0 != 0 },
            speechEnhancement: dialogValue.map { $0 != 0 },
            surroundLevel: await surround,
            subLevel: await sub,
            format: SonosTopology.formatLabel(htAudioIn: info?["HTAudioIn"]),
            speechLevel: dialogValue,
            tvDialogSync: await sync,
            musicSurroundLevel: await musicSurround,
            bass: await bass,
            treble: await treble,
            loudness: await loudness.map { $0 != 0 },
            heightLevel: await height,
            trueplay: trueplayOn,
            isTrueplayTuned: trueplayTuned,
            musicSurroundMode: await musicMode
        )
    }

    public func set(_ setting: SonosSetting, to value: Int, on player: SonosPlayer) async throws {
        let value = setting.clamped(value)
        switch setting {
        case .volume:
            try await soap.call(
                host: player.host, service: .renderingControl, action: "SetVolume",
                arguments: [("InstanceID", "0"), ("Channel", "Master"), ("DesiredVolume", String(value))]
            )
        case .nightMode:
            try await setEQ("NightMode", value, on: player)
        case .speechEnhancement:
            do {
                // `DialogLevel` runs 0…4 on speakers with graded speech enhancement (Arc Ultra).
                try await setEQ("DialogLevel", value, on: player)
            } catch SonosError.fault(_) where value > 1 {
                // The others only know off and on, and reject a level.
                try await setEQ("DialogLevel", 1, on: player)
            }
        case .tvDialogSync:
            try await setEQ("AudioDelay", value, on: player)
        case .surroundLevel:
            try await setEQ("SurroundLevel", value, on: player)
        case .musicSurroundLevel:
            try await setEQ("MusicSurroundLevel", value, on: player)
        case .subLevel:
            try await setEQ("SubGain", value, on: player)
        case .volumeLimit:
            return  // Plozz enforces this itself; nothing to write to the speaker
        case .bass:
            try await soap.call(
                host: player.host, service: .renderingControl, action: "SetBass",
                arguments: [("InstanceID", "0"), ("DesiredBass", String(value))])
        case .treble:
            try await soap.call(
                host: player.host, service: .renderingControl, action: "SetTreble",
                arguments: [("InstanceID", "0"), ("DesiredTreble", String(value))])
        case .loudness:
            try await soap.call(
                host: player.host, service: .renderingControl, action: "SetLoudness",
                arguments: [("InstanceID", "0"), ("Channel", "Master"), ("DesiredLoudness", String(value))])
        case .trueplay:
            try await soap.call(
                host: player.host, service: .renderingControl, action: "SetRoomCalibrationStatus",
                arguments: [("InstanceID", "0"), ("RoomCalibrationEnabled", String(value))])
        case .heightLevel:
            try await setEQ("HeightChannelLevel", value, on: player)
        case .musicSurroundMode:
            try await setEQ("SurroundMode", value, on: player)
        }
    }

    /// Sonos scales the entire 0…100 slider into this percentage of the output range.
    public func volumeScalingFactor(of player: SonosPlayer) async -> Int? {
        guard let value = await eq("VolumeScalingFactor", on: player), (1...100).contains(value) else { return nil }
        return value
    }

    private func eq(_ type: String, on player: SonosPlayer) async -> Int? {
        guard let output = try? await soap.call(
            host: player.host, service: .renderingControl, action: "GetEQ",
            arguments: [("InstanceID", "0"), ("EQType", type)]
        ) else { return nil }
        return output["CurrentValue"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// A RenderingControl getter that is not an EQ type (bass, treble, loudness).
    private func tone(_ action: String, output: String, extra: [(String, String)] = [], on player: SonosPlayer) async -> Int? {
        guard let result = try? await soap.call(
            host: player.host, service: .renderingControl, action: action,
            arguments: [("InstanceID", "0")] + extra
        ) else { return nil }
        return result[output].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    private func setEQ(_ type: String, _ value: Int, on player: SonosPlayer) async throws {
        try await soap.call(
            host: player.host, service: .renderingControl, action: "SetEQ",
            arguments: [("InstanceID", "0"), ("EQType", type), ("DesiredValue", String(value))]
        )
    }
}
