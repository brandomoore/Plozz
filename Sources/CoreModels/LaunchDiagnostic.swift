import Foundation

public struct LaunchDiagnostic: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case slow
        case unfinished
        case restore
    }

    public enum Mark: String, Codable, Sendable, CaseIterable {
        case appInit, launchPrepared, stateReady, interfaceReady
        case restoreStarted, restoreProfiles, restoreServers, restoreLiveTVSources, restoreSignIn, restoreStalled
        case restoreFinished, firstScreen
    }

    public enum Restore: String, Codable, Sendable {
        case none
        case running, restored, unavailable, manual, cancelled
    }

    public enum Screen: String, Codable, Sendable {
        case content, profiles, profileSetup, accountSetup, consent, onboarding, restoreUnavailable, setupUnavailable, error
    }

    public static let maximumMilliseconds = 86_400_000

    public let kind: Kind
    public let marks: [String: Int]
    public let restore: Restore
    public let restorePendingAtLaunch: Bool
    public let screen: Screen?
    public let prewarmed: Bool

    public init(
        kind: Kind, marks: [Mark: Int], restore: Restore = .none, restorePendingAtLaunch: Bool = false,
        screen: Screen? = nil, prewarmed: Bool = false
    ) {
        self.kind = kind
        self.marks = Dictionary(uniqueKeysWithValues: marks.map {
            ($0.key.rawValue, min(max(0, $0.value), Self.maximumMilliseconds))
        })
        self.restore = restore
        self.restorePendingAtLaunch = restorePendingAtLaunch
        self.screen = screen
        self.prewarmed = prewarmed
    }

    public func milliseconds(at mark: Mark) -> Int? { marks[mark.rawValue] }

    public var isValid: Bool {
        !marks.isEmpty && marks.allSatisfy { Mark(rawValue: $0.key) != nil && (0...Self.maximumMilliseconds).contains($0.value) }
    }

    public var last: Mark? {
        Mark.allCases.filter { marks[$0.rawValue] != nil }.max { marks[$0.rawValue]! < marks[$1.rawValue]! }
    }

    public var slowest: Mark? {
        let considered = kind == .restore ? Mark.allCases.filter { $0.rawValue.hasPrefix("restore") } : Mark.allCases
        let reached = considered.compactMap { mark in marks[mark.rawValue].map { (mark, $0) } }.sorted { $0.1 < $1.1 }
        var previous = kind == .restore ? (reached.first?.1 ?? 0) : 0
        var best: (Mark, Int)?
        for (mark, at) in reached {
            let gap = at - previous
            if best == nil || gap > best!.1 { best = (mark, gap) }
            previous = at
        }
        return best?.0
    }

    public var totalMilliseconds: Int {
        switch kind {
        case .slow: milliseconds(at: .firstScreen) ?? 0
        case .unfinished: last.flatMap { milliseconds(at: $0) } ?? 0
        case .restore:
            (milliseconds(at: .restoreFinished) ?? last.flatMap { milliseconds(at: $0) } ?? 0)
                - (milliseconds(at: .restoreStarted) ?? 0)
        }
    }
}

public final class LaunchDiagnostics: @unchecked Sendable {
    public typealias Sink = @Sendable (LaunchDiagnostic) -> Void

    public static let shared = LaunchDiagnostics()
    public static let slowLaunchMilliseconds = 8_000
    public static let slowRestoreMilliseconds = 8_000
    static let storageKey = "com.plozz.launchDiagnostics.inProgress.v1"

    private struct InProgress: Codable {
        var build: String
        var marks: [String: Int]
        var restore: LaunchDiagnostic.Restore
        var restorePendingAtLaunch: Bool
        var prewarmed: Bool
        var backgrounded: Bool
    }

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let now: @Sendable () -> Date
    private var origin: Date?
    private var current: InProgress?
    private var finished = false
    private var restoreReported = false
    private var pending: [LaunchDiagnostic] = []
    private var sink: Sink?

    public init(defaults: UserDefaults = .standard, now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
    }

    public func begin(build: String, processStart: Date? = LaunchDiagnostics.processStartDate(), prewarmed: Bool = false) {
        lock.withLock {
            guard current == nil else { return }
            let appInit = now()
            if !prewarmed, let processStart, processStart <= appInit, appInit.timeIntervalSince(processStart) < 600 {
                origin = processStart
            } else {
                origin = appInit
            }
            if let data = defaults.data(forKey: Self.storageKey),
               let previous = try? JSONDecoder().decode(InProgress.self, from: data),
               previous.build == build, !previous.backgrounded {
                let marks = Dictionary(uniqueKeysWithValues: previous.marks.compactMap { key, value in
                    LaunchDiagnostic.Mark(rawValue: key).map { ($0, value) }
                })
                let diagnostic = LaunchDiagnostic(
                    kind: .unfinished, marks: marks, restore: previous.restore,
                    restorePendingAtLaunch: previous.restorePendingAtLaunch, prewarmed: previous.prewarmed
                )
                if diagnostic.isValid { pending.append(diagnostic) }
            }
            current = InProgress(
                build: build, marks: [:], restore: .none, restorePendingAtLaunch: false, prewarmed: prewarmed,
                backgrounded: false
            )
            record(.appInit, at: appInit)
        }
        deliver()
    }

    public func mark(_ mark: LaunchDiagnostic.Mark) {
        lock.withLock { record(mark, at: now()) }
    }

    public func noteRestorePendingAtLaunch() {
        lock.withLock {
            guard current != nil, !finished else { return }
            current?.restorePendingAtLaunch = true
            save()
        }
    }

    public func restoreStarted() {
        lock.withLock {
            guard current != nil else { return }
            current?.restore = .running
            restoreReported = false
            current?.marks[LaunchDiagnostic.Mark.restoreFinished.rawValue] = nil
            record(.restoreStarted, at: now(), replacing: true)
        }
    }

    public func restoreActivity(_ activity: InitialSetupRestorationActivity) {
        let mark: LaunchDiagnostic.Mark? = switch activity {
        case .checkingICloud: nil
        case .profilesAndSettings: .restoreProfiles
        case .servers: .restoreServers
        case .liveTVSources: .restoreLiveTVSources
        case .signingInToServers: .restoreSignIn
        }
        guard let mark else { return }
        self.mark(mark)
    }

    public func restoreFinished(_ outcome: LaunchDiagnostic.Restore) {
        lock.withLock {
            guard let started = current?.marks[LaunchDiagnostic.Mark.restoreStarted.rawValue],
                  current?.restore == .running else { return }
            current?.restore = outcome
            record(.restoreFinished, at: now(), replacing: true)
            guard !restoreReported, let state = current else { return }
            let length = (state.marks[LaunchDiagnostic.Mark.restoreFinished.rawValue] ?? started) - started
            guard outcome == .unavailable || outcome == .manual
                    || (outcome == .restored && length > Self.slowRestoreMilliseconds) else { return }
            restoreReported = true
            pending.append(diagnostic(.restore, from: state))
        }
        deliver()
    }

    @discardableResult
    public func finish(screen: LaunchDiagnostic.Screen) -> [String: Int]? {
        let marks: [String: Int]? = lock.withLock {
            guard current != nil, !finished else { return nil }
            record(.firstScreen, at: now())
            finished = true
            defaults.removeObject(forKey: Self.storageKey)
            guard let state = current else { return nil }
            if !state.backgrounded,
               (state.marks[LaunchDiagnostic.Mark.firstScreen.rawValue] ?? 0) > Self.slowLaunchMilliseconds {
                pending.append(diagnostic(.slow, from: state, screen: screen))
            }
            return state.marks
        }
        deliver()
        return marks
    }

    public func noteBackground() {
        lock.withLock {
            guard current != nil, !finished else { return }
            current?.backgrounded = true
            save()
        }
    }

    public func start(sink: @escaping Sink) {
        lock.withLock { self.sink = sink }
        deliver()
    }

    public func stop() {
        lock.withLock { sink = nil }
    }

    private func record(_ mark: LaunchDiagnostic.Mark, at date: Date, replacing: Bool = false) {
        guard let origin, current != nil else { return }
        guard replacing || current?.marks[mark.rawValue] == nil else { return }
        let elapsed = Int((date.timeIntervalSince(origin) * 1_000).rounded())
        current?.marks[mark.rawValue] = min(max(0, elapsed), LaunchDiagnostic.maximumMilliseconds)
        save()
    }

    private func save() {
        guard !finished, let current, let data = try? JSONEncoder().encode(current) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    private func diagnostic(
        _ kind: LaunchDiagnostic.Kind, from state: InProgress, screen: LaunchDiagnostic.Screen? = nil
    ) -> LaunchDiagnostic {
        let marks = Dictionary(uniqueKeysWithValues: state.marks.compactMap { key, value in
            LaunchDiagnostic.Mark(rawValue: key).map { ($0, value) }
        })
        return LaunchDiagnostic(
            kind: kind, marks: marks, restore: state.restore, restorePendingAtLaunch: state.restorePendingAtLaunch,
            screen: screen, prewarmed: state.prewarmed
        )
    }

    private func deliver() {
        let (sink, reports): (Sink?, [LaunchDiagnostic]) = lock.withLock {
            guard let sink else { return (nil, []) }
            defer { pending.removeAll() }
            return (sink, pending)
        }
        guard let sink else { return }
        for report in reports { sink(report) }
    }

    public static func processStartDate() -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        guard start.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }
}
