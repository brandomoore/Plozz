import CoreModels
import XCTest
@testable import CoreNetworking

final class SonosReaderTests: XCTestCase {
    func testAcceptsOnlyLiteralLocalSpeakerAddresses() {
        for address in ["127.0.0.1", "8.8.8.8", "192.168.1.1:1400", "10.0.0.2/path", "10-0-0-1.plex.direct", "10.0.0.01"] {
            XCTAssertThrowsError(try SonosReader(address: address))
        }
        XCTAssertNoThrow(try SonosReader(address: "172.16.1.12"))
    }

    func testSpeakerFormatsDistinguishSilenceFromPCMAndAtmos() {
        XCTAssertNil(SonosReader.format(0))
        XCTAssertNil(SonosReader.format(22))
        XCTAssertNil(SonosReader.format(33554454))
        XCTAssertNil(SonosReader.format(999))
        XCTAssertEqual(SonosReader.format(33554434), "Stereo PCM")
        XCTAssertEqual(SonosReader.format(84934658), "Multichannel PCM 5.1")
        XCTAssertEqual(SonosReader.format(118489148), "Dolby TrueHD 7.1")
        XCTAssertEqual(SonosReader.format(61), "Dolby Atmos")
        XCTAssertEqual(SonosReader.format(63), "Dolby Atmos")
    }

    func testOnlyTheRootSonosDeviceCanIdentifyTheSpeaker() async throws {
        let device = "<device><UDN>uuid:RINCON_TEST</UDN><roomName>TV</roomName></device>"
        for xml in [
            "<root><device><deviceList>\(device)</deviceList></device></root>",
            "<root>\(device.replacingOccurrences(of: "RINCON_", with: "OTHER_"))</root>",
            "<!DOCTYPE root [<!ENTITY room 'TV'>]><root>\(device)</root>"
        ] {
            let reader = try SonosReader(address: "192.168.1.10", http: DescriptionHTTP(xml: xml))
            do {
                _ = try await reader.speaker()
                XCTFail("Unexpected speaker")
            } catch AppError.invalidResponse {}
        }
    }

    func testTVInputUsesFeatureTwoBeforeLegacyModelNames() async throws {
        func reader(_ fields: String) throws -> SonosReader {
            let xml = """
            <root xmlns="urn:schemas-upnp-org:device-1-0"><device>
            <UDN>uuid:RINCON_TEST</UDN><roomName>TV</roomName>\(fields)
            </device></root>
            """
            return try SonosReader(address: "192.168.1.10", http: DescriptionHTTP(xml: xml))
        }
        for fields in [
            "<feature1>0</feature1><feature2>0x00200010</feature2>",
            "<feature2>2097152</feature2>",
            "<modelName>Sonos Playbar</modelName>"
        ] {
            let speaker = try await reader(fields).speaker(homeTheaterOnly: true)
            XCTAssertEqual(speaker.room, "TV")
        }
        for fields in [
            "<feature1>0x200000</feature1><feature2>0</feature2>",
            "<modelName>Sonos Arc</modelName><feature2>0</feature2>",
            "<modelName>Sonos One</modelName>"
        ] {
            do {
                _ = try await reader(fields).speaker(homeTheaterOnly: true)
                XCTFail("Listed a speaker without a TV input")
            } catch AppError.invalidResponse {}
        }
    }

    #if os(tvOS)
    func testDiscoveryVerifiesLocalAddressesOnceAndCombinesMatchingSpeakers() async {
        let http = DiscoveryHTTP()
        let addresses = AsyncStream<String> { output in
            for address in ["8.8.8.8", "127.0.0.1", "10.0.0.1", "10.0.0.1", "10.0.0.2", "10.0.0.3", "10.0.0.4"] {
                output.yield(address)
            }
            output.finish()
        }
        var found = [SonosSpeaker]()
        for await speaker in SonosDiscovery.speakers(at: addresses, http: http) { found.append(speaker) }
        let hosts = await http.hosts
        XCTAssertEqual(hosts.sorted(), ["10.0.0.1", "10.0.0.2", "10.0.0.3", "10.0.0.4"])
        XCTAssertEqual(found.map(\.id), ["uuid:RINCON_TEST"])
        XCTAssertEqual(found.first?.modelName, "Sonos Beam")
    }

    func testDiscoveryBoundsDeviceChecks() async {
        let http = DiscoveryHTTP()
        let addresses = AsyncStream<String> { output in
            for index in 1...30 { output.yield("10.0.0.\(index)") }
            output.finish()
        }
        for await _ in SonosDiscovery.speakers(at: addresses, http: http) {}
        let hosts = await http.hosts
        let peak = await http.peak
        XCTAssertEqual(hosts.count, 16)
        XCTAssertLessThanOrEqual(peak, 4)
    }

    func testLeavingPickerCancelsPendingDiscovery() async {
        let (addresses, input) = AsyncStream<String>.makeStream()
        let stopped = expectation(description: "Stopped Bonjour browsing")
        input.onTermination = { event in
            if case .cancelled = event { stopped.fulfill() }
        }
        let speakers = SonosDiscovery.speakers(at: addresses, http: DiscoveryHTTP())
        let consumer = Task { for await _ in speakers { XCTFail("Unexpected result") } }
        consumer.cancel()
        await fulfillment(of: [stopped], timeout: 2)
    }
    #endif
}

#if os(tvOS)
private actor DiscoveryHTTP: HTTPClient {
    private(set) var hosts = [String]()
    private(set) var peak = 0
    private var active = 0

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let host = try XCTUnwrap(baseURL.host)
        hosts.append(host)
        active += 1
        defer { active -= 1 }
        peak = max(peak, active)
        await Task.yield()
        let id = host == "10.0.0.3" ? "OTHER" : "RINCON_TEST"
        let model = host == "10.0.0.4" ? "Sonos One" : "Sonos Beam"
        let xml = """
        <root><device><UDN>uuid:\(id)</UDN><roomName>TV</roomName><modelName>\(model)</modelName></device></root>
        """
        let response = try XCTUnwrap(HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data(xml.utf8), response)
    }
}
#endif

private struct DescriptionHTTP: HTTPClient {
    let xml: String

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        XCTAssertEqual(baseURL.absoluteString, "http://192.168.1.10:1400")
        XCTAssertEqual(endpoint.path, "/xml/device_description.xml")
        XCTAssertEqual(endpoint.method, .get)
        XCTAssertEqual(endpoint.redirectPolicy, .doNotFollow)
        XCTAssertEqual(endpoint.maximumResponseBytes, 128 * 1024)
        let response = try XCTUnwrap(HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data(xml.utf8), response)
    }
}
