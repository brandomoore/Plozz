@testable import CoreModels
import Foundation
import XCTest

final class PlozzLocalStorageTests: XCTestCase {
    /// A file manager that refuses Application Support, as tvOS does.
    private final class NoApplicationSupport: FileManager, @unchecked Sendable {
        override func url(
            for directory: FileManager.SearchPathDirectory, in domain: FileManager.SearchPathDomainMask,
            appropriateFor url: URL?, create shouldCreate: Bool
        ) throws -> URL {
            if directory == .applicationSupportDirectory { throw CocoaError(.fileWriteNoPermission) }
            return try super.url(for: directory, in: domain, appropriateFor: url, create: shouldCreate)
        }
    }

    /// A file manager whose Application Support is a fixed directory.
    private final class FixedApplicationSupport: FileManager, @unchecked Sendable {
        let applicationSupport = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("as-\(UUID().uuidString)")
        override func url(
            for directory: FileManager.SearchPathDirectory, in domain: FileManager.SearchPathDomainMask,
            appropriateFor url: URL?, create shouldCreate: Bool
        ) throws -> URL {
            if directory == .applicationSupportDirectory { return applicationSupport }
            return try super.url(for: directory, in: domain, appropriateFor: url, create: shouldCreate)
        }
    }

    func testUsesApplicationSupportWhereItCanBeCreated() {
        let manager = FixedApplicationSupport()
        XCTAssertEqual(PlozzLocalStorage.baseDirectory(fileManager: manager), manager.applicationSupport)
    }

    /// tvOS refuses Application Support; stores fall back to Caches so what they write survives the launch.
    func testFallsBackToCachesWhenApplicationSupportIsRefused() throws {
        let caches = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        XCTAssertEqual(PlozzLocalStorage.baseDirectory(fileManager: NoApplicationSupport()), caches)
    }

    func testChannelHealthIsKeptWhereApplicationSupportIsRefused() throws {
        let caches = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let file = LiveTVChannelHealthStore.defaultFileURL(for: "health", fileManager: NoApplicationSupport())
        XCTAssertTrue(file.path.hasPrefix(caches.path + "/"), "Saving the scan results must not fail on tvOS.")
    }

    func testMeasuredChannelQualityIsKeptWhereApplicationSupportIsRefused() throws {
        let caches = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let file = LiveChannelMeasuredQualityStore.defaultFileURL(fileManager: NoApplicationSupport())
        XCTAssertTrue(file.path.hasPrefix(caches.path + "/"), "Saving a measured resolution must not fail on tvOS.")
    }
}
