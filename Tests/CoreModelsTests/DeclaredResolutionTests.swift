import CoreModels
import Foundation
import XCTest

/// A provider-declared resolution tier (an IPTV title filed under `4K`) is a fallback for files whose streams are
/// unknown; real dimensions always win.
final class DeclaredResolutionTests: XCTestCase {
    func testDeclaredResolutionBadgesOnlyWithoutRealDimensions() {
        let declared = MediaSourceMetadata(container: "mkv", declaredResolution: "4K")
        XCTAssertFalse(declared.isEmpty)
        XCTAssertEqual(declared.technicalBadges.map(\.label), ["4K"])
        XCTAssertEqual(declared.resolutionBadge?.style, .prominent)
        XCTAssertTrue(declared.dynamicRangeBadges.isEmpty, "4K says nothing about HDR.")

        var probed = declared
        probed.video = .init(codec: "h264", width: 1920, height: 1080)
        XCTAssertEqual(probed.resolutionBadge?.label, "1080p")

        var codecOnly = declared
        codecOnly.video = .init(codec: "hevc")
        XCTAssertEqual(codecOnly.resolutionBadge?.label, "4K", "A stream without dimensions keeps the declared tier.")

        XCTAssertNil(MediaSourceMetadata(container: "mkv").resolutionBadge)
    }

    func testMetadataSavedBeforeTheFieldExistedStillDecodes() throws {
        let old = #"{"container":"mkv","bitrate":9150000}"#
        let decoded = try JSONDecoder().decode(MediaSourceMetadata.self, from: Data(old.utf8))
        XCTAssertNil(decoded.declaredResolution)
        XCTAssertEqual(decoded.bitrate, 9_150_000)
        let roundTrip = try JSONDecoder().decode(
            MediaSourceMetadata.self,
            from: JSONEncoder().encode(MediaSourceMetadata(declaredResolution: "4K"))
        )
        XCTAssertEqual(roundTrip.declaredResolution, "4K")
    }
}
