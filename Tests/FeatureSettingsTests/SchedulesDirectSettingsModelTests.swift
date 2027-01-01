#if canImport(SwiftUI)
import CoreModels
import CoreNetworking
import Foundation
import XCTest
@testable import FeatureSettings
@testable import SchedulesDirectService

@MainActor
final class SchedulesDirectSettingsModelTests: XCTestCase {
    private final class CancellingHTTPClient: HTTPClient, @unchecked Sendable {
        func send(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            throw CancellationError()
        }
        func sendRaw(_ endpoint: Endpoint, baseURL: URL) async throws -> (Data, HTTPURLResponse) {
            throw CancellationError()
        }
    }

    private final class MemorySecureStore: SecureStoring, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]
        func setString(_ value: String, for key: String) throws { lock.withLock { values[key] = value } }
        func string(for key: String) -> String? { lock.withLock { values[key] } }
        func readString(for key: String) throws -> String? { string(for: key) }
        func removeValue(for key: String) throws { lock.withLock { values[key] = nil } }
    }

    func testCancellationErrorDoesNotSetGenericFailure() async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sd-settings-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = SchedulesDirectService(
            namespace: "test",
            secureStore: MemorySecureStore(),
            http: CancellingHTTPClient(),
            storage: SchedulesDirectStorage(root: root),
            featureFlags: RuntimeFeatureFlags(enabled: [.schedulesDirect]),
            jitter: { 0 },
            isNetworkAllowed: { true }
        )
        let model = SchedulesDirectSettingsModel(service: service)
        let ok = await model.signIn(username: "user", password: "secret")
        XCTAssertFalse(ok)
        XCTAssertNil(model.failure, "CancellationError must not surface as a generic UI failure")
    }
}
#endif
