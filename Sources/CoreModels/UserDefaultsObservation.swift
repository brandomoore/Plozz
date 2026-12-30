import Foundation

public final class UserDefaultsObservation {
    private let token: any NSObjectProtocol

    public init(defaults: UserDefaults? = nil, onChange: @escaping @MainActor @Sendable () -> Void) {
        token = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { onChange() }
            } else {
                // A synchronous hop to the main queue can deadlock a background
                // UserDefaults writer.
                Task { @MainActor in onChange() }
            }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}
