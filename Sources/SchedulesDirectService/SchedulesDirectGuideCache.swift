import Foundation

struct SchedulesDirectCachedDay: Codable, Equatable, Sendable {
    var md5: String?
    var programs: [SchedulesDirectScheduleProgram]
}

struct SchedulesDirectGuideCache: Codable, Equatable, Sendable {
    var lineupModified: [String: String] = [:]
    var lineupStations: [String: [String]] = [:]
    var stationOrder: [String] = []
    var stations: [String: SchedulesDirectStation] = [:]
    var days: [String: [String: SchedulesDirectCachedDay]] = [:]
    var programs: [String: SchedulesDirectProgram] = [:]
    var savedAt: Date?
}

public struct SchedulesDirectAccountSnapshot: Codable, Equatable, Sendable {
    public var expires: Date?
    public var maxLineups: Int?
    public var lineups: [SchedulesDirectAccountLineup]
    public var changesRemaining: Int?

    public init(expires: Date? = nil, maxLineups: Int? = nil, lineups: [SchedulesDirectAccountLineup] = [], changesRemaining: Int? = nil) {
        self.expires = expires
        self.maxLineups = maxLineups
        self.lineups = lineups
        self.changesRemaining = changesRemaining
    }
}

struct SchedulesDirectCacheLimits: Sendable, Equatable {
    var pastWindow: TimeInterval = 6 * 3600
    var futureWindow: TimeInterval = 72 * 3600
    var maxBytes = 50 * 1024 * 1024
    var maxStations = 500
}

struct SchedulesDirectGuideCacheStore: Sendable {
    static let cacheFile = "guide-cache.json"
    static let accountFile = "account.json"

    let storage: SchedulesDirectStorage
    let limits: SchedulesDirectCacheLimits

    func load(accountKey: String) -> SchedulesDirectGuideCache {
        storage.read(SchedulesDirectGuideCache.self, name: Self.cacheFile, accountKey: accountKey)
            ?? SchedulesDirectGuideCache()
    }

    func loadAccount(accountKey: String) -> SchedulesDirectAccountSnapshot? {
        storage.read(SchedulesDirectAccountSnapshot.self, name: Self.accountFile, accountKey: accountKey)
    }

    func saveAccount(_ snapshot: SchedulesDirectAccountSnapshot, accountKey: String) {
        _ = try? storage.write(snapshot, name: Self.accountFile, accountKey: accountKey)
    }

    @discardableResult
    func save(_ cache: SchedulesDirectGuideCache, accountKey: String, now: Date) throws -> SchedulesDirectGuideCache {
        var cache = prune(cache, now: now)
        cache.savedAt = now
        var data = try JSONEncoder.sdStorage.encode(cache)
        if data.count > limits.maxBytes {
            cache = enforceCap(cache)
            data = try JSONEncoder.sdStorage.encode(cache)
        }
        _ = try storage.write(cache, name: Self.cacheFile, accountKey: accountKey)
        return cache
    }

    func purge(accountKey: String) {
        storage.remove(name: Self.cacheFile, accountKey: accountKey)
        storage.remove(name: Self.accountFile, accountKey: accountKey)
    }

    func prune(_ cache: SchedulesDirectGuideCache, now: Date) -> SchedulesDirectGuideCache {
        var cache = cache
        let start = now.addingTimeInterval(-limits.pastWindow)
        let end = now.addingTimeInterval(limits.futureWindow)
        var kept: Set<String> = []
        for (station, days) in cache.days {
            var newDays: [String: SchedulesDirectCachedDay] = [:]
            for (day, entry) in days {
                let dayStart = Self.start(ofDay: day)
                let overlaps = dayStart.map { $0.addingTimeInterval(86_400) > start && $0 < end } ?? false
                let cutoff = overlaps ? max(end, dayStart?.addingTimeInterval(86_400) ?? end) : end
                let programs = entry.programs.filter { program in
                    guard let air = SchedulesDirectDates.parse(program.airDateTime) else { return false }
                    let finish = air.addingTimeInterval(TimeInterval(program.duration ?? 0))
                    return finish > start && air < cutoff
                }
                if !programs.isEmpty || overlaps {
                    newDays[day] = SchedulesDirectCachedDay(md5: entry.md5, programs: programs)
                    programs.forEach { kept.insert($0.programID) }
                }
            }
            cache.days[station] = newDays.isEmpty ? nil : newDays
        }
        cache.programs = cache.programs.filter { kept.contains($0.key) }
        return cache
    }

    private func enforceCap(_ input: SchedulesDirectGuideCache) -> SchedulesDirectGuideCache {
        var cache = input
        while !cache.stationOrder.isEmpty {
            guard let size = try? JSONEncoder.sdStorage.encode(cache).count, size > limits.maxBytes else { break }
            let drop = max(1, cache.stationOrder.count / 10)
            let dropped = cache.stationOrder.suffix(drop)
            cache.stationOrder.removeLast(min(drop, cache.stationOrder.count))
            for station in dropped {
                cache.days[station] = nil
                cache.stations[station] = nil
            }
            var referenced: Set<String> = []
            for days in cache.days.values { for day in days.values { day.programs.forEach { referenced.insert($0.programID) } } }
            cache.programs = cache.programs.filter { referenced.contains($0.key) }
        }
        return cache
    }

    private static func start(ofDay day: String) -> Date? {
        let calendar = SchedulesDirectDates.utcCalendar
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
