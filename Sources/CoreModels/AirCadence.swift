import Foundation

public struct AirCadence: Codable, Sendable, Equatable, Hashable {
    public var weekdays: [Int]
    public var airsTime: String?

    public init(weekdays: [Int] = [], airsTime: String? = nil) {
        self.weekdays = weekdays
        self.airsTime = airsTime
    }

    public var isSingleWeekday: Bool { weekdays.count == 1 }

    public var isEmpty: Bool { weekdays.isEmpty && airsTime == nil }
}
