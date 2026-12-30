import Foundation
import Observation

// MARK: - Persisted settings

public struct NightShiftSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var regionID: String
    public var warmth: NightShiftWarmth
    public var dimness: NightShiftDimness
    public var scheduleMode: NightShiftScheduleMode
    /// Both manual times count minutes since local midnight, from 0 to 1439.
    public var manualOnMinutes: Int
    public var manualOffMinutes: Int
    public var fadeMinutes: Int

    public init(
        isEnabled: Bool,
        regionID: String,
        warmth: NightShiftWarmth,
        dimness: NightShiftDimness,
        scheduleMode: NightShiftScheduleMode,
        manualOnMinutes: Int,
        manualOffMinutes: Int,
        fadeMinutes: Int
    ) {
        self.isEnabled = isEnabled
        self.regionID = regionID
        self.warmth = warmth
        self.dimness = dimness
        self.scheduleMode = scheduleMode
        self.manualOnMinutes = manualOnMinutes
        self.manualOffMinutes = manualOffMinutes
        self.fadeMinutes = fadeMinutes
    }

    public static var `default`: NightShiftSettings {
        NightShiftSettings(
            isEnabled: false,
            regionID: NightShiftRegion.guessFromCurrentTimeZone().id,
            warmth: .warmer,
            dimness: .medium,
            scheduleMode: .solar,
            manualOnMinutes: 20 * 60,
            manualOffMinutes: 6 * 60,
            fadeMinutes: 90
        )
    }
}

// MARK: - Store

public protocol NightShiftSettingsStoring: Sendable {
    func load() -> NightShiftSettings
    func save(_ settings: NightShiftSettings)
}

public final class NightShiftSettingsStore: NightShiftSettingsStoring, @unchecked Sendable {
    public static let storageKey = "com.plozz.nightShift"
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped(Self.storageKey, namespace: namespace)
    }

    public func load() -> NightShiftSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(NightShiftSettings.self, from: data) else {
            return .default
        }
        return settings
    }

    public func save(_ settings: NightShiftSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}

// MARK: - Observable model

@MainActor
@Observable
public final class NightShiftSettingsModel {
    public var settings: NightShiftSettings {
        didSet { store.save(settings) }
    }

    public var isPreviewing: Bool = false

    public var previewDate: Date?
    public var previewProgress: Double?

    public static let fadeOptions: [Int] = [15, 30, 45, 60, 90, 120, 180, 240, 300]

    public static let manualStepMinutes = 15
    public static let manualClockOptions = Array(stride(from: 0, to: 1440, by: manualStepMinutes))

    public static func nearestManualClockOption(to minutes: Int) -> Int {
        let wrapped = (minutes % 1440 + 1440) % 1440
        return ((wrapped + manualStepMinutes / 2) / manualStepMinutes * manualStepMinutes) % 1440
    }

    private let store: NightShiftSettingsStoring
    private var tick: Date = .init()

    /// Timer teardown in deinit cannot access main-actor state, and switching profiles discards
    /// the model while its run-loop timers may still be active.
    private final class TimerBox: @unchecked Sendable {
        var tick: Timer?
        var preview: Timer?

        func invalidateAll() {
            tick?.invalidate()
            tick = nil
            preview?.invalidate()
            preview = nil
        }

        deinit {
            let tick = self.tick
            let preview = self.preview
            let drop = {
                tick?.invalidate()
                preview?.invalidate()
            }
            if Thread.isMainThread {
                drop()
            } else {
                DispatchQueue.main.async(execute: drop)
            }
        }
    }

    private let timers = TimerBox()
    private var previewStart: Date = .init()
    private var previewStep = 0
    private static let previewSteps = 180

    public init(store: NightShiftSettingsStoring = NightShiftSettingsStore()) {
        self.store = store
        self.settings = store.load()

        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick = Date() }
        }
        RunLoop.main.add(timer, forMode: .common)
        timers.tick = timer
    }

    // MARK: Transition timing

    private var transitionInterval: TimeInterval { Double(settings.fadeMinutes) * 60 }

    // MARK: Resolved values

    public var region: NightShiftRegion {
        NightShiftRegion.region(id: settings.regionID) ?? NightShiftRegion.guessFromCurrentTimeZone()
    }

    public var activeTimeZone: TimeZone {
        switch settings.scheduleMode {
        case .solar: return region.timeZone
        case .manual, .alwaysOn: return .current
        }
    }

    public var fadeDescription: String {
        Self.fadeLabel(minutes: settings.fadeMinutes)
    }

    public static func fadeLabel(
        minutes: Int,
        locale: Locale = .current
    ) -> String {
        let allowed: Set<Duration.UnitsFormatStyle.Unit> =
            minutes < 60 ? [.minutes] : [.hours, .minutes]
        return Duration.seconds(minutes * 60).formatted(
            .units(
                allowed: allowed,
                width: .abbreviated,
                zeroValueUnits: .hide
            )
            .locale(locale)
        )
    }

    public func clockLabel(
        minutes: Int,
        timeZone: TimeZone = .current,
        locale: Locale = .current
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let normalized = ((minutes % 1440) + 1440) % 1440
        let base = calendar.startOfDay(for: Date())
        let date = calendar.date(byAdding: .minute, value: normalized, to: base) ?? base
        let formatter = DateFormatter()
        formatter.timeZone = timeZone
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        return formatter.string(from: date)
    }

    public var currentIntensity: Double {
        guard settings.isEnabled else { return 0 }
        if let previewDate { return intensity(at: previewDate) }
        if isPreviewing { return 1 }
        return intensity(at: tick)
    }

    public var previewClockText: String {
        guard let previewDate else { return "" }
        let formatter = DateFormatter()
        formatter.timeZone = activeTimeZone
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate("jmm")
        return formatter.string(from: previewDate)
    }

    public var currentDimOpacity: Double {
        currentIntensity * settings.dimness.peakOpacity
    }

    public var currentWarmOpacity: Double {
        currentIntensity * settings.warmth.peakOpacity
    }

    public var channelScalars: NightShiftChannelScalars {
        let dim = currentDimOpacity
        let warm = currentWarmOpacity
        let red = 1 - dim
        let green = (1 - dim) * (1 - warm * settings.warmth.greenKill)
        let blue = (1 - dim) * (1 - warm)
        return NightShiftChannelScalars(red: red, green: green, blue: blue)
    }

    public var isActiveNow: Bool { currentDimOpacity > 0.001 || currentWarmOpacity > 0.001 }

    // MARK: Day preview

    public func runDayNightPreview(duration: TimeInterval = 9) {
        guard settings.isEnabled else { return }
        timers.preview?.invalidate()

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = activeTimeZone
        previewStart = calendar.startOfDay(for: Date())
        previewStep = 0
        previewProgress = 0
        previewDate = previewStart

        let stepInterval = duration / Double(Self.previewSteps)
        let timer = Timer(timeInterval: stepInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.advancePreview() }
        }
        RunLoop.main.add(timer, forMode: .common)
        timers.preview = timer
    }

    private func advancePreview() {
        previewStep += 1
        let fraction = min(Double(previewStep) / Double(Self.previewSteps), 1)
        previewProgress = fraction
        previewDate = previewStart.addingTimeInterval(24 * 60 * 60 * fraction)
        if fraction >= 1 {
            timers.preview?.invalidate()
            timers.preview = nil
            previewProgress = nil
            previewDate = nil
        }
    }

    // MARK: Schedule summary

    public func scheduleMenuLabel(now: Date? = nil, locale: Locale = .current) -> LocalizedStringResource {
        switch settings.scheduleMode {
        case .alwaysOn:
            return settings.scheduleMode.displayName
        case .manual:
            let on = clockLabel(minutes: settings.manualOnMinutes, locale: locale)
            let off = clockLabel(minutes: settings.manualOffMinutes, locale: locale)
            return "Manual · \(on)–\(off)"
        case .solar:
            guard let window = solarWindow(at: now ?? tick) else {
                return "Sunrise/sunset unavailable at this location today."
            }
            let clock = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: region.timeZone)
            let sunset = window.dusk.formatted(clock), sunrise = window.dawn.formatted(clock)
            return "Auto · \(sunset)–\(sunrise)"
        }
    }

    public func scheduleSummary(
        now: Date = Date(),
        locale: Locale = .current
    ) -> LocalizedStringResource {
        let fade = Self.fadeLabel(
            minutes: settings.fadeMinutes,
            locale: locale
        )
        switch settings.scheduleMode {
        case .alwaysOn:
            if !settings.isEnabled {
                return "Off. Set to always on."
            }
            return "Always on. Tints the screen at full strength around the clock."

        case .manual:
            let on = clockLabel(
                minutes: settings.manualOnMinutes,
                locale: locale
            )
            let off = clockLabel(
                minutes: settings.manualOffMinutes,
                locale: locale
            )
            if !settings.isEnabled {
                return "Off. Manual: on \(on), off \(off)."
            }
            if isActiveNow {
                let percent = currentIntensity.formatted(
                    .percent.precision(.fractionLength(0)).locale(locale)
                )
                return "Active now (\(percent)). Manual: on \(on), off \(off) · \(fade) fade."
            }
            return "Idle until \(on). Manual · \(fade) fade."

        case .solar:
            let region = self.region
            let tz = region.timeZone
            guard let window = solarWindow(at: now) else {
                return "Sunrise/sunset unavailable at this location today."
            }

            let formatter = DateFormatter()
            formatter.timeZone = tz
            formatter.locale = locale
            formatter.setLocalizedDateFormatFromTemplate("jmm")

            let sunset = formatter.string(from: window.dusk)
            let sunrise = formatter.string(from: window.dawn)

            if !settings.isEnabled {
                return "Off. \(region.name): sunset \(sunset), sunrise \(sunrise)."
            }
            if isActiveNow {
                let percent = currentIntensity.formatted(
                    .percent.precision(.fractionLength(0)).locale(locale)
                )
                return "Active now (\(percent)). \(region.name) sunrise \(sunrise) · \(fade) fade."
            }
            return "Idle until sunset (\(sunset)) in \(region.name) · \(fade) fade."
        }
    }

    // MARK: Ramp math

    private func intensity(at date: Date) -> Double {
        switch settings.scheduleMode {
        case .manual:
            return manualIntensity(at: date)
        case .solar:
            return solarIntensity(at: date)
        case .alwaysOn:
            return 1
        }
    }

    private func manualIntensity(at date: Date) -> Double {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let startOfToday = calendar.startOfDay(for: date)
        for dayOffset in [0, -1] {
            guard
                let base = calendar.date(byAdding: .day, value: dayOffset, to: startOfToday),
                let on = calendar.date(byAdding: .minute, value: settings.manualOnMinutes, to: base),
                let rawOff = calendar.date(byAdding: .minute, value: settings.manualOffMinutes, to: base)
            else { continue }
            let off = rawOff <= on ? rawOff.addingTimeInterval(86_400) : rawOff
            if date >= on, date < off {
                return ramp(now: date, dusk: on, dawn: off)
            }
        }
        return 0
    }

    private func solarIntensity(at date: Date) -> Double {
        guard let window = solarWindow(at: date) else { return 0 }
        return ramp(now: date, dusk: window.dusk, dawn: window.dawn)
    }

    private func solarWindow(at date: Date) -> (dusk: Date, dawn: Date)? {
        let region = self.region
        let tz = region.timeZone
        guard let today = SolarTime.sunriseSunset(
            latitude: region.latitude, longitude: region.longitude, on: date, timeZone: tz
        ) else {
            return nil
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let beforeSunrise = date < today.sunrise
        guard let adjacentDay = calendar.date(byAdding: .day, value: beforeSunrise ? -1 : 1, to: date) else { return nil }
        let adjacent = SolarTime.sunriseSunset(
            latitude: region.latitude, longitude: region.longitude, on: adjacentDay, timeZone: tz
        )
        return beforeSunrise
            ? (adjacent?.sunset ?? today.sunset.addingTimeInterval(-86_400), today.sunrise)
            : (today.sunset, adjacent?.sunrise ?? today.sunrise.addingTimeInterval(86_400))
    }

    private func ramp(now: Date, dusk: Date, dawn: Date) -> Double {
        guard now > dusk, now < dawn else { return 0 }
        let interval = max(transitionInterval, 1)
        let up = now.timeIntervalSince(dusk) / interval
        let down = dawn.timeIntervalSince(now) / interval
        return Swift.max(0, Swift.min(1, Swift.min(up, down)))
    }
}
