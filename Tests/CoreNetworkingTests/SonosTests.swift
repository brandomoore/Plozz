import CoreModels
import Foundation
import XCTest
@testable import CoreNetworking

private actor FakeSpeaker: SonosControlling {
    var current: SonosLiveState
    private(set) var writes: [SonosProfileApplier.Write] = []
    var failing: Set<SonosSetting> = []
    var refusing: Set<SonosSetting> = []

    init(_ state: SonosLiveState) { current = state }

    func state(of player: SonosPlayer) async throws -> SonosLiveState { current }

    func set(_ setting: SonosSetting, to value: Int, on player: SonosPlayer) async throws {
        if failing.contains(setting) { throw SonosError.unsupported }
        if refusing.contains(setting) { throw SonosError.fault(code: 402) }
        writes.append(.init(setting: setting, value: value))
        switch setting {
        case .volume: current.volume = value
        case .nightMode: current.nightMode = value != 0
        case .speechEnhancement: current.speechLevel = value
        case .tvDialogSync: current.tvDialogSync = value
        case .surroundLevel: current.surroundLevel = value
        case .musicSurroundLevel: current.musicSurroundLevel = value
        case .subLevel: current.subLevel = value
        case .volumeLimit: break
        case .bass: current.bass = value
        case .treble: current.treble = value
        case .loudness: current.loudness = value != 0
        case .trueplay: current.trueplay = value != 0
        case .heightLevel: current.heightLevel = value
        case .musicSurroundMode: current.musicSurroundMode = value
        }
    }

    func fail(_ setting: SonosSetting) { failing.insert(setting) }
    func refuse(_ setting: SonosSetting) { refusing.insert(setting) }
}

private let player = SonosPlayer(id: "RINCON_1", roomName: "Living Room", modelName: "Beam", host: "10.0.0.2:1400", isHomeTheater: true)

private func profiles() -> SonosSoundProfiles {
    var profiles = SonosSoundProfiles(selectedPlayerID: "RINCON_1")
    profiles.changes[.movies] = [
        SonosProfileChange(setting: .speechEnhancement, value: 3),
        SonosProfileChange(setting: .subLevel, value: 4),
        SonosProfileChange(setting: .volume, value: 60),
        SonosProfileChange(setting: nil)
    ]
    profiles.changes[.tvShows] = [SonosProfileChange(setting: .speechEnhancement, value: 3)]
    profiles.changes[.night] = [
        SonosProfileChange(setting: .nightMode, value: 1),
        SonosProfileChange(setting: .subLevel, value: -4)
    ]
    return profiles
}

private func baseState() -> SonosLiveState {
    SonosLiveState(volume: 12, nightMode: false, speechEnhancement: false, surroundLevel: 0, subLevel: 2,
                   speechLevel: 0, tvDialogSync: 0, musicSurroundLevel: 0)
}

final class SonosProfileApplierTests: XCTestCase {
    func testDesiredChangesDropDontChangeRows() {
        let writes = SonosProfileApplier.desiredChanges(for: .movies, profiles: profiles(), nightActive: false)
        XCTAssertEqual(writes.map(\.setting), [.speechEnhancement, .subLevel, .volume])
    }

    func testNightLayersOnTopAndWins() {
        let writes = SonosProfileApplier.desiredChanges(for: .movies, profiles: profiles(), nightActive: true)
        XCTAssertEqual(writes.first { $0.setting == .subLevel }?.value, -4)
        XCTAssertEqual(writes.first { $0.setting == .nightMode }?.value, 1)
        XCTAssertEqual(writes.count, 4)
    }

    func testVolumeIsNeverRaisedPastCap() {
        let desired = [SonosProfileApplier.Write(setting: .volume, value: 60)]
        XCTAssertEqual(SonosProfileApplier.writes(for: desired, current: SonosLiveState(volume: 12)).first?.value, 40)
        // Already above the cap: never raised further.
        XCTAssertTrue(SonosProfileApplier.writes(for: desired, current: SonosLiveState(volume: 50)).isEmpty)
        XCTAssertTrue(SonosProfileApplier.writes(for: desired, current: SonosLiveState(volume: 60)).isEmpty)
    }

    func testSkipsUnsupportedAndUnchanged() {
        let desired = [
            SonosProfileApplier.Write(setting: .subLevel, value: 2),
            SonosProfileApplier.Write(setting: .tvDialogSync, value: 3)
        ]
        let writes = SonosProfileApplier.writes(for: desired, current: SonosLiveState(volume: 5, subLevel: 2))
        XCTAssertTrue(writes.isEmpty)
    }

    func testApplyWritesAndSnapshotsBefore() async throws {
        let speaker = FakeSpeaker(baseState())
        let outcome = try await SonosProfileApplier(controller: speaker)
            .apply(kind: .movies, profiles: profiles(), nightActive: false, on: player)
        let writes = await speaker.writes
        XCTAssertEqual(writes.map(\.setting), [.speechEnhancement, .subLevel, .volume])
        XCTAssertEqual(outcome.snapshot.values, [.speechEnhancement: 0, .subLevel: 2, .volume: 12])
        XCTAssertTrue(outcome.failed.isEmpty)
        let volume = await speaker.current.volume
        XCTAssertEqual(volume, 40)
    }

    func testRestorePutsEverythingBack() async throws {
        let speaker = FakeSpeaker(baseState())
        let applier = SonosProfileApplier(controller: speaker)
        let outcome = try await applier.apply(kind: .movies, profiles: profiles(), nightActive: false, on: player)
        let failed = try await applier.restore(outcome.snapshot, on: player)
        XCTAssertTrue(failed.isEmpty)
        let state = await speaker.current
        XCTAssertEqual(state.volume, 12)
        XCTAssertEqual(state.subLevel, 2)
        XCTAssertEqual(state.speechLevel, 0)
    }

    /// One read that got no answer must not lose the room's own value; a setting the speaker refuses is done with.
    func testRestoreWritesAValueTheSpeakerDidNotReport() async throws {
        let speaker = FakeSpeaker(SonosLiveState(volume: 12))
        await speaker.refuse(.subLevel)
        let failed = try await SonosProfileApplier(controller: speaker)
            .restore(SonosSettingsSnapshot([.nightMode: 0, .subLevel: 2, .volume: 12]), on: player)
        XCTAssertTrue(failed.isEmpty)
        let writes = await speaker.writes
        XCTAssertEqual(writes, [SonosProfileApplier.Write(setting: .nightMode, value: 0)])
    }

    func testSwitchingKindRestoresSettingsTheNewKindLeavesAlone() async throws {
        let speaker = FakeSpeaker(baseState())
        let applier = SonosProfileApplier(controller: speaker)
        let first = try await applier.apply(kind: .movies, profiles: profiles(), nightActive: false, on: player)
        let second = try await applier.apply(
            kind: .tvShows, profiles: profiles(), nightActive: false, on: player, existing: first.snapshot
        )
        let state = await speaker.current
        XCTAssertEqual(state.subLevel, 2)
        XCTAssertEqual(state.volume, 12)
        XCTAssertEqual(state.speechLevel, 3)
        // Original value survives; our own write is never captured as "before".
        XCTAssertEqual(second.snapshot.values, [.speechEnhancement: 0])
    }

    func testVolumeLimitIsNeverWrittenToTheSpeaker() async throws {
        var withLimit = SonosSoundProfiles(selectedPlayerID: "RINCON_1")
        withLimit.changes[.night] = [SonosProfileChange(setting: .volumeLimit, value: 20), SonosProfileChange(setting: .bass, value: 2)]
        let speaker = FakeSpeaker(baseState())
        _ = try await speaker.state(of: player)
        let outcome = try await SonosProfileApplier(controller: speaker)
            .apply(kind: .night, profiles: withLimit, nightActive: true, on: player)
        XCTAssertEqual(outcome.applied.map(\.setting), [])
    }

    func testFailedWriteIsReportedNotThrown() async throws {
        let speaker = FakeSpeaker(baseState())
        await speaker.fail(.subLevel)
        let outcome = try await SonosProfileApplier(controller: speaker)
            .apply(kind: .movies, profiles: profiles(), nightActive: false, on: player)
        XCTAssertEqual(outcome.failed, [.subLevel])
        XCTAssertEqual(outcome.applied.map(\.setting), [.speechEnhancement, .volume])
    }
}

private struct FakeTransport: SonosHTTPTransport {
    let handler: @Sendable (URLRequest) -> (String, Int)

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (body, status) = handler(request)
        return (Data(body.utf8), status)
    }
}

final class SonosProtocolTests: XCTestCase {
    func testSSDPResponseParsing() {
        let response = "HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age = 1800\r\nLOCATION: http://192.168.1.20:1400/xml/device_description.xml\r\nSERVER: Linux UPnP/1.0 Sonos/80.1 (ZPS13)\r\nST: urn:schemas-upnp-org:device:ZonePlayer:1\r\n\r\n"
        XCTAssertEqual(SonosSSDP.host(fromResponse: response), "192.168.1.20:1400")
        XCTAssertNil(SonosSSDP.host(fromResponse: "HTTP/1.1 200 OK\r\nLOCATION: http://1.2.3.4:80/x.xml\r\nSERVER: Other\r\n\r\n"))
        XCTAssertTrue(SonosSSDP.searchMessage.contains("ST: urn:schemas-upnp-org:device:ZonePlayer:1"))
    }

    func testChannelMapAndTopology() {
        let xml = """
        <ZoneGroupState><ZoneGroups><ZoneGroup Coordinator="RINCON_BAR" ID="RINCON_BAR:1">\
        <ZoneGroupMember UUID="RINCON_BAR" Location="http://10.0.0.2:1400/xml/device_description.xml" ZoneName="Living Room" \
        HTSatChanMapSet="RINCON_BAR:LF,RF;RINCON_SUB:SW">\
        <Satellite UUID="RINCON_SUB" Location="http://10.0.0.3:1400/xml/device_description.xml" ZoneName="Living Room"/>\
        </ZoneGroupMember></ZoneGroup>\
        <ZoneGroup Coordinator="RINCON_KIT" ID="RINCON_KIT:2">\
        <ZoneGroupMember UUID="RINCON_KIT" Location="http://10.0.0.9:1400/xml/device_description.xml" ZoneName="Kitchen"/>\
        </ZoneGroup></ZoneGroups></ZoneGroupState>
        """
        let rooms = SonosTopology.rooms(fromZoneGroupState: xml)
        XCTAssertEqual(rooms.map(\.name), ["Living Room", "Kitchen"])
        XCTAssertTrue(rooms[0].isHomeTheater)
        XCTAssertFalse(rooms[1].isHomeTheater)
        XCTAssertEqual(rooms[0].satellites.first?.channels, ["SW"])
        XCTAssertEqual(rooms[0].satellites.first?.host, "10.0.0.3:1400")
    }

    func testFormatLabels() {
        XCTAssertEqual(SonosTopology.formatLabel(htAudioIn: "63"), "Dolby Atmos")
        XCTAssertNil(SonosTopology.formatLabel(htAudioIn: "0"))
        XCTAssertNil(SonosTopology.formatLabel(htAudioIn: nil))
    }

    func testDeviceDescriptionParsing() {
        let xml = """
        <root xmlns="urn:schemas-upnp-org:device-1-0"><device><displayName>Sonos Era 300</displayName>\
        <modelName>Sonos Era 300</modelName><roomName>Den</roomName><UDN>uuid:RINCON_ABC</UDN>\
        <deviceList><device><UDN>uuid:RINCON_ABC_MR</UDN></device></deviceList></device></root>
        """
        let description = SonosDeviceDescription(data: Data(xml.utf8))
        XCTAssertEqual(description?.uuid, "RINCON_ABC")
        XCTAssertEqual(description?.roomName, "Den")
        XCTAssertEqual(description?.modelName, "Era 300")
    }

    func testStateReadsVolumeEQAndFormat() async throws {
        let transport = FakeTransport { request in
            let action = request.value(forHTTPHeaderField: "SOAPACTION") ?? ""
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            func reply(_ name: String, _ inner: String) -> (String, Int) {
                ("<s:Envelope xmlns:s=\"x\"><s:Body><u:\(name)Response xmlns:u=\"y\">\(inner)</u:\(name)Response></s:Body></s:Envelope>", 200)
            }
            if action.hasSuffix("#GetVolume\"") { return reply("GetVolume", "<CurrentVolume>17</CurrentVolume>") }
            if action.hasSuffix("#GetMute\"") { return reply("GetMute", "<CurrentMute>1</CurrentMute>") }
            if action.hasSuffix("#GetZoneInfo\"") { return reply("GetZoneInfo", "<HTAudioIn>63</HTAudioIn>") }
            if action.hasSuffix("#GetEQ\"") {
                if body.contains("NightMode") { return reply("GetEQ", "<CurrentValue>1</CurrentValue>") }
                if body.contains("SubGain") { return reply("GetEQ", "<CurrentValue>-3</CurrentValue>") }
                return ("<s:Envelope xmlns:s=\"x\"><s:Body><s:Fault><detail><UPnPError><errorCode>402</errorCode></UPnPError></detail></s:Fault></s:Body></s:Envelope>", 500)
            }
            return ("", 404)
        }
        let client = SonosClient(transport: transport, ssdp: { _ in [] }, subnetHosts: { [] })
        let state = try await client.state(of: player)
        XCTAssertEqual(state.volume, 17)
        XCTAssertTrue(state.isMuted)
        XCTAssertEqual(state.nightMode, true)
        XCTAssertEqual(state.subLevel, -3)
        XCTAssertNil(state.surroundLevel)
        XCTAssertEqual(state.format, "Dolby Atmos")
    }

    func testStateReadsToneLoudnessHeightAndTrueplay() async throws {
        let transport = FakeTransport { request in
            let action = request.value(forHTTPHeaderField: "SOAPACTION") ?? ""
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            func reply(_ name: String, _ inner: String) -> (String, Int) {
                ("<s:Envelope xmlns:s=\"x\"><s:Body><u:\(name)Response xmlns:u=\"y\">\(inner)</u:\(name)Response></s:Body></s:Envelope>", 200)
            }
            if action.hasSuffix("#GetVolume\"") { return reply("GetVolume", "<CurrentVolume>12</CurrentVolume>") }
            if action.hasSuffix("#GetBass\"") { return reply("GetBass", "<CurrentBass>-2</CurrentBass>") }
            if action.hasSuffix("#GetTreble\"") { return reply("GetTreble", "<CurrentTreble>3</CurrentTreble>") }
            if action.hasSuffix("#GetLoudness\"") { return reply("GetLoudness", "<CurrentLoudness>1</CurrentLoudness>") }
            if action.hasSuffix("#GetRoomCalibrationStatus\"") {
                return reply("GetRoomCalibrationStatus", "<RoomCalibrationEnabled>1</RoomCalibrationEnabled><RoomCalibrationAvailable>0</RoomCalibrationAvailable>")
            }
            if action.hasSuffix("#GetEQ\"") {
                if body.contains("HeightChannelLevel") { return reply("GetEQ", "<CurrentValue>2</CurrentValue>") }
                if body.contains("SurroundMode") { return reply("GetEQ", "<CurrentValue>1</CurrentValue>") }
            }
            return ("", 404)
        }
        let client = SonosClient(transport: transport, ssdp: { _ in [] }, subnetHosts: { [] })
        let state = try await client.state(of: player)
        XCTAssertEqual(state.bass, -2)
        XCTAssertEqual(state.treble, 3)
        XCTAssertEqual(state.loudness, true)
        XCTAssertEqual(state.heightLevel, 2)
        XCTAssertEqual(state.musicSurroundMode, 1)
        XCTAssertEqual(state.trueplay, true)
        XCTAssertEqual(state.isTrueplayTuned, false)
        // an untuned room has nothing to write for Trueplay, and the limit is Plozz's own
        XCTAssertNil(state.value(for: .trueplay))
        XCTAssertNil(state.value(for: .volumeLimit))
        XCTAssertEqual(state.value(for: .bass), -2)
    }

    func testSetWritesToneLoudnessTrueplayAndSkipsTheLimit() async throws {
        let captured = LockedBox<[URLRequest]>([])
        let transport = FakeTransport { request in
            captured.mutate { $0.append(request) }
            let action = (request.value(forHTTPHeaderField: "SOAPACTION") ?? "")
                .split(separator: "#").last.map { $0.replacingOccurrences(of: "\"", with: "") } ?? ""
            return ("<s:Envelope xmlns:s=\"x\"><s:Body><u:\(action)Response xmlns:u=\"y\"/></s:Body></s:Envelope>", 200)
        }
        let client = SonosClient(transport: transport, ssdp: { _ in [] }, subnetHosts: { [] })
        try await client.set(.bass, to: -40, on: player)
        try await client.set(.loudness, to: 1, on: player)
        try await client.set(.trueplay, to: 0, on: player)
        try await client.set(.heightLevel, to: 4, on: player)
        try await client.set(.volumeLimit, to: 20, on: player)
        let requests = captured.value
        XCTAssertEqual(requests.count, 4)
        let bodies = requests.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) }
        XCTAssertTrue(bodies[0].contains("<DesiredBass>-10</DesiredBass>"))
        XCTAssertTrue(bodies[1].contains("<DesiredLoudness>1</DesiredLoudness>"))
        XCTAssertTrue(bodies[2].contains("<RoomCalibrationEnabled>0</RoomCalibrationEnabled>"))
        XCTAssertTrue(bodies[3].contains("<EQType>HeightChannelLevel</EQType>"))
    }

    /// The level lives in `DialogLevel` itself: writing only on/off there turned High into Low, also when putting it back.
    func testSpeechEnhancementWritesItsLevelAndFallsBackToOnWhereLevelsAreRejected() async throws {
        for (graded, expected) in [(true, ["3"]), (false, ["3", "1"])] {
            let levels = LockedBox<[String]>([])
            let transport = FakeTransport { request in
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                let level = body.components(separatedBy: "<DesiredValue>").last?.components(separatedBy: "</").first ?? ""
                if body.contains("<EQType>DialogLevel</EQType>") { levels.mutate { $0.append(level) } }
                if !graded, level != "0", level != "1" {
                    return ("<s:Envelope xmlns:s=\"x\"><s:Body><s:Fault><detail><UPnPError><errorCode>402</errorCode></UPnPError></detail></s:Fault></s:Body></s:Envelope>", 500)
                }
                return ("<s:Envelope xmlns:s=\"x\"><s:Body><u:SetEQResponse xmlns:u=\"y\"/></s:Body></s:Envelope>", 200)
            }
            let client = SonosClient(transport: transport, ssdp: { _ in [] }, subnetHosts: { [] })
            try await client.set(.speechEnhancement, to: 3, on: player)
            XCTAssertEqual(levels.value, expected)
        }
    }

    func testSetSendsSOAPWithEscapedArguments() async throws {
        let captured = LockedBox<[URLRequest]>([])
        let transport = FakeTransport { request in
            captured.mutate { $0.append(request) }
            return ("<s:Envelope xmlns:s=\"x\"><s:Body><u:SetEQResponse xmlns:u=\"y\"/></s:Body></s:Envelope>", 200)
        }
        let client = SonosClient(transport: transport, ssdp: { _ in [] }, subnetHosts: { [] })
        try await client.set(.subLevel, to: 99, on: player)
        let request = try XCTUnwrap(captured.value.first)
        XCTAssertEqual(request.url?.absoluteString, "http://10.0.0.2:1400/MediaRenderer/RenderingControl/Control")
        XCTAssertEqual(request.value(forHTTPHeaderField: "SOAPACTION"), "\"urn:schemas-upnp-org:service:RenderingControl:1#SetEQ\"")
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains("<EQType>SubGain</EQType>"))
        XCTAssertTrue(body.contains("<DesiredValue>15</DesiredValue>"))
    }

    func testFaultThrows() async {
        let transport = FakeTransport { _ in
            ("<s:Envelope xmlns:s=\"x\"><s:Body><s:Fault><detail><UPnPError><errorCode>701</errorCode></UPnPError></detail></s:Fault></s:Body></s:Envelope>", 500)
        }
        let client = SonosClient(transport: transport, ssdp: { _ in [] }, subnetHosts: { [] })
        do {
            try await client.set(.volume, to: 10, on: player)
            XCTFail("expected fault")
        } catch {
            XCTAssertEqual(error as? SonosError, .fault(code: 701))
        }
    }

    func testRejectsMaliciousHost() async {
        let client = SonosClient(transport: FakeTransport { _ in ("", 200) }, ssdp: { _ in [] }, subnetHosts: { [] })
        let bad = SonosPlayer(id: "x", roomName: "", modelName: "", host: "evil.example/path?x=", isHomeTheater: false)
        do {
            _ = try await client.state(of: bad)
            XCTFail("expected invalidHost")
        } catch {
            XCTAssertEqual(error as? SonosError, .invalidHost)
        }
    }

    func testDiscoveryBuildsHomeTheaterRoomWithMembers() async throws {
        func description(_ uuid: String, model: String, room: String) -> String {
            "<root><device><displayName>\(model)</displayName><roomName>\(room)</roomName><UDN>uuid:\(uuid)</UDN></device></root>"
        }
        let topology = """
        <ZoneGroupState><ZoneGroups><ZoneGroup Coordinator="RINCON_BAR">\
        <ZoneGroupMember UUID="RINCON_BAR" Location="http://10.0.0.2:1400/xml/device_description.xml" ZoneName="Living Room" HTSatChanMapSet="RINCON_BAR:LF,RF;RINCON_SUB:SW">\
        <Satellite UUID="RINCON_SUB" Location="http://10.0.0.3:1400/xml/device_description.xml" ZoneName="Living Room"/></ZoneGroupMember></ZoneGroup>\
        <ZoneGroup Coordinator="RINCON_KIT"><ZoneGroupMember UUID="RINCON_KIT" Location="http://10.0.0.9:1400/xml/device_description.xml" ZoneName="Kitchen"/></ZoneGroup>\
        </ZoneGroups></ZoneGroupState>
        """
        let escaped = topology
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let transport = FakeTransport { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("device_description") {
                if url.contains("10.0.0.2") { return (description("RINCON_BAR", model: "Beam", room: "Living Room"), 200) }
                if url.contains("10.0.0.3") { return (description("RINCON_SUB", model: "Sub 4", room: "Living Room"), 200) }
                if url.contains("10.0.0.9") { return (description("RINCON_KIT", model: "Era 100", room: "Kitchen"), 200) }
            }
            if url.contains("ZoneGroupTopology") {
                return ("<s:Envelope xmlns:s=\"x\"><s:Body><u:GetZoneGroupStateResponse xmlns:u=\"y\"><ZoneGroupState>\(escaped)</ZoneGroupState></u:GetZoneGroupStateResponse></s:Body></s:Envelope>", 200)
            }
            return ("", 404)
        }
        let client = SonosClient(
            transport: transport,
            ssdp: { _ in ["10.0.0.9:1400", "10.0.0.2:1400", "10.0.0.3:1400"] },
            subnetHosts: { [] }
        )
        let players = try await client.discover(timeout: .seconds(1))
        XCTAssertEqual(players.map(\.roomName), ["Living Room", "Kitchen"])
        XCTAssertTrue(players[0].isHomeTheater)
        XCTAssertEqual(players[0].groupMembers, ["Sub 4"])
        XCTAssertEqual(players[0].host, "10.0.0.2:1400")
        XCTAssertFalse(players[1].isHomeTheater)
    }

    /// A home with two Sonos households (Kitchen on its own beside the Living Room home theater). Each speaker's
    /// topology lists only its own household, so both must be read: the room the Apple TV plays through was missing.
    func testDiscoveryReadsEveryHousehold() async throws {
        func description(_ uuid: String, model: String, room: String) -> String {
            "<root><device><displayName>\(model)</displayName><roomName>\(room)</roomName><UDN>uuid:\(uuid)</UDN></device></root>"
        }
        func envelope(_ state: String) -> String {
            let escaped = state.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            return "<s:Envelope xmlns:s=\"x\"><s:Body><u:GetZoneGroupStateResponse xmlns:u=\"y\"><ZoneGroupState>\(escaped)</ZoneGroupState></u:GetZoneGroupStateResponse></s:Body></s:Envelope>"
        }
        let kitchen = """
        <ZoneGroupState><ZoneGroups><ZoneGroup Coordinator="RINCON_KIT"><ZoneGroupMember UUID="RINCON_KIT" \
        Location="http://10.0.0.9:1400/xml/device_description.xml" ZoneName="Kitchen"/></ZoneGroup></ZoneGroups></ZoneGroupState>
        """
        let livingRoom = """
        <ZoneGroupState><ZoneGroups><ZoneGroup Coordinator="RINCON_ARC">\
        <ZoneGroupMember UUID="RINCON_ARC" Location="http://10.0.0.2:1400/xml/device_description.xml" ZoneName="Living Room" \
        HTSatChanMapSet="RINCON_ARC:LF,RF;RINCON_SUB:SW">\
        <Satellite UUID="RINCON_SUB" Location="http://10.0.0.3:1400/xml/device_description.xml" ZoneName="Sub 4" Invisible="1"/>\
        </ZoneGroupMember></ZoneGroup></ZoneGroups></ZoneGroupState>
        """
        let transport = FakeTransport { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("device_description") {
                if url.contains("10.0.0.2") { return (description("RINCON_ARC", model: "Arc Ultra", room: "Living Room"), 200) }
                if url.contains("10.0.0.3") { return (description("RINCON_SUB", model: "Sub 4", room: "Living Room"), 200) }
                if url.contains("10.0.0.9") { return (description("RINCON_KIT", model: "Play:5", room: "Kitchen"), 200) }
            }
            if url.contains("ZoneGroupTopology") {
                if url.contains("10.0.0.9") { return (envelope(kitchen), 200) }
                return (envelope(livingRoom), 200)
            }
            return ("", 404)
        }
        // One household alone used to be read as the whole home, dropping every room of the other.
        let client = SonosClient(
            transport: transport, ssdp: { _ in ["10.0.0.9:1400", "10.0.0.3:1400", "10.0.0.2:1400"] }, subnetHosts: { [] }
        )
        let players = try await client.discover(timeout: .seconds(1))
        XCTAssertEqual(players.map(\.roomName), ["Living Room", "Kitchen"])
        XCTAssertEqual(players.first?.groupMembers, ["Sub 4"])
        XCTAssertEqual(players.first?.host, "10.0.0.2:1400")
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.lock(); defer { lock.unlock() }; return stored }
    func mutate(_ change: (inout Value) -> Void) { lock.lock(); defer { lock.unlock() }; change(&stored) }
}

final class SonosEventParserTests: XCTestCase {
    func testAVolumeMessageCarriesTheLevelAndMute() {
        let text = #"[{"namespace":"playerVolume:1","playerId":"RINCON_1","name":"playerVolume","type":"playerVolume"},{"_objectType":"playerVolume","volume":23,"muted":false,"fixed":false}]"#
        XCTAssertEqual(SonosEventParser.volumeEvent(fromMessage: text), SonosVolumeEvent(volume: 23, isMuted: false))
    }

    func testOtherMessagesAreIgnored() {
        XCTAssertNil(SonosEventParser.volumeEvent(fromMessage: #"[{"type":"groupVolume"},{"volume":5}]"#))
        XCTAssertNil(SonosEventParser.volumeEvent(fromMessage: "not json"))
    }

    /// A player that closes while the connection is being set up stops it before it starts.
    func testStartingAfterStopDoesNotConnect() async {
        let events = SonosVolumeEvents(onEvent: { _ in })
        events.stop()
        do {
            try await events.start(host: "192.0.2.10:1400", playerID: "RINCON_1")
            XCTFail("expected the stopped connection to stay closed")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testOnlyTheFirstPingAnswerCounts() {
        let once = SonosOnce()
        XCTAssertTrue(once.claim())
        XCTAssertFalse(once.claim())
    }

    func testTheSubscribeMessageNamesThePlayer() {
        XCTAssertTrue(SonosEventParser.subscribeMessage(playerID: "RINCON_1").contains(#""playerId":"RINCON_1""#))
    }

    func testSubscribeMessageSafelyJSONEscapesPlayerID() throws {
        let tricky = #"RINCON_"1"\line"# + "\n" + "tab\t"
        let message = SonosEventParser.subscribeMessage(playerID: tricky)
        let data = try XCTUnwrap(message.data(using: .utf8))
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(parsed.first?["playerId"] as? String, tricky)
        XCTAssertEqual(parsed.first?["namespace"] as? String, "playerVolume:1")
        XCTAssertEqual(parsed.first?["command"] as? String, "subscribe")
    }

    func testPromptReconnectWithBoundedBackoffOnDrop() async throws {
        let sleeps = LockedBox<[Duration]>([])
        let drops = LockedBox<Int>(0)
        let attempts = LockedBox<Int>(0)
        let events = SonosVolumeEvents(
            onEvent: { _ in },
            reconnectBaseDelay: .milliseconds(50),
            reconnectMaxDelay: .milliseconds(200),
            keepAliveInterval: .seconds(30),
            sleep: { duration in
                if duration >= .seconds(30) {
                    try await Task.sleep(for: duration)
                    return
                }
                sleeps.mutate { $0.append(duration) }
                await Task.yield()
            },
            connect: { _, _ in
                let count = { () -> Int in
                    var current = 0
                    attempts.mutate { $0 += 1; current = $0 }
                    return current
                }()
                // Initial connect succeeds; next 3 fail; 5th succeeds; 6th succeeds after reset.
                if (2...4).contains(count) { throw SonosError.badResponse }
            }
        )
        events.onDrop = { drops.mutate { $0 += 1 } }
        try await events.start(host: "192.0.2.10:1400", playerID: "RINCON_1")
        defer { events.stop() }

        events.handleDrop()
        let deadline = ContinuousClock.now + .seconds(2)
        while attempts.value < 5, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(drops.value, 1)
        XCTAssertEqual(attempts.value, 5)
        XCTAssertEqual(
            sleeps.value,
            [.milliseconds(50), .milliseconds(100), .milliseconds(200), .milliseconds(200)]
        )

        // Backoff resets after a successful reconnect.
        events.handleDrop()
        let resetDeadline = ContinuousClock.now + .seconds(2)
        while attempts.value < 6, ContinuousClock.now < resetDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(drops.value, 2)
        XCTAssertEqual(sleeps.value.last, .milliseconds(50))
    }

    func testDropAfterStopDoesNotNotifyOrReconnect() async throws {
        let drops = LockedBox<Int>(0)
        let attempts = LockedBox<Int>(0)
        let events = SonosVolumeEvents(
            onEvent: { _ in },
            reconnectBaseDelay: .milliseconds(10),
            reconnectMaxDelay: .milliseconds(20),
            keepAliveInterval: .seconds(30),
            sleep: { try await Task.sleep(for: $0) },
            connect: { _, _ in attempts.mutate { $0 += 1 } }
        )
        events.onDrop = { drops.mutate { $0 += 1 } }
        try await events.start(host: "192.0.2.10:1400", playerID: "RINCON_1")
        events.stop()
        events.handleDrop()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(drops.value, 0)
        XCTAssertEqual(attempts.value, 1)
    }
}
