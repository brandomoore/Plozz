#if canImport(SwiftUI)
import CoreModels
import XCTest
@testable import FeaturePlayback

/// The order in which the Info card gives up badges when they do not all fit.
final class InfoBadgeFitTests: XCTestCase {
    private let fourK = MediaBadge("4K", style: .prominent)
    private let dolbyVision = MediaBadge("Dolby Vision", style: .dolby, detail: "HDR10")
    private let hdr10 = MediaBadge("HDR10", style: .hdr)
    private let atmos = MediaBadge("Dolby Atmos", style: .dolby)
    private let trueHD = MediaBadge("Dolby TrueHD", style: .dolby)
    private let sdr = MediaBadge("SDR", style: .sdr)
    private let rating = MediaBadge("TV-MA", style: .rating)

    private var longList: [MediaBadge] { [fourK, dolbyVision, trueHD, atmos] }

    private func labels(_ badges: [MediaBadge]) -> [String] { badges.map(\.label) }

    func testDolbyVisionOutranksAtmosOutranksTheRest() {
        let ranks = [dolbyVision, atmos, hdr10, trueHD, fourK, sdr, rating].map(InfoBadgeFit.keepRank)
        XCTAssertEqual(ranks, ranks.sorted(by: >), "DV, Atmos, HDR, audio, resolution, SDR, rating")
        XCTAssertEqual(ranks.count, Set(ranks).count, "every step is a distinct rank")
        XCTAssertGreaterThan(
            InfoBadgeFit.keepRank(MediaBadge("DTS:X Atmos-ready", style: .dts)), InfoBadgeFit.keepRank(trueHD),
            "an Atmos label is ranked as Atmos whatever its style"
        )
    }

    func testKeepingDropsTheLeastValuableFirstAndKeepsOrder() {
        let fit = InfoBadgeFit(longList)
        XCTAssertEqual(labels(fit.keeping(4)), ["4K", "Dolby Vision", "Dolby TrueHD", "Dolby Atmos"])
        XCTAssertEqual(labels(fit.keeping(3)), ["Dolby Vision", "Dolby TrueHD", "Dolby Atmos"], "the 4K goes first")
        XCTAssertEqual(labels(fit.keeping(2)), ["Dolby Vision", "Dolby Atmos"], "then the plain audio format")
        XCTAssertEqual(labels(fit.keeping(1)), ["Dolby Vision"])
        XCTAssertEqual(fit.keeping(0), [])
        XCTAssertEqual(fit.keeping(-3), [])
        XCTAssertEqual(fit.keeping(99), longList, "asking for more than there are returns all")
    }

    func testEqualRanksKeepTheEarlierBadge() {
        let first = MediaBadge("DTS", style: .dts)
        let second = MediaBadge("AAC", style: .audio)
        XCTAssertEqual(labels(InfoBadgeFit([first, second]).keeping(1)), ["DTS"])
        XCTAssertEqual(labels(InfoBadgeFit([second, first]).keeping(1)), ["AAC"])
    }

    func testStackedFallbacksShedOneBadgeAtATimeDownToOne() {
        XCTAssertEqual(InfoBadgeFit(longList).stackedKeepCounts, [4, 3, 2, 1, 1])
        XCTAssertEqual(InfoBadgeFit([fourK, dolbyVision, atmos, trueHD, hdr10, sdr]).stackedKeepCounts, [6, 5, 4, 3, 1])
    }

    func testStackedFallbacksNeverKeepNone() {
        // With no badge a stacked row is as wide as the plain meta row, so it would
        // beat the real fallbacks and take a synopsis line for nothing.
        XCTAssertEqual(InfoBadgeFit([dolbyVision]).stackedKeepCounts, [1, 1, 1, 1, 1])
        XCTAssertEqual(InfoBadgeFit([dolbyVision, atmos]).stackedKeepCounts, [2, 1, 1, 1, 1])
        XCTAssertTrue(InfoBadgeFit([]).stackedKeepCounts.allSatisfy { $0 >= 1 })
    }
}
#endif
