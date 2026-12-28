import Foundation

public final class UserDefaultsObservation {
    private let token: any NSObjectProtocol

    public init(defaults: UserDefaults? = nil, onChange: @escaping @MainActor @Sendable () -> Void) {
        // Observe all instances by default: different instances can write the same domain.
        token = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { onChange() }
            } else {
                // A synchronous main-queue observer can deadlock a background writer.
                Task { @MainActor in onChange() }
            }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}
