import Foundation

public enum PlozzViewDiagnostics {
    public static let tracesViewBodies: Bool =
        ProcessInfo.processInfo.environment["PLOZZ_TRACE_BODIES"] == "1"
}

@inline(__always)
public func plozzTraceBodyChanges(_ printChanges: () -> Void) {
    guard PlozzViewDiagnostics.tracesViewBodies else { return }
    printChanges()
}
