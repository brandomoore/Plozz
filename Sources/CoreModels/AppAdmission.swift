import CoreFoundation
import Foundation
import Observation

public struct AppAdmissionContext: Equatable, Sendable {
    public let hasMediaAccounts: Bool
    public let explicitStandaloneChoice: Bool

    public init(
        hasMediaAccounts: Bool,
        explicitStandaloneChoice: Bool = false
    ) {
        self.hasMediaAccounts = hasMediaAccounts
        self.explicitStandaloneChoice = explicitStandaloneChoice
    }

    public var canEnterApp: Bool {
        hasMediaAccounts || explicitStandaloneChoice
    }
}

public enum AppAdmissionNavigation {
    public static func destinations<Destination: Equatable>(
        _ configured: [Destination],
        liveTV: Destination,
        includesExplicitEntry: Bool
    ) -> [Destination] {
        guard includesExplicitEntry, !configured.contains(liveTV) else { return configured }
        return [liveTV] + configured
    }

    public static func initialSelection<Destination: Equatable>(
        current: Destination,
        visible: [Destination],
        liveTV: Destination,
        fallback: Destination,
        admission: AppAdmissionContext,
        hasPendingLiveTVEntry: Bool,
        prefersLiveTV: Bool = false
    ) -> Destination {
        if admission.explicitStandaloneChoice,
           hasPendingLiveTVEntry || (!admission.hasMediaAccounts && visible.contains(liveTV)) {
            return liveTV
        }
        if prefersLiveTV, visible.contains(liveTV) { return liveTV }
        return visible.contains(current) ? current : (visible.first ?? fallback)
    }
}

public protocol AppAdmissionStoring: Sendable {
    func loadStandaloneChoice() -> Bool
    func recordStandaloneChoice()
    func resetStandaloneChoiceForDebugging()
}

public final class AppAdmissionStore: AppAdmissionStoring, @unchecked Sendable {
    static let standaloneChoiceKey = "com.plozz.appAdmission.standalonePlayback"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func loadStandaloneChoice() -> Bool {
        // UserDefaults.bool(forKey:) coerces strings and numbers. Only a stored Boolean can
        // opt this installation into standalone admission.
        guard let value = defaults.object(forKey: Self.standaloneChoiceKey) as? NSNumber,
              CFGetTypeID(value) == CFBooleanGetTypeID() else {
            return false
        }
        return value.boolValue
    }

    public func recordStandaloneChoice() {
        defaults.set(true, forKey: Self.standaloneChoiceKey)
    }

    public func resetStandaloneChoiceForDebugging() {
        defaults.removeObject(forKey: Self.standaloneChoiceKey)
    }
}

@MainActor
@Observable
public final class AppAdmissionModel {
    public private(set) var explicitStandaloneChoice: Bool
    public private(set) var pendingLiveTVEntry = false
    private let store: any AppAdmissionStoring

    public init(store: any AppAdmissionStoring = AppAdmissionStore()) {
        self.store = store
        self.explicitStandaloneChoice = store.loadStandaloneChoice()
    }

    public func context(
        hasMediaAccounts: Bool,
        standalonePlaybackAvailable: Bool
    ) -> AppAdmissionContext {
        AppAdmissionContext(
            hasMediaAccounts: hasMediaAccounts,
            explicitStandaloneChoice: standalonePlaybackAvailable && explicitStandaloneChoice
        )
    }

    @discardableResult
    public func enterStandalonePlayback(isAvailable: Bool) -> Bool {
        guard isAvailable else { return false }
        guard !explicitStandaloneChoice else { return true }
        pendingLiveTVEntry = true
        return recordStandaloneChoice(isAvailable: isAvailable)
    }

    @discardableResult
    public func recordStandaloneChoice(isAvailable: Bool) -> Bool {
        guard isAvailable else { return false }
        guard !explicitStandaloneChoice else { return true }
        store.recordStandaloneChoice()
        explicitStandaloneChoice = true
        return true
    }

    @discardableResult
    public func consumeLiveTVEntryIntent() -> Bool {
        guard pendingLiveTVEntry else { return false }
        pendingLiveTVEntry = false
        return true
    }

    public func resetForDebugging() {
        pendingLiveTVEntry = false
        store.resetStandaloneChoiceForDebugging()
        explicitStandaloneChoice = false
    }
}
