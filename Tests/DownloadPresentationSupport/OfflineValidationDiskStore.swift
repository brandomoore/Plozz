import CoreModels
import Foundation
import XCTest

/// Persist only synthetic catalog envelopes across test hosts, never credentials.
final class OfflineValidationDiskStore: SecureStoring, @unchecked Sendable {
    private let lock = NSLock()
    private let url: URL
    init(url: URL) { self.url = url }
    private func read() throws -> [String: String] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
    }
    func readString(for key: String) throws -> String? {
        try lock.withLock { try read()[key] }
    }
    func string(for key: String) -> String? {
        do { return try readString(for: key) }
        catch { XCTFail("Fixture catalog read failed: \(error)"); return nil }
    }
    func setString(_ value: String, for key: String) throws {
        try lock.withLock {
            var values = try read()
            values[key] = value
            try JSONEncoder().encode(values).write(to: url, options: .atomic)
        }
    }
    func removeValue(for key: String) throws {
        try lock.withLock {
            var values = try read()
            values.removeValue(forKey: key)
            try JSONEncoder().encode(values).write(to: url, options: .atomic)
        }
    }
}
