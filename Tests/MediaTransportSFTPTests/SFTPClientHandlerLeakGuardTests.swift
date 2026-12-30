import NIOCore
import NIOEmbedded
import MediaTransportCore
import XCTest

@testable import MediaTransportSFTP

/// If SSH rejects authentication before the channel opens, the handler never receives
/// `channelInactive` and NIO traps in debug builds if its readiness promise remains unresolved.
final class SFTPClientHandlerLeakGuardTests: XCTestCase {
    func testFailReadyPromiseCompletesNeverAttachedHandler() throws {
        let loop = EmbeddedEventLoop()
        defer { try? loop.syncShutdownGracefully() }

        let handler = SFTPClientHandler(eventLoop: loop)

        var completed = false
        handler.readyFuture.whenComplete { _ in completed = true }

        handler.failReadyPromise(error: MediaTransportError.authentication(reason: "rejected"))
        loop.run()

        XCTAssertTrue(completed, "readyPromise must be completed to avoid a leaked-promise trap")
    }
}
