import Foundation

/// The gap before AVKit's will-start callback, shared by live and on-demand video.
/// Only a transient loss of AVKit availability may reuse an inactive candidate.
@MainActor
public final class AutomaticPictureInPictureHandoff {
    public enum Readiness: Equatable {
        case disabled, unavailable, ready
    }

    public var readiness: @MainActor () -> Readiness = { .disabled }
    private var candidate: UUID?
    var isPending: Bool { candidate != nil }
    private var timeout: Task<Void, Never>?

    public init() {}

    func prepare(for session: UUID) -> Bool {
        switch readiness() {
        case .disabled: candidate = nil
        case .unavailable: break
        case .ready: candidate = session
        }
        return candidate == session
    }

    func waitForStart(onTimeout: @escaping @MainActor () -> Void) {
        guard timeout == nil else { return }
        // The system automatic-start preference is not readable. AVKit may
        // decline silently, or deliver will-start after background entry.
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.timeout = nil
            self.candidate = nil
            onTimeout()
        }
    }

    func cancel() {
        candidate = nil
        timeout?.cancel()
        timeout = nil
    }
}

/// AVKit callback ordering is asynchronous; keep pending starts and stops owned.
public struct LivePictureInPictureLifecycle: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case idle, starting, active, stopping
    }

    public private(set) var state: State = .idle
    public var continuesPlayback: Bool { state != .idle }
    public init() {}

    @discardableResult
    public mutating func beginStart(isPossible: Bool) -> Bool {
        guard isPossible, state == .idle else { return false }
        state = .starting
        return true
    }

    @discardableResult
    public mutating func didStart() -> Bool {
        guard state == .starting else { return false }
        state = .active
        return true
    }

    @discardableResult
    public mutating func requestStop() -> Bool {
        guard continuesPlayback else { return false }
        state = .stopping
        return true
    }

    public mutating func finish() { state = .idle }

    public func shouldDetach(preservingPresentation: Bool, externalPlaybackActive: Bool = false) -> Bool {
        !preservingPresentation || !(continuesPlayback || externalPlaybackActive)
    }
}
