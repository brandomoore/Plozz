import CoreNetworking
import Darwin

public enum ProcessSignalPolicy {
    /// Native dependencies own some sockets, so per-socket flags cannot prevent every SIGPIPE.
    /// Install SIG_IGN before Sentry starts so it preserves the disposition across restarts.
    @discardableResult
    public static func ignoreBrokenPipe() -> Bool {
        var action = sigaction()
        action.__sigaction_u.__sa_handler = SIG_IGN
        sigemptyset(&action.sa_mask)
        guard sigaction(SIGPIPE, &action, nil) == 0 else {
            let errorCode = errno
            PlozzLog.app.error("Could not install broken-pipe protection (errno \(errorCode))")
            return false
        }
        return true
    }
}
