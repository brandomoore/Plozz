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
}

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
