import CoreModels
import Foundation

public struct LiveTVChannelCardContent: Equatable, Sendable {
    public let title: String
    public let subtitle: String?
    public let badges: [String]
    public let number: Int

    public init(
        channel: LiveTVChannel, measured: LiveChannelResolutionLabel?, now: Date,
        calendar: Calendar = .current, locale: Locale = .current
    ) {
        number = channel.number
        if let slot = channel.eventSlot, let event = slot.title {
            title = event
            let start = slot.start.map { start in
                calendar.isDate(start, inSameDayAs: now)
                    ? start.formatted(Date.FormatStyle(
                        date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
                    : start.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                        .month(.abbreviated).day().hour().minute())
            }
            let parts = [LiveTVEventSlotClassifier.service(in: channel.name), start].compactMap { $0 }
            subtitle = parts.isEmpty ? nil : parts.joined(separator: " · ")
        } else {
            title = channel.loopTitle ?? channel.name
            subtitle = nil
        }
        let quality = IPTVChannelTag.displayTexts(for: channel.tags.filter(\.isResolutionClaim), measured: measured)
        let country = channel.tags.first { $0.country != nil }.map(\.badgeText)
        badges = (channel.loopTitle == nil ? [] : ["24/7"]) + quality + (country.map { [$0] } ?? [])
    }
}
