import UIKit

@MainActor
func signalProbeReadiness(mounted: String? = nil) {
    #if targetEnvironment(simulator)
    let environment = ProcessInfo.processInfo.environment
    guard environment["PLOZZ_FEATURE_SHOT"] == mounted,
          let token = environment["PLOZZ_PROBE_READY"].flatMap(UUID.init(uuidString:)) else {
        return
    }
    Task { @MainActor in
        // A window (and even TV focus) can exist before the launch transition finishes.
        let deadline = ContinuousClock.now + .seconds(20)
        while !Task.isCancelled && ContinuousClock.now < deadline {
            if let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })?.keyWindow,
               window.rootViewController?.viewIfLoaded?.window === window {
                #if os(tvOS)
                let ready = mounted != nil || UIFocusSystem.focusSystem(for: window)?.focusedItem != nil
                #else
                let ready = !window.bounds.isEmpty
                #endif
                if ready {
                    let file = URL.cachesDirectory.appendingPathComponent(token.uuidString)
                    do {
                        #if os(iOS)
                        try ProbeNavigation.observe(window: window, marker: file)
                        #endif
                        let pid = String(ProcessInfo.processInfo.processIdentifier)
                        try (mounted.map { "\(pid):\($0)" } ?? pid).write(to: file, atomically: true, encoding: .utf8)
                    } catch {
                        preconditionFailure("Could not signal probe readiness: \(error)")
                    }
                    return
                }
            }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
        }
    }
    #endif
}

#if os(iOS) && targetEnvironment(simulator)
/// A page can expose its controls to AX while UIKit still ignores touches.
/// Only inspect transition coordinators on an explicit wait request.
@MainActor
private enum ProbeNavigation {
    private static var source: DispatchSourceFileSystemObject?

    static func observe(window: UIWindow, marker: URL) throws {
        let request = marker.appendingPathExtension("wait")
        try Data().write(to: request)
        let descriptor = open(request.path, O_EVTONLY)
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        let observer = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        observer.setCancelHandler { close(descriptor) }
        observer.setEventHandler { [weak window] in
            Task { @MainActor in
                guard let root = window?.rootViewController else { return }
                do {
                    let token = try Data(contentsOf: request)
                    let deadline = ContinuousClock.now + .seconds(9)
                    while transitioning(root) {
                        guard ContinuousClock.now < deadline else { return }
                        try await Task.sleep(for: .milliseconds(8))
                    }
                    try token.write(to: marker.appendingPathExtension("settled"), options: .atomic)
                } catch is CancellationError {
                    return
                } catch {
                    preconditionFailure("Cannot signal navigation completion: \(error)")
                }
            }
        }
        source = observer
        observer.resume()
    }

    private static func transitioning(_ controller: UIViewController) -> Bool {
        if controller.transitionCoordinator?.isAnimated == true { return true }
        if let modal = controller.presentedViewController, transitioning(modal) { return true }
        return controller.children.contains { $0.viewIfLoaded?.window != nil && transitioning($0) }
    }
}
#endif
