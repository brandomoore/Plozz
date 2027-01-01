#if os(tvOS)
import CoreGraphics
import FeatureLiveTVCore
import Foundation

enum LiveTVGlassLineupMetrics {
    typealias Base = LiveTVGlassTagSheetMetrics
    static let subtitleSize: CGFloat = 25
    static let subtitleTop: CGFloat = Base.padding + Base.titleHeight + 10
    static let sublabelSize: CGFloat = 23
    static let keepRowHeight: CGFloat = 60
    static let keepRowHeightWithNote: CGFloat = 76
    static let keepRowRadius: CGFloat = 22
    static let wordGap: CGFloat = 22
    static let lineGap: CGFloat = 2

    static var fixedRowTop: CGFloat { Base.padding + Base.titleHeight + 14 + 34 + 22 }
    static var fixedHeight: CGFloat { fixedRowTop + Base.chipHeight + 18 }
}

enum LiveTVGlassLineupText {
    static var title: LocalizedStringResource { "My Channels" }
    static var subtitle: LocalizedStringResource { "Only these channels are loaded, given guides and searched." }
    static var findCountry: LocalizedStringResource { "Find a country" }
    static var apply: LocalizedStringResource { "Apply" }
    static var withoutCountryNote: LocalizedStringResource { "Kept unless you remove them — the 4K groups are here." }
    static var adultNote: LocalizedStringResource { "Off unless turned on with the Parental PIN. Never on Kids profiles." }
    static var adultNeedsPINNote: LocalizedStringResource {
        "To turn this on, first set a Parental PIN in Settings, under Manage Plozz."
    }
    static var alwaysKeep: LocalizedStringResource { "Always Keep" }

    static func countResource(kept: Int, total: Int, locale: Locale) -> LocalizedStringResource {
        "\(kept.formatted(.number.locale(locale))) of \(total.formatted(.number.locale(locale))) channels"
    }

    static func count(kept: Int, total: Int) -> String {
        LiveTVDisplayText.resolve(countResource(kept: kept, total: total, locale: .current), locale: .current)
    }

    static func noMatchResource(_ query: String) -> LocalizedStringResource { "No countries match “\(query)”" }

    static func noMatch(_ query: String) -> String { LiveTVDisplayText.resolve(noMatchResource(query), locale: .current) }

    struct KeepRow: Equatable {
        let keep: LiveTVLineupKeep
        let title: LocalizedStringResource
        let note: LocalizedStringResource?
        var height: CGFloat { note == nil ? LiveTVGlassLineupMetrics.keepRowHeight : LiveTVGlassLineupMetrics.keepRowHeightWithNote }
    }

    static var keepRows: [KeepRow] {
        [
            KeepRow(keep: .favouritesAndRecents, title: "Favourites and Recently Watched", note: nil),
            KeepRow(keep: .liveEvents, title: "All Live Events", note: "From every country"),
            KeepRow(keep: .searchLeftOut, title: "Left-out Channels in Search", note: "By name only, without guide")
        ]
    }
}
#endif
