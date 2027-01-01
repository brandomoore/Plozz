import Foundation
import XCTest

@testable import CoreNetworking

private struct StubTransport: SonosHTTPTransport {
    let handler: @Sendable (URLRequest) -> (String, Int)

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (body, status) = handler(request)
        return (Data(body.utf8), status)
    }
}

final class SonosDiscoveryTopologyTests: XCTestCase {
    func testARoomThatMissedTheSearchIsFoundThroughAnother() async throws {
        let topology = """
        <ZoneGroupState><ZoneGroups><ZoneGroup><ZoneGroupMember UUID="RINCON_DEN" \
        Location="http://10.0.0.9:1400/xml/device_description.xml" ZoneName="Den"/></ZoneGroup>\
        <ZoneGroup><ZoneGroupMember UUID="RINCON_LOUNGE" \
        Location="http://10.0.0.2:1400/xml/device_description.xml" ZoneName="Lounge"/></ZoneGroup></ZoneGroups></ZoneGroupState>
        """
        let escaped = topology.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        let transport = StubTransport { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("device_description") {
                let (id, model, room) = url.contains("10.0.0.2") ? ("RINCON_LOUNGE", "Beam", "Lounge") : ("RINCON_DEN", "Era 100", "Den")
                return ("<root><device><displayName>\(model)</displayName><roomName>\(room)</roomName><UDN>uuid:\(id)</UDN></device></root>", 200)
            }
            return ("<s:Envelope xmlns:s=\"x\"><s:Body><u:GetZoneGroupStateResponse xmlns:u=\"y\"><ZoneGroupState>\(escaped)</ZoneGroupState></u:GetZoneGroupStateResponse></s:Body></s:Envelope>", 200)
        }
        let client = SonosClient(transport: transport, ssdp: { _ in ["10.0.0.9:1400"] }, subnetHosts: { [] })
        let players = try await client.discover(timeout: .seconds(1))
        XCTAssertEqual(players.map(\.roomName), ["Lounge", "Den"])
        XCTAssertEqual(players.first?.host, "10.0.0.2:1400")
    }

    func testStereoPairIsNotMisclassifiedAsHomeTheater() {
        let xml = """
        <ZoneGroupState><ZoneGroups><ZoneGroup Coordinator="RINCON_L" ID="RINCON_L:1">\
        <ZoneGroupMember UUID="RINCON_L" Location="http://192.168.1.20:1400/xml/device_description.xml" ZoneName="Office" \
        ChannelMapSet="RINCON_L:LF,LF;RINCON_R:RF,RF"/>\
        <ZoneGroupMember UUID="RINCON_R" Location="http://192.168.1.21:1400/xml/device_description.xml" ZoneName="Office" Invisible="1"/>\
        </ZoneGroup></ZoneGroups></ZoneGroupState>
        """
        let rooms = SonosTopology.rooms(fromZoneGroupState: xml)
        XCTAssertEqual(rooms.count, 1)
        XCTAssertFalse(rooms[0].isHomeTheater)
        XCTAssertEqual(rooms[0].satellites.first?.role, .stereoPair)
        XCTAssertEqual(SonosTopology.fallbackName(role: .stereoPair), "Speaker")
    }

    func testExtendedHTAudioInCodesMapAtmosTrueHDAndPCM() {
        XCTAssertEqual(SonosTopology.formatLabel(htAudioIn: "2"), "Stereo")
        XCTAssertEqual(SonosTopology.formatLabel(htAudioIn: "7"), "Dolby Digital 2.0")
        XCTAssertEqual(SonosTopology.formatLabel(htAudioIn: "18"), "Dolby Digital 5.1")
        XCTAssertEqual(SonosTopology.formatLabel(htAudioIn: "33"), "DTS Digital Surround")
        XCTAssertEqual(SonosTopology.formatLabel(htAudioIn: "59"), "Dolby Digital Plus")
        XCTAssertEqual(SonosTopology.formatLabel(htAudioIn: "63"), "Dolby Atmos")
        XCTAssertEqual(SonosTopology.formatLabel(htAudioIn: "33554450"), "Multichannel PCM 5.1")
        XCTAssertEqual(SonosTopology.formatLabel(htAudioIn: "33554454"), "Multichannel PCM 7.1")
        XCTAssertEqual(SonosTopology.formatLabel(htAudioIn: "33554494"), "Dolby TrueHD")
        XCTAssertEqual(SonosTopology.formatLabel(htAudioIn: "33554495"), "Dolby Atmos (TrueHD)")
        XCTAssertEqual(SonosTopology.formatLabel(htAudioIn: "33554496"), "Dolby Atmos (MAT)")
        XCTAssertNil(SonosTopology.formatLabel(htAudioIn: "0"))
        XCTAssertNil(SonosTopology.formatLabel(htAudioIn: "21"))
        XCTAssertNil(SonosTopology.formatLabel(htAudioIn: "22")) // Silence / no active audio payload
    }
}
