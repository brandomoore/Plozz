import Foundation

/// so this is a plain `@unchecked Sendable`. The other stored properties are
final class DetailSnapshotPruneCoordinator: @unchecked Sendable {
    private let queue: DispatchQueue
    private let debounce: DispatchTimeInterval
    private let perform: @Sendable () -> Void

    private var pending: DispatchWorkItem?

    init(
        label: String = "com.thatcube.Plozz.DetailSnapshotCache.prune",  // l10n:content — internal DispatchQueue label, never shown to the user
        qos: DispatchQoS = .background,
        debounce: DispatchTimeInterval = .milliseconds(500),
        perform: @escaping @Sendable () -> Void
    ) {
        self.queue = DispatchQueue(label: label, qos: qos)
        self.debounce = debounce
        self.perform = perform
    }

    func schedule() {
        queue.async { self.scheduleOnQueue() }
    }

    private func scheduleOnQueue() {
        guard pending == nil else { return }
        let item = DispatchWorkItem { [weak self] in self?.fire() }
        pending = item
        queue.asyncAfter(deadline: .now() + debounce, execute: item)
    }

    private func fire() {
        pending = nil
        perform()
    }

#if DEBUG
    func settleForTesting() async {
        await withCheckedContinuation { continuation in
            queue.async {
                if let pending = self.pending {
                    pending.cancel()
                    self.pending = nil
                    self.perform()
                }
                continuation.resume()
            }
        }
    }
#endif
}
