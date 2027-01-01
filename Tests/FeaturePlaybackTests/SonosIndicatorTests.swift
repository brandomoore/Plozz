#if os(tvOS)
import CoreModels
import CoreNetworking
@testable import FeaturePlayback
import XCTest

@MainActor
final class SonosIndicatorTests: XCTestCase {
    private let speaker = SonosSpeaker(address: "192.168.1.10", id: "uuid:RINCON_TEST", room: "TV")

    func testConnectingDoesNotOptInAndSelectionsStayOnThisDevice() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = SonosIndicatorSettings(defaults: defaults)
        model.indicators.speaker = speaker
        let http = SpeakerHTTP()
        await SonosMonitor.run(model.indicators, http: http) { _ in XCTFail("Unexpected indicator") }
        let calls = await http.actions
        XCTAssertTrue(calls.isEmpty)
        model.indicators.showFormat = true
        let reopened = SonosIndicatorSettings(defaults: defaults)
        XCTAssertEqual(reopened.indicators.monitoredSpeaker, speaker)
        XCTAssertFalse(reopened.indicators.showVolume)
        let other = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        XCTAssertEqual(SonosIndicatorSettings(defaults: other).indicators, SonosIndicators())
    }

    func testWithoutSpeakerOrAfterIPReassignmentNothingIsReadFromTheRoom() async {
        var settings = SonosIndicators()
        settings.showVolume = true
        settings.showFormat = true
        let http = SpeakerHTTP()
        await SonosMonitor.run(settings, http: http) { _ in XCTFail("No room") }
        settings.speaker = SonosSpeaker(address: speaker.address, id: "uuid:RINCON_OLD", room: "TV")
        await SonosMonitor.run(settings, http: http) { _ in XCTFail("Wrong speaker") }
        let calls = await http.actions
        XCTAssertEqual(calls, ["description"])
    }

    func testFormatAloneReportsTheSpeakerWithoutReadingVolume() async {
        var settings = SonosIndicators()
        settings.speaker = speaker
        settings.showFormat = true
        let http = SpeakerHTTP()
        let received = expectation(description: "Speaker format")
        let task = Task {
            await SonosMonitor.run(settings, http: http) { reading in
                XCTAssertEqual(reading, .format("Multichannel PCM 7.1"))
                received.fulfill()
            }
        }
        await fulfillment(of: [received], timeout: 3)
        task.cancel()
        await task.value
        let calls = await http.actions
        XCTAssertEqual(calls, ["description", "GetZoneInfo"])
    }

    func testVolumeOnlySkipsBaselineAndDistinguishesZeroMuteAndUnmute() async {
        var settings = SonosIndicators()
        settings.speaker = speaker
        settings.showVolume = true
        let http = SpeakerHTTP()
        let received = expectation(description: "Volume changes")
        received.expectedFulfillmentCount = 3
        var readings: [SonosReading] = []
        let task = Task {
            await SonosMonitor.run(settings, http: http) { reading in
                readings.append(reading)
                received.fulfill()
            }
        }
        await fulfillment(of: [received], timeout: 5)
        task.cancel()
        await task.value
        XCTAssertEqual(readings, [.volume(0), .muted, .volume(0)])
        let calls = await http.actions
        XCTAssertFalse(calls.contains("GetZoneInfo"))
    }
}

private actor SpeakerHTTP: HTTPClient {
    private(set) var actions: [String] = []

    func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
        let action = endpoint.headers["SOAPACTION"]?.split(separator: "#").last.map { String($0.dropLast()) } ?? "description"
        if action != "description" {
            XCTAssertEqual(endpoint.method, .post)
            XCTAssertEqual(endpoint.redirectPolicy, .doNotFollow)
            XCTAssertEqual(endpoint.path, action == "GetZoneInfo" ? "/DeviceProperties/Control" : "/MediaRenderer/RenderingControl/Control")
            let body = try XCTUnwrap(endpoint.body)
            XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("<u:\(action) "))
        }
        let index = actions.filter { $0 == action }.count
        actions.append(action)
        let body: String
        switch action {
        case "description":
            body = "<root><device><UDN>uuid:RINCON_TEST</UDN><roomName>TV</roomName></device></root>"
        case "GetZoneInfo": body = "<HTAudioIn>118489090</HTAudioIn>"
        case "GetVolume": body = "<CurrentVolume>\(index == 0 ? 12 : 0)</CurrentVolume>"
        case "GetMute": body = "<CurrentMute>\(index == 2 ? 1 : 0)</CurrentMute>"
        default: throw AppError.invalidResponse
        }
        let xml = action == "description" ? body :
            "<u:\(action)Response xmlns:u=\"urn:test\">\(body)</u:\(action)Response>"
        let response = try XCTUnwrap(HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data(xml.utf8), response)
    }
}
#endif
