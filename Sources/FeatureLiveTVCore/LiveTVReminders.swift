import Foundation
import Observation

public struct LiveTVReminders: Equatable, Sendable {
    public static let isAvailable = false

    public struct Entry: Equatable, Hashable, Sendable {
        public let channelID: String
        public let programID: String
        public let title: String
        public let start: Date

        public init(channelID: String, programID: String, title: String, start: Date) {
            self.channelID = channelID
            self.programID = programID
            self.title = title
            self.start = start
        }

        public init(_ program: LiveTVProgram) {
            self.init(channelID: program.channelID, programID: program.id, title: program.title, start: program.start)
        }

        var startMinute: Int { Int((start.timeIntervalSinceReferenceDate / 60).rounded(.down)) }
    }

    public enum Lead: Int, CaseIterable, Sendable {
        case atStart = 0, oneMinute = 1, twoMinutes = 2, fiveMinutes = 5, tenMinutes = 10

        public var minutes: Int { rawValue }
        public var next: Lead {
            let all = Lead.allCases
            return all[(all.firstIndex(of: self)! + 1) % all.count]
        }
    }

    public enum Action: CaseIterable, Sendable {
        case showBanner, switchToChannel

        public var next: Action { self == .showBanner ? .switchToChannel : .showBanner }
    }

    public enum Change: Equatable, Sendable {
        case set
        case moved(replacing: Entry)
        case removed
    }

    public enum Selection: Equatable, Sendable {
        case needsSetup
        case changed(Change)
    }

    public private(set) var isOn = false
    public private(set) var lead: Lead = .twoMinutes
    public private(set) var action: Action = .showBanner
    public private(set) var entries: [Entry] = []

    public init() {}

    public func contains(channelID: String, programID: String) -> Bool {
        entries.contains { $0.channelID == channelID && $0.programID == programID }
    }

    public func programIDs(on channelID: String) -> Set<String> {
        Set(entries.lazy.filter { $0.channelID == channelID }.map(\.programID))
    }

    public mutating func select(_ entry: Entry) -> Selection {
        guard isOn else { return .needsSetup }
        return .changed(toggle(entry))
    }

    public mutating func turnOn(setting entry: Entry) -> Change {
        isOn = true
        return toggle(entry)
    }

    public mutating func cycleLead() { lead = lead.next }
    public mutating func cycleAction() { action = action.next }
    public mutating func setLead(_ lead: Lead) { self.lead = lead }
    public mutating func setAction(_ action: Action) { self.action = action }

    private mutating func toggle(_ entry: Entry) -> Change {
        if contains(channelID: entry.channelID, programID: entry.programID) {
            entries.removeAll { $0.channelID == entry.channelID && $0.programID == entry.programID }
            return .removed
        }
        let replaced = entries.first { $0.startMinute == entry.startMinute }
        entries.removeAll { $0.startMinute == entry.startMinute }
        entries.append(entry)
        return replaced.map { .moved(replacing: $0) } ?? .set
    }
}

@MainActor
@Observable
public final class LiveTVReminderSession {
    public private(set) var state = LiveTVReminders()

    public init() {}

    public var lead: LiveTVReminders.Lead { state.lead }
    public var action: LiveTVReminders.Action { state.action }

    public func contains(channelID: String, programID: String) -> Bool {
        state.contains(channelID: channelID, programID: programID)
    }

    public func programIDs(on channelID: String) -> Set<String> { state.programIDs(on: channelID) }

    public func select(_ program: LiveTVProgram) -> LiveTVReminders.Selection { state.select(.init(program)) }

    public func turnOn(setting program: LiveTVProgram) -> LiveTVReminders.Change { state.turnOn(setting: .init(program)) }

    public func cycleLead() { state.cycleLead() }
    public func cycleAction() { state.cycleAction() }
    public func setLead(_ lead: LiveTVReminders.Lead) { state.setLead(lead) }
    public func setAction(_ action: LiveTVReminders.Action) { state.setAction(action) }
}
