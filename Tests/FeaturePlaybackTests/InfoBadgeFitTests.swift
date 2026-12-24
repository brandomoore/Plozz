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

    func testStackedRowsGiveUpChannelLayoutsBeforeABadge() {
        let surround = MediaBadge("Dolby TrueHD", style: .dolby, detail: "7.1")
        let rows = InfoBadgeFit([fourK, dolbyVision, surround, atmos]).stackedRows
        XCTAssertEqual(rows[0], [fourK, dolbyVision, surround, atmos])
        XCTAssertEqual(rows[1], [fourK, dolbyVision, trueHD, atmos], "Dolby Vision keeps its HDR10")
        XCTAssertEqual(rows[2], [dolbyVision, surround, atmos])
        XCTAssertEqual(rows[3], [dolbyVision, trueHD, atmos])
        XCTAssertEqual(rows.last, [dolbyVision])
    }

    func testStackedRowsSkipRepeats() {
        XCTAssertEqual(InfoBadgeFit([dolbyVision]).stackedRows, [[dolbyVision]])
    }

    func testStackedFallbacksNeverKeepNone() {
        // With no badge a stacked row is as wide as the plain meta row, so it would
        // beat the real fallbacks and take a synopsis line for nothing.
        XCTAssertEqual(InfoBadgeFit([dolbyVision]).stackedKeepCounts, [1, 1, 1, 1, 1])
        XCTAssertEqual(InfoBadgeFit([dolbyVision, atmos]).stackedKeepCounts, [2, 1, 1, 1, 1])
        XCTAssertTrue(InfoBadgeFit([]).stackedKeepCounts.allSatisfy { $0 >= 1 })
    }

    /// Only a short band gives up a synopsis line to a stacked badge row. The presets
    /// are used directly: `resolved` answers with the TV card on tvOS, where these tests run.
    @MainActor
    func testOnlyAShortBandGivesASynopsisLineToAStackedBadgeRow() {
        for (name, metrics, givesUp) in [
            ("phone held sideways", PlayerCardMetrics.horizontalNarrow, 1),
            ("phone upright", .verticalNarrow, 0),
            ("tablet held sideways", .horizontalWide, 0),
            ("tablet upright", .verticalWide, 0),
            ("TV", .tv, 0)
        ] {
            let full = metrics.overviewLineLimit
            XCTAssertEqual(
                metrics.synopsisLineLimit(badgesStacked: true, isTranscoding: false), full - givesUp, name
            )
            XCTAssertEqual(metrics.synopsisLineLimit(badgesStacked: false, isTranscoding: false), full, name)
            XCTAssertEqual(metrics.synopsisLineLimit(badgesStacked: true, isTranscoding: true), full, name)
        }
    }
}
#endif
