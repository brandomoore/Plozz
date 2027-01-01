import CoreModels
import Foundation

enum LiveTVPlaceholder {
    static func isPlaceholder(
        name: String, groups: [String], eventGroups: [String], now: Date = Date(), timeZone: TimeZone = .current,
        isEventGroup: (String) -> Bool = LiveTVEventSlotClassifier.isEventGroup
    ) -> Bool {
        if LiveTVChannelKind.isSectionMarker(name: name, groups: groups) { return true }
        if LiveTVDiscontinuedChannel.isDiscontinuedChannelName(name) { return true }
        guard LiveTVEventSlotClassifier.isCandidate(name: name, groups: eventGroups, groupIsEvent: isEventGroup),
              let slot = LiveTVEventSlotClassifier.classify(name: name, groups: eventGroups, timeZone: timeZone) else { return false }
        return isPlaceholder(slot, inEventGroup: eventGroups.contains(where: isEventGroup), now: now)
    }

    private static let ungroupedDuration: TimeInterval = 24 * 3_600

    static func isPlaceholder(_ slot: LiveTVEventSlot, inEventGroup: Bool, now: Date) -> Bool {
        if slot.isIdle { return true }
        if let end = slot.end { return end <= now }
        guard let start = slot.start else { return false }
        return start.addingTimeInterval(inEventGroup ? LiveTVEventSlot.defaultDuration : ungroupedDuration) <= now
    }
}
