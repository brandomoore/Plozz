import Foundation
import XCTest
@testable import CoreModels

/// tvOS may purge the file that holds scan results.
final class LiveTVChannelHealthPurgeTests: XCTestCase {
    private func record(_ channel: String, hidden: Bool) -> LiveTVChannelHealthRecord {
        LiveTVChannelHealthRecord(
            identity: .init(profileID: "p", sourceID: "s", channelID: channel, streamIdentity: "v1"),
            status: hidden ? .unavailable : .reachable, reason: hidden ? .repeatedlyMissing : .mediaObserved,
            checkedAt: Date(timeIntervalSince1970: 1_700_000_000), isScanHidden: hidden
        )
    }

    func testChannelsAScanHidStayHiddenAfterThePurge() throws {
        let namespace = "purge-\(UUID())"
        let key = SettingsKey.scoped(LiveTVChannelHealthStore.baseKey, namespace: namespace)
        let file = LiveTVChannelHealthStore.defaultFileURL(for: key)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: file)
            for name in UserDefaults.standard.dictionaryRepresentation().keys where name.contains(namespace) {
                UserDefaults.standard.removeObject(forKey: name)
            }
        }
        let hidden = record("gone", hidden: true)
        try LiveTVChannelHealthStore(namespace: namespace).save([hidden, record("fine", hidden: false)])
        try FileManager.default.removeItem(at: file)
        let store = LiveTVChannelHealthStore(namespace: namespace)
        XCTAssertEqual(try store.load(), [hidden])

        try store.save([hidden.restored()])
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(try LiveTVChannelHealthStore(namespace: namespace).load(), [], "A channel shown again stays shown.")
    }

    func testResultsMovedOutOfSettingsKeepTheirHiddenChannels() throws {
        let namespace = "purge-\(UUID())"
        let key = SettingsKey.scoped(LiveTVChannelHealthStore.baseKey, namespace: namespace)
        let file = LiveTVChannelHealthStore.defaultFileURL(for: key)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: file)
            for name in UserDefaults.standard.dictionaryRepresentation().keys where name.contains(namespace) {
                UserDefaults.standard.removeObject(forKey: name)
            }
        }
        let hidden = record("gone", hidden: true)
        UserDefaults.standard.set(try JSONEncoder().encode([hidden, record("fine", hidden: false)]), forKey: key)
        XCTAssertEqual(try LiveTVChannelHealthStore(namespace: namespace).load().count, 2)
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(try LiveTVChannelHealthStore(namespace: namespace).load(), [hidden])
    }
}
