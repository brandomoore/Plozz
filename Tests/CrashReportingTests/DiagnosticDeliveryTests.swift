#if canImport(Sentry)
import CoreModels
import Foundation
import Sentry
import XCTest
@testable import CrashReporting
@testable import TestSupportNetworking

final class DiagnosticDeliveryTests: XCTestCase {
    @MainActor
    func testSDKEnvelopeAndLinkedFeedbackReceiveTheirOwnLoopbackReceipts() async throws {
        struct Header: Decodable { let event_id: String }
        let server = try LoopbackHTTPServer { request in
            guard let bytes = DiagnosticEnvelope.decompress(request.body),
                  let envelope = String(data: bytes, encoding: .utf8),
                  let header = envelope.split(separator: "\n").first,
                  let fields = try? JSONDecoder().decode(Header.self, from: Data(header.utf8)) else {
                return .json("{}", status: 400)
            }
            return .json("{\"id\":\"\(fields.event_id)\"}")
        }
        let base = try await server.start()
        addTeardownBlock { await server.stop() }
        let port = try XCTUnwrap(base.port)
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cache) }
        let options = Options()
        options.dsn = "http://test@127.0.0.1:\(port)/1"
        options.cacheDirectoryPath = cache.path
        options.beforeSend = { SentryCrashReporter.prepareEvent($0) }
        options.sendClientReports = false
        options.urlSession = DiagnosticReceiptProtocol.session(for: try SentryDsn(string: options.dsn))
        let delivery = DiagnosticDelivery.shared
        defer { delivery.configure(endpoint: nil) }
        let client = try XCTUnwrap(SentryClient(options: options))
        defer { client.close() }
        let result = await delivery.confirm { reportID, feedbackID in
            CrashDiagnostics.send(note: "Fixture message", isEnabled: true, captureEvent: { event, attachment in
                event.eventId = reportID
                let scope = Scope()
                scope.addAttachment(attachment)
                return client.capture(event: event, scope: scope)
            }, captureFeedback: { event in
                event.eventId = feedbackID
                return client.capture(event: event)
            })
        }
        let requests = await server.requests
        let envelopes = requests.compactMap { DiagnosticEnvelope.decompress($0.body) }.map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(envelopes.count, 2)
        XCTAssertTrue(envelopes.contains { $0.contains("plozz-diagnostics.json") })
        XCTAssertTrue(envelopes.contains { $0.contains("associated_event_id") && $0.contains("Fixture message") })
        XCTAssertTrue(result.isSent, "\(result)")
    }

    @MainActor
    func testWrongIDNonSuccessOfflineAndPartialDeliveryNeverConfirmThePair() async throws {
        let endpoint = try XCTUnwrap(URL(string: "https://example.invalid/envelope/"))
        let delivery = DiagnosticDelivery()
        delivery.configure(endpoint: endpoint)
        let reference = DiagnosticReference()
        for acceptedReport in [false, true] {
            let result = await delivery.confirm(timeout: .milliseconds(50)) { report, feedback in
                func respond(
                    _ id: SentryId, status: Int = 200, error: Error? = nil,
                    items: Set<String> = ["event", "attachment"], outgoingID: SentryId? = nil
                ) {
                    let http = HTTPURLResponse(url: endpoint, statusCode: status, httpVersion: nil, headerFields: nil)
                    delivery.receive(data: Data("{\"id\":\"\(id.sentryIdString)\"}".utf8), response: http, error: error,
                                     envelope: DiagnosticEnvelope(id: (outgoingID ?? id).sentryIdString, items: items))
                }
                respond(SentryId())
                respond(report, status: 429)
                respond(report, items: ["event"])
                respond(report, outgoingID: feedback)
                respond(feedback, error: URLError(.notConnectedToInternet), items: ["feedback"])
                if acceptedReport { respond(report); respond(report) }
                return .queued(reference)
            }
            XCTAssertEqual(result, acceptedReport ? .reportWithoutMessage(reference) : .unconfirmed(reference))
        }
    }

    @MainActor
    func testCancellingBeforeCaptureDoesNotSubmit() async {
        let task = Task { @MainActor in
            await DiagnosticDelivery().confirm { _, _ in
                XCTFail("Cancelled work must not enter the SDK queue")
                return .queued(.init())
            }
        }
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result, .failed)
    }
}
#endif
