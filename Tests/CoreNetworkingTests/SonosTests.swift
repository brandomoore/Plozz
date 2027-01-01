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

final class SonosProfileApplierTests: XCTestCase {
    func testRestoreNeverWritesVolumeOrVolumeLimit() async throws {
        let speaker = FakeSpeaker(SonosLiveState(volume: 15, nightMode: true, subLevel: -4))
        let snapshot = SonosSettingsSnapshot([.volume: 80, .volumeLimit: 60, .nightMode: 0, .subLevel: 2])
        let planned = SonosProfileApplier.restoreWrites(snapshot: snapshot, current: await speaker.current)
        XCTAssertFalse(planned.contains { $0.setting == .volume || $0.setting == .volumeLimit })

        let failed = try await SonosProfileApplier(controller: speaker).restore(snapshot, on: player)
        XCTAssertTrue(failed.isEmpty)
        let state = await speaker.current
        XCTAssertEqual(state.volume, 15, "restore must never raise speaker volume")
        XCTAssertEqual(state.nightMode, false)
        XCTAssertEqual(state.subLevel, 2)
    }

    func testRestoreWritesAValueTheSpeakerDidNotReportAndSkipsFaults() async throws {
        let speaker = FakeSpeaker(SonosLiveState(volume: 12))
        await speaker.refuse(.subLevel)
        let failed = try await SonosProfileApplier(controller: speaker)
            .restore(SonosSettingsSnapshot([.nightMode: 0, .subLevel: 2, .volume: 50]), on: player)
        XCTAssertTrue(failed.isEmpty)
        let writes = await speaker.writes
        XCTAssertEqual(writes, [SonosProfileApplier.Write(setting: .nightMode, value: 0)])
    }

    func testRestoreReportsTransportFailures() async throws {
        let speaker = FakeSpeaker(SonosLiveState(volume: 12, nightMode: true, subLevel: -2))
        await speaker.fail(.subLevel)
        let failed = try await SonosProfileApplier(controller: speaker)
            .restore(SonosSettingsSnapshot([.nightMode: 0, .subLevel: 2]), on: player)
        XCTAssertEqual(failed, [.subLevel])
        let state = await speaker.current
        XCTAssertEqual(state.nightMode, false)
    }
}

private struct FakeTransport: SonosHTTPTransport {
    let handler: @Sendable (URLRequest) -> (String, Int)

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (body, status) = handler(request)
        return (Data(body.utf8), status)
    }
}

private final class OversizedURLProtocol: URLProtocol {
    nonisolated(unsafe) static var bodySize = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let payload = Data(repeating: 0x41, count: Self.bodySize)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class SonosProtocolTests: XCTestCase {
    func testSSDPResponseParsingAndSSRFHardening() {
        let response = "HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age = 1800\r\nLOCATION: http://192.168.1.20:1400/xml/device_description.xml\r\nSERVER: Linux UPnP/1.0 Sonos/80.1 (ZPS13)\r\nST: urn:schemas-upnp-org:device:ZonePlayer:1\r\n\r\n"
        XCTAssertEqual(SonosSSDP.host(fromResponse: response, expectedIP: "192.168.1.20"), "192.168.1.20:1400")
        XCTAssertNil(SonosSSDP.host(fromResponse: response, expectedIP: "192.168.1.99"), "mismatched sender IP rejected")

        let wanReply = "HTTP/1.1 200 OK\r\nLOCATION: http://8.8.8.8:1400/xml/device_description.xml\r\nSERVER: Sonos\r\n\r\n"
        XCTAssertNil(SonosSSDP.host(fromResponse: wanReply), "public IP rejected")

        let wrongPort = "HTTP/1.1 200 OK\r\nLOCATION: http://192.168.1.20:8080/xml/device_description.xml\r\nSERVER: Sonos\r\n\r\n"
        XCTAssertNil(SonosSSDP.host(fromResponse: wrongPort), "non-1400 port rejected")

        let httpsScheme = "HTTP/1.1 200 OK\r\nLOCATION: https://192.168.1.20:1400/xml/device_description.xml\r\nSERVER: Sonos\r\n\r\n"
        XCTAssertNil(SonosSSDP.host(fromResponse: httpsScheme), "non-HTTP scheme rejected")

        let hostname = "HTTP/1.1 200 OK\r\nLOCATION: http://evil.example:1400/xml/device_description.xml\r\nSERVER: Sonos\r\n\r\n"
        XCTAssertNil(SonosSSDP.host(fromResponse: hostname), "hostname rejected")

        XCTAssertNil(SonosSSDP.host(fromResponse: "HTTP/1.1 200 OK\r\nLOCATION: http://1.2.3.4:80/x.xml\r\nSERVER: Other\r\n\r\n"))
        XCTAssertTrue(SonosSSDP.searchMessage.contains("ST: urn:schemas-upnp-org:device:ZonePlayer:1"))
    }

    func testTopologyRejectsNonLANLocations() {
        XCTAssertEqual(SonosTopology.host(fromLocation: "http://10.0.0.2:1400/xml/device_description.xml"), "10.0.0.2:1400")
        XCTAssertEqual(SonosTopology.host(fromLocation: "http://169.254.10.2:1400/xml/device_description.xml"), "169.254.10.2:1400")
        XCTAssertEqual(SonosTopology.host(fromLocation: "http://172.16.5.4:1400/xml/device_description.xml"), "172.16.5.4:1400")
        XCTAssertNil(SonosTopology.host(fromLocation: "http://172.32.0.1:1400/xml/device_description.xml"))
        XCTAssertNil(SonosTopology.host(fromLocation: "http://127.0.0.1:1400/xml/device_description.xml"))
        XCTAssertNil(SonosTopology.host(fromLocation: "http://10.0.0.2:80/xml/device_description.xml"))
        XCTAssertNil(SonosTopology.host(fromLocation: "https://10.0.0.2:1400/xml/device_description.xml"))
    }

    func testXMLRejectsDoctypeAndExternalEntities() {
        let xxe = """
        <?xml version="1.0"?>
        <!DOCTYPE root [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
        <root><device><UDN>&xxe;</UDN></device></root>
        """
        XCTAssertNil(SonosXML.parse(xxe))
        XCTAssertNil(SonosXML.parse("<!doctype html><html></html>"))

        let utf16LE = Data(xxe.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        let utf16BE = Data(xxe.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
        XCTAssertNil(SonosXML.parse(utf16LE))
        XCTAssertNil(SonosXML.parse(Data([0xFF, 0xFE]) + utf16LE))
        XCTAssertNil(SonosXML.parse(utf16BE))
        XCTAssertNil(SonosXML.parse(Data([0xFE, 0xFF]) + utf16BE))
        XCTAssertNil(SonosXML.parse(Data("<root>\0</root>".utf8)))
        XCTAssertNotNil(SonosXML.parse("<root><ok>1</ok></root>"))
    }

    func testSubnetDiscoveryHostsFiltersToPrivateAndLinkLocalIPv4() {
        let addresses = [
            "10.0.0.5",
            "172.16.1.2",
            "172.32.0.1",
            "192.168.1.20",
            "169.254.10.2",
            "127.0.0.1",
            "8.8.8.8",
            "100.64.0.1",
            "evil.example",
        ]
        XCTAssertEqual(
            SonosClient.subnetDiscoveryHosts(from: addresses),
            ["10.0.0.5:1400", "172.16.1.2:1400", "192.168.1.20:1400", "169.254.10.2:1400"]
        )
    }

    func testHTTPTransportEnforces512KBSizeCap() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OversizedURLProtocol.self]
        let transport = URLSessionSonosTransport(session: URLSession(configuration: config), maxBytes: 1024)
        OversizedURLProtocol.bodySize = 2048
        do {
            _ = try await transport.send(URLRequest(url: URL(string: "http://10.0.0.2:1400/xml/device_description.xml")!))
            XCTFail("expected responseTooLarge")
        } catch {
            XCTAssertEqual(error as? SonosError, .responseTooLarge)
        }
        OversizedURLProtocol.bodySize = 512
        let (data, status) = try await transport.send(URLRequest(url: URL(string: "http://10.0.0.2:1400/xml/device_description.xml")!))
        XCTAssertEqual(status, 200)
        XCTAssertEqual(data.count, 512)
    }

    func testTLSValidatorRequiresSonosIdentity() {
        XCTAssertTrue(SonosTLSValidator.matchesSonosIdentity(["RINCON_949F3E1A2B3C01400"]))
        XCTAssertTrue(SonosTLSValidator.matchesSonosIdentity(["CN=Sonos Local CA"]))
        XCTAssertFalse(SonosTLSValidator.matchesSonosIdentity(["CN=attacker.local", "O=Rogue"]))
        XCTAssertFalse(SonosTLSValidator.matchesSonosIdentity([]))
    }

    func testSOAPEscapesAllXMLSpecialCharacters() {
        XCTAssertEqual(SonosSOAP.escape(#"a&b<c>d"e'f"#), "a&amp;b&lt;c&gt;d&quot;e&apos;f")
    }

    func testSSDPSearchCancelsPromptly() async {
        let task = Task { await SonosSSDP.searchAsync(timeout: 10) }
        task.cancel()
        let start = ContinuousClock.now
        let result = await task.value
        XCTAssertTrue(result.isEmpty)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
    }

    func testDescribeChecksCancellationBetweenChunks() async {
        let calls = LockedBox<Int>(0)
        let hosts = (1...40).map { "10.0.0.\($0):1400" }
        let client = SonosClient(
            transport: FakeTransport { _ in
                calls.mutate { $0 += 1 }
                return ("", 404)
            },
            ssdp: { _ in [] },
            subnetHosts: { hosts }
        )
        let task = Task { try await client.discover(timeout: .seconds(1)) }
        task.cancel()
        do {
            _ = try await task.value
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertEqual(calls.value, 0)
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
        XCTAssertEqual(rooms[0].satellites.first?.role, .sub)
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
        XCTAssertEqual(SonosEventParser.volumeEvent(fromMessage: text, expectedPlayerID: "RINCON_1"), SonosVolumeEvent(volume: 23, isMuted: false))
    }

    func testEventParserFiltersPlayerIDClampsVolumeAndRejectsMismatchedTypes() {
        let wrongPlayer = #"[{"type":"playerVolume","playerId":"RINCON_OTHER"},{"volume":23,"muted":false}]"#
        XCTAssertNil(SonosEventParser.volumeEvent(fromMessage: wrongPlayer, expectedPlayerID: "RINCON_1"))

        let outOfRange = #"[{"type":"playerVolume","playerId":"RINCON_1"},{"volume":150,"muted":true}]"#
        XCTAssertEqual(SonosEventParser.volumeEvent(fromMessage: outOfRange, expectedPlayerID: "RINCON_1"), SonosVolumeEvent(volume: 100, isMuted: true))

        let negative = #"[{"type":"playerVolume","playerId":"RINCON_1"},{"volume":-10,"muted":false}]"#
        XCTAssertEqual(SonosEventParser.volumeEvent(fromMessage: negative, expectedPlayerID: "RINCON_1"), SonosVolumeEvent(volume: 0, isMuted: false))

        let wrongTypes = #"[{"type":"playerVolume","playerId":"RINCON_1"},{"volume":true,"muted":1}]"#
        XCTAssertNil(SonosEventParser.volumeEvent(fromMessage: wrongTypes, expectedPlayerID: "RINCON_1"))
    }

    func testOtherMessagesAreIgnored() {
        XCTAssertNil(SonosEventParser.volumeEvent(fromMessage: #"[{"type":"groupVolume"},{"volume":5}]"#))
        XCTAssertNil(SonosEventParser.volumeEvent(fromMessage: "not json"))
    }

    func testStartingAfterStopDoesNotConnect() async {
        let events = SonosVolumeEvents(onEvent: { _ in })
        events.stop()
        do {
            try await events.start(host: "10.0.0.10:1400", playerID: "RINCON_1")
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
                    try await SonosTimer.sleep(for: duration)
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
                if (2...4).contains(count) { throw SonosError.badResponse }
            }
        )
        events.onDrop = { drops.mutate { $0 += 1 } }
        try await events.start(host: "10.0.0.10:1400", playerID: "RINCON_1")
        defer { events.stop() }

        events.handleDrop()
        let deadline = ContinuousClock.now + .seconds(2)
        while attempts.value < 5, ContinuousClock.now < deadline {
            await Task.yield()
        }
        XCTAssertEqual(drops.value, 1)
        XCTAssertEqual(attempts.value, 5)
        XCTAssertEqual(
            sleeps.value,
            [.milliseconds(50), .milliseconds(100), .milliseconds(200), .milliseconds(200)]
        )

        events.handleDrop()
        let resetDeadline = ContinuousClock.now + .seconds(2)
        while attempts.value < 6, ContinuousClock.now < resetDeadline {
            await Task.yield()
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
            sleep: { try await SonosTimer.sleep(for: $0) },
            connect: { _, _ in attempts.mutate { $0 += 1 } }
        )
        events.onDrop = { drops.mutate { $0 += 1 } }
        try await events.start(host: "10.0.0.10:1400", playerID: "RINCON_1")
        events.stop()
        events.handleDrop()
        await Task.yield()
        XCTAssertEqual(drops.value, 0)
        XCTAssertEqual(attempts.value, 1)
    }
}
