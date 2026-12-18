#if canImport(SwiftUI)
import CoreText
import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Shared by the Upcoming rail and the standalone widget extension.
public struct ReleaseDayMark: View {
    #if canImport(UIKit)
    private typealias SystemFont = UIFont
    #else
    private typealias SystemFont = NSFont
    #endif
    let date: Date
    let referenceDate: Date
    let baseSize: CGFloat
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var direction

    public init(date: Date, referenceDate: Date, baseSize: CGFloat) {
        self.date = date
        self.referenceDate = referenceDate
        self.baseSize = baseSize
    }

    public var body: some View {
        var local = calendar
        local.timeZone = timeZone
        let thisWeek = local.isDate(date, equalTo: referenceDate, toGranularity: .weekOfYear)
        let style = Date.FormatStyle(locale: locale, calendar: local, timeZone: timeZone)
        let label = date.formatted(thisWeek ? style.weekday(.abbreviated) : style.month(.abbreviated))
        return VStack(alignment: .trailing, spacing: 0) {
            line(label.uppercased(with: locale), font: .systemFont(ofSize: baseSize * 0.74, weight: .bold))
            line(date.formatted(style.day()), font: .systemFont(ofSize: baseSize * 1.85, weight: .semibold))
        }
        .fixedSize()
        .accessibilityHidden(true)
    }

    private func line(_ value: String, font: SystemFont) -> some View {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: [.font: font]))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        // Align the visible ink, not the side bearing of the last digit.
        let bearing = direction == .rightToLeft ? ink.minX : CTLineGetTypographicBounds(line, nil, nil, nil) - ink.maxX
        return Text(verbatim: value).font(Font(font)).padding(.trailing, -bearing)
    }
}
#endif
