import XCTest
@testable import EnginePlozzigen

@MainActor
final class LiveScrubPreviewHostedTests: XCTestCase {
    func testScrubDecodesTheRequestedSegmentInLargeTSAndSmallFragmentedWindows() async throws {
        let bundle = Bundle(for: Self.self)
        for fragmented in [false, true] {
            let count = fragmented ? 2 : 18_000
            let ext = fragmented ? "m4s" : "ts"
            let token = String(repeating: "a", count: 400)
            let segment = try XCTUnwrap(bundle.url(forResource: fragmented ? "iptv-segment-0" : "iptv",
                                                   withExtension: ext, subdirectory: "Fixtures"))
            let size = try XCTUnwrap(segment.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            let initURL = try XCTUnwrap(bundle.url(forResource: "iptv-init", withExtension: "mp4", subdirectory: "Fixtures"))
            let initData = try Data(contentsOf: initURL)
            let map = fragmented ? "#EXT-X-MAP:URI=\"init.mp4\"\n" : ""
            let target = "/\(count - 1).\(ext)?token=\(token)"
            let manifest = Data(("#EXTM3U\n" + map + (0..<count).map {
                "#EXTINF:4,\n\($0).\(ext)?token=\(token)\n"
            }.joined()).utf8)
            let server = try IPTVTestHTTPServer { request in
                let path = request.split(separator: " ").dropFirst().first
                if path == "/live.m3u8" { return .init(data: manifest) }
                if path == "/init.mp4" { return .init(data: initData) }
                guard path == Substring(target) else { return .init(status: 404) }
                return .rangedFile(segment, size: size, type: fragmented ? "video/mp4" : "video/mp2t", request: request)
            }
            let base = try await server.start()
            addTeardownBlock { await server.stop() }
            let thumbnails = LiveHLSScrubThumbnails(playlistURL: base.appendingPathComponent("live.m3u8"), headers: [:])
            let width = 180
            let frame = await thumbnails.thumbnail(secondsIntoWindow: Double(count - 1) * 4, maxWidth: width)
            let image = try XCTUnwrap(frame, "Expected \(ext) preview from segment \(count - 1)")
            XCTAssertGreaterThan(image.height, 0)
            XCTAssertLessThanOrEqual(image.width, width)
        }
    }
}
