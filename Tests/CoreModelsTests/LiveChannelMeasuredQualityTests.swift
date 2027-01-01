import Foundation
import XCTest
@testable import CoreModels

final class LiveChannelMeasuredQualityTests: XCTestCase {
    private func store() -> LiveChannelMeasuredQualityStore {
        LiveChannelMeasuredQualityStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("measured-\(UUID().uuidString)/measured.json"))
    }

    func testLabelThresholds() {
        XCTAssertEqual(LiveChannelResolutionLabel(height: 2_160), .ultraHD)
        XCTAssertEqual(LiveChannelResolutionLabel(height: 2_000), .ultraHD)
        XCTAssertEqual(LiveChannelResolutionLabel(height: 1_999), .fullHD)
        XCTAssertEqual(LiveChannelResolutionLabel(height: 1_080), .fullHD)
        XCTAssertEqual(LiveChannelResolutionLabel(height: 1_000), .fullHD)
        XCTAssertEqual(LiveChannelResolutionLabel(height: 999), .hd)
        XCTAssertEqual(LiveChannelResolutionLabel(height: 720), .hd)
        XCTAssertEqual(LiveChannelResolutionLabel(height: 700), .hd)
        XCTAssertEqual(LiveChannelResolutionLabel(height: 699), .sd)
        XCTAssertEqual(LiveChannelResolutionLabel(height: 480), .sd)
        XCTAssertEqual(["4K", "1080p", "720p", "SD"], [LiveChannelResolutionLabel.ultraHD, .fullHD, .hd, .sd].map(\.text))
    }

    func testRecorderTakesTheHeightHeldLongestAfterTheFirstTenSeconds() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var recorder = LiveChannelResolutionRecorder()
        // 0-10 s at 480 (ignored), then 720 for 60 s with a 6 s dip to 1080 and a 4 s dip to 480.
        recorder.record(height: 480, at: t0)
        recorder.record(height: 720, at: t0.addingTimeInterval(10))
        recorder.record(height: 1_080, at: t0.addingTimeInterval(30))
        recorder.record(height: 720, at: t0.addingTimeInterval(36))
        recorder.record(height: 480, at: t0.addingTimeInterval(60))
        recorder.record(height: 720, at: t0.addingTimeInterval(64))
        XCTAssertEqual(recorder.steadyHeight(endingAt: t0.addingTimeInterval(90)), 720)
    }

    func testRecorderWithNothingHeldLongEnoughHasNoHeight() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var recorder = LiveChannelResolutionRecorder()
        recorder.record(height: 720, at: t0)
        XCTAssertNil(recorder.steadyHeight(endingAt: t0.addingTimeInterval(8)), "the first 10 s never count")
        XCTAssertNil(LiveChannelResolutionRecorder().steadyHeight(endingAt: t0))
    }

    func testStoreKeepsTheModeOfTheLastFivePlaysSoOneSpikeOrDipDoesNotChangeIt() {
        let store = store()
        for height in [720, 720, 720, 720] { store.record(height: height, sourceID: "s", channelID: "16940") }
        store.record(height: 1_080, sourceID: "s", channelID: "16940")
        XCTAssertEqual(store.measuredHeight(sourceID: "s", channelID: "16940"), 720)
        store.record(height: 480, sourceID: "s", channelID: "16940")
        XCTAssertEqual(store.measuredHeight(sourceID: "s", channelID: "16940"), 720)
        // Older plays fall out: after five 1080 plays the 720s are gone.
        for _ in 0..<5 { store.record(height: 1_080, sourceID: "s", channelID: "16940") }
        XCTAssertEqual(store.measuredHeight(sourceID: "s", channelID: "16940"), 1_080)
        XCTAssertNil(store.measuredHeight(sourceID: "s", channelID: "other"))
        XCTAssertNil(store.measuredHeight(sourceID: "other", channelID: "16940"))
    }

    func testStoreSurvivesRelaunch() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("measured-\(UUID().uuidString)/m.json")
        LiveChannelMeasuredQualityStore(fileURL: url).record(height: 720, sourceID: "s", channelID: "1")
        XCTAssertEqual(LiveChannelMeasuredQualityStore(fileURL: url).label(sourceID: "s", channelID: "1"), .hd)
    }

    func testMeasured720pReplacesTheNamesHD() {
        XCTAssertEqual(IPTVChannelTag.displayTexts(for: [.country("CA"), .hd, .fps(60)], measured: .hd), ["CA", "720p", "60fps"])
        XCTAssertEqual(IPTVChannelTag.displayTexts(for: [.fhd, .hdr], measured: .hd), ["720p", "HDR"])
        XCTAssertEqual(IPTVChannelTag.displayTexts(for: [.country("CA")], measured: .sd), ["CA", "SD"],
                       "a measured label is shown even when the name made no claim")
    }

    func testNoMeasurementKeepsTheClaim() {
        XCTAssertEqual(IPTVChannelTag.displayTexts(for: [.country("CA"), .hd], measured: nil), ["CA", "HD"])
        XCTAssertEqual(IPTVChannelTag.guideBadge(in: [.k4], measured: nil), .k4)
    }

    func testMeasured1080pFourKChannelLosesTheGuideBadge() {
        XCTAssertNil(IPTVChannelTag.guideBadge(in: [.k4], measured: .fullHD))
        XCTAssertNil(IPTVChannelTag.guideBadge(in: [.uhd, .hdr], measured: .hd))
        XCTAssertEqual(IPTVChannelTag.guideBadge(in: [.k4], measured: .ultraHD), .k4)
        XCTAssertNil(IPTVChannelTag.guideBadge(in: [.hd], measured: .ultraHD), "a measured 4K channel is not given a badge the name never claimed")
    }

    func testSingle4KObservationFlipsChannelToCertifiedImmediatelyAndSurvivesRelaunch() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("certified-\(UUID().uuidString)/m.json")
        let firstDate = Date(timeIntervalSinceReferenceDate: 1_000_000)
        let store = LiveChannelMeasuredQualityStore(fileURL: url)

        // Three off-peak 1080p observations keep the channel uncertified.
        for _ in 0..<3 {
            store.record(height: 1_080, sourceID: "s", channelID: "sn4k", at: firstDate)
        }
        XCTAssertFalse(store.isCertified4K(sourceID: "s", channelID: "sn4k"))
        XCTAssertNil(IPTVChannelTag.guideBadge(in: [.k4], measured: store.label(sourceID: "s", channelID: "sn4k"), isCertified4K: false))

        // One real 2160p observation immediately certifies the channel even though 1080p is still the mode.
        store.record(height: 2_160, sourceID: "s", channelID: "sn4k", at: firstDate.addingTimeInterval(60))
        XCTAssertTrue(store.isCertified4K(sourceID: "s", channelID: "sn4k"))
        XCTAssertEqual(store.certified4KDate(sourceID: "s", channelID: "sn4k"), firstDate.addingTimeInterval(60))
        XCTAssertEqual(
            IPTVChannelTag.guideBadge(
                in: [.k4],
                measured: store.label(sourceID: "s", channelID: "sn4k"),
                isCertified4K: store.isCertified4K(sourceID: "s", channelID: "sn4k")
            ),
            .k4
        )

        // Certification survives store relaunch.
        let reloaded = LiveChannelMeasuredQualityStore(fileURL: url)
        XCTAssertTrue(reloaded.isCertified4K(sourceID: "s", channelID: "sn4k"))
        XCTAssertEqual(reloaded.certified4KDate(sourceID: "s", channelID: "sn4k"), firstDate.addingTimeInterval(60))
    }

    func testEffectiveResolutionLinesKeepsScope4KAnd1080p() {
        XCTAssertEqual(LiveChannelResolutionLabel(width: 3_840, height: 1_600), .ultraHD)
        XCTAssertEqual(LiveChannelResolutionLabel(width: 1_920, height: 804), .fullHD)
        XCTAssertNil(LiveChannelResolutionLabel(width: 0, height: 0))

        let store = store()
        store.record(width: 3_840, height: 1_600, sourceID: "s", channelID: "scope4k")
        XCTAssertEqual(store.measuredHeight(sourceID: "s", channelID: "scope4k"), 2_160)
        XCTAssertEqual(store.label(sourceID: "s", channelID: "scope4k"), .ultraHD)
        XCTAssertTrue(store.isCertified4K(sourceID: "s", channelID: "scope4k"))
    }

    func testStoreCapsEntriesAndPrunesRemovedSources() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("capped-\(UUID().uuidString)/measured.json")
        let store = LiveChannelMeasuredQualityStore(fileURL: url, maximumEntries: 3)
        let t0 = Date(timeIntervalSinceReferenceDate: 10_000)

        store.record(height: 2_160, sourceID: "s1", channelID: "c1", at: t0)
        store.record(height: 1_080, sourceID: "s1", channelID: "c2", at: t0.addingTimeInterval(10))
        store.record(height: 720, sourceID: "s2", channelID: "c3", at: t0.addingTimeInterval(20))
        store.record(height: 1_080, sourceID: "s2", channelID: "c4", at: t0.addingTimeInterval(30))

        XCTAssertEqual(store.entryCount, 3)
        XCTAssertNil(store.measuredHeight(sourceID: "s1", channelID: "c1"))
        XCTAssertFalse(store.isCertified4K(sourceID: "s1", channelID: "c1"))
        XCTAssertEqual(store.measuredHeight(sourceID: "s2", channelID: "c4"), 1_080)

        store.prune(keepingSourceIDs: ["s2"])
        XCTAssertEqual(store.entryCount, 2)
        XCTAssertNil(store.measuredHeight(sourceID: "s1", channelID: "c2"))
        XCTAssertEqual(store.measuredHeight(sourceID: "s2", channelID: "c3"), 720)
        XCTAssertEqual(store.measuredHeight(sourceID: "s2", channelID: "c4"), 1_080)

        let reloaded = LiveChannelMeasuredQualityStore(fileURL: url, maximumEntries: 3)
        XCTAssertEqual(reloaded.entryCount, 2)
        XCTAssertNil(reloaded.measuredHeight(sourceID: "s1", channelID: "c2"))
        XCTAssertEqual(reloaded.measuredHeight(sourceID: "s2", channelID: "c4"), 1_080)
    }

    func testWriteErrorDoesNotCrashAndRetainsInMemoryMeasurements() throws {
        let blocker = FileManager.default.temporaryDirectory
            .appendingPathComponent("blocker-\(UUID().uuidString)")
        try Data("not-a-directory".utf8).write(to: blocker)
        defer { try? FileManager.default.removeItem(at: blocker) }

        let store = LiveChannelMeasuredQualityStore(fileURL: blocker.appendingPathComponent("measured.json"))
        store.record(height: 1_080, sourceID: "s", channelID: "1")
        XCTAssertEqual(store.measuredHeight(sourceID: "s", channelID: "1"), 1_080)
    }
}
