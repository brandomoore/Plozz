import Foundation

public enum PlaybackInstrumentation {
    public enum Kind: String, Sendable, CaseIterable {
        case viewModel
        case nativeEngine
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var counts: [Kind: Int] = [:]

    public static func increment(_ kind: Kind) {
        lock.lock()
        counts[kind, default: 0] += 1
        lock.unlock()
    }

    public static func decrement(_ kind: Kind) {
        lock.lock()
        counts[kind, default: 0] -= 1
        lock.unlock()
    }

    public static func count(_ kind: Kind) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return counts[kind, default: 0]
    }

    public static func snapshot() -> [Kind: Int] {
        lock.lock()
        defer { lock.unlock() }
        return counts
    }

    public static func memoryFootprintBytes() -> Int64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Int64(info.phys_footprint)
    }
}
