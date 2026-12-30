import Foundation
import Observation

// MARK: - Store

public protocol DeveloperModeStoring: Sendable {
    func loadIsEnabled() -> Bool
    func saveIsEnabled(_ isEnabled: Bool)
}

public final class DeveloperModeStore: DeveloperModeStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "com.plozz.developerModeEnabled"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func loadIsEnabled() -> Bool {
        defaults.bool(forKey: key)
    }

    public func saveIsEnabled(_ isEnabled: Bool) {
        defaults.set(isEnabled, forKey: key)
    }
}

// MARK: - Observable model

@MainActor
@Observable
public final class DeveloperModeModel {
    public static let shared = DeveloperModeModel()

    public private(set) var isEnabled: Bool

    private let store: DeveloperModeStoring

    public static let requiredActivations = 7
    private static let activationWindow: TimeInterval = 3

    private var activationCount = 0
    private var lastActivationAt: Date = .distantPast

    public init(store: DeveloperModeStoring = DeveloperModeStore()) {
        self.store = store
        self.isEnabled = store.loadIsEnabled()
    }

    public enum UnlockOutcome: Equatable, Sendable {
        case alreadyEnabled
        case progress(remaining: Int)
        case justEnabled
    }

    @discardableResult
    public func registerUnlockActivation(now: Date = Date()) -> UnlockOutcome {
        if isEnabled { return .alreadyEnabled }

        if now.timeIntervalSince(lastActivationAt) > Self.activationWindow {
            activationCount = 0
        }
        lastActivationAt = now
        activationCount += 1

        if activationCount >= Self.requiredActivations {
            activationCount = 0
            setEnabled(true)
            return .justEnabled
        }
        return .progress(remaining: Self.requiredActivations - activationCount)
    }

    public func disable() {
        activationCount = 0
        setEnabled(false)
    }

    private func setEnabled(_ newValue: Bool) {
        guard isEnabled != newValue else { return }
        isEnabled = newValue
        store.saveIsEnabled(newValue)
    }
}
