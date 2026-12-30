import Foundation

enum ShareScanOutcome: Sendable, Equatable {
    case freshNoOp

    case completedClean

    /// A failed listing can hide existing files, so skip pruning but still throttle retries to
    /// avoid endless scans of inaccessible folders.
    case completedPartial

    case cancelled(scanGeneration: UUID?)

    case invalidated

    case failedToStart

    var earnsCompletionStamp: Bool {
        switch self {
        case .completedClean, .completedPartial, .freshNoOp:
            return true
        case .cancelled, .invalidated, .failedToStart:
            return false
        }
    }

    var diagnosticLabel: String {
        switch self {
        case .freshNoOp: return "freshNoOp"
        case .completedClean: return "completedClean"
        case .completedPartial: return "completedPartial"
        case .cancelled: return "cancelled"
        case .invalidated: return "invalidated"
        case .failedToStart: return "failedToStart"
        }
    }
}
