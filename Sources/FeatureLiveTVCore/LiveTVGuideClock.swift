import Foundation
import Observation

public enum LiveTVGuideClock {
    public static let slot: TimeInterval = 1_800
    public static let idleBeforeAdvance: TimeInterval = 8
    public static let labelRefresh: TimeInterval = 30
    public static let shiftAnimationDuration: TimeInterval = 0.35

    public enum ReturnCatchUp: Equatable, Sendable {
        case deferred
        case immediate
    }

    public static func windowStart(for now: Date, in timeZone: TimeZone = .autoupdatingCurrent) -> Date {
        let offset = TimeInterval(timeZone.secondsFromGMT(for: now))
        let local = now.timeIntervalSince1970 + offset
        return Date(timeIntervalSince1970: (local / slot).rounded(.down) * slot - offset)
    }

    public static func nextSlotBoundary(after date: Date, in timeZone: TimeZone = .autoupdatingCurrent) -> Date {
        windowStart(for: date, in: timeZone).addingTimeInterval(slot)
    }

    public static func timelineAfterShift(
        anchor: Date, offset: CGFloat, newAnchor: Date, pointsPerSecond: CGFloat
    ) -> (anchor: Date, offset: CGFloat) {
        let shift = CGFloat(newAnchor.timeIntervalSince(anchor)) * pointsPerSecond
        return (newAnchor, max(0, offset - shift))
    }
}

@MainActor
@Observable
final class LiveTVGuideClockState {
    var windowStart = Date(timeIntervalSince1970: 0)
    var lastInteraction: Date?
}

public enum LiveTVProgramPhase: Equatable, Sendable {
    case ended, onNow, upcoming

    public init(program: LiveTVProgram, now: Date) {
        if program.end <= now { self = .ended }
        else if program.start <= now { self = .onNow }
        else { self = .upcoming }
    }
}

public struct LiveTVHeroActions: Equatable, Sendable {
    public enum Primary: Equatable, Sendable {
        case watch(resumes: Bool)
        case upcoming
        case none
    }

    public let primary: Primary
    public let showsMultiview: Bool
    public let showsEndedLabel: Bool

    public init(program: LiveTVProgram?, isPlayingChannel: Bool, now: Date) {
        switch program.map({ LiveTVProgramPhase(program: $0, now: now) }) {
        case .ended:
            primary = .none
            showsMultiview = false
            showsEndedLabel = true
        case .upcoming:
            primary = .upcoming
            showsMultiview = false
            showsEndedLabel = false
        case .onNow, nil:
            primary = .watch(resumes: isPlayingChannel)
            showsMultiview = !isPlayingChannel
            showsEndedLabel = false
        }
    }
}

public enum LiveTVGuideCellSelection: Equatable, Sendable {
    case tune, details, nothing

    public static func action(for program: LiveTVProgram, now: Date, picksChannel: Bool) -> Self {
        if picksChannel { return .tune }
        switch LiveTVProgramPhase(program: program, now: now) {
        case .onNow: return .tune
        case .upcoming: return .details
        case .ended: return .nothing
        }
    }
}

extension LiveTVModel {
    public func noteGuideInteraction() {
        lastGuideInteraction = now
    }

    public var guideWindowAdvanceIsDeferred: Bool {
        guideWindowStart < LiveTVGuideClock.windowStart(for: now) && !isGuideIdle
    }

    @discardableResult
    func advanceGuideWindowIfIdle() -> Bool {
        let target = LiveTVGuideClock.windowStart(for: now)
        guard target > guideWindowStart, isGuideIdle else { return false }
        guideClockState.windowStart = target
        return true
    }

    public func alignGuideWindowToNow() {
        guideClockState.windowStart = LiveTVGuideClock.windowStart(for: now)
    }

    private var isGuideIdle: Bool {
        guard let last = lastGuideInteraction else { return true }
        return now.timeIntervalSince(last) >= LiveTVGuideClock.idleBeforeAdvance
    }

    public func nextClockDeadline(channelIDs: [String]) -> Date {
        var next = now.addingTimeInterval(LiveTVGuideClock.labelRefresh)
        let slotBoundary = LiveTVGuideClock.nextSlotBoundary(after: now)
        next = min(next, slotBoundary)
        if guideWindowStart < LiveTVGuideClock.windowStart(for: now), let last = lastGuideInteraction {
            let release = last.addingTimeInterval(LiveTVGuideClock.idleBeforeAdvance)
            if release > now { next = min(next, release) }
        }
        for channelID in Set(channelIDs) {
            for program in programs(for: channelID, from: now, hours: 1) {
                if program.start > now { next = min(next, program.start) }
                if program.end > now { next = min(next, program.end) }
            }
        }
        return next
    }

    public func programToFocusAfterWindowShift(focusedProgramID: String, channelID: String) -> LiveTVProgram? {
        let programs = self.programs(for: channelID, from: guideWindowStart.addingTimeInterval(-6 * 3_600), hours: 12)
        guard let focused = programs.first(where: { $0.id == focusedProgramID }),
              focused.end <= guideWindowStart else { return nil }
        return currentProgram(for: channelID)
    }
}
