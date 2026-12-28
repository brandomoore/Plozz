import Foundation

/// Public lineup metadata only. No provider address, token or playlist template.
public struct LiveTVReplayAvailability: Codable, Hashable, Sendable {
    public let retentionDays: Int
    /// Xtream's timeshift path represents local wall-clock minutes, not UTC seconds.
    public let xtreamTimeZoneID: String?

    public init?(retentionDays: Int, xtreamTimeZoneID: String? = nil) {
        guard (1...365).contains(retentionDays),
              xtreamTimeZoneID.map({ TimeZone(identifier: $0) != nil }) != false else { return nil }
        self.retentionDays = retentionDays
        self.xtreamTimeZoneID = xtreamTimeZoneID
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let days = try values.decode(Int.self, forKey: .retentionDays)
        let zone = try values.decodeIfPresent(String.self, forKey: .xtreamTimeZoneID)
        guard let valid = Self(retentionDays: days, xtreamTimeZoneID: zone) else {
            throw DecodingError.dataCorruptedError(forKey: .retentionDays, in: values, debugDescription: "Invalid archive window")
        }
        self = valid
    }

    /// A finite recording through tune time. Never shifts the original start to fit retention.
    public func playableInterval(start: Date, end: Date, at now: Date) -> DateInterval? {
        let first = start.timeIntervalSince1970, last = end.timeIntervalSince1970
        guard (1...365).contains(retentionDays), now.timeIntervalSince1970.isFinite,
              first >= 0, last < 253_402_300_800, first < last, last - first <= 48 * 3_600,
              first.rounded() == first, start < now,
              now.timeIntervalSince(start) <= Double(retentionDays) * 86_400 else { return nil }
        let quantum: Double = xtreamTimeZoneID == nil ? 1 : 60
        guard first.truncatingRemainder(dividingBy: quantum) == 0 else { return nil }
        let duration = ((min(last, now.timeIntervalSince1970) - first) / quantum).rounded(.down) * quantum
        guard duration > 0 else { return nil }
        let interval = DateInterval(start: start, duration: duration)
        guard let xtreamTimeZoneID else { return interval }
        guard let zone = TimeZone(identifier: xtreamTimeZoneID) else { return nil }
        // A repeated minute in a fall-back transition has no unambiguous Xtream path.
        let offset = zone.secondsFromGMT(for: start)
        guard offset.isMultiple(of: 60) else { return nil }
        for delta: TimeInterval in [-86_400, 86_400] {
            let other = zone.secondsFromGMT(for: start.addingTimeInterval(delta))
            if other != offset, zone.secondsFromGMT(for: start.addingTimeInterval(Double(offset - other))) == other {
                return nil
            }
        }
        return interval
    }
}
