import AetherEngine
import CoreModels
import FeaturePlayback
import Foundation
import MediaTransportCore
@testable import MediaTransportHTTP
@testable import MediaTransportWebDAV
@testable import TestSupportNetworking
import XCTest
@testable import EnginePlozzigen

final class PlozzigenPlaybackFailureTests: XCTestCase {
    @MainActor
    func testWebDAVFailureReportSeparatesRefusedOpenRejectedBytesAndInvalidMedia() async throws {
        let url = try XCTUnwrap(URL(string: "https://private.invalid/private.mkv"))
        let size = 1024
        let validator = "\"private-validator\""
        let revision = CredentialRevision()
        let locator = try NetworkFileLocator(
            accountID: "private-account", sourceID: "private-source", credentialRevision: revision,
            relativePath: "private.mkv",
            representation: .init(size: Int64(size), identity: .init(kind: .strongETag, value: validator), consistency: .changeDetecting),
            formatHint: .init(container: "mkv")
        )
        let key = try MediaTransportSessionKey(
            accountID: locator.accountID, credentialRevision: revision,
            endpoint: .init(transportIdentifier: "https", host: "private.invalid", rootPath: "/"),
            trustRevision: UUID(), role: .playback
        )
        let item = MediaItem(id: "private-item", title: "private-title", kind: .movie)
        let playback = PlaybackRequest(item: item, playbackSource: .networkFile(locator))
        for stage in [NetworkFilePlaybackEvidence.Stage.resolve, .read, .engine] {
            defer { StubURLProtocol.reset() }
            let registry = MediaTransportResolverRegistry(adapter: WebDAVMediaTransportAdapter(
                scheme: .https, configurationProvider: { _, _ in .init(credential: .anonymous, trustPolicy: .system) },
                registryFactory: { TransportSessionRegistry(testProtocolClasses: [StubURLProtocol.self]) }
            ))
            let engine = try PlozzigenVideoEngine(networkFileResolver: MediaTransportNetworkFileResolver(registry: registry) { _ in key })
            engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true))
            if stage == .resolve {
                StubURLProtocol.queue(.init(statusCode: 403), for: url)
            } else {
                let xml = """
                <multistatus xmlns="DAV:"><response><href>/private.mkv</href><propstat><prop>
                <getcontentlength>\(size)</getcontentlength><getetag>\(validator)</getetag>
                </prop><status>HTTP/1.1 200 OK</status></propstat></response></multistatus>
                """
                StubURLProtocol.queue(.init(statusCode: 207, body: Data(xml.utf8)), for: url)
                StubURLProtocol.queue(.init(statusCode: 206, headers: [
                    "Content-Range": "bytes 0-1/\(size)", "ETag": validator
                ], body: Data(repeating: 0, count: 2)), for: url)
                let invalidMedia = Data("<html>private error page</html>".utf8)
                StubURLProtocol.queue(.init(statusCode: 206, headers: [
                    "Content-Range": "bytes 0-\(size - 1)/\(size)", "ETag": stage == .read ? "\"private-changed\"" : validator
                ], body: invalidMedia + Data(repeating: 0, count: size - invalidMedia.count)), for: url)
            }
            await engine.load(request: playback, startPosition: 0)
            let evidence = engine.networkFilePlaybackEvidence
            let failure = engine.streamingFailure ?? .init(kind: .unknown)
            engine.stop()
            await engine.drainTransport()
            await registry.retire(accountID: locator.accountID, credentialRevision: revision)
            XCTAssertNil(engine.networkFilePlaybackEvidence)
            let facts = try XCTUnwrap(evidence)
            XCTAssertEqual(facts.stage, stage)
            XCTAssertEqual(facts.transport, .webDAV)
            switch stage {
            case .resolve:
                XCTAssertEqual(facts.reason, .permissionDenied)
                XCTAssertEqual(facts.request?.operation, .propfind)
                XCTAssertEqual(facts.request?.status, 403)
            case .read:
                XCTAssertEqual(facts.reason, .sourceChanged)
                XCTAssertEqual(facts.request?.operation, .rangeRead)
                XCTAssertEqual(facts.request?.status, 206)
                XCTAssertEqual(facts.request?.validatorMatches, false)
                XCTAssertEqual(facts.request?.returnedTotal, Int64(size))
                XCTAssertEqual(facts.deliveredBytes, false)
            case .engine:
                XCTAssertEqual(facts.deliveredBytes, true)
                XCTAssertEqual(facts.prefix, .html)
                XCTAssertNotNil(facts.ffmpegCode)
            }
            let text = PlaybackDiagnosticReport.onDemand(
                error: .playback(failure), provider: .mediaShare, engine: .plozzigen, stage: .opening, networkFile: facts
            ).supportText
            XCTAssertTrue(text.contains("file_stage=\(stage.rawValue)"))
            XCTAssertFalse(text.contains("private"))
        }
    }

    func testMediaServicesResetIsNotACodecFailure() throws {
        let failure = try XCTUnwrap(PlozzigenPlaybackFailure.classify(.init(
            kind: .nativeItemFailed, message: "private",
            underlyingDomain: "AVFoundationErrorDomain", underlyingCode: -11819
        )))
        XCTAssertEqual(failure.kind, .mediaServicesReset)
        XCTAssertEqual(failure.diagnosticCode, "AVFoundation -11819")
        XCTAssertFalse(failure.allowsCodecFallback)
    }

    func testAudioSessionStagePreservesNumericEvidenceWithoutEngineInfo() throws {
        let error = NSError(domain: NSOSStatusErrorDomain, code: 561210739, userInfo: [
            NSLocalizedDescriptionKey: "private https://fixture.test?token=secret"
        ])
        let failure = NativePlaybackFailure.audioSessionFailure(error)
        XCTAssertEqual(failure.kind, .audioOutputFailed)
        XCTAssertEqual(failure.engineFailure, .audioSessionFailed)
        XCTAssertEqual(failure.diagnosticCode, "OSStatus 561210739")
        XCTAssertEqual(failure.underlyingErrors.first?.domain, .osstatus)
        XCTAssertFalse(failure.allowsCodecFallback)
        XCTAssertFalse(String(localized: failure.userMessage).contains("secret"))
        let journal = PlaybackDiagnosticJournal.Failure(.playback(failure))
        let restored = try JSONDecoder().decode(
            PlaybackDiagnosticJournal.Failure.self, from: JSONEncoder().encode(journal)
        )
        XCTAssertEqual(restored, journal)
        XCTAssertEqual(restored.nativeCode, 561210739)
        XCTAssertEqual(restored.engineFailure, .audioSessionFailed)
    }

    func testUntypedNativeErrorKeepsItsNumericEvidence() throws {
        let failure = try XCTUnwrap(PlozzigenPlaybackFailure.classify(
            nil, fallbackError: NSError(domain: NSOSStatusErrorDomain, code: 561210739)
        ))
        XCTAssertEqual(failure.kind, .unknown, "A numeric code without stage context cannot invent an audio failure.")
        XCTAssertEqual(failure.diagnosticCode, "OSStatus 561210739")
    }

    func testHTTPRefusalRetainsStatusAndNeverBecomesACodecFailure() throws {
        for (status, kind) in [
            (401, StreamingPlaybackFailure.Kind.accessDenied), (403, .accessDenied),
            (404, .unavailable), (410, .unavailable), (429, .rateLimited),
            (451, .accessRestricted), (500, .server), (504, .timedOut)
        ] {
            let info = PlaybackErrorInfo(
                kind: .sourceRefused, message: "https://private.test?token=secret", underlyingCode: status
            )
            let failure = try XCTUnwrap(PlozzigenPlaybackFailure.classify(info))
            XCTAssertEqual(failure.kind, kind)
            XCTAssertEqual(failure.diagnosticCode, "HTTP \(status)")
            XCTAssertEqual(failure.engineFailure, .sourceRefused)
            XCTAssertFalse(failure.allowsCodecFallback)
            XCTAssertFalse(String(localized: failure.userMessage).contains("secret"))
        }
    }

    func testRateLimitingStorageAndAudioFailuresHaveSpecificRecovery() throws {
        for (engineKind, kind) in [
            (PlaybackErrorKind.sourceRateLimited, StreamingPlaybackFailure.Kind.rateLimited),
            (.storageExhausted, .storageExhausted), (.audioSessionFailed, .audioOutputFailed)
        ] {
            let failure = try XCTUnwrap(PlozzigenPlaybackFailure.classify(
                .init(kind: engineKind, message: "private failure")
            ))
            XCTAssertEqual(failure.kind, kind)
            XCTAssertFalse(failure.allowsCodecFallback)
        }
    }

    func testDecoderFailureStillAllowsCompatibilityFallback() {
        let failure = PlozzigenPlaybackFailure.classify(.init(kind: .softwarePipelineFailed, message: "private"))
        XCTAssertEqual(failure?.kind, .processingFailed)
        XCTAssertEqual(failure?.engineFailure, .softwarePipelineFailed)
        XCTAssertEqual(failure?.allowsCodecFallback, true)
    }

    func testNativeResourceErrorAllowsRecoveryButTypedRefusalDoesNot() throws {
        for (kind, allowsRecovery) in [
            (PlaybackErrorKind.nativeItemFailed, true), (.sourceRefused, false),
            (.sourceRateLimited, false), (.sourceCertificateRejected, false)
        ] {
            let failure = try XCTUnwrap(PlozzigenPlaybackFailure.classify(.init(
                kind: kind, message: "private",
                underlyingDomain: NSURLErrorDomain, underlyingCode: URLError.resourceUnavailable.rawValue
            )))
            XCTAssertEqual(failure.diagnosticCode, "URL -1008")
            XCTAssertEqual(failure.allowsCodecFallback, allowsRecovery)
        }
    }

    func testCertificateFailureUsesTypedEvidenceNotMessage() {
        let failure = PlozzigenPlaybackFailure.classify(.init(
            kind: .sourceCertificateRejected, message: "localized failure",
            underlyingDomain: NSURLErrorDomain, underlyingCode: URLError.serverCertificateUntrusted.rawValue
        ))
        XCTAssertEqual(failure?.kind, .network)
        XCTAssertEqual(failure?.diagnosticCode, "URL -1202")
        XCTAssertEqual(failure?.allowsCodecFallback, false)
    }

    func testUnknownTextAndDomainCannotInventHTTPOrLeakSecrets() {
        let failure = PlozzigenPlaybackFailure.classify(.init(
            kind: .sourceOpenFailed, message: "HTTP 410 https://private.test?token=secret",
            underlyingDomain: "private-domain", underlyingCode: 410
        ))
        XCTAssertEqual(failure?.kind, .unknown)
        XCTAssertNil(failure?.httpStatus)
        XCTAssertNil(failure?.diagnosticCode)
        XCTAssertEqual(failure?.underlyingErrors, [.init(domain: "private-domain", code: 410)])
        XCTAssertEqual(failure?.underlyingErrors.first?.domain, .other)
    }

    func testReadinessTimeoutIsNotReportedAsANetworkTimeout() throws {
        for kind in [PlaybackErrorKind.noPlayableTrackWithinBudget, .liveReloadNeverReady] {
            let failure = try XCTUnwrap(PlozzigenPlaybackFailure.classify(.init(kind: kind, message: "private")))
            XCTAssertEqual(failure.kind, .readinessTimedOut)
            XCTAssertEqual(failure.engineFailure?.rawValue, kind.rawValue)
            XCTAssertFalse(failure.allowsCodecFallback)
            XCTAssertFalse(String(localized: failure.userMessage).contains("request"))
        }
    }

    func testUnrecognizedEngineKindCannotEnterTheReport() throws {
        let failure = try XCTUnwrap(PlozzigenPlaybackFailure.classify(.init(
            kind: .init(rawValue: "https://private.test?token=secret"), message: "private"
        )))
        XCTAssertEqual(failure.engineFailure, .unknown)
    }
}
