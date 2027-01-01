import CoreModels
import Foundation
import XCTest

final class LiveChannelMeasuredQualityPersistenceTests: XCTestCase {
    /// A channel scan records thousands of heights in a burst; they share one write, and none is lost.
    func testABurstOfRecordsIsKeptByOneDelayedWrite() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("quality-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("measured.json")
        let store = LiveChannelMeasuredQualityStore(fileURL: file, asyncPersistence: true, minimumWriteInterval: .zero)
        for channel in 0..<500 { store.record(height: 1_080, sourceID: "source", channelID: "\(channel)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "Recording never writes on the caller's time.")

        for _ in 0..<250 where !FileManager.default.fileExists(atPath: file.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let reopened = LiveChannelMeasuredQualityStore(fileURL: file)
        XCTAssertEqual(reopened.measuredHeight(sourceID: "source", channelID: "0"), 1_080)
        XCTAssertEqual(reopened.measuredHeight(sourceID: "source", channelID: "499"), 1_080)

        store.record(height: 2_160, sourceID: "source", channelID: "late")
        for _ in 0..<250 {
            if LiveChannelMeasuredQualityStore(fileURL: file).isCertified4K(sourceID: "source", channelID: "late") { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("A record after the first write must be written too.")
    }

    /// Every write is the whole file. A scan that keeps recording must not rewrite it every second.
    func testALongScanDoesNotKeepRewritingTheFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("quality-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("measured.json")
        let store = LiveChannelMeasuredQualityStore(fileURL: file, asyncPersistence: true)
        var versions = Set<Int>()
        for channel in 0..<100 {
            store.record(height: 1_080, sourceID: "source", channelID: "\(channel)")
            try await Task.sleep(for: .milliseconds(40))
            // Each write replaces the file, so a new file number is a new write.
            if let number = try? FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? Int {
                versions.insert(number)
            }
        }
        XCTAssertEqual(versions.count, 1, "one write in four seconds of scanning")
        store.flush()
        for _ in 0..<100 {
            if LiveChannelMeasuredQualityStore(fileURL: file).measuredHeight(sourceID: "source", channelID: "99") != nil { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("The end of a scan writes what was still waiting.")
    }
}
