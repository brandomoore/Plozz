#if canImport(SwiftUI)
import CoreModels

/// Which technical badges the Info card keeps when they do not all fit.
///
/// The card tries, widest first: the badges beside the meta line, then the badges on
/// their own line under it (all of them, then one fewer at a time, each step with and
/// without the channel layouts), and only then the meta line alone. This type owns the
/// order in which badges give way; `InfoPanelView` owns drawing the rows.
struct InfoBadgeFit: Equatable {
    let badges: [MediaBadge]

    init(_ badges: [MediaBadge]) {
        self.badges = badges
    }

    /// The higher the rank, the longer a badge stays. Dolby Vision and Atmos are what
    /// the viewer chose the file for; the resolution is the easiest to infer from the
    /// picture and goes first among the capability badges.
    static func keepRank(_ badge: MediaBadge) -> Int {
        switch badge.style {
        case .dolby where badge.label.hasPrefix("Dolby Vision"): 100
        case _ where badge.label.localizedCaseInsensitiveContains("Atmos"): 90
        case .hdr: 70
        case .dolby, .dts, .audio: 50
        case .prominent: 40
        case .spec: 30
        case .sdr: 20
        case .rating: 10
        }
    }

    /// The `count` highest ranked badges, still in their original order. Of two equally
    /// ranked badges the earlier one stays.
    func keeping(_ count: Int) -> [MediaBadge] {
        guard count < badges.count else { return badges }
        let kept = badges.enumerated()
            .sorted { (Self.keepRank($0.element), -$0.offset) > (Self.keepRank($1.element), -$1.offset) }
            .prefix(max(count, 0))
            .map(\.offset)
        return kept.sorted().map { badges[$0] }
    }

    /// How many badges each stacked row keeps, widest first: all of them, then one
    /// fewer at a time for three steps, then a single badge.
    ///
    /// Never fewer than one: an empty stacked row would be as narrow as the meta line
    /// alone and be picked over the one-badge row. Repeats (fewer than four badges)
    /// are harmless, a `ViewThatFits` takes the first row that fits.
    var stackedKeepCounts: [Int] {
        let n = badges.count
        return [max(n, 1), max(n - 1, 1), max(n - 2, 1), max(n - 3, 1), 1]
    }

    /// The badges of each stacked row, widest first. Every step is tried with the channel
    /// layouts and then without them, so "7.1" gives way before a whole badge does.
    var stackedRows: [[MediaBadge]] {
        var rows: [[MediaBadge]] = []
        for count in stackedKeepCounts {
            let kept = keeping(count)
            for row in [kept, kept.map(\.withoutChannelLayout)] where row != rows.last {
                rows.append(row)
            }
        }
        return rows
    }
}
#endif
