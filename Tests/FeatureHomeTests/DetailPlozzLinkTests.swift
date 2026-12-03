#if canImport(SwiftUI)
import XCTest
import CoreModels
@testable import FeatureHome

final class DetailPlozzLinkTests: XCTestCase {
    func testVersionUsesPortableIdentityOfBackingItemAndRawFileID() {
        var item = MediaItem(id: "first", title: "Movie", kind: .movie).taggingSource("legacy-uuid")
        let identities = ["legacy-uuid": "stable-first", "other-uuid": "stable-second"]
        item.selectedVersionID = "recommended"
        XCTAssertEqual(DetailPlozzLink.url(for: item, sourceIDs: identities),
                       MediaDeepLink.itemURL(accountID: "stable-first", itemID: "first"))

        let file = MediaVersion(id: "picker-id", sourceItemID: "second", sourceAccountID: "other-uuid",
                                providerMediaSourceID: "raw-file")
        XCTAssertEqual(DetailPlozzLink.url(for: item, sourceIDs: identities, explicitVersion: file),
                       MediaDeepLink.itemURL(accountID: "stable-second", itemID: "second", versionID: "raw-file"))
        XCTAssertNil(DetailPlozzLink.url(for: item, sourceIDs: ["legacy-uuid": "stable-first"], explicitVersion: file))
        item.locallyValidatedPlayableSource = false
        XCTAssertNil(DetailPlozzLink.url(for: item, sourceIDs: identities))
    }
}
#endif
