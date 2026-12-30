import Foundation

public protocol SecureStoring: Sendable {
    func setString(_ value: String, for key: String) throws
    func string(for key: String) -> String?
    /// Only a missing item returns nil. Treating a read or decode failure as absence risks
    /// losing irreplaceable state.
    func readString(for key: String) throws -> String?
    func removeValue(for key: String) throws
}
