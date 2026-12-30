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
    /// Only the den answers the search. It still knows the lounge and its address.
    func testARoomThatMissedTheSearchIsFoundThroughAnother() async throws {
        let topology = """
        <ZoneGroupState><ZoneGroups><ZoneGroup><ZoneGroupMember UUID="RINCON_DEN" \
        Location="http://192.0.2.9:1400/xml/device_description.xml" ZoneName="Den"/></ZoneGroup>\
        <ZoneGroup><ZoneGroupMember UUID="RINCON_LOUNGE" \
        Location="http://192.0.2.2:1400/xml/device_description.xml" ZoneName="Lounge"/></ZoneGroup></ZoneGroups></ZoneGroupState>
        """
        let escaped = topology.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        let transport = StubTransport { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("device_description") {
                let (id, model, room) = url.contains("192.0.2.2") ? ("RINCON_LOUNGE", "Beam", "Lounge") : ("RINCON_DEN", "Era 100", "Den")
                return ("<root><device><displayName>\(model)</displayName><roomName>\(room)</roomName><UDN>uuid:\(id)</UDN></device></root>", 200)
            }
            return ("<s:Envelope xmlns:s=\"x\"><s:Body><u:GetZoneGroupStateResponse xmlns:u=\"y\"><ZoneGroupState>\(escaped)</ZoneGroupState></u:GetZoneGroupStateResponse></s:Body></s:Envelope>", 200)
        }
        let client = SonosClient(transport: transport, ssdp: { _ in ["192.0.2.9:1400"] }, subnetHosts: { [] })
        let players = try await client.discover(timeout: .seconds(1))
        XCTAssertEqual(players.map(\.roomName), ["Lounge", "Den"])
        XCTAssertEqual(players.first?.host, "192.0.2.2:1400")
    }
}
