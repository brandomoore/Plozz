import CoreModels
import Foundation
import XCTest
@testable import EnginePlozzigen

final class PlozzigenLiveSourceProbeTests: XCTestCase {
    func testFreshRelayPlaylistClassifiesRewindWithoutOpeningAnotherRequest() async throws {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:1234/\(UUID())/stream"))
        let state = PlaybackDeliveryFailure.register(loopbackURL: url)
        defer { PlaybackDeliveryFailure.unregister(loopbackURL: url) }
        let data = Data("#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\nchunk.ts".utf8)
        let facts = PlaybackDeliveryEvidence.Playlist(
            hasHeader: true, isMaster: false, targetDurationMilliseconds: 4_000,
            maximumSegmentMilliseconds: 4_000, mediaSequence: 0, segments: 1, hasEndList: false,
            hasByteRanges: false, hasMap: false, hasEncryption: false
        )
        let probe = PlozzigenLiveSourceProbe(requestBytes: { _, _ in throw URLError(.notConnectedToInternet) })
        defer { probe.cancel() }
        state.rememberLivePlaylist(data, facts: facts, for: .seconds(5))
        let inspection = try await probe.inspect(url: url, headers: [:], forLocalRewind: true)
        XCTAssertTrue(inspection.localHLS)
        state.rememberLivePlaylist(data, facts: facts, for: .zero)
        do {
            _ = try await probe.inspect(url: url, headers: [:], forLocalRewind: true)
            XCTFail("Expired relay bytes must not decide the new playback route.")
        } catch let error as URLError { XCTAssertEqual(error.code, .notConnectedToInternet) }
    }

    func testOnlyShortLiveTransportStreamPlaylistsMoveOffNativeHLS() throws {
        let base = try XCTUnwrap(URL(string: "https://example.test/live.m3u8"))
        let header = "#EXTM3U\n#EXT-X-TARGETDURATION:4\n"
        let segment = "#EXTINF:4,\nsegment.ts\n"
        let short = header + String(repeating: segment, count: 4)
        let fullWindow = header + String(repeating: segment, count: 453) // 30 minutes + 12s holdback
        for local in [
            short, header + String(repeating: segment, count: 18), // scrubbable, but not 30 minutes
            header + String(repeating: segment, count: 452),
            fullWindow + "#EXT-X-SERVER-CONTROL:HOLD-BACK=16"
        ] {
            XCTAssertEqual(PlozzigenLiveSourceProbe.playlistRoute(local, base: base), .local)
        }
        for native in [
            fullWindow, fullWindow + segment,
            short + "#EXT-X-ENDLIST", short + "#EXT-X-PLAYLIST-TYPE:EVENT",
            header + "#EXT-X-MAP:URI=\"init.mp4\"\n" + segment,
            header + "#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"key\"\n" + segment,
            header + "#EXT-X-KEY:METHOD=AES-128,URI=\"key\"\n" + segment,
            short.replacingOccurrences(of: "segment.ts", with: "audio.aac"),
            header + "#EXTINF:nan,\nsegment.ts"
        ] {
            XCTAssertEqual(PlozzigenLiveSourceProbe.playlistRoute(native, base: base), .native)
        }
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=200\nhigh.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=100\nlow.m3u8"
        let variant = base.deletingLastPathComponent().appendingPathComponent("high.m3u8")
        XCTAssertEqual(PlozzigenLiveSourceProbe.playlistRoute(master, base: base),
                       .variant(variant, advertisesVideo: false))
        for attributes in ["RESOLUTION=640x360", "CODECS=\"mp4a.40.2,avc1.64001e\""] {
            let video = master.replacingOccurrences(of: "BANDWIDTH=100", with: "BANDWIDTH=100,\(attributes)")
            XCTAssertEqual(PlozzigenLiveSourceProbe.playlistRoute(video, base: base),
                           .variant(variant, advertisesVideo: true))
        }
        XCTAssertEqual(PlozzigenLiveSourceProbe.playlistRoute(
            master + "\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",URI=\"other.m3u8\"", base: base
        ), .native)
    }

    func testOpaqueHTTPAddressesRequireContentInspection() throws {
        for address in ["https://example.test/channel", "http://example.test/live.php?id=1"] {
            XCTAssertTrue(PlozzigenLiveSourceProbe.isRequired(for: try XCTUnwrap(URL(string: address))))
        }
        for address in ["https://example.test/channel.m3u8", "https://example.test/channel.TS",
                        "https://example.test/channel.m2ts", "file:///channel"] {
            XCTAssertFalse(PlozzigenLiveSourceProbe.isRequired(for: try XCTUnwrap(URL(string: address))))
        }
    }

    func testManifestBytesIdentifyNativeHLSIncludingBOMAndLeadingWhitespace() {
        for prefix in ["#EXTM3U\n", "#EXTM3U\r\n", "\u{FEFF} \n#EXTM3U\n"] {
            XCTAssertEqual(PlozzigenLiveSourceProbe.recognizedFormat(Data(prefix.utf8)), .hls)
        }
        XCTAssertNil(PlozzigenLiveSourceProbe.recognizedFormat(Data("#EXTM3U-not-a-playlist".utf8)))
        XCTAssertNil(PlozzigenLiveSourceProbe.recognizedFormat(Data("<html>not media</html>".utf8)))
    }

    func testTransportStreamRequiresThreeFramedSyncBytes() {
        for (stride, offset) in [(188, 0), (192, 4), (204, 0)] {
            var prefix = Data(repeating: 0, count: offset + 2 * stride + 1)
            for index in 0..<3 { prefix[offset + stride * index] = 0x47 }
            XCTAssertEqual(PlozzigenLiveSourceProbe.recognizedFormat(prefix), .transportStream)
            prefix[offset + stride] = 0
            XCTAssertNil(PlozzigenLiveSourceProbe.recognizedFormat(prefix))
        }
        XCTAssertNil(PlozzigenLiveSourceProbe.recognizedFormat(Data([0x47])))
    }

    func testCrossOriginRedirectNeverForwardsAccountHeadersEvenWhenReturningToOrigin() throws {
        let origin = try XCTUnwrap(URL(string: "https://account.test/live"))
        let delivery = try XCTUnwrap(URL(string: "http://delivery.test/channel?issued=opaque"))
        var request = URLRequest(url: delivery)
        request.setValue("private", forHTTPHeaderField: "Authorization")
        request.setValue("private", forHTTPHeaderField: "Cookie")
        request.setValue("private", forHTTPHeaderField: "X-Provider-Key")
        let clean = try XCTUnwrap(PlozzigenLiveSourceProbe.redirect(request, previous: origin, original: origin))
        XCTAssertEqual(clean.url, delivery)
        XCTAssertEqual(clean.allHTTPHeaderFields, ["Accept-Encoding": "identity"])
        request.url = origin
        let returning = try XCTUnwrap(PlozzigenLiveSourceProbe.redirect(
            request, previous: delivery, original: origin
        ))
        XCTAssertEqual(returning.allHTTPHeaderFields, ["Accept-Encoding": "identity"])
        let sameOrigin = try XCTUnwrap(PlozzigenLiveSourceProbe.redirect(
            request, previous: origin, original: origin
        ))
        XCTAssertEqual(sameOrigin.value(forHTTPHeaderField: "Authorization"), "private")
        request.url = URL(string: "file:///etc/passwd")
        XCTAssertNil(PlozzigenLiveSourceProbe.redirect(request, previous: origin, original: origin))
    }

    func testProbeHasFiniteDeadlineAndNoPersistentHTTPState() {
        let configuration = URLSessionConfiguration.default
        let probe = PlozzigenLiveSourceProbe(configuration: configuration)
        defer { probe.cancel() }
        XCTAssertNil(configuration.urlCache)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertNil(configuration.urlCredentialStorage)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertEqual(configuration.timeoutIntervalForRequest, 15)
        XCTAssertEqual(configuration.timeoutIntervalForResource, 15)
        XCTAssertEqual(PlozzigenLiveSourceProbe.maximumBytes, 1_024)
    }

    func testPreloadErrorsStayTypedWithoutNativeItemEvidence() {
        XCTAssertEqual(PlozzigenLiveFailure.appError(nil, fallbackError: AppError.accessRestricted), .accessRestricted)
        XCTAssertEqual(PlozzigenLiveFailure.appError(nil, fallbackError: URLError(.timedOut)), .serverUnreachable)
        XCTAssertEqual(PlozzigenLiveFailure.appError(nil, fallbackError: URLError(.cancelled)), .cancelled)
        XCTAssertEqual(
            PlozzigenLiveFailure.appError(nil, deliveryFailure: .unauthorized, fallbackError: AppError.invalidResponse),
            .unauthorized
        )
    }

    func testClosedProbeRejectsRequestAdmissionBeforeNativeTaskCreation() async throws {
        let probe = PlozzigenLiveSourceProbe(requestBytes: { _, _ in
            XCTFail("A closed probe must not admit native task creation.")
            throw CancellationError()
        })
        probe.cancel()
        probe.cancel()
        do {
            _ = try await probe.format(url: XCTUnwrap(URL(string: "https://example.test/channel")), headers: [:])
            XCTFail("A closed probe must cancel.")
        } catch is CancellationError {
        }
    }

    func testFinishReturnsAfterTheRequestsEnded() async throws {
        final class Native: @unchecked Sendable { var task: URLSessionTask? }
        let native = Native()
        let probe = PlozzigenLiveSourceProbe(requestBytes: { session, request in
            native.task = session.dataTask(with: request)
            native.task?.resume()
            throw URLError(.notConnectedToInternet)
        })
        _ = try? await probe.format(url: XCTUnwrap(URL(string: "http://127.0.0.1:9/channel")), headers: [:])
        await probe.finish()
        XCTAssertEqual(native.task?.state, .completed)
        // Nothing is left to wait for.
        await probe.finish()
        await PlozzigenLiveSourceProbe().finish()
    }

    func testCancellationDuringNativeTaskCreationDefersSessionInvalidation() async throws {
        for cancelCaller in [false, true] {
            let started = expectation(description: "Native creation boundary reached")
            let gate = StartupGate()
            let probe = PlozzigenLiveSourceProbe(requestBytes: { session, request in
                await gate.suspend { started.fulfill() }
                let native = session.dataTask(with: request)
                native.cancel()
                await gate.recordCreation()
                throw CancellationError()
            })
            let url = try XCTUnwrap(URL(string: "https://example.test/channel"))
            let request = Task { try await probe.format(url: url, headers: [:]) }
            await fulfillment(of: [started], timeout: 2)
            if cancelCaller { request.cancel() }
            else { probe.cancel() }
            await gate.release()
            do {
                _ = try await request.value
                XCTFail("Cancelled startup must not publish a playable format.")
            } catch is CancellationError {
            }
            let creations = await gate.creations
            XCTAssertEqual(creations, 1)
            probe.cancel()
        }
    }

    func testCancellingFirstFinishWaiterLeavesSecondWaiterBlockedUntilSessionInvalidation() async throws {
        let started = expectation(description: "Request reached startup gate")
        let gate = StartupGate()
        let probe = PlozzigenLiveSourceProbe(requestBytes: { session, request in
            await gate.suspend { started.fulfill() }
            let native = session.dataTask(with: request)
            native.cancel()
            throw CancellationError()
        })
        let url = try XCTUnwrap(URL(string: "https://example.test/channel"))
        let request = Task { try await probe.format(url: url, headers: [:]) }
        await fulfillment(of: [started], timeout: 2)

        let firstWaiter = Task { await probe.finish() }
        while probe.pendingFinishWaiterCount == 0 { await Task.yield() }
        firstWaiter.cancel()
        await firstWaiter.value
        XCTAssertEqual(probe.pendingFinishWaiterCount, 0)
        XCTAssertFalse(probe.isInvalidated)

        let secondWaiter = Task { await probe.finish() }
        while probe.pendingFinishWaiterCount == 0 { await Task.yield() }
        XCTAssertEqual(probe.pendingFinishWaiterCount, 1)
        XCTAssertFalse(probe.isInvalidated)

        await gate.release()
        await secondWaiter.value
        XCTAssertTrue(probe.isInvalidated)
        XCTAssertEqual(probe.pendingFinishWaiterCount, 0)
        do {
            _ = try await request.value
            XCTFail("Cancelled request must not succeed.")
        } catch is CancellationError {
        }
    }

    private actor StartupGate {
        private var continuation: CheckedContinuation<Void, Never>?
        private(set) var creations = 0

        func suspend(started: @Sendable () -> Void) async {
            await withCheckedContinuation {
                continuation = $0
                started()
            }
        }

        func recordCreation() { creations += 1 }

        func release() {
            continuation?.resume()
            continuation = nil
        }
    }
}
