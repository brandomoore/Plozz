#if os(tvOS)
import FeatureLiveTVCore
import XCTest
@testable import FeatureLiveTV

@MainActor
final class LiveTVLinkRouterTests: XCTestCase {
    /// Opening Live TV closes a film in front of it, so a request must open it once and never again on a later return.
    func testOneRequestOpensLiveTVOnce() throws {
        let router = LiveTVLinkRouter.shared
        router.deliver(.watch(channelID: "example"))
        let delivery = try XCTUnwrap(router.delivery)
        XCTAssertTrue(router.claimOpen(delivery))
        XCTAssertFalse(router.claimOpen(delivery), "Live TV shown again with the same request")
    }
}
#endif
